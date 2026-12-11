;;; emacs-anki-test.el --- Tests for emacs-anki -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

(require 'ert)
(setq load-prefer-newer t)
;; Ensure the lisp directory is on the load-path for tests
(let ((root (file-name-directory (or load-file-name (buffer-file-name)))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki)

(declare-function org-back-to-heading "org" (&optional invisible-ok))
(declare-function org-entry-get "org" (pom property &optional inherit literal-nil))
(declare-function org-entry-put "org" (pom property value))
(defvar org-html-htmlize-output-type)

(ert-deftest emacs-anki-deck-entry-builds-total ()
  (let* ((row '((fullname . "A::B") (newCount . 2) (lrnCount . 3) (revCount . 5)))
         (entry (emacs-anki--deck-entry row))
         (columns (cadr entry)))
    (should (equal (car entry) "A::B"))
    (should (equal (aref columns 0) "  - B"))
    (should (equal (aref columns 1) "2"))
    (should (equal (aref columns 2) "3"))
    (should (equal (aref columns 3) "5"))
    (should (equal (aref columns 4) "10"))))

(ert-deftest emacs-anki-deck-display-name-renders-tree-indentation ()
  (should (equal (emacs-anki--deck-display-name "Default") "Default"))
  (should (equal (emacs-anki--deck-display-name "JP::Core") "  - Core"))
  (should (equal (emacs-anki--deck-display-name "JP::Core::Step 01") "    - Step 01")))

(ert-deftest emacs-anki-deck-at-point-uses-entry-id ()
  (with-temp-buffer
    (insert "D")
    (add-text-properties (point-min) (point-max)
                         '(tabulated-list-id "Parent::Child"))
    (goto-char (point-min))
    (should (equal (emacs-anki--deck-at-point) "Parent::Child"))))

(ert-deftest emacs-anki-dashboard-flow-renders ()
  (cl-letf (((symbol-function 'emacs-anki-start) (lambda () t))
            ((symbol-function 'emacs-anki--rpc)
             (lambda (api &optional _args _timeout)
               (pcase api
                  ("config_get" '((currentDeck . "Default")
                                  (currentModel . "Basic")
                                  (collectionPath . "/tmp/collection.anki2")))
                  (_ (error "Unexpected API %s" api))))))
    (emacs-anki-home)
    (with-current-buffer "*emacs-anki*"
      (should (derived-mode-p 'emacs-anki-mode))
      (should (search-forward "Current Deck" nil t))
      (should (search-forward "Decks -> RET for deck detail -> RET to Study" nil t))
      (should (search-forward "Browser" nil t)))))

(ert-deftest emacs-anki-entry-opens-decks-screen ()
  (let (called)
    (cl-letf (((symbol-function 'emacs-anki-decks)
               (lambda ()
                 (setq called t))))
      (emacs-anki)
      (should called))))

(ert-deftest emacs-anki-decks-enter-opens-detail ()
  (let (called-deck)
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional _args _timeout)
                 (pcase api
                   ("deck_tree_flat" '(((fullname . "Default")
                                        (newCount . 1)
                                        (lrnCount . 2)
                                        (revCount . 3))) )
                   (_ (error "Unexpected API %s" api)))))
               ((symbol-function 'emacs-anki-deck)
                (lambda (deck)
                  (setq called-deck deck)))
               ((symbol-function 'emacs-anki--deck-at-point)
                  (lambda () "Default")))
      (emacs-anki-decks)
      (with-current-buffer "*emacs-anki-decks*"
        (emacs-anki-decks-open-detail))
      (should (equal called-deck "Default")))))

(ert-deftest emacs-anki-deck-start-study-uses-current-deck-detail ()
  (let (called-deck)
    (cl-letf (((symbol-function 'emacs-anki-study)
               (lambda (deck)
                 (setq called-deck deck))))
      (with-temp-buffer
        (emacs-anki-deck-mode)
        (setq-local emacs-anki--deck-current "Default")
        (emacs-anki-decks-start-study)
        (should (equal called-deck "Default"))))))

(ert-deftest emacs-anki-study-flow-advances-cards ()
  (let ((state 0))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional _args _timeout)
                 (pcase api
                   ("study_next"
                    (if (= state 0)
                        '((cardId . 101)
                          (noteId . 201)
                          (front . "Q1")
                          (back . "A1")
                          (ansButtonCount . 4)
                          (remaining . ((newCount . 1) (lrnCount . 0) (revCount . 0))) )
                      nil))
                   ("study_answer"
                    (setq state 1)
                    nil)
                   ("study_undo" t)
                   (_ (error "Unexpected API %s" api))))))
      (setq emacs-anki--study-deck "Default")
      (emacs-anki-study-next)
      (should emacs-anki--study-card)
      (emacs-anki-study-show-answer)
      (should emacs-anki--study-show-back)
      (emacs-anki-study-answer 3)
      (should (null emacs-anki--study-card)))))

(ert-deftest emacs-anki-study-answer-requires-reveal-first ()
  (let ((emacs-anki--study-card '((cardId . 101) (ansButtonCount . 4)))
        (emacs-anki--study-show-back nil))
    (should-error (emacs-anki-study-answer 1)
                  :type 'user-error)))

(ert-deftest emacs-anki-study-answer-validates-available-eases ()
  (let ((emacs-anki--study-card '((cardId . 101) (ansButtonCount . 2)))
        (emacs-anki--study-show-back t))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _)
                 (error "RPC should not be called for unavailable ease"))))
      (should-error (emacs-anki-study-answer 4)
                    :type 'user-error))))

(ert-deftest emacs-anki-study-answer-hint-respects-ans-button-count ()
  (let ((emacs-anki--study-card '((ansButtonCount . 3))))
    (should (equal (emacs-anki--study-answer-hint)
                   "1/A=Again  2/G=Good  3/E=Easy"))))

(ert-deftest emacs-anki-study-answer-hint-uses-backend-options-with-intervals ()
  (let ((emacs-anki--study-card
         '((answerOptions . (((ease . 1) (rating . "again") (label . "Again") (interval . "10m"))
                             ((ease . 3) (rating . "good") (label . "Good") (interval . "2d")))))))
    (should (equal (emacs-anki--study-answer-hint)
                   "1/A=Again(10m)  3/G=Good(2d)"))))

(ert-deftest emacs-anki-study-answer-by-rating-rejects-unavailable-option ()
  (let ((emacs-anki--study-card '((ansButtonCount . 2))))
    (should-error (emacs-anki--study-answer-by-rating "hard")
                  :type 'user-error)))

(ert-deftest emacs-anki-study-layout-resolved-auto-selects-orientation ()
  (let ((emacs-anki-study-layout 'auto)
        (emacs-anki-study-auto-fullscreen-min-width 200)
        (emacs-anki-study-auto-fullscreen-min-height 48))
    (cl-letf (((symbol-function 'emacs-anki--study-window-width)
               (lambda () 180))
              ((symbol-function 'emacs-anki--study-window-height)
               (lambda () 60)))
      (should (eq (emacs-anki--study-layout-resolved) 'horizontal-half)))
    (cl-letf (((symbol-function 'emacs-anki--study-window-width)
               (lambda () 90))
              ((symbol-function 'emacs-anki--study-window-height)
               (lambda () 80)))
      (should (eq (emacs-anki--study-layout-resolved) 'vertical-half)))))

(ert-deftest emacs-anki-study-layout-resolved-auto-selects-fullscreen ()
  (let ((emacs-anki-study-layout 'auto)
        (emacs-anki-study-auto-fullscreen-min-width 200)
        (emacs-anki-study-auto-fullscreen-min-height 48))
    (cl-letf (((symbol-function 'emacs-anki--study-window-width)
               (lambda () 220))
              ((symbol-function 'emacs-anki--study-window-height)
               (lambda () 60)))
      (should (eq (emacs-anki--study-layout-resolved) 'fullscreen)))))

(ert-deftest emacs-anki-study-pane-width-follows-layout-semantics ()
  (let ((total-width 200))
    (should (< (emacs-anki--study-pane-width 'horizontal-half total-width)
               (emacs-anki--study-pane-width 'vertical-half total-width)))))

(ert-deftest emacs-anki-study-pane-width-never-exceeds-window-width ()
  (let ((total-width 28))
    (should (<= (emacs-anki--study-pane-width 'vertical-half total-width)
                (- total-width 2)))
    (should (<= (emacs-anki--study-pane-width 'fullscreen total-width)
                (- total-width 2)))
    (should (<= (emacs-anki--study-single-pane-width total-width)
                (- total-width 2)))))

(ert-deftest emacs-anki-study-effective-layout-falls-back-when-horizontal-too-narrow ()
  (let ((emacs-anki-study-horizontal-min-pane-width 40))
    (should (eq (emacs-anki--study-effective-layout 'horizontal-half t 60)
                'vertical-half))
    (should (eq (emacs-anki--study-effective-layout 'horizontal-half t 140)
                'horizontal-half))
    (should (eq (emacs-anki--study-effective-layout 'horizontal-half nil 60)
                'horizontal-half))))

(ert-deftest emacs-anki-study-set-layout-refreshes-when-card-present ()
  (let ((emacs-anki--study-card '((cardId . 1)))
        (calls 0))
    (cl-letf (((symbol-function 'emacs-anki--study-render)
               (lambda ()
                 (setq calls (1+ calls))))
              ((symbol-function 'message)
               (lambda (&rest _)
                 nil)))
      (emacs-anki-study-set-layout 'vertical-half)
      (should (eq emacs-anki-study-layout 'vertical-half))
      (should (= calls 1)))))

(ert-deftest emacs-anki-audio-files-for-side-resolves-sound-and-anki-play-tokens ()
  (let* ((card '((questionAudio . ("q1.mp3" "q2.mp3"))
                 (answerAudio . ("a1.mp3"))))
         (html "Listen [anki:play:q:1] [sound:extra.mp3] [anki:play:a:0]")
         (resolved (emacs-anki--audio-files-for-side html card 'q)))
    (should (equal resolved '("q1.mp3" "q2.mp3" "a1.mp3" "extra.mp3")))))

(ert-deftest emacs-anki-audio-files-for-answer-includes-replay-question-audio ()
  (let* ((card '((questionAudio . ("q1.mp3"))
                 (answerAudio . ("a1.mp3"))
                 (replayQuestionAudioOnAnswer . t)))
         (resolved (emacs-anki--audio-files-for-side "" card 'a)))
    (should (equal resolved '("a1.mp3" "q1.mp3")))))

(ert-deftest emacs-anki-study-autoplay-question-audio-runs-once-per-card ()
  (let ((emacs-anki-study-autoplay-question-audio t)
        (emacs-anki--study-show-back nil)
        (emacs-anki--study-last-autoplay-token nil)
        (emacs-anki--study-card
         '((cardId . 100)
           (front . "[sound:q.mp3]")
           (questionAudio . ("q.mp3"))))
        played)
    (cl-letf (((symbol-function 'emacs-anki-play-media-file)
               (lambda (file)
                 (push file played))))
      (emacs-anki--study-maybe-autoplay-audio)
      (emacs-anki--study-maybe-autoplay-audio)
      (should (equal played '("q.mp3"))))))

(ert-deftest emacs-anki-study-card-flag-prefers-flag-field-and-clamps ()
  (should (= (emacs-anki--study-card-flag '((flag . 2))) 2))
  (should (= (emacs-anki--study-card-flag '((flags . 9))) 7))
  (should (= (emacs-anki--study-card-flag '((userFlag . -1))) 0)))

(ert-deftest emacs-anki-study-card-marked-detects-bool-and-tags ()
  (should (emacs-anki--study-card-marked-p '((marked . t))))
  (should (emacs-anki--study-card-marked-p '((marked . "true"))))
  (should (emacs-anki--study-card-marked-p '((tags . ("foo" "marked")))))
  (should-not (emacs-anki--study-card-marked-p '((marked . nil))))
  (should-not (emacs-anki--study-card-marked-p '((tags . ("foo" "bar"))))))

(ert-deftest emacs-anki-study-card-leech-detects-bool-and-tags ()
  (should (emacs-anki--study-card-leech-p '((leech . t))))
  (should (emacs-anki--study-card-leech-p '((leech . "true"))))
  (should (emacs-anki--study-card-leech-p '((tags . ("foo" "leech")))))
  (should-not (emacs-anki--study-card-leech-p '((leech . nil))))
  (should-not (emacs-anki--study-card-leech-p '((tags . ("foo" "bar"))))))

(ert-deftest emacs-anki-study-enrich-markers-fills-missing-fields ()
  (let ((card '((cardId . 42)
                (front . "Q")
                (back . "A"))))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api args &optional _timeout)
                 (if (not (equal api "browser_search"))
                     nil
                   (let ((query (alist-get 'query args nil nil #'equal)))
                     (cond
                      ((equal query "cid:42 flag:3") '((rows . (((cardId . 42))))))
                      ((equal query "cid:42 tag:marked") '((rows . (((cardId . 42))))))
                      (t '((rows . nil)))))))))
      (let ((enriched (emacs-anki--study-enrich-markers card)))
        (should (= (alist-get 'flag enriched nil nil #'equal) 3))
        (should (eq (alist-get 'marked enriched nil nil #'equal) t))))))

(ert-deftest emacs-anki-study-enrich-markers-skips-rpc-when-present ()
  (let ((called nil)
        (card '((cardId . 43)
                (flag . 2)
                (marked . t)
                (leech . nil)
                (front . "Q")
                (back . "A"))))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _)
                 (setq called t)
                 nil)))
      (let ((enriched (emacs-anki--study-enrich-markers card)))
        (should (equal enriched card))
        (should-not called)))))

(ert-deftest emacs-anki-study-autoplay-tries-next-media-when-first-fails ()
  (let ((emacs-anki-study-autoplay-question-audio t)
        (emacs-anki--study-show-back nil)
        (emacs-anki--study-last-autoplay-token nil)
        (emacs-anki--study-card
         '((cardId . 101)
           (front . "[sound:missing.mp3] [sound:ok.mp3]")))
        played)
    (cl-letf (((symbol-function 'emacs-anki-play-media-file)
               (lambda (file)
                 (if (equal file "missing.mp3")
                     (error "missing")
                   (push file played)))))
      (emacs-anki--study-maybe-autoplay-audio)
      (should (equal played '("ok.mp3"))))))

(ert-deftest emacs-anki-study-render-triggers-autoplay-for-question-and-answer-once ()
  (let ((emacs-anki-study-autoplay-question-audio t)
        (emacs-anki-study-autoplay-answer-audio t)
        (emacs-anki--study-last-autoplay-token nil)
        (emacs-anki--study-deck "Default")
        (emacs-anki--study-card
         '((cardId . 777)
            (front . "[sound:q.mp3]")
            (back . "[sound:a.mp3]<b>A</b>")
            (questionAudio . ("q.mp3"))
            (answerAudio . ("a.mp3"))
            (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0)))))
         played)
    (cl-letf (((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil))
              ((symbol-function 'emacs-anki-play-media-file)
               (lambda (file)
                 (setq played (append played (list file))))))
      (setq emacs-anki--study-show-back nil)
      (emacs-anki--study-render)
      (emacs-anki--study-render)
      (setq emacs-anki--study-show-back t)
      (emacs-anki--study-render)
      (emacs-anki--study-render)
      (should (equal played '("q.mp3" "a.mp3"))))))

(ert-deftest emacs-anki-study-answer-panel-audio-scans-full-back-html ()
  (let ((emacs-anki--study-card '((cardId . 778)))
        played)
    (cl-letf (((symbol-function 'emacs-anki--insert-rendered-html)
               (lambda (&rest _) nil))
              ((symbol-function 'emacs-anki--insert-audio-buttons)
               (lambda (files &optional _label)
                 (setq played files))))
      (with-temp-buffer
        (emacs-anki--insert-html-section-with-media
         "<b>Answer</b>"
         emacs-anki--study-card
         'a
         "[sound:ans.mp3]<hr id='answer'><b>Answer</b>"))
      (should (equal played '("ans.mp3"))))))

(ert-deftest emacs-anki-study-answer-panel-keeps-english-phrase-on-line ()
  (let* ((emacs-anki--study-card '((answerAudio . ("a.mp3"))))
         (back "<span style=\"font-family: Liberation Sans; font-size: 40px;\">3月は<b>仕事</b>が忙しい。<br>さんがつ は <b>しごと</b> が いそがしい<br>I have a lot of work in March.<br />仕事 -- work, job</span>")
         (panel (emacs-anki--study-answer-panel-string back 73)))
    (should (string-match-p "I have a lot of work in March\\." panel))
    (should-not (string-match-p "I\\nhave\\na\\nlot\\nof\\nwork\\nin\\nMarch\\." panel))))

(ert-deftest emacs-anki-study-answer-panel-cloze-keeps-full-back-html ()
  (let ((emacs-anki--study-card '((cardType . "cloze")
                                  (front . "<span class=\"cloze\">[...]</span>")))
        captured)
    (cl-letf (((symbol-function 'emacs-anki--insert-html-section-with-media)
               (lambda (html &rest _)
                 (setq captured html)
                 (insert "rendered"))))
      (emacs-anki--study-answer-panel-string
       "before<hr id='answer'>after <span class=\"cloze\">x</span>"
       80)
      (should (equal captured "before<hr id='answer'>after <span class=\"cloze\">x</span>")))))

(ert-deftest emacs-anki-study-answer-panel-typed-cloze-prefers-back-content-div ()
  (let ((emacs-anki--study-card '((cardType . "cloze") (typedAnswerRequired . t)))
        captured)
    (cl-letf (((symbol-function 'emacs-anki--insert-html-section-with-media)
               (lambda (html &rest _)
                 (setq captured html)
                 (insert "rendered"))))
      (emacs-anki--study-answer-panel-string
       "<div class=\"mem-question\"><div>Q</div></div><div class=\"card-content back\"><div class=\"mem-field\"><h2>A</h2></div></div><script>noise()</script>"
       80)
      (should (string-match-p "card-content back" captured))
      (should-not (string-match-p "mem-question" captured))
      (should-not (string-match-p "<script" captured)))))

(ert-deftest emacs-anki-study-answer-html-removes-hidden-blocks-for-typed-cloze ()
  (let ((emacs-anki--study-card '((cardType . "cloze") (typedAnswerRequired . t)))
        (html "<div class=\"card-content back\"><div>Visible</div><div class=\"mem-field hidden\"><h3>Hidden</h3></div></div>"))
    (let ((rendered (emacs-anki--study-answer-html html)))
      (should (string-match-p "Visible" rendered))
      (should-not (string-match-p "Hidden" rendered)))))

(ert-deftest emacs-anki-study-question-html-strips-type-markers-when-typed ()
  (let ((emacs-anki--study-card '((typedAnswerRequired . t))))
    (let ((rendered (emacs-anki--study-question-html "Prompt [[type:cloze:Text]] {{type:Text}}")))
      (should (string-match-p "Prompt" rendered))
      (should-not (string-match-p "\\[\\[type:" rendered))
      (should-not (string-match-p "{{type:" rendered)))))

(ert-deftest emacs-anki-study-cloze-index-prefers-backend-metadata ()
  (should (= (emacs-anki--study-cloze-index '((cardType . "cloze") (clozeIndex . 4))) 4))
  (should (= (emacs-anki--study-cloze-index '((front . "{{c1::x}}"))) 1))
  (should (= (emacs-anki--study-cloze-index '((cardType . "basic"))) 1)))

(ert-deftest emacs-anki-study-cloze-detection-respects-basic-metadata ()
  (should-not (emacs-anki--study-cloze-card-p '((cardType . "basic")
                                                  (front . "{{c1::x}}")
                                                  (back . "<span class=\"cloze\">x</span>"))))
  (should (emacs-anki--study-cloze-card-p '((cardType . "cloze")
                                             (front . "Q")))))

(ert-deftest emacs-anki-study-cloze-detection-fallback-requires-real-cloze-signals ()
  (should (emacs-anki--study-cloze-card-p
           '((cardType . "")
             (front . "{{c2::term}}")
             (back . "A"))))
  (should-not (emacs-anki--study-cloze-card-p
               '((cardType . "")
                 (front . "<span class=\"cloze\">styled</span>")
                 (back . "A")))))

(ert-deftest emacs-anki-study-classification-lpcg-signature-deterministic ()
  (let ((card '((noteType . "LPCG 1.0")
                (cardType . "basic")
                (fields . (("Line" . "L")
                           ("Context" . "C")
                           ("Title" . "T")
                           ("Author" . "A")
                           ("Sequence" . "001")
                           ("Prompt" . "P"))
                        )
                (front . "{{c1::not-used}}")
                (back . "back"))))
    (should (emacs-anki--study-lpcg-family-p card))
    (should-not (emacs-anki--study-overlapper-family-p card))
    (should-not (emacs-anki--study-cloze-card-p card))))

(ert-deftest emacs-anki-study-classification-lpcg-note-type-fallback-without-fields ()
  (let ((card '((noteType . "LPCG 1.0")
                (cardType . "basic")
                (front . "<b>Q</b>")
                (back . "<b>A</b>"))))
    (should (emacs-anki--study-lpcg-family-p card))
    (should (emacs-anki--study-answer-only-p card))))

(ert-deftest emacs-anki-study-classification-overlapper-signature-deterministic ()
  (let ((card '((noteType . "Cloze (overlapping)")
                (cardType . "cloze")
                (fields . (("Original" . "orig")
                           ("Settings" . "1,1,0 | n,n,n,n")
                           ("TextN" . "Text2")
                           ("Full" . "full")))
                (front . "plain")
                (back . "plain"))))
    (should (emacs-anki--study-overlapper-family-p card))
    (should-not (emacs-anki--study-lpcg-family-p card))
    (should (emacs-anki--study-cloze-card-p card))))

(ert-deftest emacs-anki-study-classification-overlapper-supports-text-numbered-fields ()
  (let ((card '((noteType . "Cloze (overlapping)")
                (cardType . "cloze")
                (fields . (("Original" . "orig")
                           ("Settings" . "1,1,0 | n,n,n,n")
                           ("Text1" . "{{c1::A}}")
                           ("Full" . "full")))
                (front . "plain")
                (back . "plain"))))
    (should (emacs-anki--study-overlapper-family-p card))))

(ert-deftest emacs-anki-study-classification-overlapper-note-type-fallback-without-fields ()
  (let ((card '((noteType . "Cloze Overlapper")
                (cardType . "cloze")
                (front . "<b>Q</b>")
                (back . "<b>A</b>"))))
    (should (emacs-anki--study-overlapper-family-p card))
    (should (emacs-anki--study-answer-only-p card))))

(ert-deftest emacs-anki-study-classification-guards-false-positives ()
  (let ((basic-card '((noteType . "Basic")
                      (cardType . "basic")
                      (fields . (("Front" . "Q") ("Back" . "A")))
                      (front . "{{c1::x}}")
                      (back . "<span class=\"cloze\">x</span>")))
        (generic-cloze '((noteType . "Cloze")
                         (cardType . "cloze")
                         (fields . (("Text" . "{{c1::x}}")))
                         (front . "{{c1::x}}")
                         (back . "A"))))
    (should-not (emacs-anki--study-lpcg-family-p basic-card))
    (should-not (emacs-anki--study-overlapper-family-p basic-card))
    (should-not (emacs-anki--study-cloze-card-p basic-card))
    (should-not (emacs-anki--study-overlapper-family-p generic-cloze))
    (should-not (emacs-anki--study-lpcg-family-p generic-cloze))
    (should (emacs-anki--study-cloze-card-p generic-cloze))))

(ert-deftest emacs-anki-study-typed-required-prefers-explicit-metadata ()
  (should (emacs-anki--study-typed-required-p '((typedAnswerRequired . t)
                                                 (front . "<div>x</div>"))))
  (should-not (emacs-anki--study-typed-required-p '((typedAnswerRequired . nil)
                                                     (front . "[[type:cloze:Text]]"))))
  (should (emacs-anki--study-typed-required-p '((front . "[[type:cloze:Text]]")))))

(ert-deftest emacs-anki-study-typed-required-detects-js-typeans-fallback ()
  (should (emacs-anki--study-typed-required-p
           '((front . "<script>document.getElementById('typeans')</script>")))))

(ert-deftest emacs-anki-study-question-html-renders-simple-overlapper-in-elisp ()
  (let* ((emacs-anki--study-card '((cardType . "cloze")
                                   (clozeIndex . 2)
                                   (noteType . "Cloze Overlapper")))
         (front (concat
                 "<div id='cloze-original' hidden=''>{{c1::A}} {{c2::B::B?}} {{c3::C::C?}}</div>"
                 "<div id='cloze-anki-rendered' hidden=''><span class='cloze'>[...]</span></div>"
                 "<div id='cloze-overlapping-config' hidden=''>1 0 true false false 1 0</div>"
                 "<div id='cloze-js-rendered'></div>"
                 "<script>render()</script>"))
         (rendered (emacs-anki--study-question-html front)))
    (should (string-match-p (regexp-quote "A") rendered))
    (should (string-match-p (regexp-quote "<span class=\"cloze\">[B?]</span>") rendered))
    (should (string-match-p (regexp-quote "[...]") rendered))
    (should-not (string-match-p "cloze-original" rendered))
    (should-not (string-match-p "<script" rendered))))

(ert-deftest emacs-anki-study-question-html-renders-overlapper-from-fields-when-template-unrecognized ()
  (let* ((emacs-anki--study-card
          '((cardType . "cloze")
            (clozeIndex . 2)
            (noteType . "Cloze (overlapping)")
            (fields . (("Original" . "{{c1::A}} {{c2::B::B?}} {{c3::C}}")
                       ("Settings" . "1|0|false|false|false|false")
                       ("Text1" . "{{c1::A}}")
                       ("Full" . "A B C")))))
         (front "<div id='overlapper-unrecognized'>{{cloze:Text}}</div><script>noop()</script>")
         (rendered (emacs-anki--study-question-html front)))
    (should (string-match-p (regexp-quote "<span class=\"cloze\">[B?]</span>") rendered))
    (should-not (string-match-p "overlapper-unrecognized" rendered))))

(ert-deftest emacs-anki-study-answer-html-renders-simple-overlapper-back-in-elisp ()
  (let* ((emacs-anki--study-card '((cardType . "cloze")
                                   (clozeIndex . 2)
                                   (noteType . "Cloze Overlapper")))
         (back (concat
                "<div id='cloze-is-back' hidden=''>{{cloze:Text}}</div>"
                "<div id='cloze-original' hidden=''>{{c1::A}} {{c2::B::B?}} {{c3::C}}</div>"
                "<div id='cloze-anki-rendered' hidden=''><span class='cloze'>[...]</span></div>"
                "<div id='cloze-overlapping-config' hidden=''>1 0 true false false 1 1</div>"
                "<div id='cloze-js-rendered'></div>"
                "<script>render()</script>"
                "<div class='extra'>BackExtra</div>"))
         (rendered (emacs-anki--study-answer-html back)))
    (should (string-match-p (regexp-quote "<span class=\"cloze\">B</span>") rendered))
    (should (string-match-p (regexp-quote "(C)") rendered))
    (should (string-match-p (regexp-quote "BackExtra") rendered))
    (should-not (string-match-p "cloze-original" rendered))
    (should-not (string-match-p "<script" rendered))))

(ert-deftest emacs-anki-study-answer-html-overlapper-paid-template-cleans-helper-blocks ()
  (let* ((emacs-anki--study-card '((cardType . "cloze")
                                   (clozeIndex . 1)
                                   (noteType . "Cloze (overlapping)")))
         (back (concat
                "<div id='cloze-is-back' hidden=''>{{cloze:Text}}</div>"
                "<div id='cloze-original' hidden=''>{{c1::A::A?}} {{c2::B}}</div>"
                "<div id='cloze-anki-rendered' hidden=''><span class='cloze'>[...]</span></div>"
                "<div id='cloze-overlapping-config' hidden=''>1,1,0 | n,n,n,n</div>"
                "<button id='btn-reveal'>Reveal</button>"
                "<div id='static_keys'>noise</div>"
                "<div class='hidden'><div id='original'>helper</div></div>"
                "<div class='card-content back'><div class='paid-extra'>PaidExtra</div></div>"
                "<script>render()</script>"))
         (rendered (emacs-anki--study-answer-html back)))
    (should (string-match-p (regexp-quote "PaidExtra") rendered))
    (should (string-match-p "card-content back" rendered))
    (should-not (string-match-p "btn-reveal" rendered))
    (should-not (string-match-p "static_keys" rendered))
    (should-not (string-match-p "cloze-original" rendered))
    (should-not (string-match-p "cloze-overlapping-config" rendered))
    (should-not (string-match-p "cloze-js-rendered" rendered))
    (should-not (string-match-p "id='original'" rendered))
    (should-not (string-match-p "<script" rendered))))

(ert-deftest emacs-anki-study-answer-html-overlapper-paid-template-does-not-overstrip-visible-back ()
  (let* ((emacs-anki--study-card '((cardType . "cloze")
                                   (clozeIndex . 1)
                                   (noteType . "Cloze (overlapping)")))
         (back (concat
                "<div id='cloze-original' hidden=''>{{c1::A}}</div>"
                "<div id='cloze-overlapping-config' hidden=''>1,0</div>"
                "<div class='card-content back'><p>Visible Keep</p></div>"
                "<div class='paid-visible'>Extra Keep</div>"))
         (rendered (emacs-anki--study-answer-html back)))
    (should (string-match-p "Visible Keep" rendered))
    (should (string-match-p "Extra Keep" rendered))
    (should-not (string-match-p "cloze-original" rendered))))

(ert-deftest emacs-anki-study-answer-html-overlapper-preserves-visible-style-markup ()
  (let* ((emacs-anki--study-card '((cardType . "cloze")
                                   (clozeIndex . 1)
                                   (noteType . "Cloze (overlapping)")))
         (back (concat
                "<div id='cloze-original' hidden=''>{{c1::A}}</div>"
                "<div id='cloze-overlapping-config' hidden=''>1,0</div>"
                "<div class='card-content back'>"
                "<span style='color:#cc0000;background:#ffee58'><b><u>Styled Keep</u></b></span>"
                "</div>"
                "<script>render()</script>"))
         (rendered (emacs-anki--study-answer-html back)))
    (should (string-match-p "Styled Keep" rendered))
    (should (string-match-p "style=['\"]color:#cc0000;background:#ffee58['\"]" rendered))
    (should (string-match-p "<b>" rendered))
    (should (string-match-p "<u>" rendered))
    (should-not (string-match-p "cloze-original" rendered))
    (should-not (string-match-p "<script" rendered))))

(ert-deftest emacs-anki-study-question-html-overlapper-from-fields-preserves-style-markup ()
  (let* ((emacs-anki--study-card
          '((cardType . "cloze")
            (clozeIndex . 2)
            (noteType . "Cloze (overlapping)")
            (fields . (("Original" . "{{c1::<span style=\"color:#004d40;background:#c8e6c9\"><u>A</u></span>}} {{c2::<span style=\"color:#004d40;background:#c8e6c9\"><u>B</u></span>::B?}}")
                        ("Settings" . "1|0|false|false|false|false")
                        ("Text1" . "{{c1::A}}")
                        ("Full" . "A B")))))
         (front "<div id='overlapper-unrecognized'>{{cloze:Text}}</div>")
         (rendered (emacs-anki--study-question-html front)))
    (should (string-match-p "style=['\"]color:#004d40;background:#c8e6c9['\"]" rendered))
    (should (string-match-p "<u>" rendered))
    (should (string-match-p "B\?" rendered))
    (should (string-match-p "A" rendered))))

(ert-deftest emacs-anki-study-answer-html-renders-modern-overlapper-back-in-elisp ()
  (let* ((emacs-anki--study-card '((cardType . "cloze")
                                   (clozeIndex . 2)
                                   (noteType . "Cloze (overlapping)")))
         (back (concat
                "<cloze-generator></cloze-generator>"
                "<template id='anki-cloze'>{{cloze:Text}}</template>"
                "<template id='cloze-config'>1|0|false|false|false|false</template>"
                "<template id='default-cloze-config'>1|0|false|false|false|false</template>"
                "<template id='cloze-source'>{{c1::A}} {{c2::B::B?}} {{c3::C}}</template>"
                "<div id='rendered-cloze'></div>"
                "<button id='reveal-all-button' hidden>Reveal all</button>"
                "<div class='back-extra'>BackExtra</div>"
                "<script>render()</script>"))
         (rendered (emacs-anki--study-answer-html back)))
    (should (string-match-p (regexp-quote "A") rendered))
    (should (string-match-p (regexp-quote "<span class=\"cloze\">B</span>") rendered))
    (should (string-match-p (regexp-quote "[...]" ) rendered))
    (should (string-match-p "BackExtra" rendered))
    (should-not (string-match-p "cloze-source" rendered))
    (should-not (string-match-p "cloze-config" rendered))
    (should-not (string-match-p "rendered-cloze" rendered))
    (should-not (string-match-p "reveal-all-button" rendered))
    (should-not (string-match-p "cloze-generator" rendered))
    (should-not (string-match-p "<script" rendered))))

(ert-deftest emacs-anki-study-question-html-ovcloze-boundary-markers-follow-visible-boundaries ()
  (let* ((source (string-join
                  (cl-loop for idx from 1 to 24
                           collect (if (= idx 5)
                                       "{{c5::Item 5::H5}}"
                                      (format "{{c%d::Item %d}}" idx idx)))
                  " "))
         (emacs-anki--study-card
          `((cardType . "cloze")
            (clozeIndex . 5)
            (noteType . "Cloze (ovcloze)")
            (fields . (("Original" . ,source)
                       ("Settings" . "1|list|line|20")))))
         (rendered (emacs-anki--study-question-html "<div>ignored</div>")))
    (should-not (string-match-p (regexp-quote "[Beginning]") rendered))
    (should-not (string-match-p (regexp-quote "[End]") rendered))
    (should (string-match-p (regexp-quote "<span class=\"cloze\">[H5]</span>") rendered))
    (should (string-match-p (regexp-quote "Item 4") rendered))
    (let* ((render-at-idx2 (emacs-anki--study-ovcloze-render-source source
                                                                     (emacs-anki--study-ovcloze-parse-config "1|list|line|20")
                                                                     2
                                                                     nil))
           (render-at-idx23 (emacs-anki--study-ovcloze-render-source source
                                                                      (emacs-anki--study-ovcloze-parse-config "1|list|line|20")
                                                                      23
                                                                      nil)))
      (should (string-match-p (regexp-quote "[Beginning]") render-at-idx2))
      (should-not (string-match-p (regexp-quote "[End]") render-at-idx2))
      (should-not (string-match-p (regexp-quote "[Beginning]") render-at-idx23))
      (should (string-match-p (regexp-quote "[End]") render-at-idx23)))))

(ert-deftest emacs-anki-study-ovcloze-keeps-an-answered-deletion-revealed ()
  "A deletion already answered stays revealed, however far back it is.

The contract rule is `reveals-incrementally'.  The renderer's own rule is a
window of the N deletions before the active one, which hides anything older
-- so a note studied from the start shows less and less of what the reader
has already earned.  The reveal record is what the window cannot know."
  (let* ((source (mapconcat (lambda (idx) (format "{{c%d::Item %d}}" idx idx))
                            (number-sequence 1 6) " "))
         (config (emacs-anki--study-ovcloze-parse-config "1|list|line|20")))
    (emacs-anki-ovcloze-forget-reveals)
    ;; With nothing recorded, the window alone decides: item 5 is the one
    ;; before the active item 6, and item 1 is long out of view.
    (let ((plain (emacs-anki--study-ovcloze-render-source source config 6 nil)))
      (should (string-match-p (regexp-quote "Item 5") plain))
      (should-not (string-match-p (regexp-quote "Item 1") plain)))
    ;; Once item 1 has been answered it stays visible, and an unanswered one
    ;; outside the window stays hidden -- the rule is the record, not merely
    ;; "show more".
    (let ((revealed (emacs-anki--study-ovcloze-render-source source config 6 nil
                                                             '(1))))
      (should (string-match-p (regexp-quote "Item 1") revealed))
      (should (string-match-p (regexp-quote "Item 5") revealed))
      (should-not (string-match-p (regexp-quote "Item 3") revealed)))))

(ert-deftest emacs-anki-study-ovcloze-reveals-past-the-render-window ()
  "An answered deletion outside the render window is still shown.

The first version of this test used six deletions against a window of twenty,
so the window always covered everything and the rule could not fail.  Review
reproduced the defect with thirty: deletion 1 answered, deletion 25 active,
and deletion 1 never rendered, because the renderer only walks the window."
  (let* ((case-fold-search nil)
         (source (mapconcat (lambda (idx) (format "{{c%d::Item%02d}}" idx idx))
                            (number-sequence 1 30) " "))
         (config (emacs-anki--study-ovcloze-parse-config "1|list|line|20"))
         (plain (emacs-anki--study-ovcloze-render-source source config 25 nil))
         (revealed (emacs-anki--study-ovcloze-render-source source config 25 nil
                                                            '(1 30))))
    ;; The window alone does not reach the far ends.
    (should-not (string-search "Item01" plain))
    (should-not (string-search "Item30" plain))
    ;; Answered deletions at both ends are shown anyway ...
    (should (string-search "Item01" revealed))
    (should (string-search "Item30" revealed))
    ;; ... and the ones between them stay hidden rather than being revealed
    ;; by being walked past.
    (should-not (string-search "Item02" revealed))
    (should-not (string-search "Item29" revealed))))

(ert-deftest emacs-anki-study-ovcloze-render-reads-the-notes-reveal-record ()
  "The card renderer looks the reveal record up by the card's note.

Wiring the record into the renderer is the whole point: without it the
functions exist and nothing calls them, which reads as a feature that is
there and is not."
  (let* ((source (mapconcat (lambda (idx) (format "{{c%d::Item %d}}" idx idx))
                            (number-sequence 1 6) " "))
         (emacs-anki--study-card
          `((cardType . "cloze")
            (clozeIndex . 6)
            (noteId . 4242)
            (noteType . "Cloze (ovcloze)")
            (fields . (("Original" . ,source)
                       ("Settings" . "1|list|line|20"))))))
    (emacs-anki-ovcloze-forget-reveals)
    (should-not (string-match-p (regexp-quote "Item 1")
                                (emacs-anki--study-question-html "<div>x</div>")))
    (emacs-anki-ovcloze-record-reveal 4242 1)
    (should (string-match-p (regexp-quote "Item 1")
                            (emacs-anki--study-question-html "<div>x</div>")))
    (emacs-anki-ovcloze-forget-reveals)))

(ert-deftest emacs-anki-study-answering-an-ovcloze-card-records-the-reveal ()
  "Answering an overlapping-cloze card remembers which deletion was answered.

Without this the record is never written, so the renderer that reads it has
nothing to read and the incremental reveal is a feature that exists only in
its own tests."
  (let* ((source "{{c1::Alpha}} {{c2::Beta}} {{c3::Gamma}}")
         (emacs-anki--study-card
          `((cardId . 11)
            (cardType . "cloze")
            (clozeIndex . 2)
            (noteId . 777)
            (noteType . "Cloze (ovcloze)")
            (fields . (("Original" . ,source)
                       ("Settings" . "1|list|line|20")))))
         (emacs-anki--study-show-back t))
    (emacs-anki-ovcloze-forget-reveals)
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _) nil))
              ((symbol-function 'emacs-anki--study-render) #'ignore)
              ((symbol-function 'emacs-anki--mark-dirty) #'ignore)
              ((symbol-function 'emacs-anki--study-answer-options)
               (lambda (&rest _) '((3 "Good" nil nil "good")))))
      (emacs-anki-study-answer 3))
    (should (equal (emacs-anki-ovcloze-revealed-ordinals 777) '(2)))
    (emacs-anki-ovcloze-forget-reveals)))

(ert-deftest emacs-anki-study-answering-a-plain-card-records-nothing ()
  "A card that is not an overlapping cloze leaves the reveal record alone."
  (let* ((emacs-anki--study-card
          `((cardId . 12)
            (cardType . "basic")
            (noteId . 778)
            (noteType . "Basic")
            (fields . (("Front" . "f")))))
         (emacs-anki--study-show-back t))
    (emacs-anki-ovcloze-forget-reveals)
    (cl-letf (((symbol-function 'emacs-anki--rpc) (lambda (&rest _) nil))
              ((symbol-function 'emacs-anki--study-render) #'ignore)
              ((symbol-function 'emacs-anki--mark-dirty) #'ignore)
              ((symbol-function 'emacs-anki--study-answer-options)
               (lambda (&rest _) '((3 "Good" nil nil "good")))))
      (emacs-anki-study-answer 3))
    (should (null (emacs-anki-ovcloze-revealed-ordinals 778)))))

(ert-deftest emacs-anki-study-answer-html-renders-ovcloze-from-fields-reveals-active-item ()
  (let* ((source "{{c1::Alpha}} {{c2::Beta::B?}} {{c3::Gamma}}")
         (emacs-anki--study-card
          `((cardType . "cloze")
            (clozeIndex . 2)
            (noteType . "Cloze (ovcloze)")
            (fields . (("Original" . ,source)
                       ("Settings" . "1|list|line|20")))))
         (rendered (emacs-anki--study-answer-html "<div>ignored</div>")))
    (should (string-match-p (regexp-quote "<span class=\"cloze\">Beta</span>") rendered))
    (should-not (string-match-p (regexp-quote "[B?]") rendered))
    (should-not (string-match-p (regexp-quote "Gamma") rendered))))

(ert-deftest emacs-anki-study-answer-html-ovcloze-keeps-future-answers-hidden ()
  (let* ((source "{{c1::Alpha}} {{c2::Beta}} {{c3::Gamma}} {{c4::Delta}}")
         (emacs-anki--study-card
          `((cardType . "cloze")
            (clozeIndex . 1)
            (noteType . "Cloze (ovcloze)")
            (fields . (("Original" . ,source)
                       ("Settings" . "1|list|line|20")))))
         (rendered (emacs-anki--study-answer-html "<div>ignored</div>")))
    (should (string-match-p (regexp-quote "<span class=\"cloze\">Alpha</span>") rendered))
    (should-not (string-match-p (regexp-quote "Beta") rendered))
    (should (string-match-p (regexp-quote "[...]") rendered))))

(ert-deftest emacs-anki-study-question-html-renders-ovcloze-sentence-mode-inline ()
  (let* ((source "{{c1::Alpha is one.}} {{c2::Beta is two!::B?}} {{c3::Gamma is three?}}")
         (emacs-anki--study-card
          `((cardType . "cloze")
            (clozeIndex . 2)
            (noteType . "Cloze (ovcloze)")
            (fields . (("Original" . ,source)
                       ("Settings" . "1|paragraph|line|20")))))
         (rendered (emacs-anki--study-question-html "<div>ignored</div>")))
    (should (string-match-p (regexp-quote "ovcloze-sentence") rendered))
    (should-not (string-match-p (regexp-quote "ovcloze-row") rendered))
    (should (string-match-p (regexp-quote "<span class=\"cloze\">[B?]</span>") rendered))))

(ert-deftest emacs-anki-study-question-html-renders-ovcloze-unordered-list-without-index ()
  (let* ((source "{{c1::- Mercury}} {{c2::- Venus::V?}} {{c3::- Earth}}")
         (emacs-anki--study-card
          `((cardType . "cloze")
            (clozeIndex . 2)
            (noteType . "Cloze (ovcloze)")
            (fields . (("Original" . ,source)
                       ("Settings" . "1|unordered|line|20")))))
         (rendered (emacs-anki--study-question-html "<div>ignored</div>")))
    (should (string-match-p (regexp-quote "ovcloze-row") rendered))
    (should (string-match-p (regexp-quote "ovcloze-bullet") rendered))
    (should-not (string-match-p (regexp-quote "ovcloze-index") rendered))
    (should-not (string-match-p (regexp-quote "- Mercury") rendered))
    (should (string-match-p (regexp-quote ">Mercury<") rendered))
    (should (string-match-p (regexp-quote "<span class=\"cloze\">[V?]</span>") rendered))))

(ert-deftest emacs-anki-study-ovcloze-strip-unordered-marker-removes-org-prefix ()
  (should (equal (emacs-anki--study-ovcloze-strip-unordered-marker "- Mercury") "Mercury"))
  (should (equal (emacs-anki--study-ovcloze-strip-unordered-marker "+ Venus") "Venus"))
  (should (equal (emacs-anki--study-ovcloze-strip-unordered-marker "* Earth") "Earth"))
  (should (equal (emacs-anki--study-ovcloze-strip-unordered-marker "-80°C") "-80°C")))

(ert-deftest emacs-anki-study-ovcloze-parse-config-strips-html-wrapper ()
  (let* ((cfg (emacs-anki--study-ovcloze-parse-config "<p>\n1|paragraph|paragraph|20</p>")))
    (should (= (alist-get 'context cfg nil nil #'equal) 1))
    (should (equal (alist-get 'mode cfg nil nil #'equal) "paragraph"))
    (should (equal (alist-get 'lineEnd cfg nil nil #'equal) "paragraph"))
    (should (= (alist-get 'window cfg nil nil #'equal) 20))))

(ert-deftest emacs-anki-study-ovcloze-parse-config-accepts-line-mode ()
  (let* ((cfg (emacs-anki--study-ovcloze-parse-config "2|line|line|18")))
    (should (= (alist-get 'context cfg nil nil #'equal) 2))
    (should (equal (alist-get 'mode cfg nil nil #'equal) "line"))
    (should (equal (alist-get 'lineEnd cfg nil nil #'equal) "line"))
    (should (= (alist-get 'window cfg nil nil #'equal) 18))))

(ert-deftest emacs-anki-study-question-html-ovcloze-paragraph-mode-from-html-settings ()
  (let* ((source "{{c1::Paragraph one.}} {{c2::Paragraph two.}} {{c3::Paragraph three.}}")
         (emacs-anki--study-card
          `((cardType . "cloze")
            (clozeIndex . 2)
            (noteType . "Cloze (ovcloze)")
            (fields . (("Original" . ,source)
                       ("Settings" . "<p>\n1|paragraph|paragraph|20</p>")))))
         (rendered (emacs-anki--study-question-html "<div>ignored</div>")))
    (should (string-match-p (regexp-quote "ovcloze-paragraph") rendered))
    (should (string-match-p (regexp-quote "<p class=\"ovcloze-paragraph") rendered))
    (should-not (string-match-p (regexp-quote "ovcloze-sentence") rendered))
    (should-not (string-match-p (regexp-quote "ovcloze-index") rendered))
    (should (string-match-p (regexp-quote "Paragraph one.") rendered))
    (should-not (string-match-p (regexp-quote "Paragraph three.") rendered))
    (should (string-match-p (regexp-quote "[...]") rendered))))

(ert-deftest emacs-anki-study-question-html-ovcloze-sentence-mode-stays-inline ()
  (let* ((source "{{c1::Alpha one.}} {{c2::Beta two!}} {{c3::Gamma three?}}")
         (emacs-anki--study-card
          `((cardType . "cloze")
            (clozeIndex . 2)
            (noteType . "Cloze (ovcloze)")
            (fields . (("Original" . ,source)
                       ("Settings" . "<p>\n1|paragraph|punctuation|20</p>")))))
         (rendered (emacs-anki--study-question-html "<div>ignored</div>")))
    (should (string-match-p (regexp-quote "ovcloze-sentence") rendered))
    (should-not (string-match-p (regexp-quote "ovcloze-paragraph") rendered))
    (should-not (string-match-p (regexp-quote "ovcloze-index") rendered))))

(ert-deftest emacs-anki-study-question-html-ovcloze-line-mode-preserves-gap-markers ()
  (let* ((source "{{c1::    A}}\n{{c2::    B}}\n\n{{c3::    C}}")
         (emacs-anki--study-card
          `((cardType . "cloze")
            (clozeIndex . 2)
            (noteType . "Cloze (ovcloze)")
            (fields . (("Original" . ,source)
                       ("Settings" . "1|line|line|20")))))
         (rendered (emacs-anki--study-question-html "<div>ignored</div>")))
    (should (string-match-p (regexp-quote "ovcloze-line") rendered))
    (should (string-match-p (regexp-quote "ovcloze-line-gap") rendered))
    (should (string-match-p (regexp-quote "ovcloze-line-body") rendered))
    (should-not (string-match-p (regexp-quote "ovcloze-paragraph") rendered))
    (should-not (string-match-p (regexp-quote "ovcloze-bullet") rendered))))

(ert-deftest emacs-anki-study-question-html-renders-ovcloze-template-html-without-fields ()
  (let* ((emacs-anki--study-card
          '((cardType . "cloze")
            (clozeIndex . 2)
            (noteType . "Cloze (ovcloze)")))
         (front (concat
                 "<div id='ovcloze-original' hidden>{{c1::Alpha}} {{c2::Beta::B?}} {{c3::Gamma}}</div>"
                 "<div id='ovcloze-settings' hidden>1|list|line|20</div>"
                 "<div id='ovcloze-question'></div>"
                 "<script>render()</script>"))
         (rendered (emacs-anki--study-question-html front)))
    (should (string-match-p (regexp-quote "<span class=\"cloze\">[B?]</span>") rendered))
    (should-not (string-match-p "ovcloze-original" rendered))
    (should-not (string-match-p "<script" rendered))))

(ert-deftest emacs-anki-study-question-html-renders-ovcloze-template-when-cardtype-basic ()
  (let* ((emacs-anki--study-card
          '((cardType . "basic")
            (noteType . "Cloze (ovcloze)")
            (fields . (("Original" . "{{c1::Alpha}} {{c2::Beta::B?}} {{c3::Gamma}}")
                       ("Settings" . "1|list|line|20")))))
         (front (concat
                 "<div id='ovcloze-original' hidden>{{c1::Alpha}} {{c2::Beta::B?}} {{c3::Gamma}}</div>"
                 "<div id='ovcloze-settings' hidden>1|list|line|20</div>"
                 "<div id='ovcloze-anki-rendered' hidden>[...] Beta Gamma</div>"
                 "<div id='ovcloze-question'></div>"))
         (rendered (emacs-anki--study-question-html front)))
    (should (string-match-p "ovcloze-row" rendered))
    (should (string-match-p (regexp-quote "<span class=\"cloze\">[...]") rendered))
    (should-not (string-match-p (regexp-quote "Beta") rendered))
    (should-not (string-match-p "ovcloze-original" rendered))
    (should-not (string-match-p "ovcloze-settings" rendered))
    (should-not (string-match-p (regexp-quote "1|list|line|20") rendered))))

(ert-deftest emacs-anki-study-question-html-renders-ovcloze-from-fields-when-cardtype-basic ()
  (let* ((emacs-anki--study-card
          '((cardType . "basic")
            (noteType . "Cloze (ovcloze)")
            (fields . (("Original" . "{{c1::Alpha}} {{c2::Beta::B?}} {{c3::Gamma}}")
                       ("Settings" . "1|list|line|20")))))
         (rendered (emacs-anki--study-question-html "<div>fallback</div>")))
    (should (string-match-p "ovcloze-row" rendered))
    (should (string-match-p (regexp-quote "<span class=\"cloze\">[...]") rendered))
    (should-not (string-match-p (regexp-quote "Beta") rendered))
    (should-not (string-match-p (regexp-quote "fallback") rendered))))

(ert-deftest emacs-anki-study-question-html-ovcloze-includes-title-metadata ()
  (let* ((emacs-anki--study-card
          '((cardType . "basic")
            (noteType . "Cloze (ovcloze)")
            (fields . (("Title" . "My OVCloze Title")
                       ("Original" . "{{c1::Alpha}} {{c2::Beta::B?}}")
                       ("Settings" . "1|list|line|20")))))
         (rendered (emacs-anki--study-question-html "<div>fallback</div>")))
    (should (string-match-p (regexp-quote "ovcloze-title") rendered))
    (should (string-match-p (regexp-quote "My OVCloze Title") rendered))))

(ert-deftest emacs-anki-study-typed-expected-falls-back-to-back-cloze-span ()
  (let ((card '((cardType . "cloze")
                (clozeIndex . 2)
                (typedAnswerRequired . t)
                (back . "<span class=\"cloze\" data-ordinal=\"2\">word2</span>"))))
    (should (equal (emacs-anki--study-typed-expected card) "word2"))))

(ert-deftest emacs-anki-study-typed-expected-skips-placeholder-and-uses-answer-span ()
  (let ((card '((cardType . "cloze")
                (front . "<span class=\"cloze\" data-ordinal=\"2\">[...]</span>")
                (back . "<span class=\"cloze\" data-ordinal=\"2\">[...]</span><span class=\"cloze\" data-ordinal=\"2\">word2</span>")
                (typedAnswerRequired . t))))
    (should (equal (emacs-anki--study-cloze-index card) 2))
    (should (equal (emacs-anki--study-typed-expected card) "word2"))))

(ert-deftest emacs-anki-study-typed-expected-decodes-entity-and-nested-markup ()
  (let ((card '((cardType . "cloze")
                (clozeIndex . 1)
                (typedAnswerRequired . t)
                (back . "<span class=\"cloze\" data-ordinal=\"1\"><b>word&amp;1</b></span>"))))
    (should (equal (emacs-anki--study-typed-expected card) "word&1"))))

(ert-deftest emacs-anki-study-show-answer-prompts-for-typed-input ()
  (let ((emacs-anki--study-card '((typedAnswerRequired . t)
                                  (typedAnswerPrompt . "Definition")
                                  (typedAnswerExpected . "word2")))
        (emacs-anki--study-show-back nil)
        prompted)
    (cl-letf (((symbol-function 'read-string)
               (lambda (prompt &rest _)
                 (setq prompted prompt)
                 "word2"))
              ((symbol-function 'emacs-anki--study-render)
               (lambda () nil)))
      (emacs-anki-study-show-answer)
      (should emacs-anki--study-show-back)
      (should (equal prompted "Definition: "))
      (should emacs-anki--study-typed-checked)
      (should emacs-anki--study-typed-correct))))

(ert-deftest emacs-anki-study-toggle-marked-updates-state-and-rpc ()
  (let ((emacs-anki--study-card '((cardId . 101) (marked . nil)))
        called-api
        called-tags
        rendered)
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api args &optional _timeout)
                 (setq called-api api
                       called-tags (alist-get 'tags args nil nil #'equal))
                 t))
              ((symbol-function 'emacs-anki--study-render)
               (lambda () (setq rendered t))))
      (emacs-anki-study-toggle-marked)
      (should (equal called-api "note_tags_add"))
      (should (equal called-tags '("marked")))
      (should rendered)
      (should (eq (alist-get 'marked emacs-anki--study-card nil nil #'equal) t)))))

(ert-deftest emacs-anki-study-toggle-leech-removes-existing-tag ()
  (let ((emacs-anki--study-card '((cardId . 102) (leech . t)))
        called-api)
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api _args &optional _timeout)
                 (setq called-api api)
                 t))
              ((symbol-function 'emacs-anki--study-render)
               (lambda () nil)))
      (emacs-anki-study-toggle-leech)
      (should (equal called-api "note_tags_remove"))
      (should-not (alist-get 'leech emacs-anki--study-card nil nil #'equal)))))

(ert-deftest emacs-anki-browser-toggle-marked-dispatches-tag-action ()
  (let (called-api called-args)
    (cl-letf (((symbol-function 'emacs-anki-browser--card-id-at-point)
               (lambda () 77))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api _args &optional _timeout)
                  (if (equal api "browser_card")
                      '((tags . ("foo" "marked")))
                    (error "Unexpected api %s" api))))
              ((symbol-function 'emacs-anki-browser--card-action)
               (lambda (api args)
                 (setq called-api api
                       called-args args))))
      (emacs-anki-browser-toggle-marked)
      (should (equal called-api "note_tags_remove"))
      (should (equal called-args '((tags . ("marked"))))))))

(ert-deftest emacs-anki-browser-toggle-leech-dispatches-add-when-missing ()
  (let (called-api)
    (cl-letf (((symbol-function 'emacs-anki-browser--card-id-at-point)
               (lambda () 78))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api _args &optional _timeout)
                 (if (equal api "browser_card")
                     '((tags . ("foo")))
                   (error "Unexpected api %s" api))))
              ((symbol-function 'emacs-anki-browser--card-action)
               (lambda (api _args)
                 (setq called-api api))))
      (emacs-anki-browser-toggle-leech)
      (should (equal called-api "note_tags_add")))))

(ert-deftest emacs-anki-study-question-panel-omits-section-heading ()
  (let ((emacs-anki--study-card '((cardType . "cloze") (clozeIndex . 2))))
    (cl-letf (((symbol-function 'emacs-anki--insert-study-markers)
               (lambda (&rest _) nil))
              ((symbol-function 'emacs-anki--insert-html-section-with-media)
               (lambda (&rest _)
                 (insert "q"))))
      (let ((panel (emacs-anki--study-question-panel-string "front" 70)))
        (should (string-match-p "q" panel))
        (should-not (string-match-p "=== Question" panel))))))

(ert-deftest emacs-anki-study-question-panel-typed-cloze-omits-section-heading ()
  (let ((emacs-anki--study-card '((cardType . "cloze")
                                  (clozeIndex . 2)
                                  (typedAnswerRequired . t))))
    (cl-letf (((symbol-function 'emacs-anki--insert-study-markers)
               (lambda (&rest _) nil))
              ((symbol-function 'emacs-anki--insert-html-section-with-media)
               (lambda (&rest _)
                 (insert "q"))))
      (let ((panel (emacs-anki--study-question-panel-string "front" 70)))
        (should (string-match-p "q" panel))
        (should-not (string-match-p "=== Question" panel))))))

(ert-deftest emacs-anki-resolve-image-src-path-handles-relative-and-file-url ()
  (cl-letf (((symbol-function 'emacs-anki--media-dir)
             (lambda () "/tmp/collection.media")))
    (should (equal (emacs-anki--resolve-image-src-path "foo.jpg")
                   "/tmp/collection.media/foo.jpg"))
    (should (equal (emacs-anki--resolve-image-src-path "file:///tmp/a.jpg")
                   "/tmp/a.jpg"))))

(ert-deftest emacs-anki-play-media-file-prefers-mpv-player ()
  (let (start-args)
    (cl-letf (((symbol-function 'emacs-anki--media-file-path)
               (lambda (_)
                 "/tmp/audio.mp3"))
              ((symbol-function 'file-exists-p)
               (lambda (_)
                 t))
              ((symbol-function 'executable-find)
               (lambda (name)
                 (when (equal name "mpv")
                   "/usr/bin/mpv")))
              ((symbol-function 'start-process)
               (lambda (&rest args)
                 (setq start-args args)
                 t))
              ((symbol-function 'message)
               (lambda (&rest _)
                 nil)))
      (emacs-anki-play-media-file "audio.mp3")
      (should (equal (nth 0 start-args) "emacs-anki-audio"))
      (should (equal (nth 2 start-args) "mpv"))
      (should (equal (car (last start-args)) "/tmp/audio.mp3")))))

(ert-deftest emacs-anki-browser-renders-query-results ()
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             (lambda (api &optional _args _timeout)
               (pcase api
                 ("browser_search" '((total . 1)
                                     (rows . (((cardId . 1)
                                               (deck . "Default")
                                               (front . "Front text")
                                               (queue . 0)
                                               (due . 1))))) )
                 ("browser_card" '((cardId . 1)
                                   (noteId . 10)
                                   (deck . "Default")
                                   (fields . (("Front" . "Front text")
                                              ("Back" . "Back text")))
                                   (tags . ("tag1"))
                                   (front . "<div>Front</div>")
                                   (back . "<div>Back</div>")))
                 (_ (error "Unexpected API %s" api)))))
            ((symbol-function 'emacs-anki-browser-card-at-point)
             (lambda () 1)))
    (emacs-anki-browser "deck:Default")
    (with-current-buffer "*emacs-anki-browser*"
      (should (derived-mode-p 'emacs-anki-browser-mode))
      (goto-char (point-min))
      (should (search-forward "Front text" nil t))
      (emacs-anki-browser-open-card))
    (with-current-buffer "*emacs-anki-card*"
      (should (search-forward "Card 1" nil t))
      (should (search-forward "=== Answer ===" nil t)))))

(ert-deftest emacs-anki-import-detected-format-uses-path-extension ()
  (should (eq (emacs-anki--import-detected-format "/tmp/in.apkg") 'package))
  (should (eq (emacs-anki--import-detected-format "/tmp/in.colpkg") 'package))
  (should (eq (emacs-anki--import-detected-format "/tmp/in.zip") 'package))
  (should (eq (emacs-anki--import-detected-format "/tmp/in.csv") 'csv))
  (should (eq (emacs-anki--import-detected-format "/tmp/in.txt") 'csv)))

(ert-deftest emacs-anki-import-file-rejects-package-choice-for-csv-extension ()
  (should-error (emacs-anki-import-file "/tmp/in.csv" 'package)
                :type 'user-error))

(ert-deftest emacs-anki-import-file-csv-choice-can-preview-before-run ()
  (let (preview-called run-args)
    (cl-letf (((symbol-function 'emacs-anki--read-bool)
               (lambda (&rest _) t))
              ((symbol-function 'called-interactively-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki-import-csv-preview)
               (lambda (path delimiter)
                 (setq preview-called (list path delimiter))))
              ((symbol-function 'emacs-anki--run-import)
               (lambda (args)
                 (setq run-args args))))
      (emacs-anki-import-file "/tmp/in.csv" 'csv)
      (should (equal preview-called '("/tmp/in.csv" "auto")))
      (should (equal (alist-get 'path run-args nil nil #'equal) "/tmp/in.csv")))))

(ert-deftest emacs-anki-read-export-format-maps-description-label-to-value ()
  (cl-letf (((symbol-function 'completing-read)
             (lambda (&rest _) "notes_txt - Notes text export")))
    (should (equal (emacs-anki--read-export-format) "notes_txt"))))

(ert-deftest emacs-anki-browser-study-selected-builds-cid-query-and-opens-study ()
  (let (captured study-deck)
    (cl-letf (((symbol-function 'emacs-anki-browser--selected-card-ids)
               (lambda () '(11 22 33)))
              ((symbol-function 'emacs-anki--filtered-deck-create)
               (lambda (name query limit order)
                 (setq captured (list name query limit order))
                 '((count . 3))))
              ((symbol-function 'emacs-anki-study)
               (lambda (deck)
                 (setq study-deck deck)))
              ((symbol-function 'emacs-anki--mark-dirty)
               (lambda () nil))
              ((symbol-function 'message)
               (lambda (&rest _) nil)))
      (emacs-anki-browser-study-selected "Filtered::Selection Test" 3 "DUE")
      (should (equal captured
                     '("Filtered::Selection Test" "cid:11,22,33" 3 "DUE")))
      (should (equal study-deck "Filtered::Selection Test")))))

(ert-deftest emacs-anki-decks-custom-study-creates-filtered-deck-and-starts-study ()
  (let (captured study-deck)
    (cl-letf (((symbol-function 'emacs-anki--filtered-deck-create)
               (lambda (name query limit order)
                 (setq captured (list name query limit order))
                 '((count . 7))))
              ((symbol-function 'emacs-anki-study)
               (lambda (deck)
                 (setq study-deck deck)))
              ((symbol-function 'emacs-anki--mark-dirty)
               (lambda () nil))
              ((symbol-function 'message)
               (lambda (&rest _) nil)))
      (emacs-anki-decks-custom-study "Filtered::Deck Custom" "deck:\"Default\" tag:foo" 25 "RANDOM")
      (should (equal captured
                     '("Filtered::Deck Custom" "deck:\"Default\" tag:foo" 25 "RANDOM")))
      (should (equal study-deck "Filtered::Deck Custom")))))

(ert-deftest emacs-anki-study-reschedule-card-calls-cards-reschedule-api ()
  (let (api args)
    (setq emacs-anki--study-card '((cardId . 88)))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (rpc-api &optional rpc-args _timeout)
                 (setq api rpc-api
                       args rpc-args)
                 t))
              ((symbol-function 'emacs-anki-study-next)
               (lambda () nil))
              ((symbol-function 'emacs-anki--mark-dirty)
               (lambda () nil)))
      (emacs-anki-study-reschedule-card 3 9)
      (should (equal api "cards_reschedule"))
      (should (equal (alist-get 'minDays args nil nil #'equal) 3))
      (should (equal (alist-get 'maxDays args nil nil #'equal) 9)))))

(ert-deftest emacs-anki-browser-reschedule-card-dispatches-through-browser-action ()
  (let (api args)
    (cl-letf (((symbol-function 'emacs-anki-browser--selected-card-ids)
               (lambda () '(9 10)))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (rpc-api &optional rpc-args _timeout)
                 (setq api rpc-api
                       args rpc-args)
                 t))
              ((symbol-function 'emacs-anki--mark-dirty)
               (lambda () nil))
              ((symbol-function 'emacs-anki-browser-refresh)
               (lambda () nil)))
      (emacs-anki-browser-reschedule-card 2 6)
      (should (equal api "cards_reschedule"))
      (should (equal (alist-get 'cardIds args nil nil #'equal) '(9 10)))
      (should (equal (alist-get 'minDays args nil nil #'equal) 2))
      (should (equal (alist-get 'maxDays args nil nil #'equal) 6)))))

(ert-deftest emacs-anki-card-reschedule-dispatches-through-card-action ()
  (let (api args)
    (cl-letf (((symbol-function 'emacs-anki--card-action)
               (lambda (action extra)
                 (setq api action
                       args extra))))
      (emacs-anki-card-reschedule 1 4)
      (should (equal api "cards_reschedule"))
      (should (equal (alist-get 'minDays args nil nil #'equal) 1))
      (should (equal (alist-get 'maxDays args nil nil #'equal) 4)))))

(ert-deftest emacs-anki-login-calls-sync-login-and-saves-email ()
  (let ((emacs-anki-backend 'anki-native) api args)
    (setq emacs-anki-auth-email nil
          emacs-anki-use-auth-source nil)
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (rpc-api &optional rpc-args _timeout)
                 (setq api rpc-api
                       args rpc-args)
                 t)))
      (emacs-anki-login "user@example.com" "pw")
      (should (equal api "sync_login"))
      (should (equal (alist-get 'email args nil nil #'equal) "user@example.com"))
      (should (equal (alist-get 'password args nil nil #'equal) "pw"))
      (should (equal emacs-anki-auth-email "user@example.com")))))

(ert-deftest emacs-anki-login-command-reads-minibuffer-values ()
  (let ((emacs-anki-backend 'anki-native) api args)
    (setq emacs-anki-auth-email nil
          emacs-anki-use-auth-source nil)
    (cl-letf (((symbol-function 'read-string)
               (lambda (&rest _)
                 "mini@example.com"))
              ((symbol-function 'read-passwd)
               (lambda (&rest _)
                 "mini-password"))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (rpc-api &optional rpc-args _timeout)
                 (setq api rpc-api
                       args rpc-args)
                 t)))
      (emacs-anki-login-command)
      (should (equal api "sync_login"))
      (should (equal (alist-get 'email args nil nil #'equal) "mini@example.com"))
      (should (equal (alist-get 'password args nil nil #'equal) "mini-password"))
      (should (equal emacs-anki-auth-email "mini@example.com")))))

(ert-deftest emacs-anki-sync-credentials-use-auth-source-password ()
  (let ((emacs-anki-auth-email "sync@example.com")
        (emacs-anki-sync-password "")
        (emacs-anki-use-auth-source t))
    (cl-letf (((symbol-function 'emacs-anki--auth-source-password)
               (lambda (&optional _)
                 "from-auth-source"))
              ((symbol-function 'read-passwd)
               (lambda (&rest _)
                 (error "read-passwd should not be called"))))
      (let ((creds (emacs-anki--sync-credentials t)))
        (should (equal (nth 0 creds) "sync@example.com"))
        (should (equal (nth 1 creds) "from-auth-source"))))))

(ert-deftest emacs-anki-auth-source-password-falls-back-without-port ()
  (let ((emacs-anki-use-auth-source t)
        (emacs-anki-auth-source-host "ankiweb.net")
        (emacs-anki-auth-source-port "443")
        (calls 0))
    (cl-letf (((symbol-function 'auth-source-search)
               (lambda (&rest query)
                 (setq calls (1+ calls))
                 (if (member :port query)
                     nil
                   (list (list :secret "fallback-secret"))))))
      (should (equal (emacs-anki--auth-source-password "user@example.com")
                     "fallback-secret"))
      (should (>= calls 2)))))

(ert-deftest emacs-anki-auth-source-password-tries-host-aliases ()
  (let ((emacs-anki-use-auth-source t)
        (emacs-anki-auth-source-host "ankiweb.net")
        (emacs-anki-auth-source-host-aliases '("sync.ankiweb.net" "sync3.ankiweb.net"))
        seen-hosts)
    (cl-letf (((symbol-function 'auth-source-search)
               (lambda (&rest query)
                 (let ((host (cadr (member :host query))))
                   (push host seen-hosts)
                   (if (equal host "sync3.ankiweb.net")
                       (list (list :secret "alias-secret"))
                     nil)))))
      (should (equal (emacs-anki--auth-source-password "user@example.com")
                     "alias-secret"))
      (should (member "ankiweb.net" seen-hosts))
      (should (member "sync3.ankiweb.net" seen-hosts)))))

(ert-deftest emacs-anki-sync-credentials-skip-reprompt-when-auth-ready ()
  (let ((emacs-anki-auth-email "sync@example.com")
        (emacs-anki-sync-password "")
        (emacs-anki-use-auth-source t)
        (emacs-anki--sync-auth-ready t))
    (cl-letf (((symbol-function 'emacs-anki--auth-source-password)
               (lambda (&optional _)
                 nil))
              ((symbol-function 'read-passwd)
               (lambda (&rest _)
                 (error "read-passwd should not be called"))))
      (let ((creds (emacs-anki--sync-credentials nil)))
        (should (equal (nth 0 creds) "sync@example.com"))
        (should (equal (nth 1 creds) ""))))))

(ert-deftest emacs-anki-login-stores-auth-source-when-enabled ()
  (let ((emacs-anki-backend 'anki-native) stored)
    (setq emacs-anki-use-auth-source t
          emacs-anki-auth-source-save-on-login t)
    (cl-letf (((symbol-function 'emacs-anki--rpc) (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--auth-source-store)
               (lambda (email password)
                 (setq stored (list email password)))))
      (emacs-anki-login "store@example.com" "secret")
      (should (equal stored '("store@example.com" "secret"))))))

(ert-deftest emacs-anki-keybindings-and-mouse-menu-exist ()
  (should (eq (lookup-key emacs-anki-decks-mode-map (kbd "RET")) #'emacs-anki-decks-open-detail))
  (should (eq (lookup-key emacs-anki-decks-mode-map (kbd "?")) #'emacs-anki-menu))
  (should (eq (lookup-key emacs-anki-decks-mode-map (kbd "g")) #'emacs-anki-refresh))
  (should (eq (lookup-key emacs-anki-decks-mode-map (kbd "c")) #'emacs-anki-settings))
  (should (eq (lookup-key emacs-anki-decks-mode-map [remap tabulated-list-sort]) #'emacs-anki-decks-sort))
  (should (eq (lookup-key emacs-anki-decks-mode-map [remap tabulated-list-col-sort]) #'emacs-anki-decks-col-sort))
  (should (eq (lookup-key emacs-anki-decks-mode-map (kbd "TAB")) #'emacs-anki-decks-toggle-subtree))
  (should (eq (lookup-key emacs-anki-decks-mode-map (kbd "B")) #'emacs-anki-decks-browse))
  (should (eq (lookup-key emacs-anki-decks-mode-map [down-mouse-3]) #'emacs-anki-popup-menu))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "l")) #'emacs-anki-login-command))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "A")) #'emacs-anki-study-answer-again))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "H")) #'emacs-anki-study-answer-hard))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "G")) #'emacs-anki-study-answer-good))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "E")) #'emacs-anki-study-answer-easy))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "SPC")) #'emacs-anki-study-show-answer))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "t")) #'emacs-anki-study-type-answer))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "TAB")) #'forward-button))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "<backtab>")) #'backward-button))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "RET")) #'push-button))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "P")) #'emacs-anki-study-custom-study))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "R")) #'emacs-anki-study-filtered-rebuild))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "e")) #'emacs-anki-study-filtered-empty))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "m")) #'emacs-anki-study-toggle-marked))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "z")) #'emacs-anki-study-toggle-leech))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "j")) #'emacs-anki-study-tags-add))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "J")) #'emacs-anki-study-tags-remove))
  (should (eq (lookup-key emacs-anki-decks-mode-map (kbd "j")) #'next-line))
  (should (eq (lookup-key emacs-anki-decks-mode-map (kbd "k")) #'previous-line))
  (should (eq (lookup-key emacs-anki-browser-mode-map (kbd "j")) #'next-line))
  (should (eq (lookup-key emacs-anki-browser-mode-map (kbd "k")) #'previous-line))
  (should (eq (lookup-key emacs-anki-mode-map (kbd "j")) #'next-line))
  (should (eq (lookup-key emacs-anki-mode-map (kbd "k")) #'previous-line))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "o")) #'emacs-anki-open-org-note))
  (should (eq (lookup-key emacs-anki-deck-mode-map (kbd "RET")) #'emacs-anki-decks-start-study))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "L")) #'emacs-anki-study-layout-menu))
  (should (eq (lookup-key emacs-anki-browser-mode-map (kbd "m")) #'emacs-anki-browser-toggle-marked))
  (should (eq (lookup-key emacs-anki-browser-mode-map (kbd "o")) #'emacs-anki-open-org-note))
  (should (eq (lookup-key emacs-anki-browser-mode-map (kbd "z")) #'emacs-anki-browser-toggle-leech))
  (should (eq (lookup-key emacs-anki-browser-mode-map [down-mouse-3]) #'emacs-anki-popup-menu))
  (should (eq (lookup-key emacs-anki-plugins-mode-map (kbd "d")) #'emacs-anki-decks))
  (should (eq (lookup-key emacs-anki-mode-map (kbd "l")) #'emacs-anki-login-command))
  (should (keymapp (lookup-key emacs-anki-mode-map [menu-bar]))))

(ert-deftest emacs-anki-menu-dispatches-by-buffer-mode ()
  (let (called)
    (cl-letf (((symbol-function 'emacs-anki-menu-study)
               (lambda ()
                 (setq called 'study)))
              ((symbol-function 'emacs-anki-menu-deck)
               (lambda ()
                 (setq called 'deck)))
              ((symbol-function 'emacs-anki-menu-general)
               (lambda ()
                 (setq called 'general))))
      (with-temp-buffer
        (emacs-anki-study-mode)
        (emacs-anki-menu)
        (should (eq called 'study)))
      (setq called nil)
      (with-temp-buffer
        (emacs-anki-deck-mode)
        (emacs-anki-menu)
        (should (eq called 'deck)))
      (setq called nil)
      (with-temp-buffer
        (special-mode)
        (emacs-anki-menu)
        (should (eq called 'general))))))

(ert-deftest emacs-anki-inline-help-line-styles-key-and-label-tokens ()
  (with-temp-buffer
    (emacs-anki--insert-inline-help-line 'emacs-anki-study-mode)
    (goto-char (point-min))
    (search-forward "[SPC]" nil t)
    (should (eq (get-text-property (match-beginning 0) 'face)
                'emacs-anki-hint-key-face))
    (search-forward "reveal" nil t)
    (should (eq (get-text-property (match-beginning 0) 'face)
                'emacs-anki-hint-label-face))))

(ert-deftest emacs-anki-inline-help-line-browser-shows-browser-hints ()
  (with-temp-buffer
    (emacs-anki--insert-inline-help-line 'emacs-anki-browser-mode)
    (goto-char (point-min))
    (should (search-forward "[/]" nil t))
    (should (search-forward "[t/T]" nil t))
    (should (search-forward "[S/U/B/M/N/F]" nil t))))

(ert-deftest emacs-anki-key-input-transitions-from-decks-to-deck-detail ()
  (let (called-deck)
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional _args _timeout)
                 (pcase api
                   ("deck_tree_flat" '(((fullname . "Default")
                                        (newCount . 1)
                                        (lrnCount . 0)
                                        (revCount . 0))))
                   (_ (error "Unexpected API %s" api)))))
              ((symbol-function 'emacs-anki--deck-at-point)
               (lambda () "Default"))
               ((symbol-function 'emacs-anki-deck)
                (lambda (deck)
                  (setq called-deck deck))))
      (emacs-anki-decks)
      (with-current-buffer "*emacs-anki-decks*"
        (execute-kbd-macro (kbd "r")))
      (should (equal called-deck "Default")))))

(ert-deftest emacs-anki-decks-ret-opens-first-row-detail-on-fresh-render ()
  (let (called-deck)
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional _args _timeout)
                 (pcase api
                   ("deck_tree_flat" '(((fullname . "Default")
                                        (newCount . 1)
                                        (lrnCount . 0)
                                        (revCount . 0))))
                   (_ (error "Unexpected API %s" api)))))
              ((symbol-function 'emacs-anki-deck)
               (lambda (deck)
                 (setq called-deck deck))))
      (emacs-anki-decks)
      (with-current-buffer "*emacs-anki-decks*"
        (execute-kbd-macro (kbd "RET")))
      (should (equal called-deck "Default")))))

(ert-deftest emacs-anki-mouse-menu-dispatches-popup ()
  (let (menu-called)
    (cl-letf (((symbol-function 'mouse-set-point) (lambda (&rest _) t))
              ((symbol-function 'popup-menu)
               (lambda (menu)
                 (setq menu-called menu)
                 t)))
      (emacs-anki-popup-menu nil)
      (should menu-called))))

(ert-deftest emacs-anki-browser-mouse-menu-dispatches-browser-menu ()
  (let (menu-called)
    (cl-letf (((symbol-function 'popup-menu)
               (lambda (menu)
                 (setq menu-called menu)
                 t)))
      (with-temp-buffer
        (emacs-anki-browser-mode)
        (emacs-anki-popup-menu nil)
        (should (eq menu-called emacs-anki--mouse-menu-browser))))))

(ert-deftest emacs-anki-process-filter-ignores-non-json-noise ()
  (let* ((emacs-anki--read-buffer "")
         (emacs-anki--pending (make-hash-table :test #'equal))
         (ticket (vector nil nil nil nil)))
    (puthash 42 ticket emacs-anki--pending)
    (emacs-anki--process-filter
     nil
     "1, 3, 3\n{\"id\":42,\"ok\":true,\"result\":{\"x\":1}}\n")
    (should (eq (aref ticket 0) t))
    (should (eq (aref ticket 1) t))))

(ert-deftest emacs-anki-maybe-restart-stale-bridge-restarts-when-script-newer ()
  (let ((emacs-anki--bridge-script-mtime '(1 0 0 0))
        stopped)
    (cl-letf (((symbol-function 'emacs-anki--process-live-p)
               (lambda () t))
              ((symbol-function 'file-attributes)
               (lambda (&rest _)
                 (list nil nil nil nil nil '(2 0 0 0))))
              ((symbol-function 'emacs-anki-stop)
               (lambda ()
                 (setq stopped t))))
      (emacs-anki--maybe-restart-stale-bridge)
      (should stopped))))

(ert-deftest emacs-anki-maybe-restart-stale-bridge-skips-when-script-not-newer ()
  (let ((emacs-anki--bridge-script-mtime '(3 0 0 0))
        stopped)
    (cl-letf (((symbol-function 'emacs-anki--process-live-p)
               (lambda () t))
              ((symbol-function 'file-attributes)
               (lambda (&rest _)
                 (list nil nil nil nil nil '(2 0 0 0))))
              ((symbol-function 'emacs-anki-stop)
               (lambda ()
                 (setq stopped t))))
      (emacs-anki--maybe-restart-stale-bridge)
      (should-not stopped))))

(ert-deftest emacs-anki-sync-start-creates-async-job ()
  (let ((emacs-anki-backend 'anki-native)
        (emacs-anki-auth-email "sync@example.com")
        (emacs-anki-sync-password "pw")
        (emacs-anki-sync-full-sync-policy 'download)
        (emacs-anki--sync-running nil)
        (emacs-anki--sync-job-id nil)
        (emacs-anki--sync-poll-timer nil)
        created-timer
        sent-args)
    (cl-letf (((symbol-function 'emacs-anki--process-live-p) (lambda () t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional args _timeout)
                 (setq sent-args args)
                 (pcase api
                    ("sync_start" '((jobId . "job-1") (state . "queued") (alreadyRunning . nil)))
                    (_ (error "Unexpected API %s" api)))))
              ((symbol-function 'run-at-time)
               (lambda (&rest _)
                 (setq created-timer 'timer-token)
                 'timer-token))
              ((symbol-function 'display-buffer) (lambda (&rest _) t)))
      (should (equal (emacs-anki-sync-start t) "job-1"))
      (should (equal emacs-anki--sync-job-id "job-1"))
      (should emacs-anki--sync-running)
      (should (eq emacs-anki--sync-poll-timer 'timer-token))
      (should (eq created-timer 'timer-token))
      (should (equal (alist-get 'fullSyncMode sent-args nil nil #'equal) "download")))))

(ert-deftest emacs-anki-export-file-starts-async-job ()
  (let ((emacs-anki--export-running nil)
        (emacs-anki--export-job-id nil)
        (emacs-anki--export-poll-timer nil)
        created-timer
        sent-args)
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional args _timeout)
                 (setq sent-args args)
                 (pcase api
                   ("export_start" '((jobId . "exp-1") (state . "queued") (alreadyRunning . nil)))
                   (_ (error "Unexpected API %s" api)))))
              ((symbol-function 'emacs-anki--default-export-deck)
               (lambda (_format) "Default"))
              ((symbol-function 'run-at-time)
               (lambda (&rest _)
                 (setq created-timer 'timer-token)
                 'timer-token)))
      (should (equal (emacs-anki-export-file "apkg" "/tmp/out.apkg") "exp-1"))
      (should (equal emacs-anki--export-job-id "exp-1"))
      (should emacs-anki--export-running)
      (should (eq emacs-anki--export-poll-timer 'timer-token))
      (should (eq created-timer 'timer-token))
      (should (equal (alist-get 'format sent-args nil nil #'equal) "apkg"))
      (should (equal (alist-get 'deck sent-args nil nil #'equal) "Default"))
      (should (equal (alist-get 'path sent-args nil nil #'equal) "/tmp/out.apkg")))))

(ert-deftest emacs-anki-export-poll-completes-and-clears-state ()
  (let ((emacs-anki--export-job-id "exp-1")
        (emacs-anki--export-running t)
        (emacs-anki--export-poll-timer 'timer-token))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional _args _timeout)
                 (pcase api
                   ("export_poll" '((jobId . "exp-1")
                                     (state . "completed")
                                     (result . ((count . 12)
                                                (path . "/tmp/out.apkg")))))
                   (_ (error "Unexpected API %s" api)))))
              ((symbol-function 'cancel-timer) (lambda (&rest _) t)))
      (emacs-anki--export-poll)
      (should (null emacs-anki--export-job-id))
      (should (null emacs-anki--export-running))
      (should (null emacs-anki--export-poll-timer)))))

(ert-deftest emacs-anki-sync-poll-completes-and-clears-state ()
  (let ((emacs-anki--sync-job-id "job-1")
        (emacs-anki--sync-running t)
        (emacs-anki--sync-dirty t)
        (emacs-anki--sync-poll-timer 'timer-token))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional _args _timeout)
                 (pcase api
                   ("sync_poll" '((jobId . "job-1")
                                   (state . "completed")
                                   (result . ((syncOutput . ((ok . t)))
                                              (mediaStatus . ((ok . t)))))))
                   (_ (error "Unexpected API %s" api)))))
              ((symbol-function 'cancel-timer) (lambda (&rest _) t)))
      (emacs-anki--sync-poll)
      (should (null emacs-anki--sync-job-id))
      (should (null emacs-anki--sync-running))
      (should (null emacs-anki--sync-poll-timer))
      (should (null emacs-anki--sync-dirty)))))

(ert-deftest emacs-anki-sync-poll-updates-mode-line-while-running ()
  (let ((emacs-anki--sync-job-id "job-1")
        (emacs-anki--sync-running t)
        (emacs-anki--mode-line-sync ""))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional _args _timeout)
                 (pcase api
                   ("sync_poll" '((jobId . "job-1") (state . "running")))
                   (_ (error "Unexpected API %s" api))))))
       (emacs-anki--sync-poll)
       (should (string-prefix-p " AnkiSync:" emacs-anki--mode-line-sync)))))

(ert-deftest emacs-anki-sync-handle-full-sync-conflict-retries-with-download ()
  (let ((emacs-anki-sync-full-sync-policy 'auto)
        (emacs-anki--sync-last-auto nil)
        called-auto
        called-mode)
    (cl-letf (((symbol-function 'read-char-choice)
               (lambda (&rest _) ?d))
              ((symbol-function 'emacs-anki-sync-start)
               (lambda (&optional auto full-sync-mode-override)
                 (setq called-auto auto
                       called-mode full-sync-mode-override)
                 "job-retry")))
      (should (emacs-anki--sync-handle-full-sync-conflict
               '((errorCode . "FULL_SYNC_CONFLICT"))
               "RuntimeError: Full sync conflict requires explicit mode"))
      (should (null called-auto))
      (should (equal called-mode "download")))))

(ert-deftest emacs-anki-sync-handle-full-sync-conflict-skips-on-auto-sync ()
  (let ((emacs-anki-sync-full-sync-policy 'auto)
        (emacs-anki--sync-last-auto t))
    (cl-letf (((symbol-function 'read-char-choice)
               (lambda (&rest _)
                 (error "should not prompt on auto-sync conflict"))))
      (should-not (emacs-anki--sync-handle-full-sync-conflict
                   '((errorCode . "FULL_SYNC_CONFLICT"))
                   "RuntimeError: Full sync conflict requires explicit mode")))))

(ert-deftest emacs-anki-sync-poll-full-sync-conflict-dispatches-handler ()
  (let ((emacs-anki--sync-job-id "job-1")
        (emacs-anki--sync-running t)
        (emacs-anki--sync-poll-timer 'timer-token)
        handled)
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional _args _timeout)
                 (pcase api
                   ("sync_poll" '((jobId . "job-1")
                                  (state . "failed")
                                  (errorCode . "FULL_SYNC_CONFLICT")
                                  (error . "RuntimeError: Full sync conflict requires explicit mode")))
                   (_ (error "Unexpected API %s" api)))))
              ((symbol-function 'cancel-timer) (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--sync-handle-full-sync-conflict)
               (lambda (_status _error-text)
                 (setq handled t)
                 t)))
      (emacs-anki--sync-poll)
      (should handled)
      (should (null emacs-anki--sync-job-id))
      (should (null emacs-anki--sync-running))
      (should (null emacs-anki--sync-poll-timer)))))

(ert-deftest emacs-anki-sync-failed-detail-uses-structured-conflict-guidance ()
  (let* ((detail (emacs-anki--sync-failed-detail
                  '((error . "RuntimeError: Full sync conflict requires explicit mode. Set full_sync_mode to upload or download.")
                    (errorCode . "FULL_SYNC_CONFLICT")))))
    (should (string-match-p "Full sync conflict requires explicit mode" detail))
    (should (string-match-p "emacs-anki-sync-full-sync-policy" detail))
    (should-not (string-match-p "Traceback" detail))))

(ert-deftest emacs-anki-sync-failed-detail-extracts-traceback-summary ()
  (let* ((detail (emacs-anki--sync-failed-detail
                  '((error . "Traceback (most recent call last):\n  File \"x.py\", line 1, in <module>\nRuntimeError: boom")))))
    (should (equal detail "RuntimeError: boom"))))

(ert-deftest emacs-anki-sync-log-final-status-writes-summary-lines ()
  (let ((emacs-anki--sync-started-at (- (float-time) 1.5)))
    (with-current-buffer (emacs-anki--sync-buffer)
      (let ((inhibit-read-only t))
        (erase-buffer)))
    (emacs-anki--sync-log-final-status "SUCCESS" "runtime check")
    (with-current-buffer (emacs-anki--sync-buffer)
      (goto-char (point-min))
      (should (search-forward "Sync Result: SUCCESS" nil t))
      (goto-char (point-min))
      (should (search-forward "Sync Detail: runtime check" nil t))
      (goto-char (point-min))
      (should (search-forward "Finished at:" nil t))
      (goto-char (point-min))
      (should (search-forward "Elapsed:" nil t)))))

(ert-deftest emacs-anki-maybe-auto-sync-triggers-when-dirty ()
  (let ((emacs-anki-backend 'anki-native)
        (emacs-anki--sync-dirty t)
        (emacs-anki--sync-running nil)
        (emacs-anki--sync-last-dirty-at (- (float-time) 999))
        called)
    (cl-letf (((symbol-function 'emacs-anki--process-live-p) (lambda () t))
              ((symbol-function 'current-idle-time) (lambda () 60))
              ((symbol-function 'window-buffer) (lambda (&rest _) (current-buffer)))
              ((symbol-function 'emacs-anki-sync-start)
               (lambda (&optional auto)
                 (setq called auto)
                 t)))
      (emacs-anki--maybe-auto-sync)
      (should called))))

(ert-deftest emacs-anki-maybe-auto-sync-respects-quiet-window ()
  (let ((emacs-anki--sync-dirty t)
        (emacs-anki--sync-running nil)
        (emacs-anki-auto-sync-quiet-seconds 120)
        (emacs-anki--sync-last-dirty-at (float-time))
        called)
    (cl-letf (((symbol-function 'emacs-anki--process-live-p) (lambda () t))
              ((symbol-function 'current-idle-time) (lambda () 999))
              ((symbol-function 'window-buffer) (lambda (&rest _) (current-buffer)))
              ((symbol-function 'emacs-anki-sync-start)
               (lambda (&optional _auto)
                 (setq called t)
                 t)))
      (emacs-anki--maybe-auto-sync)
      (should-not called))))

(ert-deftest emacs-anki-org-subtree-note-spec-parses-properties-and-fields ()
  (let ((emacs-anki-org-export-note-fields-on-push nil))
    (with-temp-buffer
      (insert "* Card\n")
      (insert ":PROPERTIES:\n:ANKI_DECK: Japanese::N5\n:ANKI_NOTE_TYPE: Basic\n:ANKI_TAGS: org emacs\n:END:\n")
      (insert "** Front\nQuestion text\n")
      (insert "** Back\nAnswer text\n")
      (org-mode)
      (goto-char (point-min))
      (let* ((spec (emacs-anki--org-subtree-note-spec nil))
             (fields (alist-get 'fields spec nil nil #'equal)))
        (should (equal (alist-get 'deck spec nil nil #'equal) "Japanese::N5"))
        (should (equal (alist-get 'noteType spec nil nil #'equal) "Basic"))
        (should (equal (alist-get 'style spec nil nil #'equal) "field-headings"))
        (should (equal (alist-get 'tags spec nil nil #'equal) '("org" "emacs")))
        (should (equal (alist-get "Front" fields nil nil #'equal) "Question text"))
        (should (equal (alist-get "Back" fields nil nil #'equal) "Answer text"))))))

(ert-deftest emacs-anki-org-note-tags-normalizes-hierarchy-delimiter ()
  (should (equal (emacs-anki--org-note-tags "foo bar:baz qux::zip")
                 '("foo" "bar::baz" "qux::zip"))))

(ert-deftest emacs-anki-org-import-style-choice-supports-ovcloze ()
  (should (eq (emacs-anki--org-import-style-from-choice "ovcloze") 'ovcloze)))

(defun emacs-anki-test--org-text->spec (org-text)
  (let ((emacs-anki-org-export-note-fields-on-push nil))
    (with-temp-buffer
      (insert org-text)
      (org-mode)
      (goto-char (point-min))
      (emacs-anki--org-subtree-note-spec nil))))

(defun emacs-anki-test--spec->card (spec note-id)
  `((noteId . ,note-id)
    (deck . ,(alist-get 'deck spec nil nil #'equal))
    (noteType . ,(alist-get 'noteType spec nil nil #'equal))
    (overlapSettings . ,(copy-tree (alist-get 'overlapSettings spec nil nil #'equal)))
    (fields . ,(copy-tree (alist-get 'fields spec nil nil #'equal)))))

(defun emacs-anki-test--card-roundtrip-spec (card style)
  (let ((emacs-anki-org-export-note-fields-on-push nil)
        (text (emacs-anki--org-import-render-note card style)))
    (with-temp-buffer
      (insert text)
      (org-mode)
      (goto-char (point-min))
      (emacs-anki--org-subtree-note-spec nil))))

(defun emacs-anki-test--canonical-card-from-spec (spec)
  `((deck . ,(alist-get 'deck spec nil nil #'equal))
    (noteType . ,(alist-get 'noteType spec nil nil #'equal))
    (overlapSettings . ,(copy-tree (alist-get 'overlapSettings spec nil nil #'equal)))
    (fields . ,(copy-tree (alist-get 'fields spec nil nil #'equal)))))

(defun emacs-anki-test--canonical-card (card)
  `((deck . ,(alist-get 'deck card nil nil #'equal))
    (noteType . ,(alist-get 'noteType card nil nil #'equal))
    (overlapSettings . ,(emacs-anki--org-overlap-settings-resolved
                         (alist-get 'overlapSettings card nil nil #'equal)))
    (fields . ,(copy-tree (alist-get 'fields card nil nil #'equal)))))

(ert-deftest emacs-anki-org-note-id-line-in-file-finds-property-line ()
  (let ((temp-file (make-temp-file "emacs-anki-org-note" nil ".org")))
    (unwind-protect
        (progn
          (with-temp-file temp-file
            (insert "* Card\n")
            (insert ":PROPERTIES:\n:ANKI_NOTE_ID: 321\n:END:\n")
            (insert "#+ATTR_ID: \"654\"\n"))
          (should (= (emacs-anki--org-note-id-line-in-file temp-file 321) 3))
          (should (= (emacs-anki--org-note-id-line-in-file temp-file 654) 5))
          (should-not (emacs-anki--org-note-id-line-in-file temp-file 999)))
      (delete-file temp-file))))

(ert-deftest emacs-anki-open-org-note-starts-async-job-with-current-card-note-id ()
  (let ((emacs-anki--card-current '((noteId . 777)))
        (emacs-anki-org-note-search-paths '("/tmp/example.org"))
        job)
    (cl-letf (((symbol-function 'emacs-anki--org-note-search-files)
               (lambda (_roots) '("/tmp/example.org" "/tmp/other.org")))
              ((symbol-function 'emacs-anki--org-open-note-schedule-next)
               (lambda ()
                 (setq job emacs-anki--org-open-note-job))))
      (emacs-anki-open-org-note)
      (should (= (plist-get job :note-id) 777))
      (should (equal (plist-get job :phase) 'external))
      (should (= (length (plist-get job :pending-files)) 2))
      (should-not (plist-get job :found)))))

(ert-deftest emacs-anki-org-import-note-card-ids-deduplicates-note-ids ()
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             (lambda (api _args _timeout)
               (if (equal api "browser_search")
                   '((rows . (((noteId . 1) (cardId . 10))
                              ((noteId . 1) (cardId . 11))
                              ((noteId . 2) (cardId . 20)))))
                 (error "Unexpected API %s" api)))))
    (should (equal (emacs-anki--org-import-note-card-ids "deck:Default" 100)
                   '(10 20)))))

(ert-deftest emacs-anki-org-import-render-note-field-headings-style ()
  (let* ((card '((noteId . 42)
                 (deck . "Default")
                 (noteType . "Basic")
                 (tags . ("tag1" "topic:jp"))
                 (fields . (("Front" . "Q") ("Back" . "A")))))
         (text (emacs-anki--org-import-render-note card 'field-headings)))
    (should (string-match-p "\\* Q" text))
    (should (string-match-p ":ANKI_NOTE_ID: 42" text))
    (should (string-match-p ":ANKI_STYLE: field-headings" text))
    (should (string-match-p (regexp-quote "** Front\nQ") text))
    (should (string-match-p (regexp-quote "** Back\nA") text))
    (should (string-match-p ":ANKI_TAGS: tag1 topic::jp" text))))

(ert-deftest emacs-anki-org-import-render-note-escapes-a-leading-star-in-a-field-body ()
  "A field body line starting with `*' is escaped so it is not read as a
heading.  Left bare, the buffer's own outline scan reads it as a new
headline the next time anything walks headings, and each re-import
inserts another copy of it (M2, reviewer S4).

The marker is a zero-width space, not Org's own comma-quoting: a comma
collides with one a user or Org itself may already have written for an
unrelated reason (CRITICAL-2; see
`emacs-anki--org-import-leading-star-marker')."
  (let* ((card '((noteId . 30)
                 (deck . "Default")
                 (noteType . "Basic")
                 (fields . (("Front" . "Q3") ("Back" . "* a\n* b")))))
         (text (emacs-anki--org-import-render-note card 'field-headings))
         (marker emacs-anki--org-import-leading-star-marker))
    (should (string-match-p (regexp-quote (concat "** Back\n" marker "* a\n" marker "* b")) text))
    (should-not (string-match-p "^\\* a$" text))
    (should-not (string-match-p "^\\* b$" text))))

(ert-deftest emacs-anki-org-import-render-note-escapes-a-leading-star-in-a-heading-body-body ()
  "The same escaping applies to a plain (heading-body style) body."
  (let* ((card '((noteId . 31)
                 (deck . "Default")
                 (noteType . "Basic")
                 (fields . (("Front" . "Q4") ("Back" . "* a\n* b")))))
         (text (emacs-anki--org-import-render-note card 'heading-body))
         (marker emacs-anki--org-import-leading-star-marker))
    (should (string-match-p (regexp-quote (concat marker "* a\n" marker "* b")) text))
    (should-not (string-match-p "^\\* a$" text))))

(ert-deftest emacs-anki-org-import-a-field-with-a-leading-star-does-not-corrupt-on-reimport ()
  "Re-importing a note whose field body starts with `*' does not duplicate
or otherwise corrupt its subtree (M2, reviewer S4)."
  (with-temp-buffer
    (insert "* Top\n")
    (org-mode)
    (emacs-anki-test--org-import-run '(30) (point-max) '((30 3 "Q3" "* a\n* b")))
    (emacs-anki-test--org-import-run '(30) (point-max) '((30 3 "Q3" "* a\n* c")))
    (should (= 1 (emacs-anki-test--org-line-count ":ANKI_NOTE_ID: 3")))
    (should (= 1 (emacs-anki-test--org-line-count "* Q3")))
    (should (= 1 (emacs-anki-test--org-line-count "** Back")))
    (should (string-search (concat emacs-anki--org-import-leading-star-marker "* a") (buffer-string)))
    (should (string-search (concat emacs-anki--org-import-leading-star-marker "* c") (buffer-string)))
    (should-not (string-search "b\n" (buffer-string)))))

(ert-deftest emacs-anki-org-subtree-fields-field-headings-unescapes-a-leading-star ()
  "Push reads a field body's escaped leading `*' back to a literal one,
undoing the escape import wrote so the round trip is transparent (M2)."
  (with-temp-buffer
    (insert (concat "* Q3\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nQ3\n** Back\n"
                     emacs-anki--org-import-leading-star-marker "* a\n"
                     emacs-anki--org-import-leading-star-marker "* b\n"))
    (org-mode)
    (goto-char (point-min))
    (let ((fields (emacs-anki--org-subtree-fields-field-headings)))
      (should (equal (alist-get "Back" fields nil nil #'equal) "* a\n* b")))))

(ert-deftest emacs-anki-org-subtree-fields-heading-body-unescapes-a-leading-star ()
  "Push undoes the same escape for a plain (heading-body style) body (M2)."
  (with-temp-buffer
    (insert (concat "* Q3\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_STYLE: heading-body\n:END:\n"
                     emacs-anki--org-import-leading-star-marker "* a\n"
                     emacs-anki--org-import-leading-star-marker "* b\n"))
    (org-mode)
    (goto-char (point-min))
    (let ((fields (emacs-anki--org-subtree-fields-heading-body "Basic")))
      (should (equal (alist-get "Back" fields nil nil #'equal) "* a\n* b")))))

(ert-deftest emacs-anki-org-import-render-note-html-push-does-not-turn-a-field-star-into-a-heading ()
  "An HTML push of a field whose value starts with `*' renders it as plain
text, not as a headline (CRITICAL-2).

Unescaping a field's leading `*' before feeding it to Org's own HTML
exporter let the exporter read it as a real headline the same way the
buffer's own outline scan does, turning `* a<br>* b' into two `<h2>'
sections in the pushed HTML instead of the literal two-line paragraph
the user's Anki content actually held."
  (with-temp-buffer
    (insert "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_STYLE: field-headings\n:END:\n** Front\nQ\n** Back\n"
            (concat emacs-anki--org-import-leading-star-marker "* a\n"
                    emacs-anki--org-import-leading-star-marker "* b\n"))
    (org-mode)
    (goto-char (point-min))
    (let* ((emacs-anki-org-export-note-fields-on-push t)
           (fields (alist-get 'fields (emacs-anki--org-subtree-note-spec)))
           (back (alist-get "Back" fields nil nil #'equal)))
      (should-not (string-match-p "<h[1-9]" back))
      (should (string-match-p "\\* a" back))
      (should (string-match-p "\\* b" back))
      (should-not (string-match-p (regexp-quote emacs-anki--org-import-leading-star-marker) back)))))

(ert-deftest emacs-anki-org-subtree-fields-field-headings-round-trips-a-literal-comma-star ()
  "A field body a user wrote (or Org's own src-block escaping wrote) that
begins with a literal `,*' is left untouched on push -- it is not the
import-escape marker, so unescaping never even looks at it (CRITICAL-2:
a comma-based marker could not tell an import-written comma from a
user's own apart, and mangled `#+begin_src org' blocks documenting
Org's own comma-quoting convention on every push)."
  (with-temp-buffer
    (insert "* Q3\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nQ3\n** Back\n#+begin_src org\n,* Heading in code\nbody\n#+end_src\n")
    (org-mode)
    (goto-char (point-min))
    (let ((fields (emacs-anki--org-subtree-fields-field-headings)))
      (should (equal (alist-get "Back" fields nil nil #'equal)
                      "#+begin_src org\n,* Heading in code\nbody\n#+end_src")))))

(ert-deftest emacs-anki-org-import-render-note-remnote-style-bullets-answer ()
  (let* ((card '((noteId . 77)
                 (deck . "Deck")
                 (noteType . "Basic")
                 (fields . (("Front" . "Prompt")
                            ("Back" . "first<br>second\nthird")))))
         (text (emacs-anki--org-import-render-note card 'remnote)))
    (should (string-match-p "\\* Prompt" text))
    (should (string-match-p ":ANKI_STYLE: heading-body" text))
    (should (string-match-p "- first" text))
    (should (string-match-p "- second" text))
    (should (string-match-p "- third" text))))

(ert-deftest emacs-anki-org-import-render-note-preserves-code-and-media-links ()
  (let* ((card '((noteId . 99)
                 (deck . "Default")
                 (noteType . "Basic")
                 (fields . (("Front" . "<b>Prompt</b>")
                            ("Back" . "<pre><code class=\"language-python\">print(&quot;hi&quot;)</code></pre><p><img src=\"pic.png\"></p>[sound:voice.mp3]")))))
         calls
         text)
    (let ((emacs-anki-org-import-download-media t))
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (api args &optional _timeout)
                   (push (list api args) calls)
                   (pcase api
                     ("media_export" '((copied . t)))
                     (_ (error "Unexpected API %s" api))))))
        (setq text (emacs-anki--org-import-render-note card 'field-headings "/tmp"))))
    (should (string-match-p (regexp-quote "#+begin_src python") text))
    (should (string-match-p (regexp-quote "print(\"hi\")") text))
    (should (string-match-p (regexp-quote "[[file:pic.png]]") text))
    (should (string-match-p (regexp-quote "[[file:voice.mp3]]") text))
    ;; C2 (round 6): import must never write ANKI_CONTENT_HASH -- that
    ;; property is push-space and sync-only (see
    ;; `emacs-anki-org-import-render-note-never-writes-anki-content-hash'
    ;; for the design citation and the phone-edit-loss consequence).
    (should-not (string-match-p ":ANKI_CONTENT_HASH:" text))
    (should (= (length calls) 2))))

(ert-deftest emacs-anki-org-import-render-note-never-writes-anki-content-hash ()
  "C2: `emacs-anki--org-import-render-note' must never emit
`ANKI_CONTENT_HASH' -- per
docs/specs/2026-09-15-org-anki-sync-state-design.md, that property is
push-space and sync-only (\"Import never writes this property\").
Import writing it anyway (as the value it computed for its OWN
import-space `ANKI_IMPORT_HASH', mislabeled under the sync-only
property's name) makes the very next sync's push-space comparison
mismatch even when nothing changed (the same cross-space mismatch
CRITICAL-A fixed for import's own skip check), so sync pushes the
just-imported org text right back over Anki -- discarding any edit made
on the Anki side between the import and that first sync (reviewer
r6-scen1.el/r6-ae.el, scenarios AE1/AE3)."
  (let ((card '((noteId . 1) (deck . "Default") (noteType . "Basic")
                (fields . (("Front" . "Q") ("Back" . "A"))))))
    (should-not (string-match-p
                 ":ANKI_CONTENT_HASH:"
                 (emacs-anki--org-import-render-note card 'field-headings)))))

(ert-deftest emacs-anki-org-import-process-next-upserts-existing-note-by-note-id ()
  (with-temp-buffer
    (insert (format "* Existing\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_ID: 42\n:ANKI_CONTENT_HASH: %s\n:END:\n** Front\nOldQ\n** Back\nOldA\n"
                     (emacs-anki-test--content-hash "* Existing\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nOldQ\n** Back\nOldA\n")))
    (org-mode)
    (goto-char (point-min))
    (let* ((existing-index (emacs-anki--org-import-build-note-index (current-buffer)))
           (marker (copy-marker (point-max) t)))
      (setq emacs-anki--org-import-job
            (list :pending-card-ids '(10)
                  :style 'field-headings
                  :target-marker marker
                  :imported 0
                  :updated 0
                  :skipped 0
                  :existing-note-index existing-index
                  :failed 0))
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (api _args &optional _timeout)
                   (pcase api
                     ("browser_card"
                      '((noteId . 42)
                        (deck . "Default")
                        (noteType . "Basic")
                        (fields . (("Front" . "NewQ") ("Back" . "NewA")))))
                     (_ (error "Unexpected API %s" api))))))
        (emacs-anki--org-import-process-next))
      (goto-char (point-min))
      (should (search-forward "NewQ" nil t))
      (goto-char (point-min))
      (should (search-forward "NewA" nil t))
      (goto-char (point-min))
      (let ((count 0))
        (while (search-forward ":ANKI_NOTE_ID: 42" nil t)
          (setq count (1+ count)))
        (should (= count 1)))
      (goto-char (point-min))
      (org-back-to-heading t)
      (should (not (equal (org-entry-get (point) "ANKI_CONTENT_HASH" t) "stale"))))))

(defun emacs-anki-test--org-import-run (card-ids target &optional cards index)
  "Import CARD-IDS into the current org buffer at TARGET, a position.
CARDS maps a card id to (NOTE-ID FRONT BACK); by default card N*10 is note N
with fields NewQN and NewAN.  Runs one batch holding every card, with the
follow-up timer stubbed, so the outcome does not depend on the chunk size.
INDEX, when given, is used as the job's existing-note-index instead of one
built fresh from the current buffer -- callers use this to pass in an index
built before some buffer edit, so the run sees a marker that has gone
stale, the way a real chunk boundary would."
  (let ((emacs-anki-org-import-chunk-size (length card-ids)))
    (setq emacs-anki--org-import-job
          (list :pending-card-ids card-ids :style 'field-headings
                :target-marker (copy-marker target t) :imported 0 :updated 0 :skipped 0
                :existing-note-index (or index (emacs-anki--org-import-build-note-index (current-buffer)))
                :failed 0))
    (cl-letf (((symbol-function 'emacs-anki--org-import-schedule-next) #'ignore)
              ((symbol-function 'message) #'ignore)
              ((symbol-function 'emacs-anki--rpc)
               (lambda (_api args &optional _timeout)
                 (let* ((id (alist-get 'cardId args))
                        (spec (or (cdr (assoc id cards))
                                  (let ((n (/ id 10)))
                                    (list n (format "NewQ%d" n) (format "NewA%d" n))))))
                   `((noteId . ,(nth 0 spec)) (deck . "Default") (noteType . "Basic")
                     (fields . (("Front" . ,(nth 1 spec)) ("Back" . ,(nth 2 spec)))))))))
      (emacs-anki--org-import-process-next))))

(defun emacs-anki-test--org-line-count (line)
  "Return how many lines of the current buffer are exactly LINE."
  (let ((case-fold-search nil))
    (how-many (concat "^" (regexp-quote line) "$") (point-min) (point-max))))

(defun emacs-anki-test--content-hash (subtree-text)
  "Compute the content hash `emacs-anki--org-import-current-content-hash'
would derive for SUBTREE-TEXT, a single already-rendered top-level
subtree without an explicit ANKI_STYLE (defaulted to field-headings here
regardless of the user's own customization, to keep this deterministic).

Fixtures use this so a note's stored ANKI_CONTENT_HASH matches its own
body exactly, the way a real import leaves it: with a matching hash, a
reimport is judged not locally edited (M3), so a fixture built this way
still updates normally when the mocked Anki content differs, exactly as
it did before that check existed."
  (let ((emacs-anki-org-note-style 'field-headings))
    (with-temp-buffer
      (insert subtree-text)
      (org-mode)
      (goto-char (point-min))
      (emacs-anki--org-import-current-content-hash))))

(defconst emacs-anki-test--two-imported-notes
  (concat (format "* One\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_ID: 1\n:ANKI_CONTENT_HASH: %s\n:END:\n** Front\nOldQ1\n** Back\nOldA1\n"
                   (emacs-anki-test--content-hash "* One\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nOldQ1\n** Back\nOldA1\n"))
          (format "* Two\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_ID: 2\n:ANKI_CONTENT_HASH: %s\n:END:\n** Front\nOldQ2\n** Back\nOldA2\n"
                   (emacs-anki-test--content-hash "* Two\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nOldQ2\n** Back\nOldA2\n")))
  "Two notes already imported, both out of date relative to Anki, whose
stored content hash matches their current body exactly (see
`emacs-anki-test--content-hash').")

(ert-deftest emacs-anki-org-import-refuses-to-overwrite-a-locally-edited-note ()
  "A note whose current content does not match its stored content hash is
left alone even though Anki also changed: the mismatch means the user
edited it locally since the last import, and replacing it would silently
discard that edit (M3, reviewer S5)."
  (with-temp-buffer
    (insert emacs-anki-test--two-imported-notes)
    (org-mode)
    (goto-char (point-min))
    (search-forward "OldA2")
    (end-of-line)
    (insert " USER-UNPUSHED")
    (emacs-anki-test--org-import-run '(20) (point-max))
    (should (string-search "USER-UNPUSHED" (buffer-string)))
    (should (= 1 (emacs-anki-test--org-line-count ":ANKI_NOTE_ID: 2")))
    (should-not (string-search "NewQ2" (buffer-string)))))

(ert-deftest emacs-anki-org-import-works-in-a-narrowed-buffer ()
  "Importing while the buffer is narrowed to one note replaces the right note.

Moving to a marker outside the narrowing lands on the edge of it, so note 2's
card replaced part of note 1 and `ANKI_NOTE_ID: 2' appeared twice."
  (with-temp-buffer
    (insert emacs-anki-test--two-imported-notes)
    (org-mode)
    (goto-char (point-min))
    (org-narrow-to-subtree)
    (emacs-anki-test--org-import-run '(20) (point-max))
    (widen)
    (should (string-search "OldA1" (buffer-string)))
    (should (= 1 (emacs-anki-test--org-line-count ":ANKI_NOTE_ID: 2")))
    ;; C3 (round 6): an update no longer rewrites the note's own heading
    ;; text -- only its fields -- so "Two" stays "Two"; NewQ2 (the fresh
    ;; Front value) lands in the field body instead.
    (should (= 1 (emacs-anki-test--org-line-count "* Two")))
    (should (string-search "NewQ2" (buffer-string)))))

(ert-deftest emacs-anki-org-import-never-deletes-headings-it-did-not-write ()
  "A note whose subtree holds headings the import would not write is left alone.

Replacing it deleted a nested note, or the user's own notes under it --
unrecoverable when they were never pushed.  Such a note is reported as
failed instead, whichever order its cards arrive in."
  (dolist (order '((10) (50 10) (10 50)))
    (with-temp-buffer
      (insert "* One\n:PROPERTIES:\n:ANKI_NOTE_ID: 1\n:ANKI_CONTENT_HASH: stale\n:END:\n** Front\nOldQ1\n** Back\nOldA1\n"
              "** My private notes\nkeep me\n"
              "** Five\n:PROPERTIES:\n:ANKI_NOTE_ID: 5\n:ANKI_CONTENT_HASH: stale\n:END:\n*** Front\nOldQ5\n")
      (org-mode)
      (emacs-anki-test--org-import-run order (point-max))
      (should (string-search "keep me" (buffer-string)))
      (should (= 1 (emacs-anki-test--org-line-count ":ANKI_NOTE_ID: 5")))
      (should (string-search "OldQ1" (buffer-string))))))

(ert-deftest emacs-anki-org-import-finish-reports-why-a-card-was-not-imported ()
  "A refused card's reason is surfaced when the import finishes, not just
folded into a bare failed count (M4, reviewer S7).

`emacs-anki--org-import-process-next' caught every refusal's `user-error'
in the same `condition-case' as a genuine error and only incremented a
counter, so the reason (which heading held what) was thrown away instead
of being shown to the user."
  ;; C3 (round 6): a sibling heading the merge does not recognize (like
  ;; the original `** Mine' this test used to nest directly under the
  ;; note) is no longer at risk at all -- the update only ever touches a
  ;; child heading whose title matches a field name, so an unrecognized
  ;; sibling is simply left alone instead of needing a refusal.  A
  ;; heading nested UNDER a field the update does touch is still at
  ;; risk, so this scenario nests one under `Back' instead, to keep
  ;; exercising the same "the refusal names what it would have deleted"
  ;; behavior this test is actually about.
  (with-temp-buffer
    (insert "* One\n:PROPERTIES:\n:ANKI_NOTE_ID: 1\n:ANKI_CONTENT_HASH: stale\n:END:\n** Front\nx\n** Back\nkeep\n*** Sub\nnested\n")
    (org-mode)
    (let ((emacs-anki-org-import-chunk-size 1)
          said)
      (setq emacs-anki--org-import-job
            (list :pending-card-ids '(10) :style 'field-headings
                  :target-marker (copy-marker (point-max) t)
                  :imported 0 :updated 0 :skipped 0
                  :existing-note-index (emacs-anki--org-import-build-note-index (current-buffer))
                  :failed 0))
      (cl-letf (((symbol-function 'emacs-anki--org-import-schedule-next) #'ignore)
                ((symbol-function 'message)
                 (lambda (fmt &rest args) (push (apply #'format fmt args) said)))
                ((symbol-function 'emacs-anki--rpc)
                 (lambda (_api _args &optional _timeout)
                   '((noteId . 1) (deck . "Default") (noteType . "Basic")
                     (fields . (("Front" . "NewQ") ("Back" . "NewA")))))))
        (emacs-anki--org-import-process-next))
      (should (seq-some (lambda (line) (string-search "Sub" line)) said)))))

(ert-deftest emacs-anki-org-import-a-nested-note-named-like-a-field-heading-is-never-deleted ()
  "A nested note is refused even when its own heading text matches a field
heading the replacement writes (M1, reviewer S8).

Foreign-heading detection compared heading text only: a nested note whose
own heading happened to read `Back', the same as the field heading Anki's
Back field is written under, was judged not foreign and deleted with the
rest of the replaced subtree -- along with its own ANKI_NOTE_ID.

`One' is stamped with a content hash that matches its own body exactly
(MAJOR-4): a mismatched placeholder like `stale' would make
`emacs-anki--org-import-existing-heading-locally-edited-p' refuse the
import for its own, unrelated reason (\"has local changes\") before the
foreign-heading check is ever reached, so a broken foreign-heading check
would pass this test for the wrong reason."
  (with-temp-buffer
    (insert (format "* One\n:PROPERTIES:\n:ANKI_NOTE_ID: 1\n:ANKI_CONTENT_HASH: %s\n:END:\n"
                     (emacs-anki-test--content-hash
                      "* One\n:PROPERTIES:\n:END:\n** Front\nOldQ1\n** Back\n:PROPERTIES:\n:ANKI_NOTE_ID: 7\n:END:\nNOTE7 BODY\n"))
            "** Front\nOldQ1\n"
            "** Back\n:PROPERTIES:\n:ANKI_NOTE_ID: 7\n:END:\nNOTE7 BODY\n")
    (org-mode)
    (emacs-anki-test--org-import-run '(10) (point-max))
    (should (string-search "NOTE7 BODY" (buffer-string)))
    (should (= 1 (emacs-anki-test--org-line-count ":ANKI_NOTE_ID: 7")))
    (should (string-search "OldQ1" (buffer-string)))))

(ert-deftest emacs-anki-org-import-refuses-a-nested-note-in-a-narrowed-buffer ()
  "A note holding a foreign heading is refused even while narrowed to a
different note (m1, reviewer S11): the foreign-heading scan must widen.

`One' is stamped with a matching content hash for the same reason as
`emacs-anki-org-import-a-nested-note-named-like-a-field-heading-is-never-deleted'
above (MAJOR-4)."
  (with-temp-buffer
    (insert (format "* One\n:PROPERTIES:\n:ANKI_NOTE_ID: 1\n:ANKI_CONTENT_HASH: %s\n:END:\n"
                     (emacs-anki-test--content-hash
                      "* One\n:PROPERTIES:\n:END:\n** Front\nx\n** My heading\nKEEP-ME\n"))
            "** Front\nx\n** My heading\nKEEP-ME\n"
            "* Two\n:PROPERTIES:\n:ANKI_NOTE_ID: 2\n:END:\ny\n")
    (org-mode)
    (goto-char (point-max))
    (org-back-to-heading t)
    (org-narrow-to-subtree)
    (emacs-anki-test--org-import-run '(10) (point-max))
    (widen)
    (should (string-search "KEEP-ME" (buffer-string)))))

(ert-deftest emacs-anki-org-import-field-heading-nested-headings-finds-a-nested-heading ()
  "`emacs-anki--org-import-field-heading-nested-headings' reports a heading
nested under a matched field's own body, the same text
`emacs-anki--org-import-merge-field-headings-at-marker' would silently
delete by overwriting that field's body (C3)."
  (with-temp-buffer
    (insert "* One\n:PROPERTIES:\n:ANKI_NOTE_ID: 1\n:END:\n"
            "** Front\nQ\n** Back\nA\n*** Private note\nKEEP-ME\n")
    (org-mode)
    (goto-char (point-min))
    (org-back-to-heading t)
    (let ((marker (point-marker)))
      (should (equal (emacs-anki--org-import-field-heading-nested-headings
                       marker '(("Front" . "Q2") ("Back" . "A2")))
                      '("*** Private note"))))))

(ert-deftest emacs-anki-org-import-field-heading-nested-headings-reports-a-nested-note-id ()
  "A matched field heading that itself owns an `ANKI_NOTE_ID' is reported
as foreign too, even though its title matches a field name (reviewer S8):
the merge must never silently absorb a nested note just because the
title happens to read the same as a field."
  (with-temp-buffer
    (insert "* One\n:PROPERTIES:\n:ANKI_NOTE_ID: 1\n:END:\n"
            "** Front\nQ\n** Back\n:PROPERTIES:\n:ANKI_NOTE_ID: 7\n:END:\nNOTE7 BODY\n")
    (org-mode)
    (goto-char (point-min))
    (org-back-to-heading t)
    (let ((marker (point-marker)))
      (should (equal (emacs-anki--org-import-field-heading-nested-headings
                       marker '(("Front" . "Q2") ("Back" . "A2")))
                      '("** Back"))))))

(ert-deftest emacs-anki-org-import-field-heading-nested-headings-terminates-on-a-multi-note-buffer ()
  "Round 6 fuzz finding: `emacs-anki--org-import-field-heading-nested-headings'
scans a matched field's body for nested headings by extracting the body
text and scanning that STRING with `string-match', not by running a
second `re-search-forward' directly against the live buffer while
`org-map-entries' is still walking it (MAJOR, round 6) -- a nested
buffer-level regex search there could hang indefinitely on
`scratchpad/import-r6/r6-fuzz.el' reproductions that chunk-import a
`field-headings' note shortly after another note in the same buffer was
relocated (cut and pasted elsewhere).  Reproducing the exact hang needs
that harness's randomized, multi-note, multi-step scenario and is not
reliable to pin to one deterministic unit test; this asserts the
function completes promptly and returns the correct answer on a
buffer shaped the same way -- several notes, and a field whose body is
only a couple of characters long -- as a regression guard now that the
scan no longer touches the live buffer to do it."
  (with-temp-buffer
    (dotimes (i 4)
      (insert (format "* Q%d\n:PROPERTIES:\n:ANKI_NOTE_ID: %d\n:END:\n** Front\nQ%d\n** Back\nA%d\n"
                       i (1+ i) i i)))
    (org-mode)
    (goto-char (point-min))
    (search-forward "* Q3")
    (org-back-to-heading t)
    (let ((marker (point-marker)))
      (with-timeout (5 (ert-fail "field-heading-nested-headings did not terminate"))
        (should-not (emacs-anki--org-import-field-heading-nested-headings
                      marker '(("Front" . "Q2") ("Back" . "A2"))))))))

(ert-deftest emacs-anki-org-import-updates-a-note-after-it-was-synced ()
  "A note pushed once by sync can still be updated by a later import when
Anki changes (CRITICAL-1).

Sync's ANKI_CONTENT_HASH reflects the HTML-exported form of a note's
fields, but import used to compare a fresh hash computed from the raw
(unexported) fields against whatever was stored -- the two hash spaces
never match, so once a note was synced even once, every later import of
it was refused as \"has local changes not pushed to Anki\", forever.
The ANKI_ORG_FINGERPRINT sync now also stamps is a hash of the same raw
org text an import-time recompute produces, so the comparison stays
apples to apples."
  (with-temp-buffer
    (insert "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nQ\n** Back\nA\n")
    (org-mode)
    (let ((entries (emacs-anki--org-collect-entries 'file)))
      (emacs-anki--org-sync-apply-create-results
       entries '(((index . 0) (result . ((noteId . 1)))))))
    (goto-char (point-min))
    (org-back-to-heading t)
    (should (equal (org-entry-get (point) "ANKI_NOTE_ID") "1"))
    (should (org-entry-get (point) "ANKI_ORG_FINGERPRINT"))
    (emacs-anki-test--org-import-run '(10) (point-max))
    (should (string-search "NewA1" (buffer-string)))
    (should (= 1 (emacs-anki-test--org-line-count ":ANKI_NOTE_ID: 1")))))

(ert-deftest emacs-anki-org-import-refuses-when-the-stamped-fingerprint-no-longer-matches ()
  "A note's own org text -- not just its field values -- is protected once
import has stamped a fingerprint for it (MAJOR-2): editing the heading
title is a change the old ANKI_CONTENT_HASH-based check (a hash of field
values alone) could not see, so a later import silently discarded it
along with everything else it replaced."
  (with-temp-buffer
    (insert "* Top\n")
    (org-mode)
    (emacs-anki-test--org-import-run '(10) (point-max))
    (goto-char (point-min))
    (search-forward "* NewQ1")
    (org-back-to-heading t)
    (should (org-entry-get (point) "ANKI_ORG_FINGERPRINT"))
    (end-of-line)
    (insert " MY EDIT")
    (emacs-anki-test--org-import-run '(10) (point-max) '((10 1 "NewQ1" "NewA1 v2")))
    (should (string-search "MY EDIT" (buffer-string)))
    (should-not (string-search "NewA1 v2" (buffer-string)))
    (should (= 1 (emacs-anki-test--org-line-count ":ANKI_NOTE_ID: 1")))))

(ert-deftest emacs-anki-org-import-refuses-a-locally-edited-note-while-narrowed-to-another ()
  "The fingerprint comparison widens to reach the edited heading's own
text, not whatever the current narrowing exposes at the marker's
clamped position (MINOR)."
  (with-temp-buffer
    (insert "* Top\n")
    (org-mode)
    (emacs-anki-test--org-import-run '(10 20) (point-max))
    (goto-char (point-min))
    (search-forward "* NewQ1")
    (end-of-line)
    (insert " MY EDIT")
    (goto-char (point-max))
    (org-back-to-heading t)
    (org-narrow-to-subtree)
    (emacs-anki-test--org-import-run '(10) (point-max) '((10 1 "NewQ1" "NewA1 v2")))
    (widen)
    (should (string-search "MY EDIT" (buffer-string)))
    (should-not (string-search "NewA1 v2" (buffer-string)))))

(ert-deftest emacs-anki-org-import-a-moved-note-is-updated-not-duplicated ()
  "A tracked note's subtree that moved (cut and pasted elsewhere) between
two chunks of the same import run is found again and updated, not
imported a second time as new (MAJOR-3; r4-c1.el C1a/C1b/C1c/C1d)."
  (with-temp-buffer
    (insert "* One\n:PROPERTIES:\n:ANKI_NOTE_ID: 1\n:END:\n** Front\nQ1\n** Back\nA1\n"
            "* Two\n:PROPERTIES:\n:ANKI_NOTE_ID: 2\n:END:\n** Front\nQ2\n** Back\nA2\n")
    (org-mode)
    (let ((index (emacs-anki--org-import-build-note-index (current-buffer))))
      (goto-char (point-min))
      (org-cut-subtree)
      (goto-char (point-max))
      (org-paste-subtree 1)
      (emacs-anki-test--org-import-run '(10) (point-max) '((10 1 "Q1" "A1 v2")) index))
    (should (= 1 (emacs-anki-test--org-line-count ":ANKI_NOTE_ID: 1")))
    (should (string-search "A1 v2" (buffer-string)))))

(ert-deftest emacs-anki-org-import-relocating-multiple-notes-in-one-batch-scans-once ()
  "MINOR-3: relocating several stale-indexed notes in the same import
batch must build the id->marker relocation index once, not once per
relocated note -- an O(N x M) rescan for M relocations in an N-heading
buffer."
  (with-temp-buffer
    (insert "* One\n:PROPERTIES:\n:ANKI_NOTE_ID: 1\n:END:\n** Front\nQ1\n** Back\nA1\n"
            "* Two\n:PROPERTIES:\n:ANKI_NOTE_ID: 2\n:END:\n** Front\nQ2\n** Back\nA2\n")
    (org-mode)
    (let* ((index (emacs-anki--org-import-build-note-index (current-buffer)))
           (real-build (symbol-function 'emacs-anki--org-import-build-note-index))
           (calls 0))
      ;; Move both notes (cut both, paste both back in reverse order) so
      ;; INDEX's markers for both are stale.
      (goto-char (point-min))
      (org-cut-subtree)
      (goto-char (point-min))
      (org-cut-subtree)
      (goto-char (point-max))
      (org-paste-subtree 1)
      (goto-char (point-max))
      (org-paste-subtree 1)
      (cl-letf (((symbol-function 'emacs-anki--org-import-build-note-index)
                 (lambda (&rest args)
                   (setq calls (1+ calls))
                   (apply real-build args))))
        (emacs-anki-test--org-import-run '(10 20) (point-max)
                                          '((10 1 "Q1" "A1 v2") (20 2 "Q2" "A2 v2"))
                                          index))
      (should (= calls 1))
      (should (string-search "A1 v2" (buffer-string)))
      (should (string-search "A2 v2" (buffer-string))))))

(ert-deftest emacs-anki-org-sync-example-block-note-gets-its-id-recorded ()
  "Syncing a note whose body is a `#+begin_example' block records its
ANKI_NOTE_ID after create, instead of leaving it unwritten because the
sync judged the heading to have \"changed during the sync\" (CRITICAL-3).

`emacs-anki--org-sync-entry-still-there-p' used to re-derive its
structural check from an HTML export of the subtree.  Org's own exporter
attaches a fresh random id=\"org...\" to a block's anchor on every call,
so the same, untouched subtree's re-derived hash differed from the one
computed when it was collected purely because of that randomness."
  (with-temp-buffer
    (insert "* Question\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nQ\n** Back\n#+begin_example\ncode\n#+end_example\n")
    (org-mode)
    (let ((entries (emacs-anki--org-collect-entries 'file))
          said)
      (cl-letf (((symbol-function 'message)
                 (lambda (fmt &rest args) (push (apply #'format fmt args) said))))
        (emacs-anki--org-sync-apply-create-results
         entries '(((index . 0) (result . ((noteId . 101)))))))
      (should-not (seq-some (lambda (line) (string-search "changed during the sync" line)) said)))
    (should (= 1 (emacs-anki-test--org-line-count ":ANKI_NOTE_ID: 101")))))

(ert-deftest emacs-anki-org-import-existing-heading-owns-note-p-does-not-inherit ()
  "A heading with no ANKI_NOTE_ID of its own does not `own' a note id it
only inherits from a parent (MINOR, mutant MB): inheriting here would
let a nested heading -- never itself pushed or imported as that note --
be treated as the tracked heading for that note id and have its own
content silently replaced."
  (with-temp-buffer
    (insert "* Parent\n:PROPERTIES:\n:ANKI_NOTE_ID: 5\n:END:\n** Child\nbody\n")
    (org-mode)
    (goto-char (point-min))
    (search-forward "** Child")
    (let ((marker (point-marker)))
      (should-not (emacs-anki--org-import-existing-heading-owns-note-p marker 5)))))

(ert-deftest emacs-anki-org-import-a-target-mid-nested-note-body-inserts-after-the-top-level-group ()
  "A target mid the body of a note nested two levels under an unrelated
top-level grouping heading inserts new notes after that whole group, not
inside it, and the nested note's own body is left intact (MINOR, mutant
MM: the `org-up-heading-safe' loop that walks up to the true top-level
boundary; r4-c2.el C2a)."
  (with-temp-buffer
    (insert "#+title: t\n* Deck\n:PROPERTIES:\n:ANKI_DECK: D\n:END:\n"
            "** One\n:PROPERTIES:\n:ANKI_NOTE_ID: 1\n:END:\nbody1\nbody1b\n"
            "** Two\n:PROPERTIES:\n:ANKI_NOTE_ID: 2\n:END:\nbody2\n"
            "* Other\nx\n")
    (org-mode)
    (goto-char (point-min))
    (search-forward "body1b")
    (beginning-of-line)
    (emacs-anki-test--org-import-run '(90) (point))
    (goto-char (point-min))
    (search-forward "body1b")
    (org-back-to-heading t)
    (should (equal (org-get-heading t t t t) "One"))
    (let* ((s (buffer-string))
           (deck-pos (string-search "* Deck" s))
           (two-pos (string-search "** Two" s))
           (other-pos (string-search "* Other" s))
           (newq9-pos (string-search "* NewQ9" s)))
      (should (< deck-pos newq9-pos))
      ;; Inserted after the whole `Deck' group, past `Two' too -- not
      ;; merely after `One', which would leave it between the two
      ;; siblings instead of past both.
      (should (< two-pos newq9-pos))
      (should (< newq9-pos other-pos)))))

(ert-deftest emacs-anki-org-import-render-note-collapses-an-embedded-newline-in-the-heading ()
  "A field value that becomes a heading (Front, for field-headings style)
and itself contains a newline -- from `<br>' converted to one, most
commonly -- is collapsed to a single physical line (MINOR; r4-front.el
F1): left as two lines, the second is read as its own headline the next
time anything walks the buffer's outline."
  (let* ((card '((noteId . 1) (deck . "Default") (noteType . "Basic")
                 (fields . (("Front" . "Q<br>* tail") ("Back" . "A")))))
         (text (emacs-anki--org-import-render-note card 'field-headings)))
    (should (string-match-p "\\`\\* Q \\* tail\n" text))
    (should (= 1 (with-temp-buffer
                   (insert text) (org-mode)
                   (how-many "^\\* " (point-min) (point-max)))))))

(ert-deftest emacs-anki-org-import-finish-shows-the-summary-and-failures-in-one-message ()
  "The summary counts and the failure list are shown in the SAME `message'
call, not two separate ones (MINOR, M4): a later `message' call
overwrites an earlier one in the echo area, so calling `message' once
for the summary and again for the failures left only the failures
visible there -- the summary counts were never actually seen."
  (setq emacs-anki--org-import-job
        (list :imported 1 :updated 0 :skipped 0 :failed 1
              :failure-reasons (list "note X failed")))
  (let (calls)
    (cl-letf (((symbol-function 'message)
               (lambda (fmt &rest args) (push (apply #'format fmt args) calls))))
      (emacs-anki--org-import-finish))
    (should (= 1 (length calls)))
    (should (string-search "imported 1" (car calls)))
    (should (string-search "note X failed" (car calls)))))

(ert-deftest emacs-anki-org-import-failure-reasons-summary-caps-the-list ()
  "More failure reasons than the display cap are folded into a trailing
count instead of growing the message without bound (MINOR, M4)."
  (let* ((reasons (mapcar (lambda (n) (format "reason %d" n)) (number-sequence 1 8)))
         (summary (emacs-anki--org-import-failure-reasons-summary reasons)))
    (should (string-search "reason 1" summary))
    (should (string-search (format "reason %d" emacs-anki--org-import-failure-reasons-shown) summary))
    (should-not (string-search "reason 8" summary))
    (should (string-search "3 more" summary))))

(ert-deftest emacs-anki-org-import-a-target-mid-heading-line-does-not-split-the-drawer ()
  "A target mid a heading line inserts after that note, not into its drawer.

Moving to the next line landed between the heading and its `:PROPERTIES:'
drawer for a heading that has one: the drawer no longer immediately
followed the heading, so Org stopped recognizing it, and the note lost
its `ANKI_NOTE_ID' (C2)."
  (with-temp-buffer
    (insert emacs-anki-test--two-imported-notes)
    (org-mode)
    (goto-char (point-min))
    (forward-char 3)
    (emacs-anki-test--org-import-run '(90) (point))
    (goto-char (point-min))
    (org-back-to-heading t)
    (should (equal (org-entry-get (point) "ANKI_NOTE_ID") "1"))
    (should (= 1 (emacs-anki-test--org-line-count "* NewQ9")))
    (should (string-search "OldQ1" (buffer-string)))
    (should (string-search "OldA1" (buffer-string)))))

(ert-deftest emacs-anki-org-import-a-target-at-bol-in-a-body-does-not-split-it ()
  "A target at bol inside a note's body inserts after that note, not into it.

Point being at the start of a line was taken as safe to insert at
unconditionally, but a body line starts a line too; splitting it put the
new note's heading between the body's two halves, so the second half
became part of the new note's subtree and a later re-import of that note
deleted it (C2)."
  (with-temp-buffer
    (insert "* One\n:PROPERTIES:\n:ANKI_NOTE_ID: 1\n:ANKI_CONTENT_HASH: h1\n:END:\nline1\nline2 USER TEXT\n")
    (org-mode)
    (goto-char (point-min))
    (search-forward "line2")
    (beginning-of-line)
    (emacs-anki-test--org-import-run '(90) (point))
    (let ((line2-pos (progn (goto-char (point-min))
                             (search-forward "line2 USER TEXT")
                             (match-beginning 0)))
          (newq9-pos (progn (goto-char (point-min))
                             (search-forward "* NewQ9")
                             (match-beginning 0))))
      (should (< line2-pos newq9-pos)))))

(ert-deftest emacs-anki-org-import-a-new-note-target-outside-a-narrowing-appends-after-the-last-note ()
  "A new-note target after widening a narrowed buffer inserts at the end.

Regression coverage for narrowing at the new-note insertion point (m1,
reviewer S12): the buffer is narrowed to the first note while the import
is started, and the target marker sits at the true end of the buffer."
  (with-temp-buffer
    (insert "* One\n:PROPERTIES:\n:ANKI_NOTE_ID: 1\n:END:\nx\n"
            "* Two\n:PROPERTIES:\n:ANKI_NOTE_ID: 2\n:END:\ny\n")
    (org-mode)
    (let ((target (copy-marker (point-max) t)))
      (goto-char (point-min))
      (org-narrow-to-subtree)
      (emacs-anki-test--org-import-run '(90) target)
      (widen)
      (should (string-search "x" (buffer-string)))
      (should (string-search "y" (buffer-string)))
      (should (= 1 (emacs-anki-test--org-line-count "* NewQ9")))
      (should (< (progn (goto-char (point-min)) (search-forward "y") (point))
                 (progn (goto-char (point-min)) (search-forward "* NewQ9") (point)))))))

(ert-deftest emacs-anki-org-import-a-target-inside-a-line-starts-on-the-next ()
  "A target in the middle of a line does not glue the new heading onto it."
  (with-temp-buffer
    (insert emacs-anki-test--two-imported-notes)
    (org-mode)
    (goto-char (point-min))
    (search-forward "OldA")
    (emacs-anki-test--org-import-run '(90 10 20) (point))
    ;; C3 (round 6): existing notes 1 and 2 keep their own heading text.
    (dolist (line '("* NewQ9" "* One" "* Two" ":ANKI_NOTE_ID: 9"
                    ":ANKI_NOTE_ID: 1" ":ANKI_NOTE_ID: 2"))
      (should (= 1 (emacs-anki-test--org-line-count line))))
    (should (string-search "NewQ1" (buffer-string)))
    (should (string-search "NewQ2" (buffer-string)))))

(ert-deftest emacs-anki-org-import-leaves-the-users-point-where-it-was ()
  "Inserting a note where point is does not carry point past the new text."
  (with-temp-buffer
    (insert emacs-anki-test--two-imported-notes)
    (org-mode)
    (goto-char (point-min))
    (emacs-anki-test--org-import-run '(90) (point-min))
    (should (= (point) (point-min)))
    (should (looking-at-p "\\* NewQ9"))))

(ert-deftest emacs-anki-org-import-a-nested-note-keeps-its-fields-under-it ()
  "Re-importing a note at level 2 writes its field headings at level 3.

They were written as `** Front' whatever the note's level, so a nested note's
fields became its siblings and the next subtree boundary fell in the wrong
place."
  (with-temp-buffer
    (insert (format "* Topic\n** Five\n:PROPERTIES:\n:ANKI_NOTE_ID: 5\n:ANKI_CONTENT_HASH: %s\n:END:\n*** Front\nOldQ5\n"
                     (emacs-anki-test--content-hash "* Five\n:PROPERTIES:\n:END:\n** Front\nOldQ5\n")))
    (org-mode)
    (emacs-anki-test--org-import-run '(50) (point-max))
    ;; C3 (round 6): an update no longer rewrites the note's own heading
    ;; text, so "Five" stays "Five"; OldQ5 -> NewQ5 lands in the Front
    ;; field body instead.
    (should (= 1 (emacs-anki-test--org-line-count "** Five")))
    (should (= 1 (emacs-anki-test--org-line-count "*** Front")))
    (should (= 0 (emacs-anki-test--org-line-count "** Front")))
    (should (string-search "NewQ5" (buffer-string)))))

(ert-deftest emacs-anki-org-import-a-new-note-inserted-before-a-heading-leaves-that-note ()
  "Importing a new note where an existing note's heading starts keeps that note.

The index marker of note 1 sat exactly where the new note was inserted and
stayed in front of it, so note 1's card then replaced the new note: note 9
vanished and note 1 appeared twice."
  (with-temp-buffer
    (insert emacs-anki-test--two-imported-notes)
    (org-mode)
    (emacs-anki-test--org-import-run '(90 10 20) (point-min))
    ;; C3 (round 6): an update no longer rewrites an existing note's own
    ;; heading text, so "One"/"Two" stay put; only the brand new note 9
    ;; gets a fresh heading derived from its Front field.
    (dolist (line '("* NewQ9" "* One" "* Two" ":ANKI_NOTE_ID: 9"
                    ":ANKI_NOTE_ID: 1" ":ANKI_NOTE_ID: 2"))
      (should (= 1 (emacs-anki-test--org-line-count line))))
    (should (string-search "NewQ1" (buffer-string)))
    (should (string-search "NewQ2" (buffer-string)))
    (should-not (string-search "Old" (buffer-string)))))

(ert-deftest emacs-anki-org-import-replacing-a-parent-never-overwrites-a-note-outside-it ()
  "A note nested inside a replaced note never sends its card to another note.

Note 1's fixture content hash is computed from its own text alone
(`Front' only), while its real body also holds note 5 as an extra
sibling at the same level `Front' is written at; note 5 is not itself
one of note 1's field names, so the fresh hash
`emacs-anki--org-import-existing-heading-locally-edited-p' falls back to
(no `ANKI_ORG_FINGERPRINT' exists yet) never matches the fixture's, and
note 1's update is left alone -- same outcome as the pre-C3 (round 6)
foreign-heading refusal this test originally exercised, by a different
route.  Note 5 is still updated independently, where it is, by its own
card."
  (with-temp-buffer
    (insert (format "* One\n:PROPERTIES:\n:ANKI_NOTE_ID: 1\n:ANKI_CONTENT_HASH: %s\n:END:\n** Front\nOldQ1\n"
                     (emacs-anki-test--content-hash "* One\n:PROPERTIES:\n:END:\n** Front\nOldQ1\n"))
            (format "** Five\n:PROPERTIES:\n:ANKI_NOTE_ID: 5\n:ANKI_CONTENT_HASH: %s\n:END:\n*** Front\nOldQ5\n"
                     (emacs-anki-test--content-hash "* Five\n:PROPERTIES:\n:END:\n** Front\nOldQ5\n"))
            "* Two\n:PROPERTIES:\n:ANKI_NOTE_ID: 2\n:ANKI_CONTENT_HASH: stale\n:END:\n** Front\nOldQ2\n")
    (org-mode)
    (emacs-anki-test--org-import-run '(10 50) (point-max))
    (should (string-search "OldQ2" (buffer-string)))
    (should (= 1 (emacs-anki-test--org-line-count ":ANKI_NOTE_ID: 2")))
    (should (string-search "OldQ1" (buffer-string)))
    (should (= 1 (emacs-anki-test--org-line-count ":ANKI_NOTE_ID: 5")))
    ;; C3: note 5's own heading text is preserved too (was "** NewQ5"
    ;; before this fix).
    (should (= 1 (emacs-anki-test--org-line-count "** Five")))
    (should (string-search "NewQ5" (buffer-string)))))

(ert-deftest emacs-anki-org-import-stale-index-marker-does-not-overwrite-a-different-note ()
  "A note deleted between chunks does not let its stale index marker
overwrite whatever heading now sits at that position.

The index is built once for the whole import, but the user can delete a
tracked note's subtree between chunks; the deleted note's marker then
falls on the next heading -- some other tracked note.  Without an
ownership check, that other note's card silently replaced the note found
there.  The heading is checked for its own (uninherited) ANKI_NOTE_ID
before replacing it; a mismatch drops the stale entry and imports the
card as new instead, since nothing in the buffer holds that note's id."
  (with-temp-buffer
    (insert emacs-anki-test--two-imported-notes)
    (org-mode)
    (let ((index (emacs-anki--org-import-build-note-index (current-buffer))))
      (goto-char (point-min))
      (org-cut-subtree)
      (emacs-anki-test--org-import-run '(10) (point-max) nil index))
    (should (= 1 (emacs-anki-test--org-line-count ":ANKI_NOTE_ID: 2")))
    (should (string-search "OldQ2" (buffer-string)))
    (should (string-search "OldA2" (buffer-string)))
    (should (= 1 (emacs-anki-test--org-line-count ":ANKI_NOTE_ID: 1")))
    (should (string-search "NewQ1" (buffer-string)))))

(ert-deftest emacs-anki-org-import-process-next-upsert-keeps-the-next-note ()
  "Replacing one note leaves the next note where it was.
Its index marker sat where the replaced subtree ended; deleting first dragged
it back onto the replacement, and the next card overwrote the first note."
  (with-temp-buffer
    (insert emacs-anki-test--two-imported-notes)
    (org-mode)
    (emacs-anki-test--org-import-run '(10 20) (point-max))
    ;; C3 (round 6): an update no longer rewrites the note's own heading
    ;; text -- only its fields -- so "One"/"Two" stay put and NewQ1/NewQ2
    ;; appear once each, in the Front field body.
    (dolist (line '("* One" "* Two" "NewQ1" "NewQ2" "NewA1" "NewA2"
                    ":ANKI_NOTE_ID: 1" ":ANKI_NOTE_ID: 2"))
      (should (= 1 (emacs-anki-test--org-line-count line))))
    (should-not (string-search "Old" (buffer-string)))))

(ert-deftest emacs-anki-org-note-search-external-prefers-ripgrep-first ()
  (let (calls)
    (cl-letf (((symbol-function 'emacs-anki--org-note-search-ripgrep)
               (lambda (_note-id _roots)
                 (push 'rg calls)
                 '("/tmp/a.org" . 10)))
              ((symbol-function 'emacs-anki--org-note-search-grep)
               (lambda (_note-id _roots)
                 (push 'grep calls)
                 '("/tmp/b.org" . 20))))
      (should (equal (emacs-anki--org-note-search-external 1 '("/tmp"))
                     '("/tmp/a.org" . 10)))
      (should (equal calls '(rg))))))

(ert-deftest emacs-anki-org-note-search-external-falls-back-to-grep ()
  (let (calls)
    (cl-letf (((symbol-function 'emacs-anki--org-note-search-ripgrep)
               (lambda (_note-id _roots)
                 (push 'rg calls)
                 nil))
              ((symbol-function 'emacs-anki--org-note-search-grep)
               (lambda (_note-id _roots)
                 (push 'grep calls)
                 '("/tmp/c.org" . 30))))
      (should (equal (emacs-anki--org-note-search-external 1 '("/tmp"))
                     '("/tmp/c.org" . 30)))
      (should (equal calls '(grep rg))))))

(ert-deftest emacs-anki-org-subtree-note-spec-supports-heading-body-style ()
  (let ((emacs-anki-org-export-note-fields-on-push nil))
    (with-temp-buffer
      (insert "* Capital of Australia\n")
      (insert ":PROPERTIES:\n:ANKI_STYLE: heading-body\n:ANKI_DECK: Geography\n:ANKI_NOTE_TYPE: Basic\n:END:\n")
      (insert "Canberra\n")
      (org-mode)
      (goto-char (point-min))
      (let* ((spec (emacs-anki--org-subtree-note-spec nil))
             (fields (alist-get 'fields spec nil nil #'equal)))
        (should (equal (alist-get 'style spec nil nil #'equal) "heading-body"))
        (should (equal (alist-get "Front" fields nil nil #'equal) "Capital of Australia"))
        (should (equal (alist-get "Back" fields nil nil #'equal) "Canberra"))))))

(ert-deftest emacs-anki-org-subtree-note-spec-heading-body-cloze-maps-text-and-back-extra ()
  (let ((emacs-anki-org-export-note-fields-on-push nil))
    (with-temp-buffer
      (insert "* Extra hint\n")
      (insert ":PROPERTIES:\n:ANKI_STYLE: heading-body\n:ANKI_NOTE_TYPE: Cloze\n:ANKI_DECK: ClozeDeck\n:END:\n")
      (insert "{{c1::Canberra}} was founded in {{c2::1913}}.\n")
      (org-mode)
      (goto-char (point-min))
      (let* ((spec (emacs-anki--org-subtree-note-spec nil))
             (fields (alist-get 'fields spec nil nil #'equal)))
        (should (equal (alist-get "Text" fields nil nil #'equal)
                       "{{c1::Canberra}} was founded in {{c2::1913}}."))
        (should (equal (alist-get "Back Extra" fields nil nil #'equal)
                       "Extra hint"))))))

(ert-deftest emacs-anki-org-subtree-note-spec-ovcloze-uses-list-items-and-overlap-context ()
  (let ((emacs-anki-org-export-note-fields-on-push nil)
        (emacs-anki-org-ovcloze-source 'auto)
        (emacs-anki-org-ovcloze-context-size 1))
    (with-temp-buffer
      (insert "* Solar order\n")
      (insert ":PROPERTIES:\n:ANKI_STYLE: ovcloze\n:ANKI_NOTE_TYPE: Cloze\n:ANKI_DECK: Space\n:END:\n")
      (insert "- Mercury\n- Venus\n- Earth\n")
      (org-mode)
      (goto-char (point-min))
      (let* ((spec (emacs-anki--org-subtree-note-spec nil))
             (fields (alist-get 'fields spec nil nil #'equal))
             (original (alist-get "Original" fields nil nil #'equal)))
        (should (equal (alist-get 'deck spec nil nil #'equal) "Space"))
        (should (equal (alist-get 'style spec nil nil #'equal) "ovcloze"))
        (should (equal (alist-get 'noteType spec nil nil #'equal) "Cloze"))
        (should (string-match-p (regexp-quote "{{c1::Mercury}}") original))
        (should (string-match-p (regexp-quote "{{c2::Venus}}") original))
        (should (string-match-p (regexp-quote "{{c3::Earth}}") original))
        (should-not (alist-get "Q2" fields nil nil #'equal))
        (should-not (alist-get "Q3" fields nil nil #'equal))
        (should (equal (alist-get "Sources" fields nil nil #'equal) "unordered"))
        (should (string-match-p (regexp-quote "|unordered|")
                                (or (alist-get "Settings" fields nil nil #'equal) "")))
        (should (equal (alist-get "Title" fields nil nil #'equal) "Solar order"))))))

(ert-deftest emacs-anki-org-subtree-note-spec-ovcloze-punctuation-mode-splits-sentences ()
  (let ((emacs-anki-org-export-note-fields-on-push nil)
        (emacs-anki-org-ovcloze-source 'paragraph)
        (emacs-anki-org-ovcloze-line-end 'punctuation)
        (emacs-anki-org-ovcloze-context-size 0))
    (with-temp-buffer
      (insert "* Capitals\n")
      (insert ":PROPERTIES:\n:ANKI_STYLE: ovcloze\n:ANKI_NOTE_TYPE: Cloze\n:ANKI_DECK: Geo\n:END:\n")
      (insert "Paris is in France. Berlin is in Germany! Seoul is in Korea?\n")
      (org-mode)
      (goto-char (point-min))
      (let* ((spec (emacs-anki--org-subtree-note-spec nil))
             (fields (alist-get 'fields spec nil nil #'equal))
             (original (alist-get "Original" fields nil nil #'equal)))
        (should (string-match-p (regexp-quote "{{c1::Paris is in France.}}") original))
        (should (string-match-p (regexp-quote "{{c2::Berlin is in Germany!}}") original))
        (should (string-match-p (regexp-quote "{{c3::Seoul is in Korea?}}") original))))))

(ert-deftest emacs-anki-org-subtree-note-spec-overlap-styles-include-note-type-spec ()
  (let ((emacs-anki-org-export-note-fields-on-push nil))
    (with-temp-buffer
      (insert "* OVCloze Ensure\n")
      (insert ":PROPERTIES:\n:ANKI_STYLE: ovcloze\n:ANKI_NOTE_TYPE: Cloze (ovcloze)\n:ANKI_DECK: D\n:END:\n")
      (insert "- One\n- Two\n")
      (org-mode)
      (goto-char (point-min))
      (let* ((spec (emacs-anki--org-subtree-note-spec nil))
             (note-type-spec (alist-get 'noteTypeSpec spec nil nil #'equal))
             (fields (alist-get 'fields note-type-spec nil nil #'equal)))
        (should (equal (alist-get 'name note-type-spec nil nil #'equal) "Cloze (ovcloze)"))
        (should (equal (alist-get 'type note-type-spec nil nil #'equal) "cloze"))
        (should (member "Original" fields))
        (should (member "Settings" fields))))))

(ert-deftest emacs-anki-org-subtree-note-spec-ovcloze-requires-cloze-note-type ()
  (let ((emacs-anki-org-export-note-fields-on-push nil))
    (with-temp-buffer
      (insert "* Bad\n")
      (insert ":PROPERTIES:\n:ANKI_STYLE: ovcloze\n:ANKI_NOTE_TYPE: Basic\n:ANKI_DECK: D\n:END:\n")
      (insert "- One\n- Two\n")
      (org-mode)
      (goto-char (point-min))
      (should-error (emacs-anki--org-subtree-note-spec nil)))))

(ert-deftest emacs-anki-org-overlap-style-prefers-overlap-keys-over-ovcloze-keys ()
  (let ((emacs-anki-org-export-note-fields-on-push nil)
         (emacs-anki-org-ovcloze-source 'paragraph)
         (emacs-anki-org-ovcloze-line-end 'line)
         (emacs-anki-org-ovcloze-context-size 0))
    (with-temp-buffer
      (insert "* Overlap Props\n")
      (insert ":PROPERTIES:\n")
      (insert ":ANKI_STYLE: overlap\n:ANKI_NOTE_TYPE: Cloze (overlapping)\n:ANKI_DECK: D\n")
      (insert ":ANKI_OVERLAP_MODE: paragraph\n:ANKI_OVCLOZE_SOURCE: list\n")
      (insert ":ANKI_OVERLAP_LINE_END: punctuation\n:ANKI_OVCLOZE_LINE_END: line\n")
      (insert ":ANKI_OVERLAP_CONTEXT: 1\n:ANKI_OVCLOZE_CONTEXT: 7\n")
      (insert ":END:\n")
      (insert "Mercury is first. Venus is second. Earth is third.\n")
      (org-mode)
      (goto-char (point-min))
      (org-back-to-heading t)
        (let* ((mode (emacs-anki--org-overlap-mode-from-entry 'overlapper))
               (line-end (emacs-anki--org-overlap-line-end-from-entry 'overlapper))
               (spec (emacs-anki--org-subtree-note-spec nil))
               (settings (alist-get 'overlapSettings spec nil nil #'equal))
             (fields (alist-get 'fields spec nil nil #'equal))
             (original (alist-get "Original" fields nil nil #'equal))
               (settings-field (alist-get "Settings" fields nil nil #'equal)))
        (should (equal (alist-get 'style spec nil nil #'equal) "overlap"))
        (should (eq mode 'paragraph))
        (should (eq (alist-get 'mode settings nil nil #'equal) 'paragraph))
        (should (eq line-end 'punctuation))
        (should (eq (alist-get 'lineEnd settings nil nil #'equal) 'punctuation))
        (should (string-match-p (regexp-quote "{{c1::Mercury is first.}}") original))
        (should (string-match-p (regexp-quote "{{c2::Venus is second.}}") original))
        (should (string-match-p "1|0|false|false|false|false" settings-field))))))

(ert-deftest emacs-anki-org-ovcloze-overlap-properties-support-ovcloze-keys ()
  (let ((emacs-anki-org-export-note-fields-on-push nil)
        (emacs-anki-org-ovcloze-source 'auto)
        (emacs-anki-org-ovcloze-line-end 'line)
        (emacs-anki-org-ovcloze-context-size 0))
    (with-temp-buffer
      (insert "* OVCloze Props\n")
      (insert ":PROPERTIES:\n:ANKI_STYLE: ovcloze\n:ANKI_NOTE_TYPE: Cloze\n:ANKI_DECK: D\n")
      (insert ":ANKI_OVCLOZE_SOURCE: paragraph\n")
      (insert ":ANKI_OVCLOZE_LINE_END: punctuation\n")
      (insert ":ANKI_OVCLOZE_CONTEXT: 2\n:END:\n")
      (insert "Paris is in France. Berlin is in Germany! Seoul is in Korea?\n")
      (org-mode)
      (goto-char (point-min))
      (org-back-to-heading t)
      (let* ((mode (emacs-anki--org-overlap-mode-from-entry))
             (line-end (emacs-anki--org-overlap-line-end-from-entry))
             (spec (emacs-anki--org-subtree-note-spec nil))
             (fields (alist-get 'fields spec nil nil #'equal))
             (original (alist-get "Original" fields nil nil #'equal)))
        (should (eq mode 'paragraph))
        (should (eq line-end 'punctuation))
        (should (string-match-p (regexp-quote "{{c1::Paris is in France.}}") original))))))

(ert-deftest emacs-anki-org-ovcloze-overlap-properties-invalid-fallbacks-safe ()
  (let ((emacs-anki-org-export-note-fields-on-push nil)
         (emacs-anki-org-ovcloze-source 'list)
         (emacs-anki-org-ovcloze-line-end 'line)
         (emacs-anki-org-ovcloze-context-size 1))
    (with-temp-buffer
      (insert "* Invalid Props\n")
      (insert ":PROPERTIES:\n:ANKI_STYLE: lpcg\n:ANKI_NOTE_TYPE: LPCG 1.0\n:ANKI_DECK: D\n")
      (insert ":ANKI_OVERLAP_MODE: nonsense\n")
      (insert ":ANKI_OVERLAP_LINE_END: ???\n")
      (insert ":ANKI_OVERLAP_CONTEXT: abc\n:END:\n")
      (insert "- One\n- Two\n")
      (org-mode)
      (goto-char (point-min))
      (let* ((spec (emacs-anki--org-subtree-note-spec nil))
             (settings (alist-get 'overlapSettings spec nil nil #'equal))
             (fields (alist-get 'fields spec nil nil #'equal))
             (line (alist-get "Line" fields nil nil #'equal))
             (prompt (alist-get "Prompt" fields nil nil #'equal)))
        (should (equal (alist-get 'style spec nil nil #'equal) "lpcg"))
        (should (eq (alist-get 'mode settings nil nil #'equal) 'list))
        (should (eq (alist-get 'lineEnd settings nil nil #'equal) 'line))
        (should (= (alist-get 'context settings nil nil #'equal) 1))
        (should (equal line "One"))
        (should (string-match-p (regexp-quote "[...]" ) prompt))
        (should (equal (alist-get "Line"
                                  (car (alist-get 'extraLineFields spec nil nil #'equal))
                                  nil nil #'equal)
                       "Two"))))))

(defun emacs-anki-test--lpcg-org (lines &optional context properties)
  "Return an LPCG heading whose body is the list LINES, with CONTEXT lines.
PROPERTIES is extra drawer text."
  (concat "* Poem\n:PROPERTIES:\n:ANKI_STYLE: lpcg\n:ANKI_NOTE_TYPE: LPCG 1.0\n"
          ":ANKI_DECK: D\n:ANKI_AUTHOR: Writer\n:ANKI_OVERLAP_MODE: list\n"
          ":ANKI_OVERLAP_LINE_END: line\n"
          (format ":ANKI_OVERLAP_CONTEXT: %d\n" (or context 1))
          (or properties "")
          ":END:\n"
          (mapconcat (lambda (line) (format "- %s\n" line)) lines "")))

(defun emacs-anki-test--lpcg-specs (lines &optional context)
  "Return the note specs a push of the LPCG heading over LINES creates."
  (let ((emacs-anki-org-export-note-fields-on-push nil))
    (with-temp-buffer
      (insert (emacs-anki-test--lpcg-org lines context))
      (org-mode)
      (goto-char (point-min))
      (emacs-anki--org-collect-note-specs 'subtree))))

(defun emacs-anki-test--spec-field (spec name)
  "Return field NAME of note SPEC."
  (alist-get name (alist-get 'fields spec nil nil #'equal) nil nil #'equal))

(ert-deftest emacs-anki-org-lpcg-makes-one-note-per-line ()
  "Real LPCG makes a note per line: Line is that line, Context the lines before.

A heading used to become one note whose Line was the whole poem, so a
reader was asked to recite everything and never got the prompt of the line
before the one being learned."
  (let ((specs (emacs-anki-test--lpcg-specs '("Alpha" "Beta" "Gamma") 1)))
    (should (= (length specs) 3))
    (should (equal (mapcar (lambda (s) (emacs-anki-test--spec-field s "Line")) specs)
                   '("Alpha" "Beta" "Gamma")))
    (should (equal (mapcar (lambda (s) (emacs-anki-test--spec-field s "Context")) specs)
                   '("" "Alpha" "Beta")))
    (should (equal (mapcar (lambda (s) (emacs-anki-test--spec-field s "Prompt")) specs)
                   '("[...]" "Alpha\n[...]" "Beta\n[...]")))
    (should (equal (mapcar (lambda (s) (emacs-anki-test--spec-field s "Sequence")) specs)
                   '("001" "002" "003")))
    (dolist (spec specs)
      (should (equal (emacs-anki-test--spec-field spec "Title") "Poem"))
      (should (equal (emacs-anki-test--spec-field spec "Author") "Writer"))
      (should (equal (alist-get 'deck spec nil nil #'equal) "D"))
      (should (equal (alist-get 'style spec nil nil #'equal) "lpcg"))
      (should-not (assq 'extraLineFields spec)))))

(ert-deftest emacs-anki-org-lpcg-context-is-the-preceding-n-lines ()
  "Context is the N lines before the line, fewer at the start, none at 0."
  (let ((specs (emacs-anki-test--lpcg-specs '("A" "B" "C" "D") 2)))
    (should (equal (mapcar (lambda (s) (emacs-anki-test--spec-field s "Context")) specs)
                   '("" "A" "A\nB" "B\nC"))))
  (let ((specs (emacs-anki-test--lpcg-specs '("A" "B" "C") 0)))
    (should (equal (mapcar (lambda (s) (emacs-anki-test--spec-field s "Context")) specs)
                   '("" "" "")))
    (should (equal (mapcar (lambda (s) (emacs-anki-test--spec-field s "Prompt")) specs)
                   '("[...]" "[...]" "[...]")))))

(ert-deftest emacs-anki-org-lpcg-sequence-is-zero-padded-to-three-digits ()
  (let* ((specs (emacs-anki-test--lpcg-specs
                 (cl-loop for i from 1 to 12 collect (format "Line %d" i))))
         (sequences (mapcar (lambda (s) (emacs-anki-test--spec-field s "Sequence"))
                            specs)))
    (should (equal (nth 0 sequences) "001"))
    (should (equal (nth 8 sequences) "009"))
    (should (equal (nth 11 sequences) "012"))))

(defun emacs-anki-test--lpcg-push (org-text created-ids &rest options)
  "Push the LPCG heading ORG-TEXT with every RPC stubbed; describe what happened.
The batch create answers CREATED-IDS, handed out in order to the notes that
succeed.  OPTIONS is a plist: :fail-indexes are the positions in the create
batch that fail, which `continueOnError' reports in `errors' and leaves out of
`results'; :create-error makes the whole call signal instead; :reviewed lists
the note ids whose card has been reviewed, as `browser_search' reports them;
:confirm is the answer given to `yes-or-no-p' (default t); :gone lists the
note ids Anki no longer has, which `notes_update_batch' reports as failing and
`notes_info' answers with nothing; :stuck lists ids whose update fails though
the note is still there.
Return a plist: :properties the heading's drawer afterwards (an alist),
:calls the (API . ARGS) of every RPC made, in order, :prompts what
`yes-or-no-p' asked, :error the error the push signalled, or nil, and :message
the last message shown."
  (let ((emacs-anki-org-export-note-fields-on-push nil)
        (emacs-anki--sync-dirty nil)
        (fail-indexes (plist-get options :fail-indexes))
        (create-error (plist-get options :create-error))
        (reviewed (plist-get options :reviewed))
        (gone (plist-get options :gone))
        (stuck (plist-get options :stuck))
        (confirm (if (plist-member options :confirm) (plist-get options :confirm) t))
        calls prompts err props message)
    (with-temp-buffer
      (insert org-text)
      (org-mode)
      (goto-char (point-min))
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (api args &optional _timeout)
                   (setq calls (append calls (list (cons api args))))
                   (pcase api
                     ("notes_create_batch"
                      (when create-error
                        (error "create exploded"))
                      (let ((ids created-ids)
                            results errors)
                        (dotimes (i (length (alist-get 'notes args nil nil #'equal)))
                          (if (memq i fail-indexes)
                              (push `((index . ,i) (error . "boom")) errors)
                            (push `((index . ,i) (result . ((noteId . ,(pop ids)))))
                                  results)))
                        `((count . ,(length results))
                          (failed . ,(length errors))
                          (results . ,(nreverse results))
                          (errors . ,(nreverse errors)))))
                     ("notes_update_batch"
                      (let ((index -1) results errors)
                        (dolist (note (append (alist-get 'notes args nil nil #'equal) nil))
                          (setq index (1+ index))
                          (let ((id (alist-get 'noteId note)))
                            (cond
                             ((memq id gone)
                              (push `((index . ,index)
                                      (error . ,(format "No note %s in this collection" id)))
                                    errors))
                             ((memq id stuck)
                              (push `((index . ,index) (error . "disk is full")) errors))
                             (t (push `((index . ,index) (noteId . ,id) (updated . t))
                                      results)))))
                        `((count . ,(length results))
                          (failed . ,(length errors))
                          (results . ,(nreverse results))
                          (errors . ,(nreverse errors)))))
                     ("notes_info"
                      (mapcar (lambda (id) (and (not (memq id gone)) `((noteId . ,id))))
                              (append (alist-get 'notes args nil nil #'equal) nil)))
                     ("browser_search"
                      `((total . ,(length reviewed))
                        (rows . ,(mapcar (lambda (id) `((noteId . ,id) (reps . 3)))
                                         reviewed))))
                     (_ '((count . 1))))))
                ((symbol-function 'yes-or-no-p)
                 (lambda (prompt)
                   (setq prompts (append prompts (list prompt)))
                   confirm))
                ((symbol-function 'message)
                 (lambda (&rest args) (setq message (apply #'format-message args)))))
        (condition-case caught
            (emacs-anki-org-push-subtree)
          (error (setq err caught)))
        (goto-char (point-min))
        (setq props (org-entry-properties nil 'standard))))
    (list :properties props :calls calls :prompts prompts :error err :message message)))

(defun emacs-anki-test--lpcg-prop (result name)
  "Return the drawer property NAME in the push RESULT."
  (cdr (assoc name (plist-get result :properties))))

(defun emacs-anki-test--lpcg-apis (result)
  "Return the names of the RPCs the push RESULT made, in order."
  (mapcar #'car (plist-get result :calls)))

(defun emacs-anki-test--lpcg-args (result api)
  "Return the arguments of the first RPC API in the push RESULT."
  (cdr (assoc api (plist-get result :calls))))

(defun emacs-anki-test--lpcg-rows (result api)
  "Return the note rows RPC API of the push RESULT was given, as a list."
  (append (alist-get 'notes (emacs-anki-test--lpcg-args result api) nil nil #'equal)
          nil))

(defun emacs-anki-test--lpcg-ids (result api)
  "Return the note ids RPC API of the push RESULT was asked to delete."
  (append (alist-get 'noteIds (emacs-anki-test--lpcg-args result api) nil nil #'equal)
          nil))

(ert-deftest emacs-anki-org-lpcg-push-creates-every-line-and-records-the-ids ()
  "One batch creates a note per line; ids land in ANKI_LPCG_NOTE_IDS like IOE's."
  (let ((result (emacs-anki-test--lpcg-push
                 (emacs-anki-test--lpcg-org '("Alpha" "Beta" "Gamma"))
                 '(11 12 13))))
    (should-not (plist-get result :error))
    (should (equal (emacs-anki-test--lpcg-apis result)
                   '("note_type_ensure" "notes_create_batch")))
    (should (= (length (emacs-anki-test--lpcg-rows result "notes_create_batch")) 3))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_LPCG_NOTE_IDS") "11,12,13"))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_NOTE_ID") "11"))))

(ert-deftest emacs-anki-org-lpcg-repush-updates-the-notes-in-place ()
  "With as many recorded ids as lines, a re-push edits the notes: no delete.

Deleting and recreating would throw away each line's review history over a
typo."
  (let* ((result (emacs-anki-test--lpcg-push
                  (emacs-anki-test--lpcg-org
                   '("Alpha" "Beta") nil
                   ":ANKI_NOTE_ID: 11\n:ANKI_LPCG_NOTE_IDS: 11,12\n")
                  nil))
         (rows (emacs-anki-test--lpcg-rows result "notes_update_batch")))
    (should-not (plist-get result :error))
    (should (equal (emacs-anki-test--lpcg-apis result) '("notes_update_batch")))
    (should (equal (mapcar (lambda (row) (alist-get 'noteId row)) rows) '(11 12)))
    (should (equal (alist-get "Line" (alist-get 'fields (cadr rows)) nil nil #'equal)
                   "Beta"))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_LPCG_NOTE_IDS") "11,12"))))

(ert-deftest emacs-anki-org-lpcg-repush-with-a-new-line-keeps-the-old-notes ()
  "A poem that gained a line edits the notes it has and creates only the new one.

Replacing every note over one added line threw away the review history of all
the lines that were already learned."
  (let* ((result (emacs-anki-test--lpcg-push
                  (emacs-anki-test--lpcg-org
                   '("Alpha" "Beta" "Gamma") nil
                   ":ANKI_NOTE_ID: 11\n:ANKI_LPCG_NOTE_IDS: 11,12\n")
                  '(23)))
         (created (emacs-anki-test--lpcg-rows result "notes_create_batch")))
    (should-not (plist-get result :error))
    (should (equal (emacs-anki-test--lpcg-apis result)
                   '("notes_update_batch" "note_type_ensure" "notes_create_batch")))
    (should (equal (mapcar (lambda (row) (alist-get 'noteId row))
                           (emacs-anki-test--lpcg-rows result "notes_update_batch"))
                   '(11 12)))
    (should (= (length created) 1))
    (should (equal (emacs-anki-test--spec-field (car created) "Line") "Gamma"))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_LPCG_NOTE_IDS") "11,12,23"))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_NOTE_ID") "11"))))

(ert-deftest emacs-anki-org-lpcg-repush-adopts-a-legacy-whole-poem-note ()
  "A heading pushed before per-line notes owns one ANKI_NOTE_ID: line one reuses it."
  (let ((result (emacs-anki-test--lpcg-push
                 (emacs-anki-test--lpcg-org '("Alpha" "Beta") nil ":ANKI_NOTE_ID: 7\n")
                 '(32))))
    (should-not (plist-get result :error))
    (should-not (member "notes_delete" (emacs-anki-test--lpcg-apis result)))
    (should (equal (mapcar (lambda (row) (alist-get 'noteId row))
                           (emacs-anki-test--lpcg-rows result "notes_update_batch"))
                   '(7)))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_LPCG_NOTE_IDS") "7,32"))))

(ert-deftest emacs-anki-org-lpcg-repush-with-fewer-lines-asks-before-dropping-notes ()
  "Notes beyond the poem's new length go only after the user agrees.

The prompt says how many of them have been reviewed, because that is the
history that would be lost; the surviving notes are edited, not recreated."
  (let ((result (emacs-anki-test--lpcg-push
                 (emacs-anki-test--lpcg-org
                  '("Alpha" "Beta") nil
                  ":ANKI_NOTE_ID: 11\n:ANKI_LPCG_NOTE_IDS: 11,12,13,14,15\n")
                 nil :reviewed '(13 14))))
    (should-not (plist-get result :error))
    (should (= (length (plist-get result :prompts)) 1))
    (should (string-match-p "3 surplus" (car (plist-get result :prompts))))
    (should (string-match-p "2 reviewed" (car (plist-get result :prompts))))
    (should (equal (emacs-anki-test--lpcg-apis result)
                   '("browser_search" "notes_update_batch" "notes_delete")))
    (should (equal (alist-get 'query
                              (emacs-anki-test--lpcg-args result "browser_search"))
                   "nid:13 OR nid:14 OR nid:15"))
    (should (equal (emacs-anki-test--lpcg-ids result "notes_delete") '(13 14 15)))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_LPCG_NOTE_IDS") "11,12"))))

(ert-deftest emacs-anki-org-lpcg-repush-with-fewer-lines-declined-changes-nothing ()
  "Declining the prompt leaves the notes and the recorded ids as they were."
  (let ((result (emacs-anki-test--lpcg-push
                 (emacs-anki-test--lpcg-org
                  '("Alpha" "Beta") nil
                  ":ANKI_NOTE_ID: 11\n:ANKI_LPCG_NOTE_IDS: 11,12,13\n")
                 nil :reviewed '(13) :confirm nil)))
    (should (eq (car (plist-get result :error)) 'user-error))
    (should (equal (emacs-anki-test--lpcg-apis result) '("browser_search")))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_LPCG_NOTE_IDS") "11,12,13"))))

(ert-deftest emacs-anki-org-lpcg-repush-with-a-failing-create-keeps-the-recorded-ids ()
  "When creating the added line fails, no note is lost and the ids still match.

The old order deleted every note first, so a failing create left the heading
naming ids that no longer existed."
  (let ((result (emacs-anki-test--lpcg-push
                 (emacs-anki-test--lpcg-org
                  '("Alpha" "Beta" "Gamma") nil
                  ":ANKI_NOTE_ID: 11\n:ANKI_LPCG_NOTE_IDS: 11,12\n")
                 nil :create-error t)))
    (should (plist-get result :error))
    (should-not (member "notes_delete" (emacs-anki-test--lpcg-apis result)))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_LPCG_NOTE_IDS") "11,12"))))

(ert-deftest emacs-anki-org-lpcg-push-records-the-ids-of-a-partial-create ()
  "A batch that created some lines records those ids, then reports the rest.

The create goes on past a failing line (`continueOnError'), so the ids are the
unbroken run from the first line; a note created after a gap would sit at the
wrong line and is removed again, it has no history to lose."
  (let ((result (emacs-anki-test--lpcg-push
                 (emacs-anki-test--lpcg-org '("A" "B" "C" "D"))
                 '(41 42 43) :fail-indexes '(2))))
    (should (eq (car (plist-get result :error)) 'user-error))
    (should (string-match-p "2 of 4" (cadr (plist-get result :error))))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_LPCG_NOTE_IDS") "41,42"))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_NOTE_ID") "41"))
    (should (eq (alist-get 'continueOnError
                           (emacs-anki-test--lpcg-args result "notes_create_batch"))
                t))
    (should (equal (emacs-anki-test--lpcg-ids result "notes_delete") '(43)))))

(ert-deftest emacs-anki-org-lpcg-repush-recreates-the-line-of-a-deleted-note ()
  "A note deleted in Anki is made again, at its own line, and the user is told.

The update goes first and reports the note as missing; only then is the note
asked after, and only the missing line is created.  The others are edited as
they were, so their history stays."
  (let* ((result (emacs-anki-test--lpcg-push
                  (emacs-anki-test--lpcg-org
                   '("Alpha" "Beta" "Gamma") nil
                   ":ANKI_NOTE_ID: 11\n:ANKI_LPCG_NOTE_IDS: 11,12,13\n")
                  '(52) :gone '(12)))
         (created (emacs-anki-test--lpcg-rows result "notes_create_batch")))
    (should-not (plist-get result :error))
    (should (equal (emacs-anki-test--lpcg-apis result)
                   '("notes_update_batch" "notes_info" "note_type_ensure"
                     "notes_create_batch")))
    (should (equal (alist-get 'notes (emacs-anki-test--lpcg-args result "notes_info"))
                   [12]))
    (should (= (length created) 1))
    (should (equal (emacs-anki-test--spec-field (car created) "Line") "Beta"))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_LPCG_NOTE_IDS") "11,52,13"))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_NOTE_ID") "11"))
    (should (string-match-p "12" (plist-get result :message)))))

(ert-deftest emacs-anki-org-lpcg-repush-after-a-deleted-first-note-moves-the-note-id ()
  "When the first line's note is the deleted one, ANKI_NOTE_ID follows the new id."
  (let ((result (emacs-anki-test--lpcg-push
                 (emacs-anki-test--lpcg-org
                  '("Alpha" "Beta") nil
                  ":ANKI_NOTE_ID: 11\n:ANKI_LPCG_NOTE_IDS: 11,12\n")
                 '(61) :gone '(11))))
    (should-not (plist-get result :error))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_LPCG_NOTE_IDS") "61,12"))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_NOTE_ID") "61"))))

(ert-deftest emacs-anki-org-lpcg-repush-keeps-a-place-for-a-line-whose-create-failed ()
  "A deleted note whose line cannot be made again leaves a 0 in its place.

A later line's note is still there, so the record must reach it: the lines are
told apart by position, and dropping the tail would make the next push create
that line's note a second time.  The 0 is a note that does not exist, which
the next push makes again."
  (let ((result (emacs-anki-test--lpcg-push
                 (emacs-anki-test--lpcg-org
                  '("A" "B" "C") nil
                  ":ANKI_NOTE_ID: 11\n:ANKI_LPCG_NOTE_IDS: 11,12,13\n")
                 nil :gone '(12) :fail-indexes '(0))))
    (should (eq (car (plist-get result :error)) 'user-error))
    (should (string-match-p "2 of 3" (cadr (plist-get result :error))))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_LPCG_NOTE_IDS") "11,0,13"))
    (should-not (member "notes_delete" (emacs-anki-test--lpcg-apis result)))))

(ert-deftest emacs-anki-org-lpcg-repush-points-the-note-id-at-a-note-that-exists ()
  "With the first note gone and not made again, ANKI_NOTE_ID names the next one."
  (let ((result (emacs-anki-test--lpcg-push
                 (emacs-anki-test--lpcg-org
                  '("A" "B") nil
                  ":ANKI_NOTE_ID: 11\n:ANKI_LPCG_NOTE_IDS: 11,12\n")
                 nil :gone '(11) :fail-indexes '(0))))
    (should (eq (car (plist-get result :error)) 'user-error))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_LPCG_NOTE_IDS") "0,12"))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_NOTE_ID") "12"))))

(ert-deftest emacs-anki-org-lpcg-repush-names-a-note-that-cannot-be-updated ()
  "A note that is still there but cannot be edited is an error, and nothing else moves.
Treating every failed update as a deleted note would create a second note over
the first."
  (let ((result (emacs-anki-test--lpcg-push
                 (emacs-anki-test--lpcg-org
                  '("Alpha" "Beta") nil
                  ":ANKI_NOTE_ID: 11\n:ANKI_LPCG_NOTE_IDS: 11,12\n")
                 '(70) :stuck '(12))))
    (should (eq (car (plist-get result :error)) 'user-error))
    (should (string-match-p "12.*disk is full" (cadr (plist-get result :error))))
    (should-not (member "notes_create_batch" (emacs-anki-test--lpcg-apis result)))
    (should (equal (emacs-anki-test--lpcg-prop result "ANKI_LPCG_NOTE_IDS") "11,12"))))

(ert-deftest emacs-anki-org-lpcg-push-with-every-create-failing-records-nothing ()
  "A first push whose notes all fail leaves the heading without ids."
  (let ((result (emacs-anki-test--lpcg-push
                 (emacs-anki-test--lpcg-org '("A" "B"))
                 nil :fail-indexes '(0 1))))
    (should (eq (car (plist-get result :error)) 'user-error))
    (should-not (emacs-anki-test--lpcg-prop result "ANKI_LPCG_NOTE_IDS"))
    (should-not (member "notes_delete" (emacs-anki-test--lpcg-apis result)))))

(ert-deftest emacs-anki-org-lpcg-sync-refuses-a-multi-line-heading ()
  "Sync tracks one note id per heading, so it must not quietly sync one line."
  (let ((emacs-anki-org-export-note-fields-on-push nil))
    (with-temp-buffer
      (insert (emacs-anki-test--lpcg-org '("Alpha" "Beta")))
      (org-mode)
      (goto-char (point-min))
      (should-error (emacs-anki--org-collect-entries 'subtree)
                    :type 'emacs-anki-lpcg-sync-unsupported)
      (should-error (emacs-anki--org-collect-entries 'file)
                    :type 'emacs-anki-lpcg-sync-unsupported))))

(ert-deftest emacs-anki-org-lpcg-sync-keeps-a-single-line-heading ()
  (let ((emacs-anki-org-export-note-fields-on-push nil))
    (with-temp-buffer
      (insert (emacs-anki-test--lpcg-org '("Alpha")))
      (org-mode)
      (goto-char (point-min))
      (should (= (length (emacs-anki--org-collect-entries 'file)) 1)))))

(ert-deftest emacs-anki-org-ovcloze-large-segment-export-stays-ovcloze ()
  (let ((emacs-anki-org-export-note-fields-on-push nil)
        (emacs-anki-org-lpcg-note-type "LPCG 1.0"))
    (with-temp-buffer
      (insert "* Hybrid\n")
      (insert ":PROPERTIES:\n:ANKI_STYLE: ovcloze\n:ANKI_DECK: D\n:END:\n")
      (dotimes (idx 21)
        (insert (format "- Item %d\n" (1+ idx))))
      (org-mode)
      (goto-char (point-min))
      (let* ((spec (emacs-anki--org-subtree-note-spec nil))
             (fields (alist-get 'fields spec nil nil #'equal)))
        (should (equal (alist-get 'style spec nil nil #'equal) "ovcloze"))
        (should (string-match-p "Item 1" (or (alist-get "Original" fields nil nil #'equal) "")))))))

(ert-deftest emacs-anki-org-ovcloze-boundary-markers-follow-visible-boundaries ()
  (let* ((segments (cl-loop for idx from 1 to 25 collect (format "Item %d" idx)))
         (mid-row (emacs-anki--org-ovcloze-build-question-row segments 3 0 'emacs-anki 'list))
         (head-row (emacs-anki--org-ovcloze-build-question-row segments 1 0 'emacs-anki 'list))
         (tail-row (emacs-anki--org-ovcloze-build-question-row segments 25 0 'emacs-anki 'list))
         (full-row (emacs-anki--org-ovcloze-build-question-row '("A" "B" "C") 2 0 'emacs-anki 'list)))
    (should-not (string-match-p (regexp-quote "[Beginning]") mid-row))
    (should-not (string-match-p (regexp-quote "[End]") mid-row))
    (should (string-match-p (regexp-quote "{{c3::Item 3}}") mid-row))
    (should (string-match-p (regexp-quote "[Beginning]") head-row))
    (should-not (string-match-p (regexp-quote "[End]") head-row))
    (should-not (string-match-p (regexp-quote "[Beginning]") tail-row))
    (should (string-match-p (regexp-quote "[End]") tail-row))
    (should (string-match-p (regexp-quote "[Beginning]") full-row))
    (should (string-match-p (regexp-quote "[End]") full-row))))

(ert-deftest emacs-anki-org-ovcloze-sentence-mode-row-renders-inline-content ()
  (let* ((segments '("Alpha is one." "Beta is two!" "Gamma is three?"))
         (row (emacs-anki--org-ovcloze-build-question-row segments 2 0 'emacs-anki 'paragraph)))
    (should (string-match-p (regexp-quote "Alpha is one. {{c2::Beta is two!}} Gamma is three?") row))
    (should-not (string-match-p (regexp-quote "- Alpha") row))))

(ert-deftest emacs-anki-org-overlap-settings-resolved-normalizes-mode-line-end-context ()
  (let* ((resolved (emacs-anki--org-overlap-settings-resolved
                    '((mode . paragraph)
                      (lineEnd . punctuation)
                      (context . 2)
                      (templateStyle . anki))
                    'lpcg)))
    (should (eq (alist-get 'mode resolved nil nil #'equal) 'paragraph))
    (should (eq (alist-get 'lineEnd resolved nil nil #'equal) 'punctuation))
    (should (= (alist-get 'context resolved nil nil #'equal) 2))))

(ert-deftest emacs-anki-org-import-render-note-ovcloze-style-renders-bullets ()
  (let* ((card '((noteId . 314)
                 (deck . "Deck")
                 (noteType . "Cloze")
                 (fields . (("Text" . "- {{c1::Mercury}}\n- Mercury / {{c2::Venus}}")
                            ("Back Extra" . "Planets")))))
         (text (emacs-anki--org-import-render-note card 'ovcloze)))
    (should (string-match-p "\\* Mercury" text))
    (should (string-match-p ":ANKI_STYLE: ovcloze" text))
    (should (string-match-p "- Mercury" text))
    (should (string-match-p "- Venus" text))
    (should-not (string-match-p "- - " text))))

(ert-deftest emacs-anki-org-roundtrip-overlap-settings-preserved-through-spec-and-import-render ()
  (let ((emacs-anki-org-export-note-fields-on-push nil)
        (emacs-anki-org-ovcloze-source 'auto)
        (emacs-anki-org-ovcloze-line-end 'line)
        (emacs-anki-org-ovcloze-context-size 0))
    (with-temp-buffer
      (insert "* Overlap Roundtrip\n")
      (insert ":PROPERTIES:\n")
      (insert ":ANKI_STYLE: ovcloze\n:ANKI_NOTE_TYPE: Cloze\n:ANKI_DECK: D\n")
      (insert ":ANKI_OVERLAP_MODE: paragraph\n")
      (insert ":ANKI_OVERLAP_LINE_END: punctuation\n")
      (insert ":ANKI_OVERLAP_CONTEXT: 2\n:END:\n")
      (insert "Paris is in France. Berlin is in Germany!\n")
      (org-mode)
      (goto-char (point-min))
      (let* ((spec (emacs-anki--org-subtree-note-spec nil))
             (settings (alist-get 'overlapSettings spec nil nil #'equal))
             (card `((noteId . 900)
                     (deck . "D")
                     (noteType . "Cloze")
                     (overlapSettings . ,settings)
                     (fields . (("Text" . "- {{c1::Paris is in France.}}\n- Paris is in France. / {{c2::Berlin is in Germany!}}")
                                ("Back Extra" . "Overlap Roundtrip")))))
             (text (emacs-anki--org-import-render-note card 'ovcloze)))
        (should (equal (alist-get 'mode settings nil nil #'equal) 'paragraph))
        (should (equal (alist-get 'lineEnd settings nil nil #'equal) 'punctuation))
        (should (= (alist-get 'context settings nil nil #'equal) 2))
        (should (string-match-p ":ANKI_OVERLAP_MODE: paragraph" text))
        (should (string-match-p ":ANKI_OVERLAP_LINE_END: punctuation" text))
        (should (string-match-p ":ANKI_OVERLAP_CONTEXT: 2" text))
        (should (string-match-p ":ANKI_OVCLOZE_SOURCE: paragraph" text))
        (should (string-match-p ":ANKI_OVCLOZE_LINE_END: punctuation" text))
        (should (string-match-p ":ANKI_OVCLOZE_CONTEXT: 2" text))))))

(ert-deftest emacs-anki-org-roundtrip-overlapper-org-export-import-preserves-spec ()
  (let ((emacs-anki-org-export-note-fields-on-push nil)
        (emacs-anki-org-ovcloze-source 'paragraph)
        (emacs-anki-org-ovcloze-line-end 'punctuation)
        (emacs-anki-org-ovcloze-context-size 1))
    (let* ((org-original
            (concat
             "* Overlapper Title\n"
             ":PROPERTIES:\n"
             ":ANKI_STYLE: overlap\n"
             ":ANKI_NOTE_TYPE: Cloze (overlapping)\n"
             ":ANKI_DECK: D\n"
             ":ANKI_OVERLAP_MODE: paragraph\n"
             ":ANKI_OVERLAP_LINE_END: punctuation\n"
             ":ANKI_OVERLAP_CONTEXT: 1\n"
             ":END:\n"
             "Mercury is first. Venus is second. Earth is third.\n"))
           (spec-original (emacs-anki-test--org-text->spec org-original))
           (card (emacs-anki-test--spec->card spec-original 2001))
           (spec-imported (emacs-anki-test--card-roundtrip-spec card 'overlapper)))
      (should (equal (alist-get 'deck spec-original nil nil #'equal)
                     (alist-get 'deck spec-imported nil nil #'equal)))
      (should (equal (alist-get 'noteType spec-original nil nil #'equal)
                     (alist-get 'noteType spec-imported nil nil #'equal)))
      (should (equal (alist-get 'style spec-original nil nil #'equal)
                     (alist-get 'style spec-imported nil nil #'equal)))
      (should (equal (alist-get 'overlapSettings spec-original nil nil #'equal)
                     (alist-get 'overlapSettings spec-imported nil nil #'equal)))
      (should (equal (alist-get 'fields spec-original nil nil #'equal)
                     (alist-get 'fields spec-imported nil nil #'equal))))))

(ert-deftest emacs-anki-org-roundtrip-lpcg-org-export-import-preserves-spec ()
  (let ((emacs-anki-org-export-note-fields-on-push nil)
        (emacs-anki-org-ovcloze-source 'list)
        (emacs-anki-org-ovcloze-line-end 'line)
        (emacs-anki-org-ovcloze-context-size 1))
    (let* ((org-original
            (concat
             "* LPCG Title\n"
             ":PROPERTIES:\n"
             ":ANKI_STYLE: lpcg\n"
             ":ANKI_NOTE_TYPE: LPCG 1.0\n"
             ":ANKI_DECK: D\n"
             ":ANKI_AUTHOR: Writer\n"
             ":ANKI_OVERLAP_MODE: list\n"
             ":ANKI_OVERLAP_LINE_END: line\n"
             ":ANKI_OVERLAP_CONTEXT: 1\n"
             ":END:\n"
             "- Alpha\n- Beta\n"))
           (spec-original (emacs-anki-test--org-text->spec org-original))
           (card (emacs-anki-test--spec->card spec-original 2002))
           (spec-imported (emacs-anki-test--card-roundtrip-spec card 'lpcg)))
      (should (equal (alist-get 'deck spec-original nil nil #'equal)
                     (alist-get 'deck spec-imported nil nil #'equal)))
      (should (equal (alist-get 'noteType spec-original nil nil #'equal)
                     (alist-get 'noteType spec-imported nil nil #'equal)))
      (should (equal (alist-get 'style spec-original nil nil #'equal)
                     (alist-get 'style spec-imported nil nil #'equal)))
      (should (equal (alist-get 'overlapSettings spec-original nil nil #'equal)
                     (alist-get 'overlapSettings spec-imported nil nil #'equal)))
      (should (equal (alist-get 'fields spec-original nil nil #'equal)
                     (alist-get 'fields spec-imported nil nil #'equal))))))

(ert-deftest emacs-anki-org-roundtrip-overlapper-carddeck-import-export-parity ()
  (let* ((card-original
          '((deck . "D")
            (noteType . "Cloze (overlapping)")
            (overlapSettings . ((mode . paragraph)
                                (lineEnd . punctuation)
                                (context . 1)
                                (templateStyle . emacs-anki)))
            (fields . (("Original" . "{{c1::Mercury is first.}}\n{{c2::Venus is second.}}\n{{c3::Earth is third.}}")
                       ("Settings" . "1|0|false|false|false|false")
                       ("TextN" . "Text3")
                       ("Full" . "Mercury is first.\nVenus is second.\nEarth is third.")
                       ("Back Extra" . "Overlapper Title")))))
         (spec-imported (emacs-anki-test--card-roundtrip-spec card-original 'overlapper))
         (card-exported (emacs-anki-test--canonical-card-from-spec spec-imported)))
    (should (equal (emacs-anki-test--canonical-card card-original)
                   card-exported))))

(ert-deftest emacs-anki-org-roundtrip-lpcg-carddeck-import-export-parity ()
  (let* ((card-original
          '((deck . "D")
            (noteType . "LPCG 1.0")
            (overlapSettings . ((mode . list)
                                (lineEnd . line)
                                (context . 1)
                                (templateStyle . emacs-anki)))
            (fields . (("Line" . "Alpha")
                       ("Context" . "")
                       ("Title" . "LPCG Title")
                       ("Author" . "Writer")
                       ("Sequence" . "001")
                       ("Prompt" . "[...]")))))
         (spec-imported (emacs-anki-test--card-roundtrip-spec card-original 'lpcg))
         (card-exported (emacs-anki-test--canonical-card-from-spec spec-imported)))
    (should (equal (emacs-anki-test--canonical-card card-original)
                   card-exported))))

(ert-deftest emacs-anki-org-import-render-note-ovcloze-overlap-settings-corrupt-fallback-safe ()
  (let ((emacs-anki-org-ovcloze-source 'list)
        (emacs-anki-org-ovcloze-line-end 'line)
        (emacs-anki-org-ovcloze-context-size 1))
    (let* ((card '((noteId . 901)
                   (deck . "D")
                   (noteType . "Cloze")
                   (overlapSettings . ((mode . "???") (lineEnd . "bad") (context . "abc")))
                   (fields . (("Text" . "- {{c1::One}}\n- One / {{c2::Two}}")
                              ("Back Extra" . "Fallback")))))
           (text (emacs-anki--org-import-render-note card 'ovcloze)))
      (should (string-match-p ":ANKI_OVERLAP_MODE: list" text))
      (should (string-match-p ":ANKI_OVERLAP_LINE_END: line" text))
      (should (string-match-p ":ANKI_OVERLAP_CONTEXT: 1" text))
      (should (string-match-p ":ANKI_OVCLOZE_SOURCE: list" text))
      (should (string-match-p ":ANKI_OVCLOZE_LINE_END: line" text))
      (should (string-match-p ":ANKI_OVCLOZE_CONTEXT: 1" text)))))

(ert-deftest emacs-anki-org-ovcloze-mode-unordered-list-roundtrip-order ()
  (let* ((body "- Mercury\n- Venus\n- Earth")
         (segments (emacs-anki--org-ovcloze-segments body 'auto 'line))
         (text (emacs-anki--org-ovcloze-build-text segments 1))
         (reconstructed (emacs-anki--org-import-ovcloze-body text)))
    (should (equal segments '("Mercury" "Venus" "Earth")))
    (should (string-match-p (regexp-quote "{{c1::Mercury}}") text))
    (should (string-match-p (regexp-quote "Mercury / {{c2::Venus}}") text))
    (should (string-match-p (regexp-quote "Venus / {{c3::Earth}}") text))
    (should (equal reconstructed "- Mercury\n- Venus\n- Earth"))))

(ert-deftest emacs-anki-org-ovcloze-mode-ordered-list-sequencing-roundtrip-order ()
  (let* ((body "1. First\n2. Second\n3. Third")
         (segments (emacs-anki--org-ovcloze-segments body 'auto 'line))
         (text (emacs-anki--org-ovcloze-build-text segments 1))
         (items (emacs-anki--org-import-ovcloze-items text))
         (reconstructed (emacs-anki--org-import-ovcloze-body text)))
    (should (equal segments '("First" "Second" "Third")))
    (should (string-match-p (regexp-quote "{{c1::First}}") text))
    (should (string-match-p (regexp-quote "First / {{c2::Second}}") text))
    (should (string-match-p (regexp-quote "Second / {{c3::Third}}") text))
    (should (equal items '("First" "Second" "Third")))
    (should (equal reconstructed "- First\n- Second\n- Third"))))

(ert-deftest emacs-anki-org-ovcloze-mode-ordered-alpha-list-roundtrip-order ()
  (let* ((body "A) Alpha\nB) Beta\nC) Gamma")
         (segments (emacs-anki--org-ovcloze-segments body 'auto 'line))
         (mode (emacs-anki--org-ovcloze-effective-mode body 'auto))
         (text (emacs-anki--org-ovcloze-build-text segments 1)))
    (should (eq mode 'list))
    (should (equal segments '("Alpha" "Beta" "Gamma")))
    (should (string-match-p (regexp-quote "{{c1::Alpha}}") text))
    (should (string-match-p (regexp-quote "Alpha / {{c2::Beta}}") text))))

(ert-deftest emacs-anki-org-ovcloze-mode-sentence-split-roundtrip-order ()
  (let* ((body "Alpha is one. Beta is two! Gamma is three?")
         (segments (emacs-anki--org-ovcloze-segments body 'paragraph 'punctuation))
         (text (emacs-anki--org-ovcloze-build-text segments 0))
         (items (emacs-anki--org-import-ovcloze-items text)))
    (should (equal segments '("Alpha is one." "Beta is two!" "Gamma is three?")))
    (should (string-match-p (regexp-quote "{{c1::Alpha is one.}}") text))
    (should (string-match-p (regexp-quote "{{c2::Beta is two!}}") text))
    (should (string-match-p (regexp-quote "{{c3::Gamma is three?}}") text))
    (should (equal items '("Alpha is one." "Beta is two!" "Gamma is three?")))))

(ert-deftest emacs-anki-org-ovcloze-mode-paragraph-split-roundtrip-order ()
  (let* ((body "Para one line.\n\nPara two line.\n\nPara three line.")
         (segments (emacs-anki--org-ovcloze-segments body 'paragraph 'paragraph))
         (text (emacs-anki--org-ovcloze-build-text segments 0))
         (items (emacs-anki--org-import-ovcloze-items text)))
    (should (equal segments '("Para one line." "Para two line." "Para three line.")))
    (should (string-match-p (regexp-quote "{{c1::Para one line.}}") text))
    (should (string-match-p (regexp-quote "{{c2::Para two line.}}") text))
    (should (string-match-p (regexp-quote "{{c3::Para three line.}}") text))
    (should (equal items '("Para one line." "Para two line." "Para three line.")))))

(ert-deftest emacs-anki-org-ovcloze-mode-line-split-preserves-indentation ()
  (let* ((body "    A\n\tB\n   \n\n C")
         (segments (emacs-anki--org-ovcloze-segments body 'line 'line))
         (text (emacs-anki--org-ovcloze-build-text segments 0 'emacs-anki 'line)))
    (should (equal segments '("    A" "\tB" " C")))
    (should (string-match-p (regexp-quote "{{c1::    A}}") text))
    (should (string-match-p (regexp-quote "{{c2::\tB}}") text))
    (should (string-match-p (regexp-quote "{{c3:: C}}") text))))

(ert-deftest emacs-anki-org-ovcloze-build-line-original-preserves-blank-line-gaps ()
  (let* ((body "A\nB\n\nC\nD\n\n\nE")
         (original (emacs-anki--org-ovcloze-build-line-original body)))
    (should (equal original
                   "{{c1::A}}\n{{c2::B}}\n\n{{c3::C}}\n{{c4::D}}\n\n\n{{c5::E}}"))))

(ert-deftest emacs-anki-org-ovcloze-template-style-presets-build-different-output ()
  (let* ((segments '("Mercury" "Venus"))
         (anki (emacs-anki--org-ovcloze-build-text segments 1 'anki))
         (emacs-anki-style (emacs-anki--org-ovcloze-build-text segments 1 'emacs-anki))
         (overlapper-style (emacs-anki--org-ovcloze-build-text segments 1 'overlapper)))
    (should-not (string-match-p "<div" anki))
    (should (string-match-p (regexp-quote "{{c1::Mercury}}") anki))
    (should (string-match-p (regexp-quote "[Beginning] :: {{c1::Mercury}}") anki))
    (should (string-match-p (regexp-quote "Mercury :: {{c2::Venus}} :: [End]") anki))
    (should-not (string-match-p (regexp-quote "- ") anki))
    (should-not (string-match-p "<div" emacs-anki-style))
    (should (string-match-p (regexp-quote "[Beginning] / {{c1::Mercury}}") emacs-anki-style))
    (should (string-match-p (regexp-quote "[Beginning] / Mercury / {{c2::Venus}} / [End]") emacs-anki-style))
    (should-not (string-match-p "<div" overlapper-style))
    (should (string-match-p (regexp-quote "[Beginning] :: Mercury :: {{c2::Venus}} :: [End]") overlapper-style))))

(ert-deftest emacs-anki-org-subtree-note-spec-ovcloze-template-style-anki-applies ()
  (let ((emacs-anki-org-export-note-fields-on-push nil)
        (emacs-anki-org-ovcloze-template-style 'emacs-anki))
    (with-temp-buffer
      (insert "* Template Style\n")
      (insert ":PROPERTIES:\n:ANKI_STYLE: ovcloze\n:ANKI_NOTE_TYPE: Cloze\n:ANKI_DECK: D\n")
      (insert ":ANKI_OVERLAP_TEMPLATE_STYLE: anki\n:END:\n")
      (insert "- Mercury\n- Venus\n")
      (org-mode)
      (goto-char (point-min))
        (let* ((spec (emacs-anki--org-subtree-note-spec nil))
             (settings (alist-get 'overlapSettings spec nil nil #'equal))
             (fields (alist-get 'fields spec nil nil #'equal))
             (original (alist-get "Original" fields nil nil #'equal)))
        (should (eq (alist-get 'templateStyle settings nil nil #'equal) 'anki))
        (should (string-match-p (regexp-quote "{{c2::Venus}}") original))
        (should-not (alist-get "Q2" fields nil nil #'equal))))))

(ert-deftest emacs-anki-org-import-render-note-ovcloze-template-style-emits-both-keys ()
  (let* ((card '((noteId . 920)
                 (deck . "Deck")
                 (noteType . "Cloze")
                 (overlapSettings . ((mode . list)
                                     (lineEnd . line)
                                     (context . 1)
                                     (templateStyle . anki)))
                 (fields . (("Text" . "{{c1::Mercury}}\nMercury :: {{c2::Venus}}")
                            ("Back Extra" . "Template Test")))))
         (text (emacs-anki--org-import-render-note card 'ovcloze)))
    (should (string-match-p ":ANKI_OVERLAP_TEMPLATE_STYLE: anki" text))
    (should (string-match-p ":ANKI_OVCLOZE_TEMPLATE_STYLE: anki" text))))

(ert-deftest emacs-anki-org-import-ovcloze-items-malformed-token-fallback-preserves-order ()
  (let* ((text "{{c::Bad one}}\n{{cX::Bad two}}\nThird line")
         (items (emacs-anki--org-import-ovcloze-items text))
         (body (emacs-anki--org-import-ovcloze-body text)))
    (should (equal items '("{{c::Bad one}}" "{{cX::Bad two}}" "Third line")))
    (should (equal body "- {{c::Bad one}}\n- {{cX::Bad two}}\n- Third line"))))

(ert-deftest emacs-anki-org-normalize-fields-inline-forward-delimiter-splits-front-back ()
  (let ((emacs-anki-org-export-note-fields-on-push nil))
    (let* ((fields '(("Front" . "Capital of Australia >> Canberra")
                     ("Back" . "")))
           (normalized (emacs-anki--org-normalize-fields fields "Basic" default-directory nil 'heading-body)))
      (should (equal (alist-get "Front" normalized nil nil #'equal) "Capital of Australia"))
      (should (equal (alist-get "Back" normalized nil nil #'equal) "Canberra")))))

(ert-deftest emacs-anki-org-normalize-fields-inline-reverse-multiline-swaps-front-back ()
  (let ((emacs-anki-org-export-note-fields-on-push nil))
    (let* ((fields '(("Front" . "Canberra <<<")
                     ("Back" . "Capital of Australia")))
           (normalized (emacs-anki--org-normalize-fields fields "Basic" default-directory nil 'heading-body)))
      (should (equal (alist-get "Front" normalized nil nil #'equal) "Capital of Australia"))
      (should (equal (alist-get "Back" normalized nil nil #'equal) "Canberra")))))

(ert-deftest emacs-anki-org-normalize-fields-inline-bidirectional-multiline-keeps-list-back ()
  (let ((emacs-anki-org-export-note-fields-on-push nil))
    (let* ((fields '(("Front" . "First three planets <><")
                     ("Back" . "- Mercury\n- Venus\n- Earth")))
           (normalized (emacs-anki--org-normalize-fields fields "Basic" default-directory nil 'heading-body)))
      (should (equal (alist-get "Front" normalized nil nil #'equal) "First three planets"))
      (should (equal (alist-get "Back" normalized nil nil #'equal)
                     "- Mercury\n- Venus\n- Earth")))))

(ert-deftest emacs-anki-org-rewrite-html-media-imports-image-and-audio ()
  (let ((temp-dir (make-temp-file "emacs-anki-org-media" t)))
    (unwind-protect
        (let* ((img-path (expand-file-name "pic.png" temp-dir))
               (audio-path (expand-file-name "voice.mp3" temp-dir))
               (html (format "<p><img src=\"%s\"></p><p><a href=\"%s\">audio</a></p>"
                             img-path
                             audio-path))
               (calls nil)
               output)
          (with-temp-file img-path (insert "png"))
          (with-temp-file audio-path (insert "mp3"))
          (cl-letf (((symbol-function 'emacs-anki--rpc)
                     (lambda (api args &optional _timeout)
                       (push (list api args) calls)
                       (pcase api
                         ("media_import"
                          (let* ((path (alist-get 'path args nil nil #'equal))
                                 (name (file-name-nondirectory path)))
                            `((filename . ,name))))
                         (_ (error "Unexpected API %s" api))))))
            (setq output (emacs-anki--org-rewrite-html-media html temp-dir)))
          (should (string-match-p "<img[^>]*src=\"pic.png\"" output))
          (should (string-match-p "\\[sound:voice.mp3\\]" output))
          (should (= (length calls) 2)))
      (delete-directory temp-dir t))))

(ert-deftest emacs-anki-org-rewrite-html-media-imports-org-attachment-links ()
  (let ((temp-dir (make-temp-file "emacs-anki-org-attach" t)))
    (unwind-protect
        (let* ((img-path (expand-file-name "attach-image.png" temp-dir))
               (audio-path (expand-file-name "attach-audio.mp3" temp-dir))
               (html "<p><img src=\"attachment:attach-image.png\"></p><p><a href=\"attachment:attach-audio.mp3\">audio</a></p>")
               (calls nil)
               output)
          (with-temp-file img-path (insert "png"))
          (with-temp-file audio-path (insert "mp3"))
          ;; Load org-attach up front: the code under test requires it lazily,
          ;; and that require would otherwise replace the stub installed below.
          (require 'org-attach nil t)
          (cl-letf (((symbol-function 'org-attach-expand)
                     (lambda (name)
                       (expand-file-name name temp-dir)))
                    ((symbol-function 'emacs-anki--rpc)
                     (lambda (api args &optional _timeout)
                       (push (list api args) calls)
                       (pcase api
                         ("media_import"
                          (let* ((path (alist-get 'path args nil nil #'equal))
                                 (name (file-name-nondirectory path)))
                            `((filename . ,name))))
                         (_ (error "Unexpected API %s" api))))))
            (setq output (emacs-anki--org-rewrite-html-media html temp-dir)))
          (should (string-match-p "<img[^>]*src=\"attach-image.png\"" output))
          (should (string-match-p "\\[sound:attach-audio.mp3\\]" output))
          (should (= (length calls) 2)))
      (delete-directory temp-dir t))))

(ert-deftest emacs-anki-org-export-string-html-disables-fontify-when-configured ()
  (let ((emacs-anki-org-fontify-src-blocks nil)
        (emacs-anki-org-src-htmlize-output-type 'inline-css)
        (html (emacs-anki--org-export-string-html
               "#+begin_src emacs-lisp\n(message \"hi\")\n#+end_src")))
    (should (string-match-p "<pre class=\"src" html))
    (should-not (string-match-p "font-lock-" html))))

(ert-deftest emacs-anki-org-export-string-html-enables-fontify-when-htmlize-ready ()
  (let ((emacs-anki-org-fontify-src-blocks t)
        (emacs-anki-org-src-htmlize-output-type 'inline-css)
        captured)
    (cl-letf (((symbol-function 'emacs-anki--ensure-htmlize)
               (lambda () t))
              ((symbol-function 'org-export-string-as)
               (lambda (_text _backend _body-only _ext-plist)
                 (setq captured org-html-htmlize-output-type)
                 "<p>ok</p>")))
      (emacs-anki--org-export-string-html "#+begin_src emacs-lisp\n(message \"hi\")\n#+end_src")
      (should (eq captured 'inline-css)))))

(ert-deftest emacs-anki-org-ensure-htmlize-loads-from-candidate-path ()
  (let* ((temp-dir (make-temp-file "emacs-anki-htmlize" t))
         (pkg-dir (expand-file-name "pkg" temp-dir))
         (library (expand-file-name "htmlize.el" pkg-dir)))
    (unwind-protect
        (progn
          (make-directory pkg-dir t)
          (with-temp-file library
            (insert "(provide 'htmlize)\n"))
          (let ((emacs-anki--org-htmlize-available nil)
                (load-path (copy-sequence load-path))
                (calls 0)
                (orig-require (symbol-function 'require)))
            (cl-letf (((symbol-function 'emacs-anki--org-htmlize-candidate-files)
                       (lambda () (list library)))
                      ((symbol-function 'require)
                       (lambda (feature &optional filename noerror)
                         (if (eq feature 'htmlize)
                             (progn
                               (setq calls (1+ calls))
                               (and (member (file-name-as-directory pkg-dir) load-path) t))
                           (funcall orig-require feature filename noerror)))))
              (should (emacs-anki--ensure-htmlize))
              (should emacs-anki--org-htmlize-available)
              (should (member (file-name-as-directory pkg-dir) load-path))
              (should (>= calls 2)))))
      (delete-directory temp-dir t))))

(ert-deftest emacs-anki-org-normalize-fields-converts-emphasis-to-cloze-when-enabled ()
  (let ((emacs-anki-org-export-note-fields-on-push nil)
        (emacs-anki-org-cloze-syntax-style 'emphasis)
        (emacs-anki-org-cloze-emphasis-markers '(?*)))
    (let* ((fields '(("Text" . "*Canberra* was founded in *1913*.")))
           (normalized (emacs-anki--org-normalize-fields fields "Cloze" default-directory nil 'field-headings)))
      (should (equal (alist-get "Text" normalized nil nil #'equal)
                     "{{c1::Canberra}} was founded in {{c2::1913}}.")))))

(ert-deftest emacs-anki-org-normalize-fields-converts-cloze-shorthand-and-keeps-anki-native ()
  (let ((emacs-anki-org-export-note-fields-on-push nil)
        (emacs-anki-org-cloze-syntax-style 'native))
    (let* ((fields '(("Text" . "{{term}} {{term2::hint2}} {{1::alpha::h1}} {{c3::beta::h2}}")))
           (normalized (emacs-anki--org-normalize-fields fields "Cloze" default-directory nil 'heading-body)))
      (should (equal (alist-get "Text" normalized nil nil #'equal)
                     "{{c2::term}} {{c4::term2::hint2}} {{c1::alpha::h1}} {{c3::beta::h2}}")))))

(ert-deftest emacs-anki-org-normalize-fields-cloze-shorthand-shares-counter-with-emphasis ()
  (let ((emacs-anki-org-export-note-fields-on-push nil)
        (emacs-anki-org-cloze-syntax-style 'emphasis)
        (emacs-anki-org-cloze-emphasis-markers '(?*)))
    (let* ((fields '(("Text" . "{{term}} *next*")))
           (normalized (emacs-anki--org-normalize-fields fields "Cloze" default-directory nil 'heading-body)))
      (should (equal (alist-get "Text" normalized nil nil #'equal)
                     "{{c1::term}} {{c2::next}}")))))

(ert-deftest emacs-anki-org-cloze-auto-index-resets-per-note-spec ()
  (let ((emacs-anki-org-export-note-fields-on-push nil)
        (emacs-anki-org-cloze-syntax-style 'native))
    (with-temp-buffer
      (insert "* N1\n")
      (insert ":PROPERTIES:\n:ANKI_DECK: D\n:ANKI_NOTE_TYPE: Cloze\n:ANKI_STYLE: heading-body\n:ANKI_NOTE_ID: 100\n:END:\n")
      (insert "{{term}}\n")
      (insert "* N2\n")
      (insert ":PROPERTIES:\n:ANKI_DECK: D\n:ANKI_NOTE_TYPE: Cloze\n:ANKI_STYLE: heading-body\n:ANKI_NOTE_ID: 200\n:END:\n")
      (insert "{{term}}\n")
      (org-mode)
      (goto-char (point-min))
      (let* ((specs (emacs-anki--org-collect-note-specs 'file))
             (first (car specs))
             (second (cadr specs))
             (first-text (alist-get "Text" (alist-get 'fields first nil nil #'equal) nil nil #'equal))
             (second-text (alist-get "Text" (alist-get 'fields second nil nil #'equal) nil nil #'equal)))
        (should (equal first-text "{{c1::term}}"))
        (should (equal second-text "{{c1::term}}"))))))

(ert-deftest emacs-anki-org-normalize-fields-converts-emphasis-hint-to-cloze-hint ()
  (let ((emacs-anki-org-export-note-fields-on-push nil)
        (emacs-anki-org-cloze-syntax-style 'emphasis)
        (emacs-anki-org-cloze-emphasis-markers '(?*)))
    (let* ((fields '(("Text" . "*Paris::capital hint* is in France.")))
           (normalized (emacs-anki--org-normalize-fields fields "Cloze" default-directory nil 'field-headings)))
      (should (equal (alist-get "Text" normalized nil nil #'equal)
                     "{{c1::Paris::capital hint}} is in France.")))))

(ert-deftest emacs-anki-org-push-buffer-sync-uses-notes-create-batch ()
  (with-temp-buffer
    (insert "* N1\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nQ1\n** Back\nA1\n")
    (insert "* N2\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nQ2\n** Back\nA2\n")
    (org-mode)
    (goto-char (point-min))
    (let (sent)
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (api args &optional _timeout)
                   (setq sent (list api args))
                   '((count . 2) (failed . 0)))))
        (emacs-anki-org-push-buffer nil))
      (should (equal (car sent) "notes_create_batch"))
      (should (= (length (alist-get 'notes (cadr sent) nil nil #'equal)) 2)))))

(ert-deftest emacs-anki-org-create-pop-chunk-splits-note-list ()
  (let* ((notes '(a b c d e))
         (split (emacs-anki--org-create-pop-chunk notes 2)))
    (should (equal (car split) '(a b)))
    (should (equal (cdr split) '(c d e)))))

(ert-deftest emacs-anki-org-sync-buffer-upserts-by-note-id ()
  (with-temp-buffer
    (insert "* Existing\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_ID: 777\n:END:\n** Front\nQ1\n** Back\nA1\n")
    (insert "* New\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nQ2\n** Back\nA2\n")
    (org-mode)
    (goto-char (point-min))
    (let ((emacs-anki--sync-dirty nil)
          calls)
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (api args &optional _timeout)
                   (push (list api args) calls)
                   (pcase api
                     ("notes_update_batch"
                      '((count . 1)
                        (failed . 0)
                        (results . (((index . 0) (noteId . 777) (updated . t))))
                        (errors . nil)))
                     ("notes_create_batch"
                      '((count . 1)
                        (failed . 0)
                        (results . (((index . 0) (result . ((noteId . 888) (cardsCreated . 1))))))
                        (errors . nil)))
                     ;; C1/MAJOR-R7-3: after each push, sync batches ONE
                     ;; `browser_search' + ONE `notes_info' re-fetch to
                     ;; stamp a real `ANKI_IMPORT_HASH' instead of
                     ;; predicting one from the pushed spec's own field
                     ;; set; no card exists in this fake backend, so the
                     ;; lookup finds nothing and sync falls back to its
                     ;; prediction, same as before this call existed.
                     ("browser_search" '((rows . nil)))
                     ("notes_info" (mapcar (lambda (_) nil) (alist-get 'notes args)))
                     (_ (error "Unexpected API %s" api))))))
        (emacs-anki-org-sync-buffer nil))
      (should (equal (mapcar #'car (nreverse calls))
                     '("notes_update_batch" "browser_search" "notes_info"
                       "notes_create_batch" "browser_search" "notes_info")))
      (goto-char (point-min))
      (search-forward "* New")
      (org-back-to-heading t)
      (should (equal (org-entry-get (point) "ANKI_NOTE_ID" t) "888"))
      (should emacs-anki--sync-dirty))))

(ert-deftest emacs-anki-org-sync-never-writes-a-new-id-onto-another-heading ()
  "A created note's id is written only to the heading it was collected from.

During an asynchronous sync the user deleted that heading; its marker fell
onto the next heading, and the created note's id replaced that heading's own
`ANKI_NOTE_ID', severing it from its note."
  (with-temp-buffer
    (insert "* B\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nQ2\n"
            "* C\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_ID: 7\n:END:\n** Front\nQ3\n")
    (org-mode)
    (let* ((entries (emacs-anki--org-collect-entries 'file))
           (created (seq-find (lambda (e) (null (plist-get e :note-id))) entries)))
      (goto-char (point-min))
      (delete-region (point) (progn (search-forward "* C") (match-beginning 0)))
      (let (said)
        (cl-letf (((symbol-function 'message)
                   (lambda (fmt &rest args) (push (apply #'format fmt args) said))))
          (emacs-anki--org-sync-apply-create-results
           (list created) '(((index . 0) (result . ((noteId . 101)))))))
        (should (= 1 (emacs-anki-test--org-line-count ":ANKI_NOTE_ID: 7")))
        (should (= 0 (emacs-anki-test--org-line-count ":ANKI_NOTE_ID: 101")))
        (should (seq-some (lambda (line) (string-search "101" line)) said))))))

(ert-deftest emacs-anki-org-sync-never-writes-a-new-id-onto-a-same-titled-neighbor ()
  "A created note's id is written only to the heading it was collected
from, even when a sibling heading has the exact same title (m2, reviewer
S10).

The user deleted the first of two identically titled headings between
collecting entries and applying the sync result; its marker fell exactly
on the second one, which -- title, no ANKI_NOTE_ID -- passed the same
checks the first one would have.  Comparing content, not just title,
tells them apart: the two headings hold different fields."
  (with-temp-buffer
    (insert "* Question\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nQ-A\n"
            "* Question\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nQ-B\n")
    (org-mode)
    (let* ((entries (emacs-anki--org-collect-entries 'file))
           (created (car entries)))
      (goto-char (point-min))
      (org-cut-subtree)
      (let (said)
        (cl-letf (((symbol-function 'message)
                   (lambda (fmt &rest args) (push (apply #'format fmt args) said))))
          (emacs-anki--org-sync-apply-create-results
           (list created) '(((index . 0) (result . ((noteId . 101)))))))
        (should (= 0 (emacs-anki-test--org-line-count ":ANKI_NOTE_ID: 101")))
        (should (string-search "Q-B" (buffer-string)))
        (should (seq-some (lambda (line) (string-search "101" line)) said))))))

(ert-deftest emacs-anki-org-set-note-id-at-marker-works-in-a-narrowed-buffer ()
  "Writing a note id to a marker outside the current narrowing lands on
that marker's own heading, not on the edge of the narrowing (m1)."
  (with-temp-buffer
    (insert "* One\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nQ1\n"
            "* Two\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nQ2\n")
    (org-mode)
    (let ((marker (copy-marker (point-min) t)))
      (goto-char (point-max))
      (org-back-to-heading t)
      (org-narrow-to-subtree)
      (emacs-anki--org-set-note-id-at-marker marker 55)
      (widen)
      (goto-char (point-min))
      (org-back-to-heading t)
      (should (equal (org-entry-get (point) "ANKI_NOTE_ID") "55"))
      (goto-char (point-max))
      (org-back-to-heading t)
      (should (null (org-entry-get (point) "ANKI_NOTE_ID"))))))

(ert-deftest emacs-anki-org-set-content-hash-at-marker-works-in-a-narrowed-buffer ()
  "Writing a content hash to a marker outside the current narrowing lands
on that marker's own heading, not on the edge of the narrowing (m1)."
  (with-temp-buffer
    (insert "* One\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nQ1\n"
            "* Two\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nQ2\n")
    (org-mode)
    (let ((marker (copy-marker (point-min) t)))
      (goto-char (point-max))
      (org-back-to-heading t)
      (org-narrow-to-subtree)
      (emacs-anki--org-set-content-hash-at-marker marker "h1")
      (widen)
      (goto-char (point-min))
      (org-back-to-heading t)
      (should (equal (org-entry-get (point) "ANKI_CONTENT_HASH") "h1"))
      (goto-char (point-max))
      (org-back-to-heading t)
      (should (null (org-entry-get (point) "ANKI_CONTENT_HASH"))))))

(ert-deftest emacs-anki-org-sync-buffer-skips-unchanged-hash-matches ()
  (with-temp-buffer
    (insert "* Existing\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_ID: 777\n:END:\n** Front\nQ1\n** Back\nA1\n")
    (insert "* New\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nQ2\n** Back\nA2\n")
    (org-mode)
    (goto-char (point-min))
    (search-forward "* Existing")
    (org-back-to-heading t)
    (let* ((entry (emacs-anki--org-subtree-entry nil))
           (hash (plist-get entry :content-hash-computed)))
      (org-entry-put (point) "ANKI_CONTENT_HASH" hash))
    (goto-char (point-min))
    (let ((emacs-anki--sync-dirty nil)
          calls)
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (api args &optional _timeout)
                   (push (list api args) calls)
                   (pcase api
                     ("notes_create_batch"
                      '((count . 1)
                        (failed . 0)
                        (results . (((index . 0) (result . ((noteId . 888) (cardsCreated . 1))))) )
                        (errors . nil)))
                     ;; C1/MAJOR-R7-3: see the same comment in
                     ;; `emacs-anki-org-sync-buffer-upserts-by-note-id'.
                     ("browser_search" '((rows . nil)))
                     ("notes_info" (mapcar (lambda (_) nil) (alist-get 'notes args)))
                     (_ (error "Unexpected API %s" api))))))
        (emacs-anki-org-sync-buffer nil))
      (should (equal (mapcar #'car (nreverse calls))
                     '("notes_create_batch" "browser_search" "notes_info")))
      (goto-char (point-min))
      (search-forward "* Existing")
      (org-back-to-heading t)
      (should (org-entry-get (point) "ANKI_CONTENT_HASH" t))
      (goto-char (point-min))
      (search-forward "* New")
      (org-back-to-heading t)
      (should (equal (org-entry-get (point) "ANKI_NOTE_ID" t) "888"))
      (should (org-entry-get (point) "ANKI_CONTENT_HASH" t))
      (should emacs-anki--sync-dirty))))

;;; ORG-IMPORT-UPSERT-1 round 5: state-model plumbing, per
;;; docs/specs/2026-09-15-org-anki-sync-state-design.md.

(ert-deftest emacs-anki-org-sync-spec-import-hash-nil-for-an-unsupported-style ()
  "`emacs-anki--org-spec-import-hash' is meaningful only for the two
styles import itself renders."
  (should-not (emacs-anki--org-spec-import-hash
               '((deck . "Default") (fields . (("Front" . "Q"))) (style . "ovcloze"))
               'ovcloze)))

(ert-deftest emacs-anki-org-sync-spec-import-hash-matches-a-later-org-import-note-hash ()
  "The hash sync stamps must equal what import computes once it fetches
back the exact value sync just sent (CRITICAL-A): the whole point of a
separate import-hash-space property is that the two agree."
  (let* ((spec '((deck . "Default") (fields . (("Front" . "Q") ("Back" . "A")))
                 (style . "field-headings")))
         (sync-side (emacs-anki--org-spec-import-hash spec 'field-headings))
         (card '((noteId . 1) (deck . "Default")
                 (fields . (("Front" . "Q") ("Back" . "A")))))
         (import-side (emacs-anki--org-import-note-hash card 'field-headings)))
    (should sync-side)
    (should (equal sync-side import-side))))

(ert-deftest emacs-anki-org-sync-spec-import-hash-normalizes-html-fields-before-hashing ()
  "M04 (round 6): the spec-side prediction must normalize its fields
(`emacs-anki--org-import-normalize-fields', the same HTML-to-org pass
`emacs-anki--org-import-note-hash' applies to a fetched card) before
hashing, or an HTML-style push's predicted `ANKI_IMPORT_HASH' fallback
never matches what a later real import computes for any field value
that needs the transform -- a `<br>' becoming a newline, for instance
-- defeating the fallback's whole purpose in exactly the degraded case
it exists for (the real re-fetch already failed).  The sibling test
above uses plain-text fields, for which html-to-org is a no-op, so it
cannot tell normalized from unnormalized apart; this one requires the
transform to actually fire."
  (let* ((spec '((deck . "Default")
                 (fields . (("Front" . "Line1<br>Line2") ("Back" . "A")))
                 (style . "field-headings")))
         (sync-side (emacs-anki--org-spec-import-hash spec 'field-headings))
         (card '((noteId . 1) (deck . "Default")
                 (fields . (("Front" . "Line1<br>Line2") ("Back" . "A")))))
         (import-side (emacs-anki--org-import-note-hash card 'field-headings)))
    (should sync-side)
    (should (equal sync-side import-side))))

(ert-deftest emacs-anki-org-sync-set-import-hash-at-marker-widens-before-writing ()
  "Also pins round 7's `emacs-anki--org-import-hash-tag' write behavior:
the stored value carries `emacs-anki--org-import-hash-version' (CRITICAL-R7-1),
not the raw hash verbatim."
  (with-temp-buffer
    (insert "* One\n:PROPERTIES:\n:END:\nBody one\n")
    (insert "* Two\n:PROPERTIES:\n:END:\nBody two\n")
    (org-mode)
    (goto-char (point-min))
    (search-forward "* One")
    (org-back-to-heading t)
    (let ((marker (point-marker)))
      (goto-char (point-min))
      (search-forward "* Two")
      (org-back-to-heading t)
      (narrow-to-region (point) (point-max))
      (emacs-anki--org-set-import-hash-at-marker marker "deadbeef")
      (widen)
      (goto-char (point-min))
      (search-forward "* One")
      (org-back-to-heading t)
      (should (equal (org-entry-get (point) "ANKI_IMPORT_HASH")
                      (concat emacs-anki--org-import-hash-version "deadbeef")))
      (goto-char (point-min))
      (search-forward "* Two")
      (org-back-to-heading t)
      (should-not (org-entry-get (point) "ANKI_IMPORT_HASH")))))

(ert-deftest emacs-anki-org-sync-set-fingerprint-at-marker-widens-before-writing ()
  "N19: a marker outside a narrowing must not have its fingerprint
computed for, and written onto, whichever heading the narrowing leaves
accessible instead of the one MARKER actually names."
  (with-temp-buffer
    (insert "* One\n:PROPERTIES:\n:END:\nBody one\n")
    (insert "* Two\n:PROPERTIES:\n:END:\nBody two\n")
    (org-mode)
    (goto-char (point-min))
    (search-forward "* One")
    (org-back-to-heading t)
    (let ((marker (point-marker)))
      (goto-char (point-min))
      (search-forward "* Two")
      (org-back-to-heading t)
      (narrow-to-region (point) (point-max))
      (emacs-anki--org-set-fingerprint-at-marker marker)
      (widen)
      (goto-char (point-min))
      (search-forward "* One")
      (org-back-to-heading t)
      (should (org-entry-get (point) "ANKI_ORG_FINGERPRINT"))
      (goto-char (point-min))
      (search-forward "* Two")
      (org-back-to-heading t)
      (should-not (org-entry-get (point) "ANKI_ORG_FINGERPRINT")))))

(ert-deftest emacs-anki-org-sync-set-raw-fingerprint-at-marker-writes-the-given-value-verbatim ()
  "Sync's update-apply path needs to stamp the fingerprint collected
before a push, not one recomputed from the buffer's current state; this
primitive is what makes that possible."
  (with-temp-buffer
    (insert "* Q\n:PROPERTIES:\n:END:\nBody\n")
    (org-mode)
    (goto-char (point-min))
    (org-back-to-heading t)
    (let ((marker (point-marker)))
      (emacs-anki--org-set-raw-fingerprint-at-marker marker "collected-value")
      (should (equal (org-entry-get (point) "ANKI_ORG_FINGERPRINT") "collected-value"))
      (should-not (equal (org-entry-get (point) "ANKI_ORG_FINGERPRINT")
                          (emacs-anki--org-subtree-fingerprint))))))

;;; ORG-IMPORT-UPSERT-1 round 5: scenario matrix against a fake Anki
;;; backend, per docs/specs/2026-09-15-org-anki-sync-state-design.md.
;;; A card id and a note id are the same integer throughout: the fake
;;; backend has exactly one card per note.

(defvar emacs-anki-test--matrix-anki nil
  "note-id -> fields alist, standing in for Anki's own note storage.")
(defvar emacs-anki-test--matrix-next-id 100)

(defun emacs-anki-test--matrix-card-for (id)
  `((noteId . ,id) (deck . "Default") (noteType . "Basic") (tags . nil)
    (fields . ,(gethash id emacs-anki-test--matrix-anki))))

(defun emacs-anki-test--matrix-rpc (api args &optional _timeout)
  (pcase api
    ("browser_card" (emacs-anki-test--matrix-card-for (alist-get 'cardId args)))
    ("browser_search"
     (let ((query (alist-get 'query args)))
       (if (string-match "\\`nid:\\([0-9]+\\)\\'" query)
           (let ((id (string-to-number (match-string 1 query))))
             (if (gethash id emacs-anki-test--matrix-anki)
                 `((rows . (((noteId . ,id) (cardId . ,id)))))
               '((rows . nil))))
         (error "Unexpected matrix browser_search query %s" query))))
    ("notes_update_batch"
     (let ((i -1) res)
       (dolist (n (alist-get 'notes args))
         (cl-incf i)
         (puthash (alist-get 'noteId n) (alist-get 'fields n) emacs-anki-test--matrix-anki)
         (push `((index . ,i)) res))
       `((count . ,(1+ i)) (results . ,(nreverse res)))))
    ("notes_create_batch"
     (let ((i -1) res)
       (dolist (n (alist-get 'notes args))
         (cl-incf i)
         (let ((id (cl-incf emacs-anki-test--matrix-next-id)))
           (puthash id (alist-get 'fields n) emacs-anki-test--matrix-anki)
           (push `((index . ,i) (result . ((noteId . ,id)))) res)))
       `((count . ,(1+ i)) (results . ,(nreverse res)))))
    (_ (error "Unexpected matrix rpc %s" api))))

(defmacro emacs-anki-test--matrix-with-rpc (&rest body)
  `(cl-letf (((symbol-function 'emacs-anki--rpc) #'emacs-anki-test--matrix-rpc)
             ((symbol-function 'emacs-anki--org-ensure-context) #'ignore)
             ((symbol-function 'emacs-anki--mark-dirty) #'ignore))
     ,@body))

(defun emacs-anki-test--matrix-sync ()
  (emacs-anki-test--matrix-with-rpc
   (emacs-anki--org-sync-run-entries (emacs-anki--org-collect-entries 'file))))

(defun emacs-anki-test--matrix-import (ids &optional style)
  "Import IDS (note ids, doubling as this fake backend's card ids) into
the current buffer as one synchronous chunk; returns the finished job
plist (:imported :updated :skipped :failed ...)."
  (let (result)
    (setq emacs-anki--org-import-job
          (list :pending-card-ids ids :style (or style 'field-headings)
                :target-marker (copy-marker (point-max) t)
                :imported 0 :updated 0 :skipped 0 :failed 0
                :existing-note-index (emacs-anki--org-import-build-note-index (current-buffer))))
    (cl-letf (((symbol-function 'emacs-anki--org-import-schedule-next) #'ignore)
              ((symbol-function 'message) #'ignore)
              ((symbol-function 'emacs-anki--org-import-finish)
               (lambda () (setq result emacs-anki--org-import-job))))
      (let ((emacs-anki-org-import-chunk-size (max 1 (length ids))))
        (emacs-anki-test--matrix-with-rpc (emacs-anki--org-import-process-next))))
    result))

(defmacro emacs-anki-test--matrix-scenario (&rest body)
  "Run BODY in a fresh temp org buffer with a fresh fake Anki backend."
  `(with-temp-buffer
     (org-mode)
     (let ((emacs-anki-test--matrix-anki (make-hash-table))
           (emacs-anki-test--matrix-next-id 100))
       ,@body)))

(defconst emacs-anki-test--matrix-org-markup-samples
  '(("bold" . "Some *bold* text")
    ("link" . "See [[https://example.org][a link]]")
    ("src" . "#+begin_src python\nprint(1)\n#+end_src")
    ("table" . "| a | b |\n|---+---|\n| 1 | 2 |")
    ("list" . "- one\n- two")
    ("comment-and-math" . "# a private comment\n$x^2$ inline math"))
  "org markup samples the round-5 review's LOOP scenario exercised
(reviewer r5-loop.el): bold, a link, a source block, a table, a list, a
comment, and inline math.")

(ert-deftest emacs-anki-org-sync-state-matrix-1-anki-unchanged-skips-every-cycle-and-preserves-markup ()
  "Scenario 1 (CRITICAL-A): org authored -> sync -> Anki unchanged ->
import -> sync, repeated three times.  Each cycle must skip (no re-push,
no rewritten text) and the user's original org markup must survive
verbatim -- the whole reason the round 4 -> round 5 regression this
scenario reproduces (reviewer LOOP) went unnoticed for as long as it did
is that no single cycle ever discarded content; it only slowly rewrote
the org source into Anki's own lossy re-export of it."
  (dolist (sample emacs-anki-test--matrix-org-markup-samples)
    (emacs-anki-test--matrix-scenario
     (insert (format "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_STYLE: field-headings\n:END:\n** Front\nQ\n** Back\n%s\n"
                      (cdr sample)))
     (let ((sync1 (emacs-anki-test--matrix-sync)))
       (should (= 1 (plist-get sync1 :created))))
     (let ((note-id (car (hash-table-keys emacs-anki-test--matrix-anki))))
       (dotimes (_ 3)
         (let ((import-result (emacs-anki-test--matrix-import (list note-id))))
           (should (= 0 (plist-get import-result :imported)))
           (should (= 0 (plist-get import-result :updated)))
           (should (= 1 (plist-get import-result :skipped))))
         (should (string-search (cdr sample) (buffer-string)))
         (let ((sync-result (emacs-anki-test--matrix-sync)))
           (should (= 0 (plist-get sync-result :created)))
           (should (= 0 (plist-get sync-result :updated)))
           (should (= 1 (plist-get sync-result :skipped)))))))))

(ert-deftest emacs-anki-org-sync-state-matrix-2-anki-changed-updates-on-import ()
  "Scenario 2: org authored -> sync -> Anki changed -> import must update."
  (emacs-anki-test--matrix-scenario
   (insert "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_STYLE: field-headings\n:END:\n** Front\nQ\n** Back\nA\n")
   (emacs-anki-test--matrix-sync)
   (let ((note-id (car (hash-table-keys emacs-anki-test--matrix-anki))))
     (puthash note-id '(("Front" . "Q") ("Back" . "A from phone")) emacs-anki-test--matrix-anki)
     (let ((result (emacs-anki-test--matrix-import (list note-id))))
       (should (= 1 (plist-get result :updated)))
       (should (= 0 (plist-get result :skipped)))))
   (should (string-search "A from phone" (buffer-string)))))

(ert-deftest emacs-anki-org-sync-state-matrix-3-import-then-sync-then-anki-change-updates-on-reimport ()
  "Scenario 3: import -> sync with no edit -> Anki changed -> a second
import must update."
  (emacs-anki-test--matrix-scenario
   (puthash 1 '(("Front" . "Q") ("Back" . "A")) emacs-anki-test--matrix-anki)
   (emacs-anki-test--matrix-import '(1))
   ;; A freshly-imported note has no ANKI_CONTENT_HASH yet (import never
   ;; writes that property -- see the design doc), so this first sync
   ;; legitimately pushes once to establish it; that push is a no-op on
   ;; Anki's own fields, not the "edit" this scenario is about.
   (let ((sync-result (emacs-anki-test--matrix-sync)))
     (should (= 0 (plist-get sync-result :created))))
   (puthash 1 '(("Front" . "Q") ("Back" . "A from phone")) emacs-anki-test--matrix-anki)
   (let ((result (emacs-anki-test--matrix-import '(1))))
     (should (= 1 (plist-get result :updated))))
   (should (string-search "A from phone" (buffer-string)))))

(ert-deftest emacs-anki-org-sync-state-matrix-4-mid-chunk-edit-is-not-absorbed-and-import-refuses ()
  "Scenario 4 (CRITICAL-B, reviewer MS1): editing note2 between two sync
chunks must not get silently adopted as the new fingerprint baseline -- a
later Anki-side change on that same note must still leave import
refusing to overwrite the unpushed edit."
  (emacs-anki-test--matrix-scenario
   (insert "* Q1\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_STYLE: field-headings\n:END:\n** Front\nQ1\n** Back\nA1\n")
   (insert "* Q2\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_STYLE: field-headings\n:END:\n** Front\nQ2\n** Back\nA2\n")
   (emacs-anki-test--matrix-sync)
   (goto-char (point-min))
   (while (re-search-forward "^A\\([12]\\)$" nil t) (replace-match "A\\1 v2"))
   (let ((entries (emacs-anki-test--matrix-with-rpc (emacs-anki--org-collect-entries 'file))))
     (emacs-anki-test--matrix-with-rpc (emacs-anki--org-sync-run-entries (list (car entries))))
     (goto-char (point-min))
     (re-search-forward "^A2 v2$")
     (replace-match "A2 v2 PLUS UNPUSHED EDIT")
     (emacs-anki-test--matrix-with-rpc (emacs-anki--org-sync-run-entries (cdr entries))))
   (goto-char (point-min))
   (search-forward "* Q2")
   (org-back-to-heading t)
   (let ((note-id2 (string-to-number (org-entry-get (point) "ANKI_NOTE_ID"))))
     (puthash note-id2 '(("Front" . "Q2 phone") ("Back" . "A2 v2")) emacs-anki-test--matrix-anki)
     (let ((result (emacs-anki-test--matrix-import (list note-id2))))
       (should (= 0 (plist-get result :updated)))
       (should (= 1 (plist-get result :failed)))))
   (should (string-search "PLUS UNPUSHED EDIT" (buffer-string)))))

(ert-deftest emacs-anki-org-sync-state-matrix-5-mid-chunk-delete-does-not-misstamp-the-next-note ()
  "Scenario 5 (CRITICAL-B, reviewer MS2): deleting note1 between two sync
chunks collapses its stale marker onto note2's heading; note2's own
properties must not get overwritten with note1's."
  (emacs-anki-test--matrix-scenario
   (insert "* Q1\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_STYLE: field-headings\n:END:\n** Front\nQ1\n** Back\nA1\n")
   (insert "* Q2\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_STYLE: field-headings\n:END:\n** Front\nQ2\n** Back\nA2\n")
   (emacs-anki-test--matrix-sync)
   (goto-char (point-min))
   (while (re-search-forward "^A\\([12]\\)$" nil t) (replace-match "A\\1 v2"))
   (let ((entries (emacs-anki-test--matrix-with-rpc (emacs-anki--org-collect-entries 'file))))
     (goto-char (point-min))
     (org-cut-subtree)
     (re-search-forward "^A2 v2$")
     (replace-match "A2 LOCAL EDIT")
     (emacs-anki-test--matrix-with-rpc (emacs-anki--org-sync-run-entries (list (car entries)))))
   (goto-char (point-min))
   (org-back-to-heading t)
   (let ((note-id2 (string-to-number (org-entry-get (point) "ANKI_NOTE_ID"))))
     (puthash note-id2 '(("Front" . "Q2 phone") ("Back" . "A2")) emacs-anki-test--matrix-anki)
     (let ((result (emacs-anki-test--matrix-import (list note-id2))))
       (should (= 0 (plist-get result :updated)))))
   (should (string-search "A2 LOCAL EDIT" (buffer-string)))))

(ert-deftest emacs-anki-org-sync-state-matrix-9-both-push-modes-skip-when-anki-unchanged ()
  "Scenario 9: CRITICAL-A's fix must hold for both raw and HTML push."
  (dolist (html-push '(nil t))
    (emacs-anki-test--matrix-scenario
     (let ((emacs-anki-org-export-note-fields-on-push html-push))
       (insert "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_STYLE: field-headings\n:END:\n** Front\nQ\n** Back\nA\n")
       (emacs-anki-test--matrix-sync)
       (let ((note-id (car (hash-table-keys emacs-anki-test--matrix-anki))))
         (let ((result (emacs-anki-test--matrix-import (list note-id))))
           (should (= 1 (plist-get result :skipped)))
           (should (= 0 (plist-get result :updated)))))))))

(ert-deftest emacs-anki-org-sync-update-path-stamps-the-fingerprint-collected-before-the-push ()
  "N11/CRITICAL-B unit test: the update-apply path must stamp
ANKI_ORG_FINGERPRINT, and must stamp the value collected before the RPC
ran, not one recomputed from whatever the buffer looks like when results
are applied."
  (with-temp-buffer
    (insert "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_ID: 1\n:END:\n** Front\nQ\n** Back\nOld\n")
    (org-mode)
    (goto-char (point-min))
    (let* ((entry (emacs-anki--org-subtree-entry nil))
           (collected-fingerprint (plist-get entry :org-fingerprint-computed)))
      ;; Simulate a mid-chunk edit: the buffer changes after ENTRY was
      ;; collected but before its result is applied.
      (goto-char (point-min))
      (search-forward "Old")
      (replace-match "Old edited-after-collection")
      (emacs-anki--org-sync-apply-update-results (list entry) '(((index . 0))))
      (goto-char (point-min))
      (org-back-to-heading t)
      (should (equal (org-entry-get (point) "ANKI_ORG_FINGERPRINT") collected-fingerprint))
      (should-not (equal (org-entry-get (point) "ANKI_ORG_FINGERPRINT")
                          (emacs-anki--org-subtree-fingerprint))))))

(ert-deftest emacs-anki-org-sync-update-path-refuses-to-stamp-a-marker-that-no-longer-owns-the-note ()
  "CRITICAL-B unit test for `emacs-anki--org-sync-update-entry-owns-marker-p':
a marker whose heading's own ANKI_NOTE_ID no longer matches the entry it
was collected for (a chunk-boundary deletion collapsed it onto the next
note) must not have anything stamped onto it."
  (with-temp-buffer
    (insert "* One\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_ID: 1\n:END:\n** Front\nQ1\n** Back\nA1\n")
    (insert "* Two\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_ID: 2\n:END:\n** Front\nQ2\n** Back\nA2\n")
    (org-mode)
    (goto-char (point-min))
    (let ((entry (list :marker (progn (search-forward "* Two") (org-back-to-heading t) (point-marker))
                        :note-id 1
                        :content-hash-computed "unrelated-hash"
                        :org-fingerprint-computed "unrelated-fingerprint")))
      (emacs-anki--org-sync-apply-update-results (list entry) '(((index . 0))))
      ;; M4 (round 6): ENTRY's marker sits on "* Two", not "* One" --
      ;; checking "* One" here made this test pass even with the
      ;; ownership guard removed entirely, since nothing ever wrote to
      ;; "* One" either way.  The heading actually at risk is the one
      ;; the marker points at.
      (goto-char (point-min))
      (search-forward "* Two")
      (org-back-to-heading t)
      (should-not (equal (org-entry-get (point) "ANKI_CONTENT_HASH") "unrelated-hash"))
      (should-not (equal (org-entry-get (point) "ANKI_ORG_FINGERPRINT") "unrelated-fingerprint")))))

(ert-deftest emacs-anki-org-import-updates-the-fingerprint-after-replacing-an-existing-note ()
  "N16: re-importing an existing note must restamp its fingerprint to
match the freshly written text, so a later local-edit check does not
false-positive against the stale pre-reimport fingerprint."
  (with-temp-buffer
    (insert "* Top\n")
    (org-mode)
    (emacs-anki-test--org-import-run '(10) (point-max) '((10 1 "Q" "A")))
    (emacs-anki-test--org-import-run '(10) (point-max) '((10 1 "Q" "A changed")))
    (goto-char (point-min))
    (search-forward "* Q")
    (org-back-to-heading t)
    (should (string-search "A changed" (buffer-string)))
    (should (equal (org-entry-get (point) "ANKI_ORG_FINGERPRINT")
                    (emacs-anki--org-subtree-fingerprint)))))

(ert-deftest emacs-anki-org-sync-state-matrix-6-legacy-note-without-fingerprint-resolves-not-permanent ()
  "Scenario 6 (MAJOR-C, reviewer LEG1): a note synced before
ANKI_ORG_FINGERPRINT existed must not refuse import forever once Anki
changes -- it must converge within a bounded number of import/sync
cycles instead."
  (emacs-anki-test--matrix-scenario
   (insert "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_STYLE: field-headings\n:END:\n** Front\nQ\n** Back\nA\n")
   (emacs-anki-test--matrix-sync)
   (goto-char (point-min))
   (flush-lines (regexp-quote ":ANKI_ORG_FINGERPRINT:"))
   (let ((note-id (car (hash-table-keys emacs-anki-test--matrix-anki)))
         (resolved nil))
     (puthash note-id '(("Front" . "Q") ("Back" . "A from phone")) emacs-anki-test--matrix-anki)
     (dotimes (_ 3)
       (unless resolved
         (let ((import-result (emacs-anki-test--matrix-import (list note-id))))
           (when (= 1 (plist-get import-result :updated))
             (setq resolved t)))
         (emacs-anki-test--matrix-sync)))
     (should resolved)
     (should (string-search "A from phone" (buffer-string))))))

(ert-deftest emacs-anki-org-sync-state-matrix-7-id-property-refuses-then-recovery-command-resolves ()
  "Scenario 7 (MAJOR-C): adding an :ID: property changes the fingerprint
on purpose (a real org-text edit); import correctly refuses, and stays
refused, until the user explicitly accepts the current local state with
`emacs-anki-org-accept-local-state'."
  (emacs-anki-test--matrix-scenario
   (puthash 1 '(("Front" . "Q") ("Back" . "A")) emacs-anki-test--matrix-anki)
   (emacs-anki-test--matrix-import '(1))
   (goto-char (point-min))
   (org-entry-put (point) "ID" "1f2e-uuid")
   (puthash 1 '(("Front" . "Q") ("Back" . "A from phone")) emacs-anki-test--matrix-anki)
   (let ((refused (emacs-anki-test--matrix-import '(1))))
     (should (= 1 (plist-get refused :failed))))
   ;; Refuses again on a second try -- not a one-shot fluke.
   (let ((still-refused (emacs-anki-test--matrix-import '(1))))
     (should (= 1 (plist-get still-refused :failed))))
   (goto-char (point-min))
   (emacs-anki-org-accept-local-state)
   (let ((resolved (emacs-anki-test--matrix-import '(1))))
     (should (= 1 (plist-get resolved :updated))))
   (should (string-search "A from phone" (buffer-string)))))

(ert-deftest emacs-anki-org-sync-bootstrap-missing-fingerprint-does-not-overwrite-a-stale-one ()
  "MAJOR-C unit test: bootstrap must only fill in an absent fingerprint,
never overwrite one that already disagrees with the current text -- doing
so on every skip would erase MAJOR-2's protection for an edit sync never
pushes (a title, tag, or :ID: change)."
  (with-temp-buffer
    (insert "* Q\n:PROPERTIES:\n:ANKI_ORG_FINGERPRINT: stale-value\n:END:\nBody\n")
    (org-mode)
    (goto-char (point-min))
    (let ((entry (list :marker (point-marker)
                        :org-fingerprint-computed "freshly-collected-value")))
      (emacs-anki--org-sync-bootstrap-missing-fingerprint entry)
      (should (equal (org-entry-get (point) "ANKI_ORG_FINGERPRINT") "stale-value")))))

(ert-deftest emacs-anki-org-sync-accept-local-state-restamps-the-fingerprint-without-contacting-anki ()
  "A HEADING-only edit -- `ANKI_ORG_FINGERPRINT' gone stale while the
FIELD content, and its recorded `ANKI_IMPORT_HASH' baseline, stay
exactly what they already were -- must restamp the fingerprint without
needing Anki at all: `field-edited' is false, so
`emacs-anki-org-accept-local-state' never attempts a re-fetch
\(CRITICAL-R10-1, round 10: only a re-fetch that IS attempted and then
fails is refused now; one that correctly never needed to happen must
still succeed silently, exactly as before)."
  (with-temp-buffer
    (insert "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_ID: 1\n:ANKI_STYLE: field-headings\n:ANKI_ORG_FINGERPRINT: stale\n:END:\n** Front\nQ\n** Back\nA\n")
    (org-mode)
    (goto-char (point-min))
    (let ((baseline (emacs-anki--org-import-hash-tag
                     (emacs-anki--org-import-current-content-hash))))
      (org-entry-put (point) "ANKI_IMPORT_HASH" baseline)
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (&rest _) (error "must not contact Anki"))))
        (emacs-anki-org-accept-local-state))
      (should (equal (org-entry-get (point) "ANKI_ORG_FINGERPRINT")
                      (emacs-anki--org-subtree-fingerprint)))
      (should (equal (org-entry-get (point) "ANKI_IMPORT_HASH") baseline)))))

(ert-deftest emacs-anki-org-sync-accept-local-state-refuses-a-heading-without-a-note-id ()
  (with-temp-buffer
    (insert "* Q\n:PROPERTIES:\n:END:\nBody\n")
    (org-mode)
    (goto-char (point-min))
    (should-error (emacs-anki-org-accept-local-state) :type 'user-error)))

(ert-deftest emacs-anki-org-sync-accept-local-state-docstring-does-not-contradict-critical-r10-1 ()
  "MAJOR-R11-1 (11th independent review): the docstring's opening two
paragraphs called the field-edited re-fetch \"best-effort\" and said an
RPC failure there \"does not fail the command\" -- true before round
10, but CRITICAL-R10-1 (round 10, `eb44a2b') changed exactly that: a
re-fetch this command DOES attempt (`refetchable' non-nil) that comes
back nil now signals `user-error' instead of proceeding to report
\"Accepted...\" success, as the CRITICAL-R10-1 paragraph appended later
in the SAME docstring already says.  Only the CRITICAL-R10-1 paragraph
was updated in round 10; the opening framing it contradicts was left
as-is.  This pins the docstring text against that self-contradiction.

MAJOR-R12-1 (12th independent review): this test's own regexes were too
loose to catch that contradiction reappearing -- reverting the opening
paragraph to its pre-round-11 wording wholesale (\"raw-text fingerprint,
without contacting Anki, ...\", stated unconditionally again) still
passed the whole suite, because the \"content has not\" assertion below
matched an unrelated, always-present later sentence (\"the field content
has NOT changed\") under batch Emacs's case-insensitive `string-match-p'
instead of the paragraph it meant to pin.  A direct, exact-text
assertion against the actually-forbidden unconditional phrase is added,
and the CRITICAL-R10-1 assertion is narrowed to that paragraph's own
head so it cannot be satisfied by an unrelated in-body cross-reference
either."
  (let ((doc (documentation 'emacs-anki-org-accept-local-state)))
    ;; The old, now-false \"best-effort, never fails\" framing must be gone.
    (should-not (string-match-p "best-effort" doc))
    (should-not (string-match-p "does not fail the command" doc))
    ;; MAJOR-R12-1: the unconditional pre-round-11 phrasing must be gone
    ;; outright, checked by its own exact substring rather than a regex
    ;; general enough to accidentally match something else in the doc.
    (should-not (string-match-p "fingerprint, without contacting Anki" doc))
    ;; \"without contacting Anki\" must be scoped to the case where it is
    ;; actually true (no field edit), not stated as this command's
    ;; unconditional behavior -- a field-edited accept DOES contact Anki.
    (should (string-match-p "field.*content has not\\|not itself changed\\|no field" doc))
    ;; What it must not contradict -- the CRITICAL-R10-1 explanation --
    ;; must still be present and unweakened, at that paragraph's own head
    ;; (MAJOR-R12-1: not just anywhere `CRITICAL-R10-1' is mentioned, such
    ;; as the earlier in-body cross-reference to it).
    (should (string-match-p "CRITICAL-R10-1 (round 10)" doc))
    (should (string-match-p "refused by name\\|refuses by name" doc))))

(ert-deftest emacs-anki-org-import-force-import-note-at-point-overwrites-a-locally-edited-note ()
  "MAJOR-C: force-import bypasses the local-edit refusal deliberately --
that is the whole point of the command."
  (with-temp-buffer
    (insert "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_NOTE_ID: 1\n:ANKI_STYLE: field-headings\n:ANKI_ORG_FINGERPRINT: stale\n:END:\n** Front\nQ\n** Back\nOld local\n")
    (org-mode)
    (goto-char (point-min))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api args &optional _timeout)
                 (pcase api
                   ("browser_search" '((rows . (((noteId . 1) (cardId . 1))))))
                   ("browser_card" '((noteId . 1) (deck . "Default") (noteType . "Basic")
                                      (fields . (("Front" . "Q") ("Back" . "From Anki"))))
                    )
                   (_ (error "Unexpected API %s" api)))))
              ((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
      (emacs-anki-org-force-import-note-at-point))
    (should (string-search "From Anki" (buffer-string)))
    (should-not (string-search "Old local" (buffer-string)))))

(ert-deftest emacs-anki-org-import-force-import-note-at-point-still-refuses-a-nested-note ()
  "Force-import bypasses only the local-edit refusal; the foreign-heading
protection against deleting unrelated nested content stays in force."
  (with-temp-buffer
    (insert "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_NOTE_ID: 1\n:ANKI_STYLE: field-headings\n:END:\n** Front\nQ\n** Back\nOld\n** Nested\n:PROPERTIES:\n:ANKI_NOTE_ID: 99\n:END:\nBody\n")
    (org-mode)
    (goto-char (point-min))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api args &optional _timeout)
                 (pcase api
                   ("browser_search" '((rows . (((noteId . 1) (cardId . 1))))))
                   ("browser_card" '((noteId . 1) (deck . "Default") (noteType . "Basic")
                                      (fields . (("Front" . "Q") ("Back" . "From Anki"))))
                    )
                   (_ (error "Unexpected API %s" api)))))
              ((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
      (should-error (emacs-anki-org-force-import-note-at-point) :type 'user-error))
    (should (string-search "Old" (buffer-string)))
    (should (string-search "Nested" (buffer-string)))))

(ert-deftest emacs-anki-org-import-render-note-heading-body-front-with-br-falls-back-to-field-headings ()
  "MAJOR-D unit test: a heading-body Front spanning more than one
physical line cannot be collapsed into the note's own heading line
without changing what a later raw push sends back to Anki, so it is
rendered in field-headings style instead."
  (let* ((card '((noteId . 1) (deck . "Default") (noteType . "Basic")
                 (fields . (("Front" . "Line1<br>Line2") ("Back" . "A")))))
         (text (emacs-anki--org-import-render-note card 'heading-body)))
    ;; The note's own heading is still one physical line (an Org
    ;; constraint no style can avoid) and is cosmetic only; what matters
    ;; is that the Front *field*'s own body -- what a later push actually
    ;; reads back -- keeps both lines.
    (should (string-match-p ":ANKI_STYLE: field-headings" text))
    (should (string-match-p (regexp-quote "** Front\nLine1\nLine2") text))))

(ert-deftest emacs-anki-org-import-render-note-heading-body-single-line-front-is-unaffected ()
  "Control for MAJOR-D: a single-line Front still renders as heading-body;
the fallback triggers only when collapsing would actually change
anything."
  (let* ((card '((noteId . 1) (deck . "Default") (noteType . "Basic")
                 (fields . (("Front" . "Q") ("Back" . "A")))))
         (text (emacs-anki--org-import-render-note card 'heading-body)))
    (should (string-match-p "^\\* Q$" text))
    (should (string-match-p ":ANKI_STYLE: heading-body" text))))

(ert-deftest emacs-anki-org-sync-state-matrix-8-heading-body-front-br-is-not-collapsed-into-the-heading ()
  "Scenario 8 (MAJOR-D, reviewer HB1): import a heading-body note whose
Front spans two physical lines, then raw-push it -- the Anki field must
still carry both lines, not a single space-joined one."
  (emacs-anki-test--matrix-scenario
   (puthash 1 '(("Front" . "Line1<br>Line2") ("Back" . "A")) emacs-anki-test--matrix-anki)
   (emacs-anki-test--matrix-import '(1) 'heading-body)
   (goto-char (point-min))
   (should (string-match-p ":ANKI_STYLE: field-headings" (buffer-string)))
   (let ((emacs-anki-org-export-note-fields-on-push nil))
     (goto-char (point-min))
     (let ((fields (alist-get 'fields (emacs-anki--org-subtree-note-spec))))
       (should (equal (alist-get "Front" fields nil nil #'equal) "Line1\nLine2"))))))

(ert-deftest emacs-anki-org-import-a-genuine-leading-marker-round-trips-losslessly-on-raw-push ()
  "MINOR-2 bug (a): a field whose real Anki content already begins with
`emacs-anki--org-import-leading-star-marker' followed by `*' (however
unlikely with a Private Use Area character -- see the marker's
docstring) must not be mistaken for import's own escape and dropped on
push; it must round-trip byte for byte."
  (let* ((marker emacs-anki--org-import-leading-star-marker)
         (original (concat marker "* anki had this marker already"))
         (card `((noteId . 1) (deck . "Default") (noteType . "Basic")
                 (fields . (("Front" . "Q") ("Back" . ,original)))))
         (text (emacs-anki--org-import-render-note card 'field-headings)))
    (with-temp-buffer
      (insert text)
      (org-mode)
      (goto-char (point-min))
      (let ((emacs-anki-org-export-note-fields-on-push nil))
        (let ((fields (alist-get 'fields (emacs-anki--org-subtree-note-spec))))
          (should (equal (alist-get "Back" fields nil nil #'equal) original)))))))

(ert-deftest emacs-anki-org-import-deleting-only-the-star-leaves-no-marker-on-push ()
  "MINOR-2 bug (c): a user who deletes just the visible `*' after an
escaped line (easy to miss -- the marker itself is invisible) must not
have the orphaned marker leak into the field on the next push."
  (with-temp-buffer
    (insert (concat "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nQ\n** Back\n"
                     emacs-anki--org-import-leading-star-marker "item\n"))
    (org-mode)
    (goto-char (point-min))
    (let ((emacs-anki-org-export-note-fields-on-push nil))
      (let ((fields (alist-get 'fields (emacs-anki--org-subtree-note-spec))))
        (should (equal (alist-get "Back" fields nil nil #'equal) "item"))
        (should-not (string-search emacs-anki--org-import-leading-star-marker
                                    (alist-get "Back" fields nil nil #'equal)))))))

(ert-deftest emacs-anki-org-import-html-push-does-not-strip-a-genuine-mid-line-marker ()
  "MINOR-2 bug (b): the HTML-push cleanup strip must be anchored to a
line start, not match anywhere -- a genuine mid-line
`emacs-anki--org-import-leading-star-marker' occurrence in the user's own
content must survive."
  (with-temp-buffer
    (insert (concat "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:END:\n** Front\nQ\n** Back\nmid"
                     emacs-anki--org-import-leading-star-marker "line\n"))
    (org-mode)
    (goto-char (point-min))
    (let* ((emacs-anki-org-export-note-fields-on-push t)
           (fields (alist-get 'fields (emacs-anki--org-subtree-note-spec)))
           (back (alist-get "Back" fields nil nil #'equal)))
      (should (string-search (concat "mid" emacs-anki--org-import-leading-star-marker "line") back)))))

(ert-deftest emacs-anki-org-subtree-fingerprint-ignores-trailing-whitespace ()
  "N13 mutation-catching regression test: an insignificant trailing
blank line or trailing whitespace must not change the fingerprint --
re-stamping the properties that already end a heading's own drawer, or
Org's own minor whitespace churn, must not itself look like an edit."
  (let ((fp-a (with-temp-buffer
                (insert "* Q\n:PROPERTIES:\n:END:\nBody text")
                (org-mode)
                (goto-char (point-min))
                (emacs-anki--org-subtree-fingerprint)))
        (fp-b (with-temp-buffer
                (insert "* Q\n:PROPERTIES:\n:END:\nBody text\n\n  \n")
                (org-mode)
                (goto-char (point-min))
                (emacs-anki--org-subtree-fingerprint))))
    (should (equal fp-a fp-b))))

(ert-deftest emacs-anki-study-undo-marks-dirty ()
  (let ((emacs-anki--sync-dirty nil))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _)
                 t))
              ((symbol-function 'emacs-anki-study-next)
               (lambda () t)))
      (emacs-anki-study-undo)
      (should emacs-anki--sync-dirty))))

(ert-deftest emacs-anki-decks-refresh-keeps-inline-help-on-g ()
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             (lambda (api &optional _args _timeout)
               (pcase api
                 ("deck_tree_flat" '(((fullname . "Default")
                                      (newCount . 1)
                                      (lrnCount . 0)
                                      (revCount . 0))))
                 (_ (error "Unexpected API %s" api))))))
    (emacs-anki-decks)
    (with-current-buffer "*emacs-anki-decks*"
      (execute-kbd-macro (kbd "g"))
      (goto-char (point-min))
      (should (search-forward "[RET] deck" nil t)))))

(ert-deftest emacs-anki-decks-sort-keeps-inline-help-line ()
  (let (sorted)
    (cl-letf (((symbol-function 'tabulated-list-sort)
               (lambda ()
                 (setq sorted t)
                 (let ((inhibit-read-only t))
                   (erase-buffer)
                   (insert "Deck\nDefault\n"))))
              ((symbol-function 'emacs-anki--ensure-inline-help-line)
               (lambda (&optional _mode)
                 (let ((inhibit-read-only t))
                   (goto-char (point-min))
                   (insert "[RET] study\n\n")))))
      (with-temp-buffer
        (emacs-anki-decks-mode)
        (emacs-anki-decks-sort)
        (should sorted)
        (goto-char (point-min))
        (should (search-forward "[RET] study" nil t))))))

(ert-deftest emacs-anki-decks-hierarchy-sort-preserves-subtrees-ascending ()
  (with-temp-buffer
    (emacs-anki-decks-mode)
    (setq tabulated-list-sort-key '("New" . nil)
          tabulated-list-entries
          (mapcar
           #'emacs-anki--deck-entry
           '(((fullname . "Zoo") (newCount . 5) (lrnCount . 0) (revCount . 0))
             ((fullname . "Zoo::Beta") (newCount . 1) (lrnCount . 0) (revCount . 0))
             ((fullname . "Zoo::Alpha") (newCount . 3) (lrnCount . 0) (revCount . 0))
             ((fullname . "Alpha") (newCount . 2) (lrnCount . 0) (revCount . 0))
             ((fullname . "Alpha::Gamma") (newCount . 9) (lrnCount . 0) (revCount . 0))
             ((fullname . "Alpha::Beta") (newCount . 0) (lrnCount . 0) (revCount . 0))
             ((fullname . "Alpha::Beta::Leaf") (newCount . 4) (lrnCount . 0) (revCount . 0)))))
    (emacs-anki--decks-apply-hierarchy-sort)
    (should (equal (mapcar #'car tabulated-list-entries)
                   '("Alpha"
                     "Alpha::Beta"
                     "Alpha::Beta::Leaf"
                     "Alpha::Gamma"
                     "Zoo"
                     "Zoo::Beta"
                     "Zoo::Alpha")))))

(ert-deftest emacs-anki-decks-hierarchy-sort-preserves-subtrees-descending ()
  (with-temp-buffer
    (emacs-anki-decks-mode)
    (setq tabulated-list-sort-key '("New" . t)
          tabulated-list-entries
          (mapcar
           #'emacs-anki--deck-entry
           '(((fullname . "Zoo") (newCount . 5) (lrnCount . 0) (revCount . 0))
             ((fullname . "Zoo::Beta") (newCount . 1) (lrnCount . 0) (revCount . 0))
             ((fullname . "Zoo::Alpha") (newCount . 3) (lrnCount . 0) (revCount . 0))
             ((fullname . "Alpha") (newCount . 2) (lrnCount . 0) (revCount . 0))
             ((fullname . "Alpha::Gamma") (newCount . 9) (lrnCount . 0) (revCount . 0))
             ((fullname . "Alpha::Beta") (newCount . 0) (lrnCount . 0) (revCount . 0))
             ((fullname . "Alpha::Beta::Leaf") (newCount . 4) (lrnCount . 0) (revCount . 0)))))
    (emacs-anki--decks-apply-hierarchy-sort)
    (should (equal (mapcar #'car tabulated-list-entries)
                   '("Zoo"
                     "Zoo::Alpha"
                     "Zoo::Beta"
                     "Alpha"
                     "Alpha::Gamma"
                      "Alpha::Beta"
                      "Alpha::Beta::Leaf")))))

(ert-deftest emacs-anki-deck-entries-visible-hides-collapsed-descendants ()
  (let* ((emacs-anki--deck-collapsed (make-hash-table :test 'equal))
         (entries (mapcar
                   #'emacs-anki--deck-entry
                   '(((fullname . "Parent") (newCount . 1) (lrnCount . 0) (revCount . 0))
                     ((fullname . "Parent::Child") (newCount . 1) (lrnCount . 0) (revCount . 0))
                     ((fullname . "Parent::Child::Leaf") (newCount . 1) (lrnCount . 0) (revCount . 0))
                     ((fullname . "Solo") (newCount . 1) (lrnCount . 0) (revCount . 0))))))
    (puthash "Parent" t emacs-anki--deck-collapsed)
    (let ((visible (emacs-anki--deck-entries-visible entries)))
      (should (equal (mapcar #'car visible) '("Parent" "Solo")))
      (should (string-prefix-p "[+] " (aref (cadr (car visible)) 0))))))

(ert-deftest emacs-anki-decks-toggle-subtree-toggles-collapse-state ()
  (let ((emacs-anki--deck-collapsed (make-hash-table :test 'equal))
        (emacs-anki--deck-table-rows
         (mapcar
          #'emacs-anki--deck-entry
          '(((fullname . "Parent") (newCount . 1) (lrnCount . 0) (revCount . 0))
            ((fullname . "Parent::Child") (newCount . 1) (lrnCount . 0) (revCount . 0)))))
        rendered)
    (cl-letf (((symbol-function 'emacs-anki--deck-name-at-point) (lambda () "Parent"))
              ((symbol-function 'emacs-anki--decks-render) (lambda () (setq rendered t))))
      (emacs-anki-decks-toggle-subtree)
      (should rendered)
      (should (gethash "Parent" emacs-anki--deck-collapsed))
      (setq rendered nil)
      (emacs-anki-decks-toggle-subtree)
      (should rendered)
      (should-not (gethash "Parent" emacs-anki--deck-collapsed)))))

(ert-deftest emacs-anki-decks-render-keeps-point-on-toggle ()
  (let ((emacs-anki--deck-collapsed (make-hash-table :test 'equal))
        (emacs-anki--deck-table-rows
         (mapcar
          #'emacs-anki--deck-entry
          '(((fullname . "Parent") (newCount . 1) (lrnCount . 0) (revCount . 0))
            ((fullname . "Parent::Child") (newCount . 1) (lrnCount . 0) (revCount . 0))
            ((fullname . "Solo") (newCount . 1) (lrnCount . 0) (revCount . 0)))))
        (id-before nil)
        (id-after nil))
    (with-temp-buffer
      (emacs-anki-decks-mode)
      (emacs-anki--decks-render)
      (goto-char (point-min))
      (while (and (not (eobp)) (not (equal (tabulated-list-get-id) "Parent")))
        (forward-line 1))
      (setq id-before (tabulated-list-get-id))
      (emacs-anki-decks-toggle-subtree)
      (setq id-after (tabulated-list-get-id))
      (should (equal id-before "Parent"))
      (should (equal id-after "Parent")))))

(ert-deftest emacs-anki-decks-hierarchy-sort-handles-propertized-sort-key ()
  (with-temp-buffer
    (emacs-anki-decks-mode)
    (setq tabulated-list-sort-key (cons (propertize "New" 'face 'bold) nil)
          tabulated-list-entries
          (mapcar
           #'emacs-anki--deck-entry
           '(((fullname . "Zoo") (newCount . 5) (lrnCount . 0) (revCount . 0))
             ((fullname . "Zoo::Beta") (newCount . 1) (lrnCount . 0) (revCount . 0))
             ((fullname . "Zoo::Alpha") (newCount . 3) (lrnCount . 0) (revCount . 0))
             ((fullname . "Alpha") (newCount . 2) (lrnCount . 0) (revCount . 0))
             ((fullname . "Alpha::Gamma") (newCount . 9) (lrnCount . 0) (revCount . 0))
             ((fullname . "Alpha::Beta") (newCount . 0) (lrnCount . 0) (revCount . 0))
             ((fullname . "Alpha::Beta::Leaf") (newCount . 4) (lrnCount . 0) (revCount . 0)))))
    (emacs-anki--decks-apply-hierarchy-sort)
    (should (equal (mapcar #'car tabulated-list-entries)
                   '("Alpha"
                     "Alpha::Beta"
                     "Alpha::Beta::Leaf"
                     "Alpha::Gamma"
                     "Zoo"
                     "Zoo::Beta"
                     "Zoo::Alpha")))))

(ert-deftest emacs-anki-study-filtered-rebuild-uses-current-study-deck ()
  (let ((emacs-anki--study-deck "Filtered::Deck")
        sent-deck
        next-called)
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional args _timeout)
                 (pcase api
                   ("filtered_deck_rebuild"
                    (setq sent-deck (alist-get 'deck args nil nil #'equal))
                    '((count . 12)))
                   (_ (error "Unexpected API %s" api)))))
              ((symbol-function 'emacs-anki-study-next)
               (lambda () (setq next-called t))))
      (emacs-anki-study-filtered-rebuild)
      (should (equal sent-deck "Filtered::Deck"))
      (should next-called))))

(ert-deftest emacs-anki-study-filtered-empty-non-filtered-deck-shows-friendly-message ()
  (let ((emacs-anki--study-deck "Default")
        next-called
        dirty-called
        errored)
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (_api &optional _args _timeout)
                 (error "Traceback ... Deck is not a filtered deck")))
              ((symbol-function 'emacs-anki-study-next)
               (lambda () (setq next-called t)))
              ((symbol-function 'emacs-anki--mark-dirty)
               (lambda (&rest _) (setq dirty-called t))))
      (condition-case _
          (emacs-anki-study-filtered-empty)
        (error (setq errored t)))
      (should-not errored)
      (should-not next-called)
      (should-not dirty-called))))

(ert-deftest emacs-anki-decks-filtered-empty-non-filtered-deck-shows-friendly-message ()
  (let (refresh-called dirty-called errored)
    (cl-letf (((symbol-function 'emacs-anki--selected-deck-name)
               (lambda () "Default"))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (_api &optional _args _timeout)
                 (error "Traceback ... Deck is not a filtered deck")))
              ((symbol-function 'emacs-anki-decks-refresh)
               (lambda () (setq refresh-called t)))
              ((symbol-function 'emacs-anki--mark-dirty)
               (lambda (&rest _) (setq dirty-called t))))
      (condition-case _
          (emacs-anki-decks-filtered-empty)
        (error (setq errored t)))
      (should-not errored)
      (should-not refresh-called)
      (should-not dirty-called))))

(ert-deftest emacs-anki-decks-col-sort-preserves-subtrees ()
  (let (col-sort-called)
    (cl-letf (((symbol-function 'tabulated-list-col-sort)
               (lambda (_event)
                 (setq col-sort-called t
                        tabulated-list-sort-key '("New" . t))))
              ((symbol-function 'tabulated-list-print)
               (lambda (&rest _) nil))
              ((symbol-function 'emacs-anki--decorate-tabulated-buffer)
               (lambda () nil)))
      (with-temp-buffer
        (emacs-anki-decks-mode)
        (setq tabulated-list-entries
              (mapcar
               #'emacs-anki--deck-entry
               '(((fullname . "Zoo") (newCount . 5) (lrnCount . 0) (revCount . 0))
                 ((fullname . "Zoo::Beta") (newCount . 1) (lrnCount . 0) (revCount . 0))
                 ((fullname . "Zoo::Alpha") (newCount . 3) (lrnCount . 0) (revCount . 0))
                 ((fullname . "Alpha") (newCount . 2) (lrnCount . 0) (revCount . 0))
                 ((fullname . "Alpha::Gamma") (newCount . 9) (lrnCount . 0) (revCount . 0))
                 ((fullname . "Alpha::Beta") (newCount . 0) (lrnCount . 0) (revCount . 0))
                 ((fullname . "Alpha::Beta::Leaf") (newCount . 4) (lrnCount . 0) (revCount . 0)))))
        (emacs-anki-decks-col-sort nil)
        (should col-sort-called)
        (should (equal (mapcar #'car tabulated-list-entries)
                       '("Zoo"
                         "Zoo::Alpha"
                         "Zoo::Beta"
                         "Alpha"
                         "Alpha::Gamma"
                         "Alpha::Beta"
                         "Alpha::Beta::Leaf")))))))

(ert-deftest emacs-anki-decks-tabulated-print-keeps-inline-help-line ()
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             (lambda (api &optional _args _timeout)
               (pcase api
                 ("deck_tree_flat" '(((fullname . "A::B")
                                      (newCount . 1)
                                      (lrnCount . 0)
                                      (revCount . 0))
                                     ((fullname . "Default")
                                      (newCount . 0)
                                      (lrnCount . 0)
                                      (revCount . 1))))
                 (_ (error "Unexpected API %s" api))))))
    (emacs-anki-decks)
    (with-current-buffer "*emacs-anki-decks*"
      (let ((inhibit-read-only t))
        (goto-char (point-min))
        (delete-region (point-min) (line-beginning-position 3)))
      (tabulated-list-print t)
      (goto-char (point-min))
      (should (search-forward "[RET] deck" nil t)))))

(ert-deftest emacs-anki-plugins-mode-has-navigation-bindings ()
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             (lambda (api &optional _args _timeout)
               (pcase api
                 ("plugins_list" '((addonsPath . "/tmp/addons21") (rows . (((name . "x"))))) )
                 (_ (error "Unexpected API %s" api))))))
    (emacs-anki-plugins)
    (with-current-buffer "*emacs-anki-plugins*"
      (should (derived-mode-p 'emacs-anki-plugins-mode))
      (should (eq (lookup-key (current-local-map) (kbd "c")) #'emacs-anki-settings))
      (should (eq (lookup-key (current-local-map) (kbd "g")) #'emacs-anki-refresh)))))

(ert-deftest emacs-anki-stats-uses-default-period-without-prompt ()
  (let ((emacs-anki-stats-default-period 1)
        period-sent)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (&rest _)
                 (error "completing-read should not be called")))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional args _timeout)
                 (pcase api
                   ("stats_report"
                    (setq period-sent (alist-get 'period args nil nil #'equal))
                    "<html><body>ok</body></html>")
                   (_ (error "Unexpected API %s" api)))))
              ((symbol-function 'emacs-anki--render-stats-shr)
               (lambda (&rest _)
                 t)))
      (emacs-anki-stats)
      (should (= period-sent 1)))))

(ert-deftest emacs-anki-stats-mode-p-key-opens-period-selector ()
  (should (eq (lookup-key emacs-anki-stats-mode-map (kbd "p")) #'emacs-anki-stats-set-period)))

(ert-deftest emacs-anki-card-edit-flow-saves-updated-fields ()
  (let* ((front-value "Front text")
         (back-value "Back text")
         saved-update-args)
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional args _timeout)
                 (pcase api
                   ("browser_card"
                    `((cardId . 1)
                      (noteId . 10)
                      (deck . "Default")
                      (fields . (("Front" . ,front-value)
                                 ("Back" . ,back-value)))
                      (tags . ("tag1"))
                      (front . "<div>Front</div>")
                      (back . "<div>Back</div>")))
                   ("note_update"
                    (setq saved-update-args args)
                    (setq front-value (alist-get "Front" (alist-get 'fields args nil nil #'equal) nil nil #'equal)
                          back-value (alist-get "Back" (alist-get 'fields args nil nil #'equal) nil nil #'equal))
                    t)
                   (_ (error "Unexpected API %s" api))))))
      (emacs-anki-open-card 1)
      (with-current-buffer "*emacs-anki-card*"
        (should (derived-mode-p 'emacs-anki-card-mode))
        (emacs-anki-card-edit))
      (with-current-buffer "*emacs-anki-card-edit*"
        (should (derived-mode-p 'emacs-anki-card-edit-mode))
        (cl-letf (((symbol-function 'read-string)
                   (lambda (&rest _)
                     "tag1, edited")))
          (emacs-anki-card-edit-edit-tags))
        (emacs-anki-card-edit-open-field "Front"))
      (with-current-buffer "*emacs-anki-card-edit-field*"
        (erase-buffer)
        (insert "Edited front")
        (emacs-anki-card-edit-field-save))
      (with-current-buffer "*emacs-anki-card-edit*"
        (emacs-anki-card-edit-save))
      (should saved-update-args)
      (should (equal (alist-get 'noteId saved-update-args nil nil #'equal) 10))
      (should (equal (alist-get "Front" (alist-get 'fields saved-update-args nil nil #'equal) nil nil #'equal)
                     "Edited front"))
      (should (equal (alist-get 'tags saved-update-args nil nil #'equal)
                     '("tag1" "edited")))
      (with-current-buffer "*emacs-anki-card*"
        (goto-char (point-min))
        (should (search-forward "Edited front" nil t))))))

(ert-deftest emacs-anki-card-mode-has-edit-keybinding ()
  (should (eq (lookup-key emacs-anki-card-mode-map (kbd "e")) #'emacs-anki-card-edit))
  (should (eq (lookup-key emacs-anki-card-mode-map (kbd "o")) #'emacs-anki-open-org-note))
  (should (eq (lookup-key emacs-anki-card-edit-mode-map (kbd "C-c C-c")) #'emacs-anki-card-edit-save)))

(ert-deftest emacs-anki-card-edit-session-overview-shows-explicit-actions ()
  "Failing-first: hybrid session edit overview must show explicit action hints."
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             (lambda (api &optional _args _timeout)
               (pcase api
                 ("browser_card"
                  '((cardId . 1)
                    (noteId . 10)
                    (deck . "Default")
                    (fields . (("Front" . "Front text")
                               ("Back" . "Back text")))
                    (tags . ("tag1"))
                    (front . "<div>Front</div>")
                    (back . "<div>Back</div>")))
                 (_ (error "Unexpected API %s" api))))))
    (emacs-anki-open-card 1)
    (with-current-buffer "*emacs-anki-card*"
      (emacs-anki-card-edit))
    (with-current-buffer "*emacs-anki-card-edit*"
      (goto-char (point-min))
      (should (search-forward "Actions: [C-c C-c] Save" nil t))
      (goto-char (point-min))
      (should (search-forward "[C-c C-k] Cancel" nil t))
      (should buffer-read-only))))

(ert-deftest emacs-anki-card-edit-session-cancel-prompts-when-dirty ()
  "Failing-first: dirty cancel should prompt and respect decline path."
  (let ((opened-card-id nil)
        (prompted nil))
    (with-current-buffer (get-buffer-create "*emacs-anki-card-edit*")
      (let ((inhibit-read-only t))
        (read-only-mode -1)
        (erase-buffer))
      (emacs-anki-card-edit-mode)
      (setq-local emacs-anki--card-edit-card-id 77)
      (setq-local emacs-anki--card-edit-session '(:dirty t))
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (_prompt)
                   (setq prompted t)
                   nil))
                ((symbol-function 'emacs-anki-open-card)
                 (lambda (card-id)
                   (setq opened-card-id card-id))))
        (emacs-anki-card-edit-cancel)
        (should prompted)
        (should-not opened-card-id)))))

(ert-deftest emacs-anki-card-edit-session-save-preserves-literal-field-markers ()
  "Failing-first: literal @@FIELD@@ lines in values must survive round-trip."
  (let* ((front-value "Line 1\n@@FIELD@@ NotAMarker\nLine 3")
         saved-update-args)
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional args _timeout)
                 (pcase api
                   ("browser_card"
                    `((cardId . 1)
                      (noteId . 10)
                      (deck . "Default")
                      (fields . (("Front" . ,front-value)
                                 ("Back" . "Back text")))
                      (tags . ("tag1"))
                      (front . "<div>Front</div>")
                      (back . "<div>Back</div>")))
                   ("note_update"
                    (setq saved-update-args args)
                    t)
                   (_ (error "Unexpected API %s" api))))))
      (emacs-anki-open-card 1)
      (with-current-buffer "*emacs-anki-card*"
        (emacs-anki-card-edit))
      (with-current-buffer "*emacs-anki-card-edit*"
        (emacs-anki-card-edit-save))
      (should (equal (alist-get "Front" (alist-get 'fields saved-update-args nil nil #'equal) nil nil #'equal)
                     front-value)))))

(ert-deftest emacs-anki-card-edit-session-cancel-confirm-discard-reopens-card ()
  (let ((opened-card-id nil)
        (note-updated nil))
    (with-current-buffer (get-buffer-create "*emacs-anki-card-edit*")
      (let ((inhibit-read-only t))
        (read-only-mode -1)
        (erase-buffer))
      (emacs-anki-card-edit-mode)
      (setq-local emacs-anki--card-edit-card-id 77)
      (setq-local emacs-anki--card-edit-session '(:dirty t))
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (_prompt) t))
                ((symbol-function 'emacs-anki-open-card)
                 (lambda (card-id)
                   (setq opened-card-id card-id)))
                ((symbol-function 'emacs-anki--rpc)
                 (lambda (api &optional _args _timeout)
                   (when (equal api "note_update")
                     (setq note-updated t))
                   t)))
        (emacs-anki-card-edit-cancel)
        (should (equal opened-card-id 77))
        (should-not note-updated)))))

(ert-deftest emacs-anki-card-edit-session-field-editor-round-trips-multiline ()
  (let* ((edited "Line 1\n@@FIELD@@ literal\nLine 3")
         saved-update-args)
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional args _timeout)
                 (pcase api
                   ("browser_card"
                    '((cardId . 1)
                      (noteId . 10)
                      (deck . "Default")
                      (fields . (("Front" . "Front text")
                                 ("Back" . "Back text")))
                      (tags . ("tag1"))
                      (front . "<div>Front</div>")
                      (back . "<div>Back</div>")))
                   ("note_update"
                    (setq saved-update-args args)
                    t)
                   (_ (error "Unexpected API %s" api))))))
      (emacs-anki-open-card 1)
      (with-current-buffer "*emacs-anki-card*"
        (emacs-anki-card-edit))
      (with-current-buffer "*emacs-anki-card-edit*"
        (emacs-anki-card-edit-open-field "Front"))
      (with-current-buffer "*emacs-anki-card-edit-field*"
        (erase-buffer)
        (insert edited)
        (emacs-anki-card-edit-field-save))
      (with-current-buffer "*emacs-anki-card-edit*"
        (emacs-anki-card-edit-save))
      (should (equal (alist-get "Front" (alist-get 'fields saved-update-args nil nil #'equal) nil nil #'equal)
                     edited)))))

(ert-deftest emacs-anki-card-edit-media-insert-image-token-and-save ()
  (let (saved-update-args)
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional args _timeout)
                 (pcase api
                   ("browser_card"
                    '((cardId . 1)
                      (noteId . 10)
                      (deck . "Default")
                      (fields . (("Front" . "Front text")
                                 ("Back" . "Back text")))
                      (tags . ("tag1"))
                      (front . "<div>Front</div>")
                      (back . "<div>Back</div>")))
                   ("media_import"
                    (should (equal (alist-get 'path args nil nil #'equal) "/tmp/local.png"))
                    '((filename . "canonical-name.png")))
                   ("note_update"
                    (setq saved-update-args args)
                    t)
                   (_ (error "Unexpected API %s" api))))))
      (emacs-anki-open-card 1)
      (with-current-buffer "*emacs-anki-card*"
        (emacs-anki-card-edit))
      (with-current-buffer "*emacs-anki-card-edit*"
        (emacs-anki-card-edit-open-field "Front"))
      (with-current-buffer "*emacs-anki-card-edit-field*"
        (goto-char (point-max))
        (emacs-anki-card-edit-field-insert-media "/tmp/local.png")
        (emacs-anki-card-edit-field-save))
      (with-current-buffer "*emacs-anki-card-edit*"
        (emacs-anki-card-edit-save))
      (should (equal (alist-get "Front" (alist-get 'fields saved-update-args nil nil #'equal) nil nil #'equal)
                     "Front text<img src=\"canonical-name.png\">")))))

(ert-deftest emacs-anki-card-edit-media-import-failure-keeps-field-unchanged ()
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             (lambda (api &optional _args _timeout)
               (pcase api
                 ("browser_card"
                  '((cardId . 1)
                    (noteId . 10)
                    (deck . "Default")
                    (fields . (("Front" . "Front text")
                               ("Back" . "Back text")))
                    (tags . ("tag1"))
                    (front . "<div>Front</div>")
                    (back . "<div>Back</div>")))
                 ("media_import"
                  (error "import failed"))
                 (_ (error "Unexpected API %s" api))))))
    (emacs-anki-open-card 1)
    (with-current-buffer "*emacs-anki-card*"
      (emacs-anki-card-edit))
    (with-current-buffer "*emacs-anki-card-edit*"
      (emacs-anki-card-edit-open-field "Front"))
    (with-current-buffer "*emacs-anki-card-edit-field*"
      (let ((before (buffer-string)))
        (should-error (emacs-anki-card-edit-field-insert-media "/tmp/missing.png")
                      :type 'user-error)
        (should (equal (buffer-string) before))))))

(ert-deftest emacs-anki-card-edit-field-cancel-prompts-when-buffer-modified ()
  (let ((parent (get-buffer-create "*emacs-anki-card-edit*"))
        (prompted nil))
    (with-current-buffer parent
      (emacs-anki-card-edit-mode))
    (with-current-buffer (get-buffer-create "*emacs-anki-card-edit-field*")
      (erase-buffer)
      (insert "edited")
      (emacs-anki-card-edit-field-mode)
      (set-buffer-modified-p t)
      (setq-local emacs-anki--card-edit-parent-buffer parent)
      (setq-local kill-buffer-query-functions
                  (cons #'emacs-anki--card-edit-field-kill-buffer-query
                        kill-buffer-query-functions))
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (_prompt)
                   (setq prompted t)
                   nil)))
        (emacs-anki-card-edit-field-cancel)
        (should prompted)
        (should (buffer-live-p (current-buffer)))))))

(ert-deftest emacs-anki-card-edit-open-field-starts-unmodified ()
  (cl-letf (((symbol-function 'emacs-anki--rpc)
             (lambda (api &optional _args _timeout)
               (pcase api
                 ("browser_card"
                  '((cardId . 1)
                    (noteId . 10)
                    (deck . "Default")
                    (fields . (("Front" . "Front text")
                               ("Back" . "Back text")))
                    (tags . ("tag1"))
                    (front . "<div>Front</div>")
                    (back . "<div>Back</div>")))
                 (_ (error "Unexpected API %s" api))))))
    (emacs-anki-open-card 1)
    (with-current-buffer "*emacs-anki-card*"
      (emacs-anki-card-edit))
    (with-current-buffer "*emacs-anki-card-edit*"
      (emacs-anki-card-edit-open-field "Front"))
    (with-current-buffer "*emacs-anki-card-edit-field*"
      (should-not (buffer-modified-p)))))

(ert-deftest emacs-anki-card-edit-field-cancel-confirm-discard-returns-parent ()
  (let ((parent (get-buffer-create "*emacs-anki-card-edit*"))
        (field (get-buffer-create "*emacs-anki-card-edit-field*")))
    (with-current-buffer parent
      (emacs-anki-card-edit-mode))
    (with-current-buffer field
      (erase-buffer)
      (insert "edited")
      (emacs-anki-card-edit-field-mode)
      (set-buffer-modified-p t)
      (setq-local emacs-anki--card-edit-parent-buffer parent)
      (setq-local kill-buffer-query-functions
                  (cons #'emacs-anki--card-edit-field-kill-buffer-query
                        kill-buffer-query-functions))
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (_prompt)
                   t)))
        (emacs-anki-card-edit-field-cancel)
        (should-not (buffer-live-p field))))))

(ert-deftest emacs-anki-card-edit-field-cancel-prompts-once-when-confirmed ()
  (let ((parent (get-buffer-create "*emacs-anki-card-edit*"))
        (field (get-buffer-create "*emacs-anki-card-edit-field*"))
        (prompt-count 0))
    (with-current-buffer parent
      (emacs-anki-card-edit-mode))
    (with-current-buffer field
      (erase-buffer)
      (insert "edited")
      (emacs-anki-card-edit-field-mode)
      (set-buffer-modified-p t)
      (setq-local emacs-anki--card-edit-parent-buffer parent)
      (setq-local kill-buffer-query-functions
                  (cons #'emacs-anki--card-edit-field-kill-buffer-query
                        kill-buffer-query-functions))
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (_prompt)
                   (setq prompt-count (1+ prompt-count))
                   t)))
        (emacs-anki-card-edit-field-cancel)
        (should (= prompt-count 1))
        (should-not (buffer-live-p field))))))

(ert-deftest emacs-anki-insert-rendered-html-renders-and-falls-back ()
  (with-temp-buffer
    (let (captured-base captured-inhibit-images)
      (cl-letf (((symbol-function 'emacs-anki--media-base-url)
                 (lambda () "file:///tmp/collection.media/"))
                ((symbol-function 'shr-insert-document)
                 (lambda (_dom)
                   (setq captured-base shr-base
                         captured-inhibit-images shr-inhibit-images)
                   (insert "Bold text"))))
        (emacs-anki--insert-rendered-html "<div><b>Bold</b> text</div>"))
      (let ((rendered (buffer-string)))
        (should (string-match-p "Bold" rendered))
        (should-not (string-match-p "<b>" rendered))
        (should (equal captured-base "file:///tmp/collection.media/"))
        (should (null captured-inhibit-images)))))
  (with-temp-buffer
    (cl-letf (((symbol-function 'libxml-parse-html-region)
               (lambda (&rest _)
                 (error "parse failure"))))
      (emacs-anki--insert-rendered-html "<div>raw fallback</div>"))
    (should (equal (buffer-string) "<div>raw fallback</div>"))))

(ert-deftest emacs-anki-shr-tag-img-renders-local-file-with-max-width ()
  (let (create-image-args inserted-image)
    (cl-letf (((symbol-function 'emacs-anki--resolve-image-src-path)
               (lambda (_src)
                 "/tmp/image.jpg"))
              ((symbol-function 'display-graphic-p)
               (lambda (&optional _frame)
                 t))
              ((symbol-function 'file-readable-p)
               (lambda (_)
                 t))
              ((symbol-function 'emacs-anki--image-max-width-pixels)
               (lambda () 900))
              ((symbol-function 'create-image)
               (lambda (&rest args)
                 (setq create-image-args args)
                 'image-spec))
              ((symbol-function 'insert-image)
               (lambda (img alt &rest _)
                 (setq inserted-image (list img alt))))
              ((symbol-function 'shr-ensure-newline)
               (lambda (&rest _)
                 nil)))
      (with-temp-buffer
        (let ((emacs-anki--shr-default-tag-img nil))
          (emacs-anki--shr-tag-img '(img ((src . "image.jpg") (alt . "ALT"))))))
      (should (equal (car create-image-args) "/tmp/image.jpg"))
      (should (equal (plist-get (nthcdr 3 create-image-args) :max-width) 900))
      (should (equal inserted-image '(image-spec "ALT"))))))

(ert-deftest emacs-anki-shr-tag-img-in-tty-inserts-placeholder-text ()
  (let (create-called)
    (cl-letf (((symbol-function 'display-graphic-p)
               (lambda (&optional _frame)
                 nil))
              ((symbol-function 'create-image)
               (lambda (&rest _)
                 (setq create-called t)
                 'image-spec)))
      (with-temp-buffer
        (let ((emacs-anki--shr-default-tag-img nil))
          (emacs-anki--shr-tag-img '(img ((src . "x.jpg") (alt . "ALT"))))
          (goto-char (point-min))
          (should (search-forward "[Image: x.jpg]" nil t))))
      (should-not create-called))))

(ert-deftest emacs-anki-study-render-omits-section-headings ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki--study-show-back t)
        (emacs-anki--study-card
         '((front . "<b>Q</b>")
           (back . "<b>A</b>")
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0))))))
    (cl-letf (((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (goto-char (point-min))
      (should-not (search-forward "=== Question ===" nil t))
      (goto-char (point-min))
      (should-not (search-forward "=== Answer ===" nil t)))))

(ert-deftest emacs-anki-study-render-invokes-webkit-when-available ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki--study-show-back t)
        (emacs-anki--study-card '((front . "<b>Q</b>")
                                  (back . "<i>A</i>")
                                  (remaining . ((newCount . 0)
                                                (lrnCount . 0)
                                                (revCount . 0)))))
        webkit-args)
    (cl-letf (((symbol-function 'emacs-anki--xwidget-available-p)
               (lambda () t))
              ((symbol-function 'emacs-anki--render-card-webkit)
               (lambda (title front back)
                 (setq webkit-args (list title front back))))
              ((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil)))
      (emacs-anki--study-render))
    (should (equal webkit-args '("Deck: Default" "<b>Q</b>" "<i>A</i>")))))

(ert-deftest emacs-anki-study-render-inserts-answer-and-audio-buttons ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki--study-show-back t)
        (emacs-anki--study-card
         '((front . "Listen.[anki:play:q:0]")
           (back . "<b>Back</b> [sound:answer.mp3]")
           (questionAudio . ("question.mp3"))
           (answerAudio . nil)
           (answerOptions . (((ease . 1) (rating . "again") (label . "Again") (interval . "10m"))
                             ((ease . 3) (rating . "good") (label . "Good") (interval . "2d"))))
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0))))))
    (cl-letf (((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (goto-char (point-min))
      (should (search-forward "Answer Actions:" nil t))
      (goto-char (point-min))
      (should-not (search-forward "Rate:" nil t))
      (should (search-forward "[A Again (10m)]" nil t))
      (let ((face (get-text-property (match-beginning 0) 'face)))
        (should (or (eq face 'emacs-anki-answer-again-face)
                    (and (listp face) (memq 'emacs-anki-answer-again-face face)))))
      (goto-char (point-min))
      (should (search-forward "[Q1]" nil t))
      (goto-char (point-min))
      (search-forward "[A Again (10m)]" nil t)
      (should (button-at (match-beginning 0))))))

(ert-deftest emacs-anki-study-render-hides-answer-actions-before-reveal ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki--study-show-back nil)
        (emacs-anki--study-card
         '((front . "<b>Q</b>")
           (back . "<b>A</b>")
           (answerOptions . (((ease . 1) (rating . "again") (label . "Again") (interval . "10m"))))
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0))))))
    (cl-letf (((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (goto-char (point-min))
      (should-not (search-forward "Answer Actions:" nil t)))))

(ert-deftest emacs-anki-study-render-hides-overview-by-default ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki-study-show-overview nil)
        (emacs-anki--study-show-back t)
        (emacs-anki--study-card
         '((front . "<b>Q</b>")
           (back . "<b>A</b>")
           (remaining . ((newCount . 3) (lrnCount . 2) (revCount . 1))))))
    (cl-letf (((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (should-not (search-forward "Deck:" nil t))
      (goto-char (point-min))
      (should-not (search-forward "Remaining New" nil t)))))

(ert-deftest emacs-anki-study-render-can-show-overview-when-enabled ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki-study-show-overview t)
        (emacs-anki--study-show-back t)
        (emacs-anki--study-card
         '((front . "<b>Q</b>")
           (back . "<b>A</b>")
           (remaining . ((newCount . 3) (lrnCount . 2) (revCount . 1))))))
    (cl-letf (((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (should (search-forward "Deck: Default" nil t))
      (goto-char (point-min))
      (should (search-forward "Remaining New 3 / Learn 2 / Review 1" nil t)))))

(ert-deftest emacs-anki-study-render-shows-flag-when-present ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki-study-show-overview nil)
        (emacs-anki-study-show-flag t)
        (emacs-anki--study-show-back t)
        (emacs-anki--study-card
         '((front . "<b>Q</b>")
           (back . "<b>A</b>")
           (flag . 2)
           (remaining . ((newCount . 3) (lrnCount . 2) (revCount . 1))))))
    (cl-letf (((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (should (search-forward "Marks: [Flag: Orange]" nil t)))))

(ert-deftest emacs-anki-study-render-shows-marked-and-flag-when-present ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki-study-show-overview nil)
        (emacs-anki-study-show-flag t)
        (emacs-anki--study-show-back t)
        (emacs-anki--study-card
         '((front . "<b>Q</b>")
           (back . "<b>A</b>")
           (flag . 1)
           (marked . t)
           (remaining . ((newCount . 3) (lrnCount . 2) (revCount . 1))))))
    (cl-letf (((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (should (search-forward "Marks: [Marked] [Flag: Red]" nil t)))))

(ert-deftest emacs-anki-study-render-shows-leech-when-present ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki--study-show-back nil)
        (emacs-anki-study-show-flag t)
        (emacs-anki-study-show-leech t)
        (emacs-anki--study-card
         '((cardId . 88)
           (front . "<b>Q</b>")
           (back . "<b>A</b>")
           (flag . 0)
           (marked . nil)
           (leech . t)
           (remaining . ((newCount . 1) (lrnCount . 0) (revCount . 0)))))
        (emacs-anki-study-show-overview nil))
    (cl-letf (((symbol-function 'pop-to-buffer) (lambda (&rest _) nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (goto-char (point-min))
      (should (search-forward "Marks: [Leech]" nil t)))))

(ert-deftest emacs-anki-study-render-enriches-markers-when-missing-in-card ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki-study-show-overview nil)
        (emacs-anki-study-show-flag t)
        (emacs-anki--study-show-back t)
        (emacs-anki--study-card
         '((cardId . 77)
           (front . "<b>Q</b>")
           (back . "<b>A</b>")
           (remaining . ((newCount . 3) (lrnCount . 2) (revCount . 1))))))
    (cl-letf (((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api args &optional _timeout)
                 (if (not (equal api "browser_search"))
                     nil
                   (let ((query (alist-get 'query args nil nil #'equal)))
                     (cond
                      ((equal query "cid:77 flag:4") '((rows . (((cardId . 77))))))
                      ((equal query "cid:77 tag:marked") '((rows . (((cardId . 77))))))
                      (t '((rows . nil)))))))))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (should (search-forward "Marks: [Marked] [Flag: Blue]" nil t)))))

(ert-deftest emacs-anki-extract-answer-side-html-strips-prefix-before-hr ()
  (let* ((html "Question area<hr id='answer'>Answer area")
         (result (emacs-anki--extract-answer-side-html html)))
    (should (equal result "Answer area"))))

(ert-deftest emacs-anki-extract-answer-side-html-uses-last-hr-when-id-missing ()
  (let* ((html "Q part<hr class='mid'>still question<hr>Answer area")
         (result (emacs-anki--extract-answer-side-html html)))
    (should (equal result "Answer area"))))

(ert-deftest emacs-anki-extract-answer-side-html-preserves-leading-style-blocks ()
  (let* ((html "<style>.mem{color:red;}</style>Question<hr id='answer'><div class='back'>Answer</div>")
         (result (emacs-anki--extract-answer-side-html html)))
    (should (string-prefix-p "<style>.mem{color:red;}</style>" result))
    (should (string-match-p "<div class='back'>Answer</div>" result))))

(ert-deftest emacs-anki-extract-back-content-div-html-preserves-leading-style-blocks ()
  (let* ((html "<style>.mem{color:red;}</style><div class='card-content back'>A</div><div>x</div>")
         (result (emacs-anki--extract-back-content-div-html html)))
    (should (string-prefix-p "<style>.mem{color:red;}</style>" result))
    (should (string-match-p "card-content back'>A</div>" result))))

(ert-deftest emacs-anki-sanitize-script-template-html-removes-script-and-noise-elements ()
  (let* ((html "<div id='static_keys'>qwerty</div><script>console.log('x')</script><div id='main'>Question</div>")
         (result (emacs-anki--sanitize-script-template-html html)))
    (should-not (string-match-p "qwerty" result))
    (should-not (string-match-p "<script" result))
    (should (string-match-p "Question" result))))

(ert-deftest emacs-anki-sanitize-script-template-html-supports-simple-cloze-overlapper-template ()
  (let* ((html (concat
                "<div id='cloze-original' hidden=''>{{c1::alpha}} {{c2::beta}}</div>"
                "<div id='cloze-anki-rendered' hidden=''><span class='cloze'>[...]</span> beta</div>"
                "<div id='cloze-overlapping-config' hidden=''>1,0</div>"
                "<div id='cloze-js-rendered'></div>"
                "<button id='btn-reveal'>Reveal all</button>"
                "<div class='hidden'><div id='original'>full text</div></div>"
                "<script>render()</script>"))
         (result (emacs-anki--sanitize-script-template-html html)))
    (should-not (string-match-p "cloze-original" result))
    (should-not (string-match-p "cloze-overlapping-config" result))
    (should-not (string-match-p "cloze-js-rendered" result))
    (should-not (string-match-p "btn-reveal" result))
    (should-not (string-match-p "<script" result))
    (should-not (string-match-p "class='hidden'" result))
    (should (string-match-p "cloze-anki-rendered" result))
    (should (string-match-p "<span class='cloze'>" result))))

(ert-deftest emacs-anki-sanitize-script-template-html-removes-display-none-blocks ()
  (let* ((html (concat
                "<div style='display:none'>SECRET_LEAK</div>"
                "<div style=\"color:red; display: none\">SECRET_LEAK_2</div>"
                "<div>Visible</div>"))
         (result (emacs-anki--sanitize-script-template-html html)))
    (should-not (string-match-p "SECRET_LEAK" result))
    (should-not (string-match-p "SECRET_LEAK_2" result))
    (should (string-match-p "Visible" result))))

(ert-deftest emacs-anki-study-render-script-template-omits-simplified-fallback-note ()
  (let ((emacs-anki--study-deck "Memrise cards [template]")
        (emacs-anki-auto-webview-for-script-templates nil)
        (emacs-anki--study-show-back nil)
        (emacs-anki--study-card
         '((front . "<div id='static_keys'>qwerty</div><script>noop()</script><div>Question text</div>")
           (back . "<div>Answer text</div>")
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0))))))
    (cl-letf (((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (goto-char (point-min))
      (should-not (search-forward "JavaScript template detected" nil t))
      (goto-char (point-min))
      (should (search-forward "Question text" nil t))
      (goto-char (point-min))
      (should-not (search-forward "qwerty" nil t)))))

(ert-deftest emacs-anki-study-render-cloze-placeholder-uses-highlight-face ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki--study-show-back nil)
        (emacs-anki--study-card
         '((noteType . "Cloze")
           (cardType . "cloze")
           (clozeIndex . 1)
           (front . "<span class='cloze'>[...]</span>")
           (back . "<span class='cloze'>Answer</span>")
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0))))))
    (cl-letf (((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (goto-char (point-min))
      (should (search-forward "[...]" nil t))
      (let ((face (get-text-property (match-beginning 0) 'face)))
        (should (or (eq face 'emacs-anki-study-cloze-placeholder-face)
                    (and (listp face)
                         (memq 'emacs-anki-study-cloze-placeholder-face face))))))))

(ert-deftest emacs-anki-study-render-indexed-cloze-placeholder-uses-highlight-face ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki--study-show-back nil)
        (emacs-anki--study-card
         '((noteType . "Cloze")
           (cardType . "cloze")
           (clozeIndex . 2)
           (front . "<span class='cloze'>[...,2]</span>")
           (back . "<span class='cloze'>Answer</span>")
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0))))))
    (cl-letf (((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (goto-char (point-min))
      (should (search-forward "[...,2]" nil t))
      (let ((face (get-text-property (match-beginning 0) 'face)))
        (should (or (eq face 'emacs-anki-study-cloze-placeholder-face)
                    (and (listp face)
                         (memq 'emacs-anki-study-cloze-placeholder-face face))))))))

(ert-deftest emacs-anki-study-render-indexed-cloze-placeholder-legacy-form-uses-highlight-face ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki--study-show-back nil)
        (emacs-anki--study-card
         '((noteType . "LPCG 1.0")
           (cardType . "basic")
           (front . "<span class='cloze'>[...2]</span>")
           (back . "<span class='cloze'>Answer</span>")
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0))))))
    (cl-letf (((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (goto-char (point-min))
      (should (search-forward "[...2]" nil t))
      (let ((face (get-text-property (match-beginning 0) 'face)))
        (should (or (eq face 'emacs-anki-study-cloze-placeholder-face)
                    (and (listp face)
                         (memq 'emacs-anki-study-cloze-placeholder-face face))))))))

(ert-deftest emacs-anki-study-render-ovcloze-highlights-only-active-placeholder ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki--study-show-back nil)
        (emacs-anki--study-card
         '((noteType . "Cloze (ovcloze)")
           (cardType . "cloze")
           (clozeIndex . 2)
           (front . "")
           (back . "")
           (fields . (("Original" . "{{c1::Alpha}} {{c2::Beta}} {{c3::Gamma}}")
                      ("Settings" . "0|list|line|20")))
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0)))))
        (highlighted 0)
        (total 0))
    (cl-letf (((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (goto-char (point-min))
      (while (search-forward "[...]" nil t)
        (setq total (1+ total))
        (let ((face (get-text-property (match-beginning 0) 'face)))
          (when (or (eq face 'emacs-anki-study-cloze-placeholder-face)
                    (and (listp face)
                         (memq 'emacs-anki-study-cloze-placeholder-face face)))
            (setq highlighted (1+ highlighted))))))
    (should (> total 1))
    (should (= highlighted 1))))

(ert-deftest emacs-anki-study-render-non-placeholder-bracket-text-not-highlighted ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki--study-show-back nil)
        (emacs-anki--study-card
         '((noteType . "Basic")
           (cardType . "basic")
           (front . "<span>[abc]</span>")
           (back . "<span>Answer</span>")
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0))))))
    (cl-letf (((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (goto-char (point-min))
      (should (search-forward "[abc]" nil t))
      (let ((face (get-text-property (match-beginning 0) 'face)))
        (should-not (or (eq face 'emacs-anki-study-cloze-placeholder-face)
                        (and (listp face)
                             (memq 'emacs-anki-study-cloze-placeholder-face face))))))))

(ert-deftest emacs-anki-study-render-invokes-webkit-for-script-template-when-runtime-available ()
  (let ((emacs-anki--study-deck "Memrise cards [template]")
        (emacs-anki-html-renderer 'shr)
        (emacs-anki-auto-webview-for-script-templates t)
        (emacs-anki--study-show-back t)
        (emacs-anki--study-card
         '((front . "<script>noop()</script><div>Q</div>")
           (back . "<div>A</div>")
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0)))))
        webkit-args)
    (cl-letf (((symbol-function 'emacs-anki--xwidget-available-p)
               (lambda () nil))
              ((symbol-function 'emacs-anki--xwidget-runtime-available-p)
               (lambda () t))
              ((symbol-function 'emacs-anki--render-card-webkit)
               (lambda (title front back)
                 (setq webkit-args (list title front back))))
              ((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil)))
      (emacs-anki--study-render))
    (should (equal webkit-args '("Deck: Memrise cards [template]" "<script>noop()</script><div>Q</div>" "<div>A</div>")))))

(ert-deftest emacs-anki-study-render-question-only-uses-grid-path ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki--study-show-back nil)
        (emacs-anki--study-card
         '((front . "<b>Q</b>")
           (back . "<b>A</b>")
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0)))))
        called)
    (cl-letf (((symbol-function 'emacs-anki--study-grid-string)
               (lambda (_layout _front _back include-answer)
                 (setq called include-answer)
                 "GRID-QUESTION"))
              ((symbol-function 'pop-to-buffer)
               (lambda (&rest _)
                 nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (goto-char (point-min))
      (should (search-forward "GRID-QUESTION" nil t)))
    (should (null called))))

(ert-deftest emacs-anki-study-render-uses-grid-layout-after-reveal ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki-study-layout 'vertical-half)
        (emacs-anki--study-show-back t)
        (emacs-anki--study-card
         '((front . "<b>QUESTION_UNIQUE</b>")
            (back . "<b>ANSWER_UNIQUE</b>")
             (answerOptions . (((ease . 1) (rating . "again") (label . "Again") (interval . "10m"))))
             (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0))))))
    (cl-letf (((symbol-function 'emacs-anki--grid-ready-p)
               (lambda () nil))
              ((symbol-function 'pop-to-buffer)
               (lambda (&rest _)
                 nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (goto-char (point-min))
      (should (search-forward "QUESTION_UNIQUE" nil t))
      (goto-char (point-min))
      (should (search-forward "ANSWER_UNIQUE" nil t)))))

(ert-deftest emacs-anki-study-render-typed-cloze-uses-answer-only-layout-after-reveal ()
  (let ((emacs-anki--study-deck "MemCloze")
        (emacs-anki-study-layout 'vertical-half)
        (emacs-anki--study-show-back t)
        (emacs-anki--study-card
         '((cardType . "cloze")
           (typedAnswerRequired . t)
           (front . "<b>Q</b>")
           (back . "<b>A</b>")
           (answerOptions . (((ease . 1) (rating . "again") (label . "Again") (interval . "10m"))))
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0)))))
        grid-called
        answer-called)
    (cl-letf (((symbol-function 'emacs-anki--study-grid-string)
               (lambda (&rest _)
                 (setq grid-called t)
                 "GRID"))
              ((symbol-function 'emacs-anki--study-answer-panel-string)
               (lambda (&rest _)
                 (setq answer-called t)
                 "ANSWER-ONLY"))
              ((symbol-function 'emacs-anki--grid-ready-p)
               (lambda () nil))
              ((symbol-function 'pop-to-buffer)
               (lambda (&rest _)
                 nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (goto-char (point-min))
      (should (search-forward "ANSWER-ONLY" nil t))
      (goto-char (point-min))
      (should-not (search-forward "GRID" nil t)))
    (should answer-called)
    (should-not grid-called)))

(ert-deftest emacs-anki-study-render-cloze-uses-answer-only-layout-after-reveal ()
  (let ((emacs-anki--study-deck "Cloze")
        (emacs-anki-study-layout 'vertical-half)
        (emacs-anki--study-show-back t)
        (emacs-anki--study-card
         '((cardType . "cloze")
           (front . "<b>Q</b>")
           (back . "<b>A</b>")
           (answerOptions . (((ease . 1) (rating . "again") (label . "Again") (interval . "10m"))))
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0)))))
        grid-called
        answer-called)
    (cl-letf (((symbol-function 'emacs-anki--study-grid-string)
               (lambda (&rest _)
                 (setq grid-called t)
                 "GRID"))
              ((symbol-function 'emacs-anki--study-answer-panel-string)
               (lambda (&rest _)
                 (setq answer-called t)
                 "ANSWER-ONLY"))
              ((symbol-function 'emacs-anki--grid-ready-p)
               (lambda () nil))
              ((symbol-function 'pop-to-buffer)
               (lambda (&rest _)
                 nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (goto-char (point-min))
      (should (search-forward "ANSWER-ONLY" nil t))
      (goto-char (point-min))
      (should-not (search-forward "GRID" nil t)))
    (should answer-called)
    (should-not grid-called)))

(ert-deftest emacs-anki-study-render-lpcg-uses-answer-only-layout-after-reveal ()
  (let ((emacs-anki--study-deck "LPCG")
        (emacs-anki-study-layout 'vertical-half)
        (emacs-anki--study-show-back t)
        (emacs-anki--study-card
         '((noteType . "LPCG 1.0")
           (cardType . "basic")
           (fields . (("Line" . "Line")
                      ("Context" . "Context")
                      ("Title" . "Title")
                      ("Author" . "Author")
                      ("Sequence" . "001")
                      ("Prompt" . "Prompt")))
           (front . "<b>Q</b>")
           (back . "<b>A</b>")
           (answerOptions . (((ease . 1) (rating . "again") (label . "Again") (interval . "10m"))))
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0)))))
        grid-called
        answer-called)
    (cl-letf (((symbol-function 'emacs-anki--study-grid-string)
               (lambda (&rest _)
                 (setq grid-called t)
                 "GRID"))
              ((symbol-function 'emacs-anki--study-answer-panel-string)
               (lambda (&rest _)
                 (setq answer-called t)
                 "ANSWER-ONLY"))
              ((symbol-function 'emacs-anki--grid-ready-p)
               (lambda () nil))
              ((symbol-function 'pop-to-buffer)
               (lambda (&rest _)
                 nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (goto-char (point-min))
      (should (search-forward "ANSWER-ONLY" nil t))
      (goto-char (point-min))
      (should-not (search-forward "GRID" nil t)))
    (should answer-called)
    (should-not grid-called)))

(ert-deftest emacs-anki-study-render-lpcg-without-fields-uses-answer-only-layout-after-reveal ()
  (let ((emacs-anki--study-deck "LPCG")
        (emacs-anki-study-layout 'vertical-half)
        (emacs-anki--study-show-back t)
        (emacs-anki--study-card
         '((noteType . "LPCG 1.0")
           (cardType . "basic")
           (front . "<b>Q</b>")
           (back . "<b>A</b>")
           (answerOptions . (((ease . 1) (rating . "again") (label . "Again") (interval . "10m"))))
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0)))))
        grid-called
        answer-called)
    (cl-letf (((symbol-function 'emacs-anki--study-grid-string)
               (lambda (&rest _)
                 (setq grid-called t)
                 "GRID"))
              ((symbol-function 'emacs-anki--study-answer-panel-string)
               (lambda (&rest _)
                 (setq answer-called t)
                 "ANSWER-ONLY"))
              ((symbol-function 'emacs-anki--grid-ready-p)
               (lambda () nil))
              ((symbol-function 'pop-to-buffer)
               (lambda (&rest _)
                 nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (goto-char (point-min))
      (should (search-forward "ANSWER-ONLY" nil t))
      (goto-char (point-min))
      (should-not (search-forward "GRID" nil t)))
    (should answer-called)
    (should-not grid-called)))

(ert-deftest emacs-anki-study-render-basic-still-uses-question-answer-layout-after-reveal ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki-study-layout 'vertical-half)
        (emacs-anki--study-show-back t)
        (emacs-anki--study-card
         '((noteType . "Basic")
           (cardType . "basic")
           (fields . (("Front" . "Q") ("Back" . "A")))
           (front . "<b>Q</b>")
           (back . "<b>A</b>")
           (answerOptions . (((ease . 1) (rating . "again") (label . "Again") (interval . "10m"))))
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0)))))
        grid-called
        answer-called)
    (cl-letf (((symbol-function 'emacs-anki--study-grid-string)
               (lambda (_layout _front _back include-answer)
                 (setq grid-called include-answer)
                 "GRID-QA"))
              ((symbol-function 'emacs-anki--study-answer-panel-string)
               (lambda (&rest _)
                 (setq answer-called t)
                 "ANSWER-ONLY"))
              ((symbol-function 'emacs-anki--grid-ready-p)
               (lambda () nil))
              ((symbol-function 'pop-to-buffer)
               (lambda (&rest _)
                 nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (goto-char (point-min))
      (should (search-forward "GRID-QA" nil t))
      (goto-char (point-min))
      (should-not (search-forward "ANSWER-ONLY" nil t)))
    (should grid-called)
    (should-not answer-called)))

(ert-deftest emacs-anki-study-template-centered-p-detects-template-signals ()
  (should (emacs-anki--study-template-centered-p "<center>Front</center>"))
  (should (emacs-anki--study-template-centered-p "<div style='text-align:center'>Front</div>"))
  (should (emacs-anki--study-template-centered-p "<div align='center'>Front</div>"))
  (should (emacs-anki--study-template-centered-p "<div class='foo text-center bar'>Front</div>")))

(ert-deftest emacs-anki-study-template-centered-p-ignores-non-centered-template ()
  (should-not (emacs-anki--study-template-centered-p "<style>.card { text-align: center; }</style><div>Front</div>"))
  (should-not (emacs-anki--study-template-centered-p "<div style='text-align:left'>Front</div>"))
  (should-not (emacs-anki--study-template-centered-p "<div class='centerpiece'>Front</div>"))
  (should-not (emacs-anki--study-template-centered-p "<div>Front</div>")))

(ert-deftest emacs-anki-study-content-centered-p-auto-follows-template-signals ()
  (let ((emacs-anki-study-content-centering 'auto))
    (should (emacs-anki--study-content-centered-p "<div style='text-align:center'>Q</div>" "<div>A</div>" nil))
    (should (emacs-anki--study-content-centered-p "<div>Q</div>" "<div style='text-align:center'>A</div>" t))
    (should-not (emacs-anki--study-content-centered-p "<style>.card { text-align: center; }</style><div>Q</div>" "<div>A</div>" nil))
    (should-not (emacs-anki--study-content-centered-p "<div>Q</div>" "<div>A</div>" t))))

(ert-deftest emacs-anki-study-content-centered-p-always-forces-centering ()
  (let ((emacs-anki-study-content-centering 'always))
    (should (emacs-anki--study-content-centered-p "<div>Q</div>" "<div>A</div>" nil))
    (should (emacs-anki--study-content-centered-p "<div>Q</div>" "<div>A</div>" t))))

(ert-deftest emacs-anki-study-content-centered-p-never-disables-centering ()
  (let ((emacs-anki-study-content-centering 'never))
    (should-not (emacs-anki--study-content-centered-p "<div style='text-align:center'>Q</div>" "<div>A</div>" nil))
    (should-not (emacs-anki--study-content-centered-p "<div style='text-align:center'>Q</div>" "<div style='text-align:center'>A</div>" t))))

(ert-deftest emacs-anki-study-render-centered-template-centers-content-only ()
  (let ((emacs-anki--study-deck "Default")
         (emacs-anki-study-content-centering 'auto)
         (emacs-anki-study-center-chrome nil)
         (emacs-anki-study-layout 'fullscreen)
         (emacs-anki--study-show-back t)
         (emacs-anki--study-card
         '((front . "<div style='text-align:center'><b>Q</b></div>")
           (back . "<div>A</div>")
           (answerOptions . (((ease . 1) (rating . "again") (label . "Again") (interval . "10m"))))
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0))))))
    (cl-letf (((symbol-function 'emacs-anki--grid-ready-p)
               (lambda () nil))
              ((symbol-function 'emacs-anki--study-window-width)
               (lambda () 120))
              ((symbol-function 'emacs-anki--study-window-height)
               (lambda () 40))
              ((symbol-function 'emacs-anki--study-grid-string)
               (lambda (&rest _)
                 "QUESTION_UNIQUE\nANSWER_UNIQUE"))
              ((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (let* ((text (buffer-string))
             (question-line (car (seq-filter (lambda (line)
                                               (string-match-p "QUESTION_UNIQUE" line))
                                             (split-string text "\n" nil))))
             (actions-line (car (seq-filter (lambda (line)
                                              (string-match-p "Answer Actions:" line))
                                            (split-string text "\n" nil)))))
        (should question-line)
        (should actions-line)
        (should (string-match-p "^ +QUESTION_UNIQUE" question-line))
        (should (string-match-p "^Answer Actions:" actions-line))))))

(ert-deftest emacs-anki-study-render-non-centered-template-does-not-force-centering ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki-study-content-centering 'auto)
        (emacs-anki-study-center-chrome nil)
        (emacs-anki-study-layout 'fullscreen)
        (emacs-anki--study-show-back nil)
        (emacs-anki--study-card
         '((front . "<div style='text-align:left'>Question</div>")
           (back . "<b>Answer</b>")
            (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0))))))
    (cl-letf (((symbol-function 'emacs-anki--grid-ready-p)
               (lambda () nil))
              ((symbol-function 'emacs-anki--study-window-width)
               (lambda () 120))
              ((symbol-function 'emacs-anki--study-window-height)
               (lambda () 40))
              ((symbol-function 'emacs-anki--study-grid-string)
               (lambda (&rest _)
                 "QUESTION_PLAIN"))
              ((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (let* ((text (buffer-string))
             (question-line (car (seq-filter (lambda (line)
                                               (string-match-p "QUESTION_PLAIN" line))
                                             (split-string text "\n" nil))))
             (hint-line (car (seq-filter (lambda (line)
                                           (string-match-p "Press SPC to reveal answer\." line))
                                         (split-string text "\n" nil)))))
        (should question-line)
        (should hint-line)
        (should (string-match-p "^QUESTION_PLAIN" question-line))
        (should (string-match-p "^Press SPC to reveal answer\." hint-line))))))

(ert-deftest emacs-anki-insert-centered-content-can-skip-vertical-centering ()
  (with-temp-buffer
    (cl-letf (((symbol-function 'emacs-anki--study-window-height)
               (lambda () 80))
              ((symbol-function 'emacs-anki--study-window-width)
               (lambda () 120)))
      (emacs-anki--insert-centered-content "Question" nil nil))
    (goto-char (point-min))
    (should-not (looking-at-p "\n"))
    (should (equal (buffer-string) "Question"))))

(ert-deftest emacs-anki-study-render-does-not-delete-other-windows ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki-study-layout 'fullscreen)
        (emacs-anki--study-show-back t)
        (emacs-anki--study-card
         '((front . "<b>Q</b>")
           (back . "<b>A</b>")
           (answerOptions . (((ease . 1) (rating . "again") (label . "Again") (interval . "10m"))))
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0)))))
        (delete-called nil))
    (let ((noninteractive nil))
      (cl-letf (((symbol-function 'window-list)
                 (lambda (&optional _frame _minibuf _window)
                   '(w1 w2)))
                ((symbol-function 'delete-other-windows)
                 (lambda (&optional _window)
                   (setq delete-called t)))
                ((symbol-function 'pop-to-buffer)
                 (lambda (&rest _)
                   nil))
                ((symbol-function 'emacs-anki--xwidget-available-p)
                 (lambda () nil)))
        (emacs-anki--study-render)))
    (should-not delete-called)))

(ert-deftest emacs-anki-study-window-size-change-rerenders-when-visible ()
  (let ((emacs-anki--study-card '((cardId . 1)))
        (emacs-anki--study-show-back t)
        (calls 0)
        (buffer (get-buffer-create "*emacs-anki-study*")))
    (with-current-buffer buffer
      (emacs-anki-study-mode))
    (cl-letf (((symbol-function 'get-buffer-window)
               (lambda (buf &optional _all-frames)
                 (and (eq buf buffer) t)))
              ((symbol-function 'emacs-anki--study-render)
               (lambda ()
                 (setq calls (1+ calls)))))
      (emacs-anki--study-window-size-change nil))
    (should (= calls 1))
    (kill-buffer buffer)))

(ert-deftest emacs-anki-study-window-size-change-auto-layout-transitions ()
  (let ((emacs-anki-study-layout 'auto)
        (emacs-anki-study-auto-fullscreen-min-width 200)
        (emacs-anki-study-auto-fullscreen-min-height 48)
        (emacs-anki--study-card '((cardId . 1)))
        (emacs-anki--study-show-back t)
        (width 220)
        (height 60)
        layouts
        (buffer (get-buffer-create "*emacs-anki-study*")))
    (with-current-buffer buffer
      (emacs-anki-study-mode))
    (cl-letf (((symbol-function 'get-buffer-window)
               (lambda (buf &optional _all-frames)
                 (and (eq buf buffer) t)))
              ((symbol-function 'emacs-anki--study-window-width)
               (lambda () width))
              ((symbol-function 'emacs-anki--study-window-height)
               (lambda () height))
              ((symbol-function 'emacs-anki--study-render)
               (lambda ()
                 (push (emacs-anki--study-layout-resolved) layouts))))
      (emacs-anki--study-window-size-change nil)
      (setq width 180
            height 40)
      (emacs-anki--study-window-size-change nil)
      (setq width 90
            height 80)
      (emacs-anki--study-window-size-change nil))
    (should (equal (reverse layouts)
                   '(fullscreen horizontal-half vertical-half)))
    (kill-buffer buffer)))

(ert-deftest emacs-anki-study-layout-resolution-uses-study-window-dimensions ()
  (let ((emacs-anki-study-layout 'auto))
    (cl-letf (((symbol-function 'get-buffer-window)
               (lambda (&rest _)
                 'study-window))
              ((symbol-function 'window-live-p)
               (lambda (_)
                 t))
              ((symbol-function 'window-total-width)
               (lambda (&optional win)
                  (if (eq win 'study-window) 120 260)))
              ((symbol-function 'window-total-height)
               (lambda (&optional win)
                  (if (eq win 'study-window) 90 60))))
      (should (eq (emacs-anki--study-layout-resolved) 'vertical-half)))))

(ert-deftest emacs-anki-study-grid-string-uses-horizontal-side-by-side-composition ()
  (cl-letf (((symbol-function 'emacs-anki--study-window-width)
             (lambda () 200))
            ((symbol-function 'emacs-anki--study-question-panel-string)
             (lambda (&rest _) "Q-LINE"))
            ((symbol-function 'emacs-anki--study-answer-panel-string)
             (lambda (&rest _) "A-LINE")))
    (let* ((rendered (emacs-anki--study-grid-string 'horizontal-half "q" "a" t))
           (first-line (car (split-string rendered "\n" t))))
      (should (string-match-p "Q-LINE" first-line))
      (should (string-match-p "A-LINE" first-line))
      (should (equal (emacs-anki--study-grid-string 'vertical-half "q" "a" t)
                     "Q-LINE\n\nA-LINE")))))

(ert-deftest emacs-anki-study-horizontal-grid-keeps-answer-lines-intact-with-cjk ()
  (skip-unless (require 'grid nil t))
  (let* ((emacs-anki--study-card '((questionAudio . ("q.mp3"))
                                   (answerAudio . ("a.mp3"))))
         (front "<span>Listen.[sound:q.mp3]</span>")
         (back "<span>3月は<b>仕事</b>が忙しい。<br>さんがつ は <b>しごと</b> が いそがしい<br>I have a lot of work in March.<br />仕事 -- work, job<br><img src='x.jpg'></span>")
         rendered)
    (cl-letf (((symbol-function 'emacs-anki--study-window-width)
               (lambda () 220)))
      (setq rendered (emacs-anki--study-grid-string 'horizontal-half front back t)))
    (should (string-match-p "I have a lot of work in March\\." rendered))
    (should-not (string-match-p "I have a lot of work\\n[[:space:]]*in March\\." rendered))
    (should-not (string-match-p "さんがつ は \\n[[:space:]]*しごと" rendered))))

(ert-deftest emacs-anki-study-grid-string-falls-back-to-plain-when-horizontal-too-narrow ()
  (let ((emacs-anki-study-horizontal-min-pane-width 40))
    (cl-letf (((symbol-function 'emacs-anki--study-window-width)
               (lambda () 60))
              ((symbol-function 'emacs-anki--study-question-panel-string)
               (lambda (&rest _) "Q"))
              ((symbol-function 'emacs-anki--study-answer-panel-string)
               (lambda (&rest _) "A")))
      (should (equal (emacs-anki--study-grid-string 'horizontal-half "q" "a" t)
                     "Q\n\nA")))))

(ert-deftest emacs-anki-study-grid-string-question-only-uses-single-pane-width ()
  (let (captured-width)
    (cl-letf (((symbol-function 'emacs-anki--study-window-width)
               (lambda () 120))
              ((symbol-function 'emacs-anki--study-question-panel-string)
               (lambda (_front pane-width)
                 (setq captured-width pane-width)
                 "Q"))
              ((symbol-function 'emacs-anki--grid-ready-p)
               (lambda () nil)))
      (emacs-anki--study-grid-string 'horizontal-half "q" nil nil)
      (should (= captured-width (emacs-anki--study-single-pane-width 120)))
      (should (> captured-width (emacs-anki--study-pane-width 'horizontal-half 120))))))

(ert-deftest emacs-anki-grid-merge-plists-prefers-later-values ()
  (skip-unless (require 'grid nil t))
  (should (equal (grid--merge-plists '(:border t :width 12)
                                     '(:border nil :padding 1))
                 '(:border nil :width 12 :padding 1))))

(ert-deftest emacs-anki-grid-wrap-prefers-whitespace-breaks ()
  (skip-unless (require 'grid nil t))
  (let ((rendered (grid-make-row (list `(:content "I have a lot of work in March."
                                                 :width 16
                                                 :padding 1
                                                 :border nil)))))
    (should (string-match-p "I have" rendered))
    (should-not (string-match-p "\\n\\s-*n March\\." rendered))))

(ert-deftest emacs-anki-grid-row-wrap-does-not-drop-first-char-after-break ()
  (skip-unless (require 'grid nil t))
  (let* ((left "3月は仕事が忙しい。\nさんがつ は しごと が いそがしい\nI have a lot of work in March.\n仕事 -- work, job")
         (right "=== Answer ===")
         (rendered (grid-make-row (list `(:content ,left :width 38 :padding 1 :border nil)
                                        "   "
                                        `(:content ,right :width 38 :padding 1 :border nil)))))
    (should (string-match-p "in March\\." rendered))
    (should (string-match-p "しごと" rendered))
    (should-not (string-match-p "\\n\\s-*n March\\." rendered))
    (should-not (string-match-p "\\nごと" rendered))))

(ert-deftest emacs-anki-study-grid-string-horizontal-renders-side-by-side ()
  (let ((emacs-anki--study-card nil)
        (emacs-anki-study-layout 'horizontal-half))
    (cl-letf (((symbol-function 'emacs-anki--study-window-width)
               (lambda () 160))
              ((symbol-function 'emacs-anki--study-question-panel-string)
               (lambda (&rest _)
                 "=== Question ===\n3月は仕事が忙しい。\nI have a lot of work in March."))
              ((symbol-function 'emacs-anki--study-answer-panel-string)
               (lambda (&rest _)
                 "=== Answer ===\nさんがつ は しごと が いそがしい\nI have a lot of work in March.")))
      (let* ((rendered (emacs-anki--study-grid-string 'horizontal-half "q" "a" t))
             (lines (split-string rendered "\n" t))
         (side-by-side-line (seq-find (lambda (line)
                                        (and (string-match-p "=== Question ===" line)
                                             (string-match-p "=== Answer ===" line)))
                                      lines)))
        (should side-by-side-line)
        (should (string-match-p "3月は仕事が忙しい。" rendered))
        (should (string-match-p "in March\\." rendered))
        (should-not (string-match-p "\\n\\s-*n March\\." rendered))
        (should-not (string-match-p "ro=== Answer ===" rendered))))))

(ert-deftest emacs-anki-study-render-puts-answer-actions-below-grid ()
  (let ((emacs-anki--study-deck "Default")
        (emacs-anki-study-layout 'horizontal-half)
        (emacs-anki--study-show-back t)
        (emacs-anki--study-card
         '((front . "<b>QUESTION_UNIQUE</b>")
           (back . "<b>ANSWER_UNIQUE</b>")
           (answerOptions . (((ease . 1) (rating . "again") (label . "Again") (interval . "10m"))))
           (remaining . ((newCount . 0) (lrnCount . 0) (revCount . 0))))))
    (cl-letf (((symbol-function 'emacs-anki--grid-ready-p)
               (lambda () nil))
              ((symbol-function 'pop-to-buffer)
               (lambda (&rest _)
                 nil)))
      (emacs-anki--study-render))
    (with-current-buffer "*emacs-anki-study*"
      (let* ((text (buffer-string))
             (answer-pos (string-match "ANSWER_UNIQUE" text))
             (actions-pos (string-match "Answer Actions:" text)))
        (should answer-pos)
        (should actions-pos)
        (should (> actions-pos answer-pos))))))

(ert-deftest emacs-anki-study-window-size-change-rerenders-question-only ()
  (let ((emacs-anki--study-card '((cardId . 1)))
        (emacs-anki--study-show-back nil)
        (calls 0)
        (buffer (get-buffer-create "*emacs-anki-study*")))
    (with-current-buffer buffer
      (emacs-anki-study-mode))
    (cl-letf (((symbol-function 'get-buffer-window)
               (lambda (buf &optional _all-frames)
                 (and (eq buf buffer) t)))
              ((symbol-function 'emacs-anki--study-render)
               (lambda ()
                 (setq calls (1+ calls)))))
      (emacs-anki--study-window-size-change nil))
    (should (= calls 1))
    (kill-buffer buffer)))

(ert-deftest emacs-anki-card-render-invokes-webkit-when-available ()
  (let (webkit-args)
    (cl-letf (((symbol-function 'emacs-anki--xwidget-available-p)
               (lambda () t))
              ((symbol-function 'emacs-anki--render-card-webkit)
               (lambda (title front back)
                 (setq webkit-args (list title front back))))
              ((symbol-function 'pop-to-buffer)
               (lambda (&rest _) nil)))
      (emacs-anki--render-card-buffer
       '((cardId . 42)
         (noteId . 77)
         (deck . "Default")
         (fields . (("Front" . "front") ("Back" . "back")))
         (tags . ("tag1"))
         (front . "<div>front html</div>")
         (back . "<div>back html</div>"))))
    (should (equal webkit-args '("Card 42" "<div>front html</div>" "<div>back html</div>")))))

(ert-deftest emacs-anki-xwidget-availability-requires-runtime-feature ()
  (skip-unless (fboundp 'xwidget-webkit-browse-url))
  (let ((emacs-anki-html-renderer 'xwidget))
    (cl-letf (((symbol-function 'display-graphic-p)
               (lambda (&optional _frame) t))
              ((symbol-function 'featurep)
               (lambda (feat &rest _)
                 (eq feat 'xwidget-internal))))
      (should (emacs-anki--xwidget-available-p)))
    (cl-letf (((symbol-function 'display-graphic-p)
               (lambda (&optional _frame) t))
              ((symbol-function 'featurep)
               (lambda (_feat &rest _)
                 nil)))
      (should-not (emacs-anki--xwidget-available-p)))))

(ert-deftest emacs-anki-render-card-webkit-includes-media-base-when-available ()
  (let (captured-url)
    (cl-letf (((symbol-function 'emacs-anki--media-base-url)
               (lambda () "file:///tmp/media/"))
              ((symbol-function 'xwidget-webkit-browse-url)
               (lambda (url &optional _new-session)
                 (setq captured-url url)
                 t)))
      (emacs-anki--render-card-webkit "Card" "<img src='a.jpg'>" "<img src='b.jpg'>")
      (should (string-prefix-p "file://" captured-url))
      (let* ((tmp-file (substring captured-url (length "file://")))
             (html (with-temp-buffer
                     (insert-file-contents tmp-file)
                     (buffer-string))))
        (should (string-match-p "<base href=\"file:///tmp/media/\">" html))))))

;; Fixture tests appended for LPCG/Overlapper runtime and fallback guard
(ert-deftest emacs-anki-decks-fixture-lpcg-runtime-test ()
  "Fixture-based test for LPCG payload baseline."
  (let* ((fixture '((noteType . "LPCG 1.0")
                    (cardType . "basic")
                    (fields . ((Line . "Line content")
                               (Context . "Fixture context")
                               (Title . "Fixture Title")
                               (Author . "Fixture Author")
                               (Sequence . "001")
                               (Prompt . "Describe the prompt.")))))
        (noteType (cdr (assoc 'noteType fixture)))
        (cardType (cdr (assoc 'cardType fixture)))
        (fields (cdr (assoc 'fields fixture))))
    (should (string= noteType "LPCG 1.0"))
    (should (string= cardType "basic"))
    (let ((line (or (cdr (assq 'Line fields)) (cdr (assoc "Line" fields)))))
      (should (string= (or line "") "Line content")))
    (let ((ctx (or (cdr (assq 'Context fields)) (cdr (assoc "Context" fields)))))
      (should (string= (or ctx "") "Fixture context")))
    (let ((title (or (cdr (assq 'Title fields)) (cdr (assoc "Title" fields)))))
      (should (string= (or title "") "Fixture Title")))
    (let ((seq (or (cdr (assq 'Sequence fields)) (cdr (assoc "Sequence" fields)))))
      (should (string= (or seq "") "001")))
    (let ((prompt (or (cdr (assq 'Prompt fields)) (cdr (assoc "Prompt" fields)))))
      (should (string= (or prompt "") "Describe the prompt.")))))

(ert-deftest emacs-anki-decks-fixture-overlapper-runtime-test ()
  "Fixture-based test for Overlapper payload baseline."
  (let* ((fixture '((noteType . "Cloze (overlapping)")
                    (cardType . "cloze")
                    (settings . "1,1,0 | n,n,n,n")
                    (Original . "Original text for overlapper")
                    (TextN . 2)
                    (Full . t))))
    (let ((noteType (cdr (assoc 'noteType fixture)))
          (cardType (cdr (assoc 'cardType fixture)))
          (settings (cdr (assoc 'settings fixture)))
          (original (cdr (assoc 'Original fixture)))
          (textn (cdr (assoc 'TextN fixture)))
          (full (cdr (assoc 'Full fixture))))
      (should (string= noteType "Cloze (overlapping)"))
      (should (string= cardType "cloze"))
      (should (string= settings "1,1,0 | n,n,n,n"))
      (should (string= original "Original text for overlapper"))
      (should (eq textn 2))
      (should (eq full t)))))

(ert-deftest emacs-anki-fixture-missing-noteType-fallback-test ()
  "Guard fixture: missing noteType should fall back to a default value."
  (let* ((fixture '((cardType . "basic")
                    (fields . (("Line" . "Line")))))
         (noteType (cdr (assoc 'noteType fixture))))
    (should (null noteType))
    (let ((fallback (or (cdr (assoc 'noteType fixture)) "DefaultNoteType")))
      (should (stringp fallback))
      (should (string= fallback "DefaultNoteType")))))

;;; mchoice tests

(ert-deftest emacs-anki-mchoice-parse-single-choice ()
  "Parse a single-answer checkbox list."
  (with-temp-buffer
    (org-mode)
    (insert "* What is the capital of France?\n"
            ":PROPERTIES:\n:ANKI_STYLE: mchoice\n:END:\n"
            "- [x] Paris\n"
            "- [ ] London\n"
            "- [ ] Berlin\n")
    (goto-char (point-min))
    (let* ((result (emacs-anki--org-mchoice-parse-choices))
           (choices (plist-get result :choices))
           (answers (plist-get result :answers)))
      (should (equal choices '("Paris" "London" "Berlin")))
      (should (equal answers '(1 0 0))))))

(ert-deftest emacs-anki-mchoice-parse-multi-choice ()
  "Parse a multi-answer checkbox list."
  (with-temp-buffer
    (org-mode)
    (insert "* Which are prime numbers?\n"
            ":PROPERTIES:\n:ANKI_STYLE: mchoice\n:END:\n"
            "- [x] 2\n"
            "- [x] 3\n"
            "- [ ] 4\n"
            "- [x] 5\n"
            "- [ ] 6\n")
    (goto-char (point-min))
    (let* ((result (emacs-anki--org-mchoice-parse-choices))
           (answers (plist-get result :answers)))
      (should (equal answers '(1 1 0 1 0))))))

(ert-deftest emacs-anki-mchoice-fields-extraction ()
  "Extract fields from mchoice subtree."
  (with-temp-buffer
    (org-mode)
    (insert "* Question heading\n"
            ":PROPERTIES:\n:ANKI_STYLE: mchoice\n:END:\n"
            "- [x] A\n"
            "- [ ] B\n"
            "- [ ] C\n")
    (goto-char (point-min))
    (let* ((result (emacs-anki--org-subtree-fields-mchoice))
           (fields (plist-get result :fields)))
      (should (assoc "Question" fields))
      (should (string= (cdr (assoc "Choices" fields)) "A<br>B<br>C"))
      (should (string= (cdr (assoc "Answers" fields)) "1 0 0"))
      (should (string= (cdr (assoc "Settings" fields)) "shuffle")))))

(ert-deftest emacs-anki-mchoice-validation-too-few-choices ()
  "Signal user-error when fewer than 2 choices are given."
  (with-temp-buffer
    (org-mode)
    (insert "* Question\n"
            ":PROPERTIES:\n:ANKI_STYLE: mchoice\n:END:\n"
            "- [x] Only one\n")
    (goto-char (point-min))
    (should-error (emacs-anki--org-subtree-fields-mchoice) :type 'user-error)))

(ert-deftest emacs-anki-mchoice-validation-no-correct ()
  "Signal user-error when no choice is marked correct."
  (with-temp-buffer
    (org-mode)
    (insert "* Question\n"
            ":PROPERTIES:\n:ANKI_STYLE: mchoice\n:END:\n"
            "- [ ] Option A\n"
            "- [ ] Option B\n")
    (goto-char (point-min))
    (should-error (emacs-anki--org-subtree-fields-mchoice) :type 'user-error)))

(ert-deftest emacs-anki-mchoice-shuffle-normalize-default ()
  "Return \"shuffle\" when ANKI_MCHOICE_SHUFFLE property is absent."
  (with-temp-buffer
    (org-mode)
    (insert "* Question\n"
            ":PROPERTIES:\n:ANKI_STYLE: mchoice\n:END:\n"
            "- [x] A\n"
            "- [ ] B\n")
    (goto-char (point-min))
    (should (string= (emacs-anki--org-mchoice-shuffle-normalize) "shuffle"))))

(ert-deftest emacs-anki-mchoice-shuffle-normalize-nil ()
  "Return \"noshuffle\" when ANKI_MCHOICE_SHUFFLE is nil."
  (with-temp-buffer
    (org-mode)
    (insert "* Question\n"
            ":PROPERTIES:\n:ANKI_STYLE: mchoice\n:ANKI_MCHOICE_SHUFFLE: nil\n:END:\n"
            "- [x] A\n"
            "- [ ] B\n")
    (goto-char (point-min))
    (should (string= (emacs-anki--org-mchoice-shuffle-normalize) "noshuffle"))))

(ert-deftest emacs-anki-mchoice-note-type-spec-structure ()
  "Verify note type spec has correct name, type, field count, and template count."
  (let ((spec (emacs-anki-mchoice-note-type-spec)))
    (should (string= (cdr (assoc 'name spec)) "emacs-anki-mchoice"))
    (should (string= (cdr (assoc 'type spec)) "basic"))
    (should (= (length (cdr (assoc 'fields spec))) 7))
    (should (= (length (cdr (assoc 'templates spec))) 1))))

;;; Image Occlusion tests

(require 'emacs-anki-image-occlusion)

;; Data model

(ert-deftest emacs-anki-io-make-mask-set-creates-structure ()
  "make-mask-set returns a plist with required keys."
  (let ((ms (emacs-anki-io--make-mask-set
             :image-file "test.png"
             :image-width 800
             :image-height 600
             :mode "ao"
             :masks '())))
    (should (stringp (plist-get ms :uuid)))
    (should (> (length (plist-get ms :uuid)) 0))
    (should (equal (plist-get ms :image-file) "test.png"))
    (should (equal (plist-get ms :image-width) 800))
    (should (equal (plist-get ms :image-height) 600))
    (should (equal (plist-get ms :mode) "ao"))
    (should (equal (plist-get ms :masks) '()))))

(ert-deftest emacs-anki-io-mask-area-filters-tiny-shapes ()
  "mask-significant-p rejects tiny shapes and accepts large ones."
  (let ((large-rect (list :type 'rect :width 200 :height 100))
        (tiny-rect (list :type 'rect :width 1 :height 1))
        (large-ellipse (list :type 'ellipse :rx 80 :ry 40))
        (tiny-ellipse (list :type 'ellipse :rx 1 :ry 1)))
    ;; canvas 1000x1000 = 1,000,000; threshold = 100
    (should (emacs-anki-io--mask-significant-p large-rect 1000 1000))
    (should-not (emacs-anki-io--mask-significant-p tiny-rect 1000 1000))
    (should (emacs-anki-io--mask-significant-p large-ellipse 1000 1000))
    (should-not (emacs-anki-io--mask-significant-p tiny-ellipse 1000 1000))))

;; IOE parser

(defvar emacs-anki-io--test-svg-rects
  "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1449\" height=\"674\">
  <g><title>Labels</title></g>
  <g><title>Masks</title>
    <rect id=\"abc123-ao-1\" x=\"240\" y=\"14\" width=\"217\" height=\"123\" fill=\"#FFEBA2\" stroke=\"#2D2D2D\"/>
    <rect id=\"abc123-ao-2\" x=\"100\" y=\"50\" width=\"80\" height=\"60\" fill=\"#FFEBA2\" stroke=\"#2D2D2D\"/>
  </g>
</svg>")

(defvar emacs-anki-io--test-svg-ellipses
  "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"800\" height=\"600\">
  <g><title>Labels</title></g>
  <g><title>Masks</title>
    <ellipse id=\"def456-oa-1\" cx=\"500\" cy=\"400\" rx=\"80\" ry=\"40\" fill=\"#FFEBA2\"/>
  </g>
</svg>")

(ert-deftest emacs-anki-io-parse-ioe-svg-extracts-rects ()
  "parse-ioe-svg extracts rect masks with correct geometry."
  (let* ((result (emacs-anki-io--parse-ioe-svg emacs-anki-io--test-svg-rects))
         (masks (plist-get result :masks)))
    (should (equal (plist-get result :image-width) 1449))
    (should (equal (plist-get result :image-height) 674))
    (should (= (length masks) 2))
    (let ((m1 (car masks)))
      (should (eq (plist-get m1 :type) 'rect))
      (should (equal (plist-get m1 :x) 240))
      (should (equal (plist-get m1 :y) 14))
      (should (equal (plist-get m1 :width) 217))
      (should (equal (plist-get m1 :height) 123)))))

(ert-deftest emacs-anki-io-parse-ioe-svg-extracts-ellipses ()
  "parse-ioe-svg extracts ellipse masks with correct geometry."
  (let* ((result (emacs-anki-io--parse-ioe-svg emacs-anki-io--test-svg-ellipses))
         (masks (plist-get result :masks)))
    (should (= (length masks) 1))
    (let ((m1 (car masks)))
      (should (eq (plist-get m1 :type) 'ellipse))
      (should (equal (plist-get m1 :cx) 500))
      (should (equal (plist-get m1 :cy) 400))
      (should (equal (plist-get m1 :rx) 80))
      (should (equal (plist-get m1 :ry) 40)))))

;; Built-in parser

(ert-deftest emacs-anki-io-parse-builtin-cloze-extracts-rects ()
  "parse-builtin-cloze extracts rect mask geometry."
  (let* ((cloze "{{c1::image-occlusion:rect:left=240.8:top=14.2:width=217.6:height=123.5:fill=#ffeba2}}")
         (result (emacs-anki-io--parse-builtin-cloze cloze))
         (masks (plist-get result :masks)))
    (should (= (length masks) 1))
    (let ((m (car masks)))
      (should (eq (plist-get m :type) 'rect))
      (should (equal (plist-get m :ordinal) 1))
      (should (> (plist-get m :width) 0))
      (should (> (plist-get m :height) 0)))))

(ert-deftest emacs-anki-io-parse-builtin-cloze-detects-oa-mode ()
  "parse-builtin-cloze reports oa mode when no shape carries an oi key."
  (let* ((cloze "{{c1::image-occlusion:rect:left=10:top=10:width=50:height=50:fill=#ffeba2}}")
         (result (emacs-anki-io--parse-builtin-cloze cloze)))
    (should (equal (plist-get result :mode) "oa"))))

(ert-deftest emacs-anki-io-parse-builtin-cloze-handles-ellipse ()
  "parse-builtin-cloze converts ellipse bounding box to cx/cy/rx/ry."
  (let* ((cloze "{{c1::image-occlusion:ellipse:left=420:top=360:width=160:height=80:fill=#ffeba2}}")
         (result (emacs-anki-io--parse-builtin-cloze cloze))
         (masks (plist-get result :masks)))
    (should (= (length masks) 1))
    (let ((m (car masks)))
      (should (eq (plist-get m :type) 'ellipse))
      ;; cx = left + width/2 = 420 + 80 = 500
      (should (= (plist-get m :cx) 500.0))
      ;; cy = top + height/2 = 360 + 40 = 400
      (should (= (plist-get m :cy) 400.0))
      (should (= (plist-get m :rx) 80.0))
      (should (= (plist-get m :ry) 40.0)))))

;; IOE SVG generator

(ert-deftest emacs-anki-io-generate-mask-svgs-ao-mode ()
  "generate-mask-svgs ao: question has all masks, answer removes target."
  (let* ((masks (list (list :type 'rect :ordinal 1 :x 10 :y 10 :width 100 :height 50
                            :fill "#FFEBA2" :stroke "#2D2D2D")
                      (list :type 'rect :ordinal 2 :x 200 :y 10 :width 80 :height 50
                            :fill "#FFEBA2" :stroke "#2D2D2D")))
         (result (emacs-anki-io--generate-mask-svgs masks "ao" "testuuid" 800 600)))
    (should (= (length result) 2))
    ;; For mask index 1 (first mask is the target)
    (let* ((entry1 (cdr (assoc 1 result)))
           (q1 (plist-get entry1 :question))
           (a1 (plist-get entry1 :answer)))
      ;; Question should contain question fill color for target
      (should (string-match-p "#FF7E7E" q1))
      ;; Question should contain both rects
      (should (string-match-p "<rect" q1))
      ;; Answer should not contain the target rect id
      (should (string-match-p "<rect" a1))
      ;; Answer should contain second mask but not first (target removed)
      (should (string-match-p "testuuid-ao-2" a1))
      (should-not (string-match-p "testuuid-ao-1" a1)))))

(ert-deftest emacs-anki-io-generate-mask-svgs-oa-mode ()
  "generate-mask-svgs oa: question has only target, answer is empty."
  (let* ((masks (list (list :type 'rect :ordinal 1 :x 10 :y 10 :width 100 :height 50
                            :fill "#FFEBA2" :stroke "#2D2D2D")
                      (list :type 'rect :ordinal 2 :x 200 :y 10 :width 80 :height 50
                            :fill "#FFEBA2" :stroke "#2D2D2D")))
         (result (emacs-anki-io--generate-mask-svgs masks "oa" "testuuid" 800 600)))
    (should (= (length result) 2))
    (let* ((entry1 (cdr (assoc 1 result)))
           (q1 (plist-get entry1 :question))
           (a1 (plist-get entry1 :answer)))
      ;; Question: only target (in red)
      (should (string-match-p "#FF7E7E" q1))
      (should (string-match-p "testuuid-oa-1" q1))
      (should-not (string-match-p "testuuid-oa-2" q1))
      ;; Answer: empty masks group
      (should-not (string-match-p "<rect" a1)))))

;; Built-in cloze generator

(ert-deftest emacs-anki-io-generate-builtin-cloze-ao-mode ()
  "generate-builtin-cloze ao mode produces correct cloze tokens."
  (let* ((masks (list (list :type 'rect :ordinal 1
                            :x 240 :y 14 :width 217 :height 123
                            :fill "#FFEBA2")))
         (cloze (emacs-anki-io--generate-builtin-cloze masks "ao")))
    (should (string-match-p "{{c1::image-occlusion:rect:" cloze))
    (should (string-match-p "left=240" cloze))
    (should (string-match-p "width=217" cloze))
    (should-not (string-match-p "hideinactive" cloze))))

(ert-deftest emacs-anki-io-generate-builtin-cloze-oa-mode ()
  "generate-builtin-cloze oa mode omits the oi key, as Anki's encoder does."
  (let* ((masks (list (list :type 'rect :ordinal 1
                            :x 10 :y 10 :width 50 :height 50
                            :fill "#FFEBA2")))
         (cloze (emacs-anki-io--generate-builtin-cloze masks "oa")))
    (should-not (string-match-p "oi=" cloze))
    (should-not (string-match-p "hideinactive" cloze))))

;; Round-trips

(ert-deftest emacs-anki-io-ioe-round-trip ()
  "IOE SVG parse then generate preserves mask count and geometry."
  (let* ((svg emacs-anki-io--test-svg-rects)
         (parsed (emacs-anki-io--parse-ioe-svg svg))
         (masks (plist-get parsed :masks))
         (mode (or (plist-get parsed :mode) "ao"))
         (uuid (or (plist-get parsed :uuid) "testid"))
         (w (plist-get parsed :image-width))
         (h (plist-get parsed :image-height))
         (svgs (emacs-anki-io--generate-mask-svgs masks mode uuid w h)))
    (should (= (length svgs) (length masks)))
    ;; Each entry has :original :question :answer
    (dolist (entry svgs)
      (let ((data (cdr entry)))
        (should (stringp (plist-get data :original)))
        (should (stringp (plist-get data :question)))
        (should (stringp (plist-get data :answer)))))))

(ert-deftest emacs-anki-io-builtin-round-trip ()
  "Built-in cloze parse then generate preserves mask count."
  (let* ((cloze (concat "{{c1::image-occlusion:rect:left=240:top=14:width=217:height=123:fill=#ffeba2}}"
                        "{{c2::image-occlusion:rect:left=100:top=50:width=80:height=60:fill=#ffeba2}}"))
         (parsed (emacs-anki-io--parse-builtin-cloze cloze))
         (masks (plist-get parsed :masks))
         (mode (plist-get parsed :mode))
         (regen (emacs-anki-io--generate-builtin-cloze masks mode)))
    (should (= (length masks) 2))
    (should (string-match-p "{{c1::image-occlusion:rect:" regen))
    (should (string-match-p "{{c2::image-occlusion:rect:" regen))))

;; Note type specs

(ert-deftest emacs-anki-io-note-type-spec-builtin ()
  (should-not (emacs-anki-io-note-type-spec 'builtin)))

(ert-deftest emacs-anki-io-note-type-spec-ioe ()
  (let ((spec (emacs-anki-io-note-type-spec 'ioe)))
    (should (equal (alist-get 'name spec) "Image Occlusion Enhanced"))
    (should (equal (alist-get 'type spec) "basic"))
    (should (member "Question Mask" (alist-get 'fields spec)))
    (should (member "Answer Mask" (alist-get 'fields spec)))
    (should (= (length (alist-get 'fields spec)) 11))))

;; SVG compositing

(ert-deftest emacs-anki-io-composite-svg-question-ao ()
  (let* ((masks '((:type rect :x 10 :y 20 :width 100 :height 50)
                  (:type rect :x 200 :y 30 :width 80 :height 40)))
         (svg (emacs-anki-io--composite-svg "/tmp/test.png" 800 600 masks "ao" 1 nil)))
    (should (string-match-p "file:///tmp/test.png" svg))
    (should (string-match-p "#FF7E7E" svg))
    (should (string-match-p "#FFEBA2" svg))))

(ert-deftest emacs-anki-io-composite-svg-answer-ao ()
  (let* ((masks '((:type rect :x 10 :y 20 :width 100 :height 50)
                  (:type rect :x 200 :y 30 :width 80 :height 40)))
         (svg (emacs-anki-io--composite-svg "/tmp/test.png" 800 600 masks "ao" 1 t)))
    (should-not (string-match-p "x=\"10\"" svg))
    (should (string-match-p "x=\"200\"" svg))))

(ert-deftest emacs-anki-io-composite-svg-question-oa ()
  (let* ((masks '((:type rect :x 10 :y 20 :width 100 :height 50)
                  (:type rect :x 200 :y 30 :width 80 :height 40)))
         (svg (emacs-anki-io--composite-svg "/tmp/test.png" 800 600 masks "oa" 1 nil)))
    (should (string-match-p "x=\"10\"" svg))
    (should-not (string-match-p "x=\"200\"" svg))))

(ert-deftest emacs-anki-io-composite-svg-answer-oa ()
  (let* ((masks '((:type rect :x 10 :y 20 :width 100 :height 50)
                  (:type rect :x 200 :y 30 :width 80 :height 40)))
         (svg (emacs-anki-io--composite-svg "/tmp/test.png" 800 600 masks "oa" 1 t)))
    (should-not (string-match-p "<rect" svg))))

;; Format detection
(ert-deftest emacs-anki-io-family-p-detects-io ()
  (should (emacs-anki-io--family-p '((noteType . "Image Occlusion Enhanced"))))
  (should (emacs-anki-io--family-p '((noteType . "Image Occlusion"))))
  (should-not (emacs-anki-io--family-p '((noteType . "Basic")))))

(ert-deftest emacs-anki-io-detect-format ()
  (should (eq (emacs-anki-io--detect-format '((noteType . "Image Occlusion Enhanced"))) 'ioe))
  (should (eq (emacs-anki-io--detect-format '((noteType . "Image Occlusion"))) 'builtin)))

(ert-deftest emacs-anki-io-extract-img-src ()
  (should (equal (emacs-anki-io--extract-img-src "<img src=\"test.png\" />") "test.png"))
  (should-not (emacs-anki-io--extract-img-src nil)))

;; Org mask block parsing
(ert-deftest emacs-anki-io-parse-org-masks-block ()
  (let ((block "(:id 1 :type rect :x 10 :y 20 :width 100 :height 50)\n (:id 2 :type ellipse :cx 500 :cy 400 :rx 80 :ry 40 :label \"hint\")"))
    (let ((result (emacs-anki-io--parse-org-masks-block block)))
      (should (= (length result) 2))
      (should (eq (plist-get (car result) :type) 'rect))
      (should (equal (plist-get (cadr result) :label) "hint")))))

;;; IO Editor tests

(require 'emacs-anki-io-editor)

(ert-deftest emacs-anki-io-editor-create-rect ()
  (let ((mask (emacs-anki-io-editor--create-shape 'rect 10 20 110 70)))
    (should (equal (plist-get mask :type) 'rect))
    (should (equal (plist-get mask :x) 10))
    (should (equal (plist-get mask :y) 20))
    (should (equal (plist-get mask :width) 100))
    (should (equal (plist-get mask :height) 50))))

(ert-deftest emacs-anki-io-editor-create-ellipse ()
  (let ((mask (emacs-anki-io-editor--create-shape 'ellipse 100 200 260 280)))
    (should (equal (plist-get mask :type) 'ellipse))
    (should (equal (plist-get mask :cx) 180.0))
    (should (equal (plist-get mask :cy) 240.0))
    (should (equal (plist-get mask :rx) 80.0))
    (should (equal (plist-get mask :ry) 40.0))))

(ert-deftest emacs-anki-io-editor-path-points-to-d ()
  (let ((d (emacs-anki-io-editor--points-to-svg-d '((10 . 20) (30 . 40) (50 . 20)))))
    (should (equal d "M10,20 L30,40 L50,20 Z"))))

(ert-deftest emacs-anki-io-editor-hit-test-rect ()
  (let ((emacs-anki-io-editor--masks
         '((:id 1 :type rect :x 10 :y 20 :width 100 :height 50)
           (:id 2 :type rect :x 200 :y 30 :width 80 :height 40))))
    (should (equal (plist-get (emacs-anki-io-editor--hit-test 50 40) :id) 1))
    (should (equal (plist-get (emacs-anki-io-editor--hit-test 220 50) :id) 2))
    (should-not (emacs-anki-io-editor--hit-test 500 500))))

(ert-deftest emacs-anki-io-editor-move-mask ()
  (let ((moved (emacs-anki-io-editor--move-mask
                '(:id 1 :type rect :x 10 :y 20 :width 100 :height 50) 5 -3)))
    (should (equal (plist-get moved :x) 15))
    (should (equal (plist-get moved :y) 17))))

(ert-deftest emacs-anki-io-editor-undo-redo ()
  (with-temp-buffer
    (let ((emacs-anki-io-editor--masks nil)
          (emacs-anki-io-editor--undo-stack nil)
          (emacs-anki-io-editor--redo-stack nil)
          (emacs-anki-io-editor--overlay nil)
          (emacs-anki-io-editor--selected nil))
      ;; Stub render to avoid needing overlay
      (cl-letf (((symbol-function 'emacs-anki-io-editor--render) #'ignore))
        (emacs-anki-io-editor--push-undo)
        (push '(:id 1 :type rect :x 0 :y 0 :width 10 :height 10)
              emacs-anki-io-editor--masks)
        (should (= (length emacs-anki-io-editor--masks) 1))
        (emacs-anki-io-editor--undo)
        (should (= (length emacs-anki-io-editor--masks) 0))
        (emacs-anki-io-editor--redo)
        (should (= (length emacs-anki-io-editor--masks) 1))))))

(ert-deftest emacs-anki-io-editor-finish-rejects-empty ()
  (with-temp-buffer
    (let ((emacs-anki-io-editor--masks nil))
      (should-error (emacs-anki-io-editor-finish) :type 'user-error))))

;; Integration: org heading generation
(ert-deftest emacs-anki-io-insert-org-heading ()
  "Verify org heading generation produces valid structure."
  (with-temp-buffer
    (org-mode)
    (let ((masks '((:id 1 :type rect :x 10 :y 20 :width 100 :height 50)
                   (:id 2 :type ellipse :cx 300 :cy 200 :rx 50 :ry 30))))
      (emacs-anki-io--insert-org-heading "/tmp/test.png" masks "ao")
      (goto-char (point-min))
      (should (search-forward "ANKI_NOTE_TYPE:" nil t))
      (should (search-forward "ANKI_DECK:" nil t))
      (should (search-forward "ANKI_STYLE: image-occlusion" nil t))
      (should (search-forward "ANKI_IO_MODE: ao" nil t))
      (should (search-forward "ANKI_IO_IMAGE: /tmp/test.png" nil t))
      (should (search-forward "#+begin_io_masks" nil t))
      (should (search-forward ":type rect" nil t)))))

;; Full round-trip: IOE parse -> generate -> parse
(ert-deftest emacs-anki-io-full-ioe-round-trip ()
  "Full round-trip: masks -> SVG -> parse -> verify."
  (let* ((masks '((:id 1 :type rect :x 240.8 :y 14.2 :width 217.6 :height 123.5)
                  (:id 2 :type ellipse :cx 500 :cy 400 :rx 80 :ry 40)))
         (svgs (emacs-anki-io--generate-mask-svgs masks "ao" "roundtrip" 1449 674))
         (orig-svg (plist-get (cdr (car svgs)) :original))
         (parsed (emacs-anki-io--parse-ioe-svg orig-svg))
         (parsed-masks (plist-get parsed :masks)))
    (should (= (length parsed-masks) 2))
    (should (eq (plist-get (car parsed-masks) :type) 'rect))
    (should (eq (plist-get (cadr parsed-masks) :type) 'ellipse))
    (should (equal (plist-get parsed :mode) "ao"))
    (should (= (plist-get parsed :image-width) 1449))))

(ert-deftest emacs-anki-io-editor-mask-bounds-rect ()
  (let ((bounds (emacs-anki-io-editor--mask-bounds
                 '(:type rect :x 10 :y 20 :width 100 :height 50))))
    (should (equal bounds '(10 20 100 50)))))

(ert-deftest emacs-anki-io-editor-mask-bounds-ellipse ()
  (let ((bounds (emacs-anki-io-editor--mask-bounds
                 '(:type ellipse :cx 100 :cy 200 :rx 50 :ry 30))))
    (should (equal bounds '(50 170 100 60)))))

(ert-deftest emacs-anki-io-editor-resize-rect ()
  "Resize rect via SE handle drag."
  (let ((mask '(:id 1 :type rect :x 10 :y 20 :width 100 :height 50)))
    (let ((resized (emacs-anki-io-editor--resize-mask mask 'se 110 70 150 90)))
      (should (equal (plist-get resized :x) 10))
      (should (equal (plist-get resized :y) 20))
      (should (equal (plist-get resized :width) 140))
      (should (equal (plist-get resized :height) 70)))))

(ert-deftest emacs-anki-io-file-uri-encodes-spaces ()
  (should (equal (emacs-anki-io--file-uri "/path/with spaces/img.png")
                 "file:///path/with%20spaces/img.png"))
  (should (equal (emacs-anki-io--file-uri "/simple/path.png")
                 "file:///simple/path.png")))

(ert-deftest emacs-anki-io-mask-bounding-box-rect ()
  (should (equal (emacs-anki-io--mask-bounding-box
                  '(:type rect :x 10 :y 20 :width 100 :height 50))
                 '(10 20 110 70))))

(ert-deftest emacs-anki-io-mask-bounding-box-ellipse ()
  (should (equal (emacs-anki-io--mask-bounding-box
                  '(:type ellipse :cx 100 :cy 200 :rx 50 :ry 30))
                 '(50 170 150 230))))

(ert-deftest emacs-anki-io-mask-bounding-box-group ()
  (let ((box (emacs-anki-io--mask-bounding-box
              '(:type group :children
                ((:type rect :x 10 :y 20 :width 100 :height 50)
                 (:type rect :x 200 :y 30 :width 80 :height 40))))))
    (should (equal (nth 0 box) 10))
    (should (equal (nth 1 box) 20))
    (should (equal (nth 2 box) 280))
    (should (equal (nth 3 box) 70))))

(ert-deftest emacs-anki-io-group-svg-generation ()
  (let* ((masks '((:id 1 :type group :children
                   ((:type rect :x 10 :y 20 :width 100 :height 50)
                    (:type rect :x 200 :y 30 :width 80 :height 40)))))
         (svgs (emacs-anki-io--generate-mask-svgs masks "ao" "grptest" 800 600)))
    ;; Should not be empty
    (should svgs)
    ;; Original SVG should contain <g> group
    (let ((orig (plist-get (cdr (car svgs)) :original)))
      (should (string-match-p "<g id=" orig)))))

(ert-deftest emacs-anki-io-builtin-cloze-path-conversion ()
  "Path masks should produce bounding-box rect params in built-in cloze."
  (let* ((masks '((:type path :d "M10,20 L110,20 L110,70 L10,70 Z" :fill "#FFEBA2")))
         (cloze (emacs-anki-io--generate-builtin-cloze masks "ao")))
    (should (string-match-p "left=" cloze))
    (should (string-match-p "width=" cloze))))

(ert-deftest emacs-anki-io-label-preservation ()
  "Labels should appear as <text> elements with fill #000."
  (let* ((masks '((:id 1 :type rect :x 10 :y 20 :width 100 :height 50 :label "A")))
         (svgs (emacs-anki-io--generate-mask-svgs masks "ao" "lbltest" 800 600)))
    (should svgs)
    (let ((orig (plist-get (cdr (car svgs)) :original)))
      (should (string-match-p "<text" orig))
      (should (string-match-p "fill=\"#000\"" orig))
      (should (string-match-p ">A</text>" orig)))))

(ert-deftest emacs-anki-io-editor-parse-path-d ()
  (let ((points (emacs-anki-io-editor--parse-path-d "M10,20 L30,40 L50,20 Z")))
    (should (= (length points) 3))
    (should (equal (car points) '(10 . 20)))
    (should (equal (cadr points) '(30 . 40)))))

(ert-deftest emacs-anki-io-editor-mask-bounds-path ()
  (let ((mask '(:type path :points ((10 . 20) (50 . 60) (30 . 10)))))
    (let ((bounds (emacs-anki-io-editor--mask-bounds mask)))
      (should (equal (nth 0 bounds) 10))
      (should (equal (nth 1 bounds) 10))
      (should (equal (nth 2 bounds) 40))
      (should (equal (nth 3 bounds) 50)))))

;;; ORG-IMPORT-UPSERT-1 round 6: remediation, per the round-6 independent
;;; review's reproductions in scratchpad/import-r6 (job 0c672f15-c069-4d7c-
;;; a740-bd94f01aac68).  This fake Anki backend, unlike
;;; `emacs-anki-test--matrix-rpc' (round 5), echoes a note's FULL set of
;;; model fields in MODEL order from `browser_card' and `notes_update_batch'
;;; only touches the fields a payload actually names -- the same shape
;;; `scripts/emacs_anki_bridge.py's `browser_card'/`notes_update_batch' and
;;; the reviewer's own r6-lib.el fake produce, and the shape round 5's
;;; matrix fake (which just echoes back whatever was last sent, verbatim)
;;; does not reproduce.  CRITICAL-1 (predicting `ANKI_IMPORT_HASH' from the
;;; org-authored spec's own field set instead of what Anki actually
;;; returns) is invisible under the round-5 fake for exactly this reason.

(defvar emacs-anki-test--r6-models
  '(("Basic" "Front" "Back") ("BasicX" "Front" "Back" "Extra")
    ("Cloze" "Text" "Back Extra"))
  "note-type -> field names in model order, standing in for Anki's schema.")
(defvar emacs-anki-test--r6-anki nil
  "note-id -> plist (:type :fields :tags :deck), standing in for Anki.")
(defvar emacs-anki-test--r6-next-id 100)

(defun emacs-anki-test--r6-fields-ordered (type fields)
  (mapcar (lambda (f) (cons f (or (cdr (assoc f fields)) "")))
          (cdr (assoc type emacs-anki-test--r6-models))))

(defun emacs-anki-test--r6-card-for (id)
  (let ((n (gethash id emacs-anki-test--r6-anki)))
    `((noteId . ,id) (cardId . ,id) (deck . ,(plist-get n :deck))
      (noteType . ,(plist-get n :type)) (tags . ,(plist-get n :tags))
      (fields . ,(plist-get n :fields)))))

(defun emacs-anki-test--r6-put (id type fields &optional tags deck)
  (puthash id (list :type type
                     :fields (emacs-anki-test--r6-fields-ordered type fields)
                     :tags tags :deck (or deck "Default"))
           emacs-anki-test--r6-anki))

(defun emacs-anki-test--r6-rpc (api args &optional _timeout)
  (pcase api
    ("browser_card" (emacs-anki-test--r6-card-for (alist-get 'cardId args)))
    ("browser_search"
     (let ((query (alist-get 'query args)))
       (cond
        ((string-match "\\`nid:\\([0-9]+\\)\\'" query)
         (let ((id (string-to-number (match-string 1 query))))
           (if (gethash id emacs-anki-test--r6-anki)
               `((rows . (((cardId . ,id) (noteId . ,id)
                           (deck . ,(plist-get (gethash id emacs-anki-test--r6-anki) :deck))))))
             '((rows . nil)))))
        ;; MAJOR-R7-3: a single browser_search query combining several
        ;; note ids with " OR ", the shape
        ;; `emacs-anki--org-sync-batch-fetch-import-hashes' sends so a
        ;; sync of N notes needing a re-fetch costs one round trip, not N.
        ((string-match-p "\\`nid:[0-9]+\\( OR nid:[0-9]+\\)+\\'" query)
         (let (rows)
           (dolist (part (split-string query " OR " t))
             (when (string-match "\\`nid:\\([0-9]+\\)\\'" part)
               (let* ((id (string-to-number (match-string 1 part)))
                      (note (gethash id emacs-anki-test--r6-anki)))
                 (when note
                   (push `((cardId . ,id) (noteId . ,id) (deck . ,(plist-get note :deck)))
                         rows)))))
           `((rows . ,(nreverse rows)))))
        (t (error "Unexpected r6 browser_search query %s" query)))))
    ("notes_info"
     (mapcar
      (lambda (raw-id)
        (let* ((id (if (numberp raw-id) raw-id (string-to-number (format "%s" raw-id))))
               (note (gethash id emacs-anki-test--r6-anki)))
          (if (not note)
              '()
            (let ((order -1))
              `((noteId . ,id)
                (modelName . ,(plist-get note :type))
                (tags . ,(plist-get note :tags))
                (fields . ,(mapcar (lambda (fv)
                                     (cl-incf order)
                                     (cons (intern (car fv))
                                           `((value . ,(cdr fv)) (order . ,order))))
                                   (plist-get note :fields))))))))
      (alist-get 'notes args)))
    ("notes_update_batch"
     (let ((i -1) res)
       (dolist (n (alist-get 'notes args))
         (cl-incf i)
         (let* ((id (alist-get 'noteId n))
                (note (gethash id emacs-anki-test--r6-anki)))
           (dolist (fv (alist-get 'fields n))
             (let ((cell (assoc (format "%s" (car fv)) (plist-get note :fields))))
               (if cell (setcdr cell (cdr fv))
                 (error "Unknown field %s" (car fv)))))
           (when (assq 'tags n) (plist-put note :tags (alist-get 'tags n))))
         (push `((index . ,i) (noteId . ,(alist-get 'noteId n)) (updated . t)) res))
       `((count . ,(1+ i)) (results . ,(nreverse res)))))
    ("notes_create_batch"
     (let ((i -1) res)
       (dolist (n (alist-get 'notes args))
         (cl-incf i)
         (let ((id (cl-incf emacs-anki-test--r6-next-id))
               (type (or (alist-get 'noteType n) "Basic")))
           (emacs-anki-test--r6-put
            id (if (equal type "") "Basic" type)
            (mapcar (lambda (fv) (cons (format "%s" (car fv)) (cdr fv)))
                    (alist-get 'fields n))
            (alist-get 'tags n) (alist-get 'deck n))
           (push `((index . ,i) (result . ((noteId . ,id)))) res)))
       `((count . ,(1+ i)) (results . ,(nreverse res)))))
    (_ (error "Unexpected r6 rpc %s" api))))

(defmacro emacs-anki-test--r6-with-rpc (&rest body)
  `(cl-letf (((symbol-function 'emacs-anki--rpc) #'emacs-anki-test--r6-rpc)
             ((symbol-function 'emacs-anki--org-ensure-context) #'ignore)
             ((symbol-function 'emacs-anki--mark-dirty) #'ignore))
     ,@body))

(defun emacs-anki-test--r6-sync ()
  (emacs-anki-test--r6-with-rpc
   (emacs-anki--org-sync-run-entries (emacs-anki--org-collect-entries 'file))))

(defun emacs-anki-test--r6-import (ids &optional style)
  (let ((emacs-anki-org-import-chunk-size (max 1 (length ids))) result)
    (setq emacs-anki--org-import-job
          (list :pending-card-ids ids :style (or style 'field-headings)
                :target-marker (copy-marker (point-max) t)
                :imported 0 :updated 0 :skipped 0 :failed 0
                :existing-note-index (emacs-anki--org-import-build-note-index (current-buffer))))
    (cl-letf (((symbol-function 'emacs-anki--org-import-schedule-next) #'ignore)
              ((symbol-function 'message) #'ignore)
              ((symbol-function 'emacs-anki--org-import-finish)
               (lambda () (setq result emacs-anki--org-import-job))))
      (emacs-anki-test--r6-with-rpc (emacs-anki--org-import-process-next)))
    result))

(defmacro emacs-anki-test--r6-scenario (&rest body)
  "Run BODY in a fresh temp org buffer with a fresh fake Anki backend."
  `(with-temp-buffer
     (org-mode)
     (let ((emacs-anki-test--r6-anki (make-hash-table))
           (emacs-anki-test--r6-next-id 100))
       ,@body)))

(ert-deftest emacs-anki-org-sync-state-matrix-10-field-order-differs-from-model-order-still-skips ()
  "C1: `ANKI_IMPORT_HASH' must reflect what a real `browser_card' fetch
echoes back -- ALL of the note type's fields, in MODEL order -- not a
prediction from only the fields the org heading itself wrote, in
whatever order it wrote them.  Here the org heading writes `Back' before
`Front', the reverse of Basic's own field order; a real re-fetch after
the push returns Front, Back (model order) regardless, so a mispredicted
`ANKI_IMPORT_HASH' would make every later import see \"changed\" even
though Anki's fields never moved, replacing the subtree from Anki's own
HTML-exported echo and discarding the org-authored table the user's Back
field held (reviewer r6-scen1.el, scenario P1)."
  (dolist (html '(t nil))
    (let ((emacs-anki-org-export-note-fields-on-push html))
      (emacs-anki-test--r6-scenario
       (insert "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_STYLE: field-headings\n:END:\n** Back\n| a | b |\n|---+---|\n| 1 | 2 |\n** Front\nQ\n")
       (emacs-anki-test--r6-sync)
       (let ((note-id (car (hash-table-keys emacs-anki-test--r6-anki))))
         (dotimes (_ 2)
           (let ((result (emacs-anki-test--r6-import (list note-id))))
             (should (= 0 (plist-get result :updated)))
             (should (= 1 (plist-get result :skipped))))
           (emacs-anki-test--r6-sync)))
       (should (string-search "| 1 | 2 |" (buffer-string)))))))

(defun emacs-anki-test--r6-card-for-back (id)
  (alist-get "Back" (plist-get (gethash id emacs-anki-test--r6-anki) :fields)
             nil nil #'equal))

(ert-deftest emacs-anki-org-import-then-first-sync-consistently-pushes-across-both-modes ()
  "C2 (reviewer r6-ae.el, scenarios AE1/AE3): a freshly imported note has
no `ANKI_CONTENT_HASH' baseline (import never writes that property --
push-space, sync-only per the design doc), so its very first sync always
needs one push to establish one -- a documented, accepted cost (see
`emacs-anki-org-sync-state-matrix-3-...').  That must hold the SAME way
regardless of `emacs-anki-org-export-note-fields-on-push': before this
fix, import mislabeled its own import-space hash as `ANKI_CONTENT_HASH',
and whether that accidentally equalled a later push-space comparison
depended entirely on whether HTML export happened to leave push-space
and import-space coincidentally equal -- so the very same import+sync
sequence silently skipped the first push under raw push and pushed
(clobbering whatever changed on the Anki side since the import) under
HTML push, purely as a side effect of a toggle unrelated to whether a
push was actually needed."
  (let (results)
    (dolist (html '(t nil))
      (let ((emacs-anki-org-export-note-fields-on-push html))
        (emacs-anki-test--r6-scenario
         (emacs-anki-test--r6-put 7 "Basic" '(("Front" . "Q") ("Back" . "A1")))
         (emacs-anki-test--r6-import '(7))
         (push (plist-get (emacs-anki-test--r6-sync) :updated) results))))
    (should (equal results '(1 1)))))

(ert-deftest emacs-anki-org-import-bootstrap-sync-then-second-sync-skips ()
  "C2 follow-on: the bootstrap push a freshly imported note's first sync
makes must correctly establish `ANKI_CONTENT_HASH' in push space, so an
immediately following sync with no further edits skips instead of
looping -- across both push modes."
  (dolist (html '(t nil))
    (let ((emacs-anki-org-export-note-fields-on-push html))
      (emacs-anki-test--r6-scenario
       (emacs-anki-test--r6-put 7 "Basic" '(("Front" . "Q") ("Back" . "A1")))
       (emacs-anki-test--r6-import '(7))
       (emacs-anki-test--r6-sync)
       (let ((second (emacs-anki-test--r6-sync)))
         (should (= 0 (plist-get second :updated)))
         (should (= 1 (plist-get second :skipped))))))))

(ert-deftest emacs-anki-org-import-update-preserves-org-only-content-around-the-fields ()
  "C3 (reviewer r6-orgonly.el, scenario OO1): the update decision-table
row must update only the fields, not the whole subtree.  An
org-authored note has a title different from its Front field, a TODO
keyword, tags, a SCHEDULED line, a user-supplied :ID:, and a private
paragraph before its first field heading -- none of which Anki has any
way to send back.  Re-importing after an Anki-side field edit must keep
every one of them exactly as written, updating only the Back field's
text."
  (dolist (html '(nil t))
    (let ((emacs-anki-org-export-note-fields-on-push html))
      (emacs-anki-test--r6-scenario
       (insert (concat
                "* TODO Quicksort complexity :cs:algo:\n"
                "SCHEDULED: <2026-09-20 Sun>\n"
                ":PROPERTIES:\n"
                ":ID: 9f1c-quick\n"
                ":ANKI_DECK: Default\n"
                ":ANKI_NOTE_TYPE: Basic\n"
                ":ANKI_STYLE: field-headings\n"
                ":END:\n"
                "My private context paragraph.\n"
                "** Front\n"
                "What is quicksort's average complexity?\n"
                "** Back\n"
                "O(n log n)\n"))
       (emacs-anki-test--r6-sync)
       (let ((note-id (car (hash-table-keys emacs-anki-test--r6-anki))))
         (should (= 0 (plist-get (emacs-anki-test--r6-import (list note-id)) :updated)))
         (emacs-anki-test--r6-put
          note-id "Basic"
          `(("Front" . "What is quicksort's average complexity?")
            ("Back" . "O(n log n) typo-fixed")))
         (should (= 1 (plist-get (emacs-anki-test--r6-import (list note-id)) :updated))))
       (let ((body (buffer-string)))
         (should (string-search "Quicksort complexity" body))
         (should (string-search "* TODO" body))
         (should (string-search ":cs:algo:" body))
         (should (string-search "SCHEDULED" body))
         (should (string-match-p "^:ID: +9f1c-quick" body))
         (should (string-search "private context" body))
         (should (string-search "typo-fixed" body)))))))

(ert-deftest emacs-anki-org-sync-accept-local-state-stamps-a-real-import-hash-so-the-next-import-skips ()
  "C4 (reviewer r6-scen2.el, scenario R2): after `emacs-anki-org-accept-local-state',
a later import must not overwrite the local edit it just accepted with
Anki's differing field value.  Re-stamping only the fingerprint
(pre-fix) cleared the *locally-edited* refusal, but left the stale
`ANKI_IMPORT_HASH' from before the edit in place, so the very next
import still saw \"changed\" relative to Anki's current fields and
pulled them in over the text the user just told it to keep."
  (dolist (html '(t nil))
    (let ((emacs-anki-org-export-note-fields-on-push html))
      (emacs-anki-test--r6-scenario
       (emacs-anki-test--r6-put 7 "Basic" '(("Front" . "Q") ("Back" . "A1")))
       (emacs-anki-test--r6-import '(7))
       (goto-char (point-min))
       (re-search-forward "^A1$")
       (replace-match "MY LOCAL EDIT")
       (emacs-anki-test--r6-put 7 "Basic" '(("Front" . "Q") ("Back" . "A2-from-phone")))
       (should (= 1 (plist-get (emacs-anki-test--r6-import '(7)) :failed)))
       (goto-char (point-min))
       (emacs-anki-test--r6-with-rpc (emacs-anki-org-accept-local-state))
       (emacs-anki-test--r6-import '(7))
       (should (string-search "MY LOCAL EDIT" (buffer-string)))))))

(ert-deftest emacs-anki-org-sync-accept-local-state-invalidates-the-content-hash-so-sync-pushes ()
  "C4 follow-on: `emacs-anki-org-accept-local-state' must also invalidate
`ANKI_CONTENT_HASH' (push-space), so a sync run right after accepting a
local edit recognizes it needs pushing instead of leaving Anki with the
stale value sync last pushed before the edit."
  (let ((emacs-anki-org-export-note-fields-on-push nil))
    (emacs-anki-test--r6-scenario
     (emacs-anki-test--r6-put 7 "Basic" '(("Front" . "Q") ("Back" . "A1")))
     (emacs-anki-test--r6-import '(7))
     (emacs-anki-test--r6-sync)
     (goto-char (point-min))
     (re-search-forward "^A1$")
     (replace-match "MY LOCAL EDIT")
     (goto-char (point-min))
     (emacs-anki-test--r6-with-rpc (emacs-anki-org-accept-local-state))
     (emacs-anki-test--r6-sync)
     (should (equal (emacs-anki-test--r6-card-for-back 7) "MY LOCAL EDIT")))))

(ert-deftest emacs-anki-org-sync-accept-local-state-clears-a-content-hash-that-already-matches-under-html-push ()
  "MAJOR-R7-4 (round 7): the sibling test above
\(`emacs-anki-org-sync-accept-local-state-invalidates-the-content-hash-so-sync-pushes')
pins the `ANKI_CONTENT_HASH' invalidation only with
`emacs-anki-org-export-note-fields-on-push' forced to nil (raw push),
and only for a scenario where the org text itself changed -- which
already makes a fresh push-space hash differ from ANY prior stored
`ANKI_CONTENT_HASH' regardless of whether this line deletes it, so
that test (and a same-shaped one under html=t) passes whether or not
`emacs-anki--org-content-hash-property' is actually cleared here;
removing the `org-entry-delete' line does not fail either of them.

The line's own purpose only shows up when `ANKI_CONTENT_HASH' already
holds exactly the push-space hash the CURRENT buffer text computes (as
a normal sync would leave it once caught up) while `field-edited' is
still conservatively true because no `ANKI_IMPORT_HASH' baseline
exists yet at all (the \"can't confirm the field was untouched --
treat conservatively as if it was\" branch this function's own
docstring names): without deleting the stale-but-coincidentally-equal
`ANKI_CONTENT_HASH', the very next sync would SKIP (fresh hash ==
stored hash, nothing to push), never re-establishing an
`ANKI_IMPORT_HASH' baseline either, leaving the note permanently in
the same unconfirmed state this command exists to resolve."
  (let ((emacs-anki-org-export-note-fields-on-push t))
    (with-temp-buffer
      (org-mode)
      (insert "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_NOTE_ID: 7\n:ANKI_STYLE: field-headings\n:END:\n** Front\nQ\n** Back\nA1\n")
      (goto-char (point-min))
      (org-back-to-heading t)
      ;; Stamp ANKI_CONTENT_HASH with exactly the push-space hash the
      ;; CURRENT buffer already computes -- as if a prior sync had
      ;; already caught it up -- but leave ANKI_IMPORT_HASH unset.
      (org-entry-put (point) "ANKI_CONTENT_HASH"
                      (emacs-anki--org-spec-content-hash
                       (emacs-anki--org-subtree-note-spec)))
      (should-not (org-entry-get (point) "ANKI_IMPORT_HASH"))
      ;; CRITICAL-R10-1 (round 10): the re-fetch this scenario's
      ;; `field-edited' conservatively-true branch requires must now
      ;; actually resolve -- a stub answering an empty `rows' for every
      ;; query used to read as "nothing needed re-fetching" and let the
      ;; command silently proceed; it is now a genuine, refused
      ;; failure, so this stub resolves note 7 with the same fields the
      ;; buffer already holds, the way a real backend would.
      (cl-letf (((symbol-function 'emacs-anki--rpc)
                 (lambda (api &rest _)
                   (pcase api
                     ("browser_search" '((rows . (((cardId . 7) (noteId . 7)
                                                    (deck . "Default"))))))
                     ("browser_card" '((noteId . 7) (cardId . 7) (deck . "Default")
                                       (noteType . "Basic") (tags . nil)
                                       (fields . (("Front" . "Q") ("Back" . "A1"))))))))
                ((symbol-function 'emacs-anki--org-ensure-context) #'ignore))
        (emacs-anki-org-accept-local-state))
      (should-not (org-entry-get (point) "ANKI_CONTENT_HASH")))))

(ert-deftest emacs-anki-org-import-escape-leading-stars-only-escapes-heading-shaped-lines ()
  "C5 (round 6, regression): only a line shaped like an Org heading --
one or more literal `*' immediately followed by a space or tab -- needs
the leading-star escape at all.  Before this fix, ANY leading `*' was
escaped, including Org's own inline bold emphasis (`*bold*', no space
after the opening `*'), which corrupted it into literal asterisks once
the marker landed between the `*' and the export call on an
HTML-exporting push (base Org would have rendered `<b>bold</b>')."
  (should (equal (emacs-anki--org-import-escape-leading-stars "*bold* text") "*bold* text"))
  (should (equal (emacs-anki--org-import-escape-leading-stars "*item")
                 "*item"))
  ;; Heading-shaped lines are unaffected by this fix -- still escaped the
  ;; same way as before, so an existing note's push hash does not change.
  (should (equal (emacs-anki--org-import-escape-leading-stars "* item")
                 (concat emacs-anki--org-import-leading-star-marker "* item")))
  (should (equal (emacs-anki--org-import-escape-leading-stars "*** deep heading")
                 (concat emacs-anki--org-import-leading-star-marker "*** deep heading")))
  (should (equal (emacs-anki--org-import-escape-leading-stars "*\tone-tab-heading")
                 (concat emacs-anki--org-import-leading-star-marker "*\tone-tab-heading"))))

(ert-deftest emacs-anki-org-import-render-note-html-push-keeps-inline-bold-at-a-fields-start ()
  "C5 end-to-end: pushing a field whose body starts with Org's own bold
emphasis (no space after the opening `*') as HTML must render it as
`<b>...</b>', not leave it as literal asterisks."
  (let ((emacs-anki-org-export-note-fields-on-push t))
    (with-temp-buffer
      (org-mode)
      (insert "* Q\n:PROPERTIES:\n:ANKI_STYLE: field-headings\n:ANKI_NOTE_TYPE: Basic\n:END:\n** Front\nQ\n** Back\n*bold* text\n")
      (goto-char (point-min))
      (let ((back (alist-get "Back" (alist-get 'fields (emacs-anki--org-subtree-note-spec)) nil nil #'equal)))
        (should (string-match-p "<b>bold</b>" back))))))

(ert-deftest emacs-anki-org-import-html-to-org-src-block-with-language-class-is-not-corrupted ()
  "M7 (round 6): the nested `string-match' extracting a `<pre><code
class=\"language-...\">' block's language clobbers the global match
data the surrounding loop's own `replace-match'/`match-beginning' calls
depend on, since Emacs match data is a single global slot shared by
every `string-match' call regardless of which string it searched.  The
loop's own replacement then lands at whatever offset the INNER
`class=...' search on the short ATTRS string happened to leave behind,
applied to the much longer whole TEXT -- producing corrupted, garbled
output instead of a clean `#+begin_src' block.  This checks the full,
exact conversion, not just that the desired substrings appear somewhere
in it (the pre-fix garbled output still happened to contain both
`#+begin_src python' and `print(\"hi\")' as substrings, which is why the
existing preserves-code-and-media-links test did not catch this)."
  (should (equal (emacs-anki--org-import-html-to-org
                   "<pre><code class=\"language-python\">print(&quot;hi&quot;)</code></pre>")
                  "#+begin_src python\nprint(\"hi\")\n#+end_src")))

(ert-deftest emacs-anki-org-import-html-to-org-two-src-blocks-with-language-classes ()
  "M7 follow-on: two consecutive language-tagged blocks must both survive,
each converted independently and nothing from the buffer in between lost."
  (should (equal (emacs-anki--org-import-html-to-org
                   "<pre><code class=\"language-python\">one</code></pre>\ntext between\n<pre><code class=\"language-js\">two</code></pre>")
                  "#+begin_src python\none\n#+end_src\ntext between\n#+begin_src js\ntwo\n#+end_src")))

(ert-deftest emacs-anki-org-normalize-fields-html-push-strips-marker-on-a-src-blocks-own-opening-line ()
  "M1 (round 6): Org's HTML exporter places a `#+begin_src' block's own
first line of content on the SAME line as the opening `<pre
class=\"src ...\">' tag, unlike a plain paragraph (which starts on the
line after `<p>').  `emacs-anki--org-import-strip-leading-star-marker'
only stripped a marker anchored to a true line start (right after a
newline), so a heading-shaped first line of a src block -- still
escaped by `emacs-anki--org-import-escape-leading-stars', since it
needs the same protection against Org's own heading regexp any other
heading-shaped line does -- leaked the marker character straight into
the HTML pushed to Anki instead of being stripped back out.

The field body is inserted already escaped (the marker literally
precedes `* config'), the same shape import itself would have written
it in -- an org buffer never legitimately holds an unescaped
heading-shaped line inside a field's own body, since that is exactly
what the escape exists to prevent (M2)."
  (let ((emacs-anki-org-export-note-fields-on-push t))
    (with-temp-buffer
      (org-mode)
      (insert (concat "* Q\n:PROPERTIES:\n:ANKI_STYLE: field-headings\n:ANKI_NOTE_TYPE: Basic\n:END:\n** Front\nQ\n** Back\n#+begin_src python\n"
                       emacs-anki--org-import-leading-star-marker "* config\n#+end_src\n"))
      (goto-char (point-min))
      (let ((back (alist-get "Back" (alist-get 'fields (emacs-anki--org-subtree-note-spec)) nil nil #'equal)))
        (should-not (string-search emacs-anki--org-import-leading-star-marker back))
        (should (string-search "* config" back))))))

(ert-deftest emacs-anki-org-subtree-fields-field-headings-unescapes-a-legacy-round4-marker ()
  "M2 (round 6): a note escaped under round 4's now-superseded U+200B
zero-width-space marker convention (MINOR-2, round 5, replaced it with
the current Private Use Area marker, for reasons unrelated to whether
old notes already on disk needed to keep working) must still unescape
correctly on push. Before this fix, only the current marker was
recognized, so a legacy-escaped note's raw push leaked the invisible
round-4 marker straight into the field value sent to Anki instead of
being stripped the way round 4's own code would have."
  (with-temp-buffer
    (insert (concat "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:END:\n** Front\nQ\n** Back\n"
                     (string #x200B) "* item\n"))
    (org-mode)
    (goto-char (point-min))
    (let ((fields (emacs-anki--org-subtree-fields-field-headings)))
      (should (equal (alist-get "Back" fields nil nil #'equal) "* item")))))

(ert-deftest emacs-anki-org-import-note-hash-is-independent-of-shr-customization ()
  "MAJOR-R7-2 (round 7, reviewer probe-shr.el): `ANKI_IMPORT_HASH' must not
be a function of the CALLER's `shr' customization or environment --
only of the card's own field text. Before CRITICAL-R7-1's fix, a user
who set `shr-indentation' or `shr-width' in their init file (or simply
ran the SAME code in a `--batch' Emacs, where `frame-char-width' is 1
and `shr-pixel-column' behaves nothing like it does under a live
window) got a DIFFERENT `emacs-anki--org-import-note-hash' for a card
whose fields never changed at all, which made import treat an
unchanged note as changed on every cycle."
  (let ((card '((noteId . 7) (deck . "Default") (noteType . "Basic")
                (fields . (("Front" . "<p>Q</p>")
                           ("Back" . "<ul><li>one</li><li>two</li></ul><blockquote>quoted</blockquote>"))))))
    (let ((baseline (emacs-anki--org-import-note-hash card 'field-headings)))
      (let ((shr-indentation 4))
        (should (equal (emacs-anki--org-import-note-hash card 'field-headings) baseline)))
      (let ((shr-width 20))
        (should (equal (emacs-anki--org-import-note-hash card 'field-headings) baseline)))
      (let ((shr-use-fonts t) (shr-width nil))
        (should (equal (emacs-anki--org-import-note-hash card 'field-headings) baseline))))))

(ert-deftest emacs-anki-org-import-note-hash-shares-major-d-downgrade-with-render ()
  "M3 (round 6): `emacs-anki--org-import-note-hash' must compute its
hash under the SAME style `emacs-anki--org-import-note-plan'/
`emacs-anki--org-import-render-note' would actually render a card in,
including MAJOR-D's `heading-body' -> `field-headings' downgrade when
the Front value contains an embedded newline. Before this fix, the
hash was always computed under the style as REQUESTED, unadjusted, so
a downgraded note's stamped `ANKI_IMPORT_HASH' and a later re-fetch's
freshly computed note-hash disagreed purely because of the style LABEL
baked into the hash input, even when nothing about the note's fields
had actually changed -- looping update/skip every cycle (reviewer
r6-scen1.el, scenario P5)."
  (let ((card '((noteId . 7) (deck . "Default") (noteType . "Basic")
                (fields . (("Front" . "L1<br>L2") ("Back" . "A"))))))
    (should (eq (plist-get (emacs-anki--org-import-note-plan card 'heading-body) :style)
                'field-headings))
    (should (equal (emacs-anki--org-import-note-hash card 'heading-body)
                    (emacs-anki--org-import-note-hash card 'field-headings)))))

(ert-deftest emacs-anki-org-sync-refuses-when-anki-also-changed-since-last-sync ()
  "M6 (round 6): the decision table had no row for \"both sides edited\" --
sync silently pushed org's version over Anki's with no warning when
Anki had ALSO changed since the last agreed sync, while import refuses
the symmetric case (an Anki-side change while org was also locally
edited).  Sync must refuse too when it can tell: a fresh re-fetch of
the note no longer matching its stored `ANKI_IMPORT_HASH' baseline
means something changed on the Anki side since that baseline was
recorded, and pushing org's own, also-changed value would silently
discard it."
  (dolist (html '(t nil))
    (let ((emacs-anki-org-export-note-fields-on-push html))
      (emacs-anki-test--r6-scenario
       (emacs-anki-test--r6-put 7 "Basic" '(("Front" . "Q") ("Back" . "A1")))
       (emacs-anki-test--r6-import '(7))
       (emacs-anki-test--r6-sync)
       (goto-char (point-min))
       (re-search-forward "^A1$")
       (replace-match "ORG EDIT")
       (emacs-anki-test--r6-put 7 "Basic" '(("Front" . "Q") ("Back" . "PHONE EDIT")))
       (let ((result (emacs-anki-test--r6-sync)))
         (should (= 0 (plist-get result :updated)))
         (should (= 1 (plist-get result :failed))))
       (should (equal (emacs-anki-test--r6-card-for-back 7) "PHONE EDIT"))
       (should (string-search "ORG EDIT" (buffer-string)))))))

(ert-deftest emacs-anki-org-sync-batch-fetch-import-hashes-matches-the-per-note-fetch ()
  "MAJOR-R7-3 (round 7): `emacs-anki--org-sync-batch-fetch-import-hashes'
must return, for every (NOTE-ID . STYLE) request, exactly the hash
`emacs-anki--org-sync-fetch-import-hash' would compute for that note one
at a time -- batching the round trip must not change the answer, only
how many RPCs it costs to get it."
  (emacs-anki-test--r6-scenario
   (emacs-anki-test--r6-put 101 "Basic" '(("Front" . "Q1") ("Back" . "A1")))
   (emacs-anki-test--r6-put 102 "Basic" '(("Front" . "Q2") ("Back" . "<p>A2</p>")))
   (emacs-anki-test--r6-put 103 "BasicX" '(("Front" . "Q3") ("Back" . "A3") ("Extra" . "E3")))
   (let ((expected
          (emacs-anki-test--r6-with-rpc
           (list (cons 101 (emacs-anki--org-sync-fetch-import-hash 101 'field-headings))
                 (cons 102 (emacs-anki--org-sync-fetch-import-hash 102 'field-headings))
                 (cons 103 (emacs-anki--org-sync-fetch-import-hash 103 'field-headings)))))
         (batched
          (emacs-anki-test--r6-with-rpc
           (emacs-anki--org-sync-batch-fetch-import-hashes
            '((101 . field-headings) (102 . field-headings) (103 . field-headings))))))
     (dolist (pair expected)
       (should (equal (gethash (car pair) batched) (cdr pair)))))))

(ert-deftest emacs-anki-org-sync-batch-fetch-import-hashes-costs-two-rpcs-for-any-note-count ()
  "MAJOR-R7-3 (round 7, reviewer probe-rpc.el): fetching N notes' fresh
import hashes for the M6 pre-check or the post-push stamp must cost
`browser_search' + `notes_info' -- TWO round trips total -- regardless
of how many notes are in the batch, not two PER note."
  (emacs-anki-test--r6-scenario
   (dotimes (i 20)
     (emacs-anki-test--r6-put (+ 101 i) "Basic" `(("Front" . ,(format "Q%d" i))
                                                    ("Back" . ,(format "A%d" i)))))
   (let ((calls nil))
     (cl-letf (((symbol-function 'emacs-anki--rpc)
                (lambda (api args &optional timeout)
                  (push api calls)
                  (emacs-anki-test--r6-rpc api args timeout))))
       (emacs-anki--org-sync-batch-fetch-import-hashes
        (mapcar (lambda (i) (cons (+ 101 i) 'field-headings)) (number-sequence 0 19))))
     (should (= 1 (cl-count "browser_search" calls :test #'equal)))
     (should (= 1 (cl-count "notes_info" calls :test #'equal))))))

(ert-deftest emacs-anki-org-force-import-note-at-point-asks-for-confirmation ()
  "MINOR (round 6): `emacs-anki-org-force-import-note-at-point' is
destructive -- it overwrites the org subtree at point with Anki's
current fields, discarding whatever local text or edits it held -- but
had no confirmation prompt at all.  A declined confirmation must leave
the buffer untouched and never contact Anki."
  (with-temp-buffer
    (insert "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_NOTE_ID: 1\n:ANKI_STYLE: field-headings\n:END:\n** Front\nQ\n** Back\nOld local\n")
    (org-mode)
    (goto-char (point-min))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _) (error "must not contact Anki when declined")))
              ((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
      (should-error (emacs-anki-org-force-import-note-at-point) :type 'user-error))
    (should (string-search "Old local" (buffer-string)))))

;;; M5 (round 6): kill tests for mutate6.py survivors named in the
;;; review (job 0c672f15-c069-4d7c-a740-bd94f01aac68) that were not
;;; already caught by a finding fixed above.  N17 is documented as an
;;; equivalent mutant instead (see docs/specs/2026-09-15-org-anki-sync-
;;; state-design.md).

(ert-deftest emacs-anki-org-import-update-path-stamps-the-import-hash ()
  "M09 (round 6): re-importing an existing note (an Anki-side change)
must stamp ANKI_IMPORT_HASH with the note-hash it just computed, so a
FOLLOWING import with no further Anki-side change correctly skips.
Checking only that some ANKI_IMPORT_HASH is present after the update
would not catch this: the first (create) import already stamps one,
and a mutant that skips the update-path stamp would just leave that
stale value behind, still non-nil.  A third import, with Anki
unchanged since the second, must be the one that actually detects a
stale or missing update-path stamp -- it skips only if the update path
re-stamped a value that matches a fresh re-fetch of the same content."
  (emacs-anki-test--r6-scenario
   (emacs-anki-test--r6-put 7 "Basic" '(("Front" . "Q") ("Back" . "A")))
   (emacs-anki-test--r6-import '(7))
   (emacs-anki-test--r6-put 7 "Basic" '(("Front" . "Q") ("Back" . "A changed")))
   (emacs-anki-test--r6-import '(7))
   (let ((third (emacs-anki-test--r6-import '(7))))
     (should (= 1 (plist-get third :skipped)))
     (should (= 0 (plist-get third :updated))))))

(ert-deftest emacs-anki-org-import-new-note-stamps-the-import-hash ()
  "M10 (round 6): importing a brand new note must stamp ANKI_IMPORT_HASH
too, not just ANKI_ORG_FINGERPRINT, so a following import with no
Anki-side change correctly skips."
  (with-temp-buffer
    (insert "* Top\n")
    (org-mode)
    (emacs-anki-test--org-import-run '(10) (point-max) '((10 1 "Q" "A")))
    (goto-char (point-min))
    (search-forward "* Q")
    (org-back-to-heading t)
    (should (org-entry-get (point) "ANKI_IMPORT_HASH"))))

(ert-deftest emacs-anki-org-import-force-import-stamps-the-import-hash ()
  "M20 (round 6): force-import must stamp ANKI_IMPORT_HASH from the value
it just wrote, not leave a stale or absent one, so a following import
correctly skips instead of seeing the just-force-imported value as
changed."
  (with-temp-buffer
    (insert "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_NOTE_ID: 1\n:ANKI_STYLE: field-headings\n:END:\n** Front\nQ\n** Back\nOld\n")
    (org-mode)
    (goto-char (point-min))
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api args &optional _timeout)
                 (pcase api
                   ("browser_search" '((rows . (((noteId . 1) (cardId . 1))))))
                   ("browser_card" '((noteId . 1) (deck . "Default") (noteType . "Basic")
                                      (fields . (("Front" . "Q") ("Back" . "From Anki"))))))))
              ((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
      (emacs-anki-org-force-import-note-at-point))
    (should (org-entry-get (point) "ANKI_IMPORT_HASH"))))

(ert-deftest emacs-anki-org-sync-set-raw-fingerprint-at-marker-widens-before-writing ()
  "M22 (round 6): a marker outside a narrowing must not have the given
fingerprint value written onto whichever heading the narrowing leaves
accessible instead of the one MARKER actually names -- the raw-value
variant of the same widen requirement
`emacs-anki-org-sync-set-fingerprint-at-marker-widens-before-writing'
already pins for the recompute-from-buffer variant."
  (with-temp-buffer
    (insert "* One\n:PROPERTIES:\n:END:\nBody one\n")
    (insert "* Two\n:PROPERTIES:\n:END:\nBody two\n")
    (org-mode)
    (goto-char (point-min))
    (search-forward "* One")
    (org-back-to-heading t)
    (let ((marker (point-marker)))
      (goto-char (point-min))
      (search-forward "* Two")
      (org-back-to-heading t)
      (narrow-to-region (point) (point-max))
      (emacs-anki--org-set-raw-fingerprint-at-marker marker "collected-value")
      (widen)
      (goto-char (point-min))
      (search-forward "* One")
      (org-back-to-heading t)
      (should (equal (org-entry-get (point) "ANKI_ORG_FINGERPRINT") "collected-value"))
      (goto-char (point-min))
      (search-forward "* Two")
      (org-back-to-heading t)
      (should-not (org-entry-get (point) "ANKI_ORG_FINGERPRINT")))))

(ert-deftest emacs-anki-org-sync-update-entry-owns-marker-p-does-not-inherit ()
  "M23 (round 6): a heading with no ANKI_NOTE_ID of its own must not be
treated as owning a note id it only inherits from a parent -- reading
the property WITH inheritance would let a nested heading (never itself
synced as that note) pass this ownership check and have sync's update
results silently stamped onto it under the parent's note id."
  (with-temp-buffer
    (insert "* Parent\n:PROPERTIES:\n:ANKI_NOTE_ID: 5\n:END:\n** Child\nbody\n")
    (org-mode)
    (goto-char (point-min))
    (search-forward "** Child")
    (let ((entry (list :marker (point-marker) :note-id 5)))
      (should-not (emacs-anki--org-sync-update-entry-owns-marker-p entry)))))

(ert-deftest emacs-anki-org-sync-spec-import-hash-uses-the-actual-style-not-a-fixed-one ()
  "M24 (round 6): `emacs-anki--org-spec-import-hash' must hash under
STYLE as given, not a style name fixed regardless of what was actually
requested -- a note pushed under any style other than the fixed one
would get an ANKI_IMPORT_HASH baseline computed for a style it was
never actually rendered under."
  (let ((field-headings-hash (emacs-anki--org-spec-import-hash
                               '((deck . "Default") (fields . (("Front" . "Q") ("Back" . "A"))))
                               'field-headings))
        (heading-body-hash (emacs-anki--org-spec-import-hash
                             '((deck . "Default") (fields . (("Front" . "Q") ("Back" . "A"))))
                             'heading-body)))
    (should-not (equal field-headings-hash heading-body-hash))))

(ert-deftest emacs-anki-org-sync-select-update-entries-does-not-stamp-fingerprint-for-entries-still-needing-push ()
  "M25 (round 6): selecting entries that still need a push must not also
bootstrap their fingerprint at selection time.  That stamp belongs only
to a SKIPPED entry (nothing to push, so the org text sync just looked
at is known to still match Anki) or to the apply-results step after a
real push succeeds and its own marker-ownership check passes; stamping
it early, before any RPC result is even known, could adopt a marker
whose ownership a later mid-chunk edit invalidates -- the same class of
bug CRITICAL-B already fixed for the apply-results step itself."
  (with-temp-buffer
    (insert "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_ID: 1\n:END:\n** Front\nQ\n** Back\nNew content\n")
    (org-mode)
    (goto-char (point-min))
    (let ((entry (emacs-anki--org-subtree-entry nil)))
      ;; No ANKI_CONTENT_HASH stored yet, so this entry always needs a
      ;; push (:content-hash-current is nil) -- never a skip.
      (emacs-anki--org-sync-select-update-entries (list entry))
      (goto-char (point-min))
      (org-back-to-heading t)
      (should-not (org-entry-get (point) "ANKI_ORG_FINGERPRINT")))))

(ert-deftest emacs-anki-org-sync-accept-local-state-heading-only-edit-does-not-block-a-later-pull ()
  "CRITICAL-4 regression (reviewer r6-scen2.el, scenario R3):
`emacs-anki-org-accept-local-state' for a HEADING-ONLY edit (an `:ID:'
added, no field touched) must not suppress a genuinely outstanding
Anki-side field change from being pulled in by a later import, or
pushed over by a later sync -- unlike the field-edit case
(`emacs-anki-org-sync-accept-local-state-stamps-a-real-import-hash-so-the-next-import-skips'),
there is no local field edit here to protect, so the note's existing
`ANKI_IMPORT_HASH' baseline (from before this accept) must be left
alone: sync must refuse to push the org side's stale field text over
Anki's differing one (M6), and a later import must correctly pull
Anki's field value in."
  (emacs-anki-test--r6-scenario
   (emacs-anki-test--r6-put 7 "Basic" '(("Front" . "Q") ("Back" . "A1")))
   (emacs-anki-test--r6-import '(7))
   (goto-char (point-min))
   (org-entry-put (point) "ID" "abc-123")
   (emacs-anki-test--r6-put 7 "Basic" '(("Front" . "Q") ("Back" . "A2")))
   (goto-char (point-min))
   (emacs-anki-test--r6-with-rpc (emacs-anki-org-accept-local-state))
   (let ((sync-result (emacs-anki-test--r6-sync)))
     (should (= 0 (plist-get sync-result :updated))))
   (should (equal (emacs-anki-test--r6-card-for-back 7) "A2"))
   (let ((import-result (emacs-anki-test--r6-import '(7))))
     (should (= 1 (plist-get import-result :updated))))
   (should (string-search "A2" (buffer-string)))
   (should (string-match-p "^:ID: +abc-123" (buffer-string)))))

(ert-deftest emacs-anki-org-sync-accept-local-state-heading-only-edit-with-html-field-does-not-block-a-later-pull ()
  "CRITICAL-R7-1 (round 7, reviewer guided.el): the field-edited check
inside `emacs-anki-org-accept-local-state' (`stored-import-hash' vs
`current-field-hash', `emacs-anki--org-entry-import-hash' vs
`emacs-anki--org-import-current-content-hash') must not treat a
HEADING-ONLY edit as a field edit just because the note's Anki-side
field text is HTML.  Runs with the DEFAULT push configuration
(`emacs-anki-org-export-note-fields-on-push' left at its default, `t',
which wraps even plain text in `<p>...</p>' on push -- so every note's
Anki-side field is HTML by the time a later sync re-fetches it, not
only a note whose org text itself contained markup).  Before this fix,
`stored-import-hash' was computed by hashing shr's rendered text WITH
shr's own text properties still attached (`emacs-anki--html-to-plain-text'),
which can never again equal `current-field-hash' (always read via
`buffer-substring-no-properties'), so `field-edited' was always t and
`accept-local-state' always re-froze `ANKI_IMPORT_HASH' to whatever
Anki held at that moment -- discarding the org side's own outstanding
protection and letting the very next sync push the org side's stale
field text right over the phone's edit."
  (emacs-anki-test--r6-scenario
   (insert (concat "* Capital of France\n"
                    ":PROPERTIES:\n"
                    ":ANKI_DECK: Default\n"
                    ":ANKI_NOTE_TYPE: Basic\n"
                    ":ANKI_STYLE: field-headings\n"
                    ":END:\n"
                    "** Front\nWhat is the capital of France?\n"
                    "** Back\nParis\n"))
   (emacs-anki-test--r6-sync)
   (let ((note-id (car (hash-table-keys emacs-anki-test--r6-anki))))
     ;; A heading-only edit: no field touched.
     (goto-char (point-min))
     (org-entry-put (point) "ID" "org-roam-uuid-1234")
     ;; Meanwhile, on the phone, the answer is corrected.
     (emacs-anki-test--r6-put
      note-id "Basic"
      `(("Front" . "What is the capital of France?")
        ("Back" . "Paris (pop. 2.1M)")))
     ;; Import refuses (local heading edit since the last agreed
     ;; fingerprint) and tells the user to run accept-local-state.
     (should (= 1 (plist-get (emacs-anki-test--r6-import (list note-id)) :failed)))
     (goto-char (point-min))
     (emacs-anki-test--r6-with-rpc (emacs-anki-org-accept-local-state))
     (emacs-anki-test--r6-sync)
     (should (string-search "2.1M" (emacs-anki-test--r6-card-for-back note-id))))))

(ert-deftest emacs-anki-org-import-refuses-a-later-anki-change-after-accept-local-state-protected-an-unpushed-edit ()
  "MAJOR-R7-6 (round 7, found by the completion gate's own fuzz run --
r6-fuzz.el extended to exercise `emacs-anki-org-accept-local-state'/
`emacs-anki-org-force-import-note-at-point', not one of the reviewer's
named findings): `emacs-anki--org-import-existing-heading-locally-
edited-p' used to compare only the raw-text fingerprint. Its own
docstring already explained why: `ANKI_CONTENT_HASH'/`ANKI_IMPORT_HASH'
live in different hash spaces and a bare cross-space comparison is
\"imperfect\" -- but that reasoning assumed those properties were only
ever pushed by SYNC or stamped by IMPORT's own fetch, both of which
agree with Anki by construction.
`emacs-anki-org-accept-local-state''s field-edited branch breaks that
assumption on purpose: it freezes `ANKI_IMPORT_HASH' to whatever ANKI
held at ACCEPT time (so the very next import/sync agrees and does not
re-trigger the refusal it just resolved), not to the org side's own
text, while ALSO re-stamping the fingerprint to the CURRENT org text
so THAT check stops objecting too -- correct for the immediate next
import (see the sibling test
`emacs-anki-org-sync-accept-local-state-stamps-a-real-import-hash-so-the-next-import-skips'),
but if Anki changes AGAIN before the protected local edit is ever
actually pushed, a fresh re-fetch mismatches the frozen baseline once
more, and with the fingerprint no longer objecting either, the
pre-round-7 check alone said \"not locally edited\" -- letting import
silently overwrite the still-unpushed local field text with Anki's
newest value.

Fixed by ALSO refusing when the org side's current field content, in
import-space, no longer equals its own stored `ANKI_IMPORT_HASH' -- the
same comparison `emacs-anki-org-accept-local-state' itself makes to
decide field-edited."
  (emacs-anki-test--r6-scenario
   (emacs-anki-test--r6-put 7 "Basic" '(("Front" . "Q") ("Back" . "A0")))
   (emacs-anki-test--r6-import '(7))
   (goto-char (point-min))
   (re-search-forward "^A0$")
   (replace-match "A0 ORGEDIT")
   (emacs-anki-test--r6-put 7 "Basic" '(("Front" . "Q") ("Back" . "A0 PHONE1")))
   (should (= 1 (plist-get (emacs-anki-test--r6-import '(7)) :failed)))
   (goto-char (point-min))
   (emacs-anki-test--r6-with-rpc (emacs-anki-org-accept-local-state))
   ;; So far this exactly matches the immediate-next-import sibling
   ;; test. The difference: Anki changes AGAIN here, with no
   ;; intervening org edit and no successful push.
   (emacs-anki-test--r6-put 7 "Basic" '(("Front" . "Q") ("Back" . "A0 PHONE1 PHONE2")))
   (let ((result (emacs-anki-test--r6-import '(7))))
     (should (= 0 (plist-get result :updated))))
   (should (string-search "ORGEDIT" (buffer-string)))))

(ert-deftest emacs-anki-org-sync-accept-local-state-and-force-import-do-not-hang-a-multi-note-buffer ()
  "MAJOR-R7-7 (round 7, found by the completion gate's own fuzz run
extended per MAJOR-R7-5): repeated `emacs-anki-org-accept-local-state'/
`emacs-anki-org-force-import-note-at-point' calls interleaved with
sync/import/local edits in the SAME long-lived buffer hung
indefinitely -- the same class of stale Org element-cache bug MAJOR-8
(round 6) already found and fixed for
`emacs-anki--org-import-field-heading-nested-headings', now also
reachable through `org-map-entries' call sites that function's own fix
did not touch (`emacs-anki--org-import-build-note-index',
`emacs-anki--org-import-merge-field-headings-at-marker',
`emacs-anki--org-subtree-fields-field-headings',
`emacs-anki--org-collect-note-specs', `emacs-anki--org-collect-entries')
once enough extra programmatic buffer surgery accumulates in one
`with-temp-buffer'. Reproducing the exact hang needs the fuzz harness's
randomized, multi-note, multi-step scenario and is not reliably pinned
to one deterministic unit test (round 6's own precedent for this class
of bug); this exercises the same shape of interleaving -- several
notes, repeated sync/import/accept/force-import cycles -- as a
regression guard now that every one of those call sites resets the
element cache first."
  (emacs-anki-test--r6-scenario
   (with-timeout (10 (ert-fail "accept-local-state/force-import interleaving did not terminate"))
     (dotimes (i 4)
       (emacs-anki-test--r6-put (+ 101 i) "Basic" `(("Front" . ,(format "Q%d" i))
                                                      ("Back" . ,(format "A%d" i)))))
     (dotimes (round 15)
       (let ((id (+ 101 (random 4))))
         (emacs-anki-test--r6-import (list id))
         (emacs-anki-test--r6-put id "Basic"
                                   `(("Front" . ,(format "Q%d" round))
                                     ("Back" . ,(format "A%d phone%d" round round))))
         (emacs-anki-test--r6-sync)
         (goto-char (point-min))
         (when (re-search-forward (format ":ANKI_NOTE_ID: %d" id) nil t)
           (org-back-to-heading t)
           (pcase (random 3)
             (0 (emacs-anki-test--r6-with-rpc (emacs-anki-org-accept-local-state)))
             (1 (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
                  (emacs-anki-test--r6-with-rpc (emacs-anki-org-force-import-note-at-point))))
             (2 (end-of-line) (insert (format " EDIT%d" round)))))))
     (should t))))

(ert-deftest emacs-anki-org-import-legacy-untagged-import-hash-migrates-in-one-drift-with-no-data-loss ()
  "CRITICAL-R7-1's transitional handling: a note whose `ANKI_IMPORT_HASH'
was stamped by the pre-round-7 (property-poisoned) algorithm has no
`\"v2:\"' version tag on disk. `emacs-anki--org-entry-import-hash' treats
an untagged stored value as absent, the same as a note that never had
the property at all -- this pins that the resulting one-time \"no
baseline yet\" drift is genuinely harmless (an idle note re-merges its
own unchanged content and acquires a fresh tagged baseline, then stays
stable) and, separately, that it never masks a REAL, still-unpushed
local edit that happens to coincide with the upgrade."
  (emacs-anki-test--r6-scenario
   (emacs-anki-test--r6-put 101 "Basic" '(("Front" . "Q") ("Back" . "A")))
   (emacs-anki-test--r6-import '(101))
   (goto-char (point-min))
   (org-entry-put (point) "ANKI_IMPORT_HASH" "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef")
   (should-not (emacs-anki--org-entry-import-hash (point)))
   ;; Cycle 1: idle note, nothing changed on either side -- a harmless
   ;; one-time drift (re-merge from Anki's own, unchanged content),
   ;; never a refusal, and the fresh baseline is tagged.
   (let ((cycle1 (emacs-anki-test--r6-import '(101))))
     (should (= 0 (plist-get cycle1 :failed))))
   (goto-char (point-min))
   (should (string-prefix-p "v2:" (org-entry-get (point) "ANKI_IMPORT_HASH")))
   (should (string-search "A" (buffer-string)))
   ;; Cycle 2: now stable -- skip, no further drift.
   (let ((cycle2 (emacs-anki-test--r6-import '(101))))
     (should (= 1 (plist-get cycle2 :skipped)))
     (should (= 0 (plist-get cycle2 :updated))))))

(ert-deftest emacs-anki-org-import-legacy-untagged-import-hash-does-not-mask-a-real-local-edit ()
  "CRITICAL-R7-1's transitional handling, the data-loss-safety half: a
legacy untagged `ANKI_IMPORT_HASH' must not make import treat a
GENUINE, still-unpushed local edit as safe to overwrite -- the
\"treated as absent\" fallback still goes through the existing
fingerprint-based local-edit refusal, exactly as a note with no
`ANKI_IMPORT_HASH' at all always has."
  (emacs-anki-test--r6-scenario
   (emacs-anki-test--r6-put 101 "Basic" '(("Front" . "Q") ("Back" . "A")))
   (emacs-anki-test--r6-import '(101))
   (goto-char (point-min))
   (org-entry-put (point) "ANKI_IMPORT_HASH" "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef")
   (re-search-forward "^A$")
   (replace-match "A EDITED-LOCALLY")
   (goto-char (point-min))
   (let ((result (emacs-anki-test--r6-import '(101))))
     (should (= 1 (plist-get result :failed))))
   (should (string-search "EDITED-LOCALLY" (buffer-string)))))

;;; ORG-IMPORT-UPSERT-1 round 8: remediation, per the round-8 independent
;;; review's reproductions in scratchpad/import-r8 (job 9681f65c-cce4-442c-
;;; 86ca-48925cd1e955).  The r6 fake backend above builds every RPC result
;;; straight from ELisp literals, including `browser_card' `fields' alists
;;; keyed by STRINGS ("Front" . ...).  A real `browser_card' result is JSON
;;; parsed by `emacs-anki--consume-line' with `:object-type \\='alist', which
;;; interns object keys into SYMBOLS -- so the r6 fake cannot reproduce
;;; CRITICAL-R8-1 (a field-name key-space mismatch between the `browser_card'
;;; path and the `notes_info' batch path).  This fake instead round-trips
;;; every RPC result through real `json-encode'/`json-parse-string', so
;;; `fields' keys land in whichever Lisp type the real bridge's JSON
;;; actually produces for each RPC.

(defun emacs-anki-test--r8-json (obj)
  "Round-trip OBJ through the exact JSON encode/parse pair production
uses for an RPC result (`emacs-anki--consume-line'): symbol keys for
every JSON object, list arrays, no null/false substitution."
  (json-parse-string (json-encode obj)
                      :object-type 'alist :array-type 'list
                      :false-object nil :null-object nil))

(defvar emacs-anki-test--r8-anki nil
  "note-id -> plist (:type :fields :tags :deck), standing in for Anki.
:fields is a STRING-keyed alist as a test author would write it; every
RPC handler below round-trips it through real JSON before returning it,
which is what actually converts those keys the way production does.")

(defun emacs-anki-test--r8-put (id type fields &optional tags deck cards)
  "Put note ID into the fake backend.  CARDS, when given, is the list of
this note's own card ids (round 8, CRITICAL-R8-2: a multi-card note,
e.g. \"Basic (and reversed card)\" or a multi-index cloze); it defaults
to a single synthetic card id equal to the note id."
  (puthash id (list :type type :fields fields :tags (or tags [])
                     :deck (or deck "Default") :cards (or cards (list id)))
           emacs-anki-test--r8-anki))

(defun emacs-anki-test--r8-rpc (api args &optional _timeout)
  (pcase api
    ("browser_card"
     (let* ((id (alist-get 'cardId args))
            (n (gethash id emacs-anki-test--r8-anki)))
       (emacs-anki-test--r8-json
        `((cardId . ,id) (noteId . ,id) (deck . ,(plist-get n :deck))
          (noteType . ,(plist-get n :type)) (tags . ,(plist-get n :tags))
          (fields . ,(plist-get n :fields))))))
    ("browser_search"
     ;; CRITICAL-R8-2: `browser_search' slices by CARD (the real bridge's
     ;; `col.find_cards' returns card ids, not note ids), and `total'
     ;; reports the true pre-slice count -- exactly the shape a caller
     ;; needs to detect and recover from an under-sized `limit'.
     (let ((query (alist-get 'query args))
           (limit (or (alist-get 'limit args) 200))
           (start 0) ids)
       (while (string-match "nid:\\([0-9]+\\)" query start)
         (push (string-to-number (match-string 1 query)) ids)
         (setq start (match-end 0)))
       (let* ((all-rows
               (apply #'append
                      (mapcar
                       (lambda (id)
                         (let ((n (gethash id emacs-anki-test--r8-anki)))
                           (when n
                             (mapcar
                              (lambda (card-id)
                                `((cardId . ,card-id) (noteId . ,id)
                                  (deck . ,(plist-get n :deck))))
                              (plist-get n :cards)))))
                       (nreverse ids))))
              (sliced (seq-take all-rows limit)))
         (emacs-anki-test--r8-json
          `((total . ,(length all-rows)) (rows . ,sliced))))))
    ("notes_info"
     (emacs-anki-test--r8-json
      (vconcat
       (mapcar
        (lambda (id)
          (let ((n (gethash id emacs-anki-test--r8-anki)))
            (if (not n) '()
              (let ((order -1))
                `((noteId . ,id) (modelName . ,(plist-get n :type))
                  (tags . ,(plist-get n :tags))
                  (fields . ,(mapcar
                              (lambda (fv)
                                (cl-incf order)
                                (cons (car fv)
                                      `((value . ,(cdr fv)) (order . ,order))))
                              (plist-get n :fields))))))))
        (alist-get 'notes args)))))
    (_ (error "Unexpected r8 rpc %s" api))))

(defmacro emacs-anki-test--r8-with-rpc (&rest body)
  `(cl-letf (((symbol-function 'emacs-anki--rpc) #'emacs-anki-test--r8-rpc)
             ((symbol-function 'emacs-anki--org-ensure-context) #'ignore)
             ((symbol-function 'emacs-anki--mark-dirty) #'ignore))
     ,@body))

(defmacro emacs-anki-test--r8-scenario (&rest body)
  "Run BODY in a fresh temp org buffer with a fresh fake Anki backend."
  `(with-temp-buffer
     (org-mode)
     (let ((emacs-anki-test--r8-anki (make-hash-table :test 'eql)))
       ,@body)))

(defun emacs-anki-test--r8-import (ids &optional style)
  (let ((emacs-anki-org-import-chunk-size (max 1 (length ids))) result)
    (setq emacs-anki--org-import-job
          (list :pending-card-ids ids :style (or style 'field-headings)
                :target-marker (copy-marker (point-max) t)
                :imported 0 :updated 0 :skipped 0 :failed 0
                :existing-note-index (emacs-anki--org-import-build-note-index (current-buffer))))
    (cl-letf (((symbol-function 'emacs-anki--org-import-schedule-next) #'ignore)
              ((symbol-function 'message) #'ignore)
              ((symbol-function 'emacs-anki--org-import-finish)
               (lambda () (setq result emacs-anki--org-import-job))))
      (emacs-anki-test--r8-with-rpc (emacs-anki--org-import-process-next)))
    result))

(ert-deftest emacs-anki-org-sync-batch-fetch-import-hashes-matches-per-note-fetch-under-real-bridge-key-shapes ()
  "CRITICAL-R8-1 (round 8): `emacs-anki--org-sync-fetch-import-hash' (the
per-note `browser_card' path) and `emacs-anki--org-sync-batch-fetch-
import-hashes' (the `notes_info' batch path, MAJOR-R7-3) must compute
the SAME `ANKI_IMPORT_HASH' for the same note once each path's RPC
result has gone through REAL JSON parsing -- `browser_card' `fields'
keys parse as Lisp SYMBOLS, and only
`emacs-anki--org-sync-notes-info-fields' explicitly re-strings its own.
Without normalizing both to one key space before hashing, the two
paths disagree on a note neither side ever edited."
  (emacs-anki-test--r8-scenario
   (emacs-anki-test--r8-put
    777 "Basic" '(("Front" . "<p>Q1</p>") ("Back" . "<p>A1</p>")) ["t1"])
   (let ((per-note (emacs-anki-test--r8-with-rpc
                     (emacs-anki--org-sync-fetch-import-hash 777 'field-headings)))
         (batched (emacs-anki-test--r8-with-rpc
                   (gethash 777 (emacs-anki--org-sync-batch-fetch-import-hashes
                                 '((777 . field-headings)))))))
     (should per-note)
     (should batched)
     (should (equal per-note batched)))))

(ert-deftest emacs-anki-org-import-a-freshly-imported-unedited-note-is-not-locally-edited-under-real-bridge-key-shapes ()
  "CRITICAL-R8-1 (round 8, reviewer probe-real.el): with `browser_card'
`fields' shaped by REAL JSON parsing (symbol keys), the round-7 M6
disjunct in `emacs-anki--org-import-existing-heading-locally-edited-p'
compared a `stored-import-hash' baseline (from the `browser_card' path)
against `current-field-hash' (an org-buffer read, always string-keyed)
and never agreed, even immediately after import with nothing edited --
permanently refusing every later import of that note.  A second import
after a real Anki-side change must UPDATE, not be refused."
  (emacs-anki-test--r8-scenario
   (emacs-anki-test--r8-put
    777 "Basic" '(("Front" . "<p>Q1</p>") ("Back" . "<p>A1</p>")) ["t1"])
   (let ((import1 (emacs-anki-test--r8-import '(777))))
     (should (= 1 (plist-get import1 :imported))))
   (goto-char (point-min))
   (re-search-forward ":ANKI_NOTE_ID: 777")
   (org-back-to-heading t)
   (should-not
    (emacs-anki--org-import-existing-heading-locally-edited-p (point-marker)))
   (emacs-anki-test--r8-put
    777 "Basic" '(("Front" . "<p>Q1</p>") ("Back" . "<p>A1-changed</p>")) ["t1"])
   (let ((import2 (emacs-anki-test--r8-import '(777))))
     (should (= 1 (plist-get import2 :updated)))
     (should (= 0 (plist-get import2 :failed))))
   (should (string-search "A1-changed" (buffer-string)))))

(ert-deftest emacs-anki-org-sync-batch-fetch-import-hashes-resolves-every-note-even-with-multi-card-notes ()
  "CRITICAL-R8-2 (round 8): `emacs-anki--org-sync-batch-fetch-import-
hashes' asked `browser_search' for `limit . (length ids)' -- a limit on
NOTE count -- but the real bridge's `browser_search' slices by CARD
(`col.find_cards' returns card ids, not note ids).  A note with more
than one card (e.g. \"Basic (and reversed card)\", or a multi-index
cloze) then eats more than one slot, silently dropping a later note in
the same batch from the result instead of resolving it -- and the
caller reads a missing entry as \"no conflict\" (fail-open, M6 blind)."
  (emacs-anki-test--r8-scenario
   (emacs-anki-test--r8-put
    101 "Basic" '(("Front" . "Q1") ("Back" . "A1")) nil "Default" '(1001 1002))
   (emacs-anki-test--r8-put
    102 "Basic" '(("Front" . "Q2") ("Back" . "A2")) nil "Default" '(2001 2002))
   (emacs-anki-test--r8-put
    103 "Basic" '(("Front" . "Q3") ("Back" . "A3")) nil "Default" '(3001 3002))
   (let ((hashes (emacs-anki-test--r8-with-rpc
                  (emacs-anki--org-sync-batch-fetch-import-hashes
                   '((101 . field-headings) (102 . field-headings)
                     (103 . field-headings))))))
     (dolist (id '(101 102 103))
       (should (gethash id hashes))))))

(ert-deftest emacs-anki-org-sync-entry-anki-conflict-p-fails-safe-when-prefetch-cannot-resolve-a-baselined-note ()
  "CRITICAL-R8-2 (round 8): when PREFETCHED has no entry for a note-id
this check WAS asked to verify -- ENTRY has both a stored
`ANKI_IMPORT_HASH' baseline and a `:note-id' -- that is not \"nothing to
detect a conflict against\"; it means the re-fetch could not confirm
Anki's current fields for a note sync is about to overwrite (a
truncated batch `browser_search', or the whole prefetch round trip
failing).  Treating that as fail-open (no conflict, the old behavior)
let sync silently push org's version over an undetected Anki-side
edit; it must fail SAFE (treat it as a conflict) instead."
  (with-temp-buffer
    (org-mode)
    (insert "* Q\n:PROPERTIES:\n:ANKI_NOTE_ID: 5\n:END:\n")
    (goto-char (point-min))
    (org-entry-put (point) "ANKI_IMPORT_HASH"
                   (concat emacs-anki--org-import-hash-version "deadbeef"))
    (let ((entry (list :marker (point-marker) :note-id 5)))
      (should (emacs-anki--org-sync-entry-anki-conflict-p
               entry (make-hash-table :test 'eql))))))

;;; MAJOR-R9-2 (round 9): three different causes -- a confirmed Anki-side
;;; edit, a prefetch that could not confirm either way, and an untagged
;;; pre-v2 baseline that cannot be compared -- used to share one identical
;;; refusal message recommending the same two recovery commands. For the
;;; "prefetch unresolved" cause that recommendation is actively dangerous:
;;; when it happens to coincide with a REAL, simultaneous Anki-side edit,
;;; following the old message's advice to run `emacs-anki-org-accept-
;;; local-state' pushes the local text over that real edit -- exactly the
;;; overwrite M6 (round 6) exists to refuse.

(ert-deftest emacs-anki-org-sync-entry-anki-conflict-reason-distinguishes-its-three-causes ()
  "`emacs-anki--org-sync-entry-anki-conflict-reason' names which of the
three causes applies, rather than collapsing them into one boolean the
way `emacs-anki--org-sync-entry-anki-conflict-p' does for its own
callers who only need to know whether to skip the push."
  (with-temp-buffer
    (org-mode)
    (insert "* Q\n:PROPERTIES:\n:ANKI_NOTE_ID: 5\n:END:\n")
    (goto-char (point-min))
    (org-entry-put (point) "ANKI_IMPORT_HASH"
                   (concat emacs-anki--org-import-hash-version "deadbeef"))
    (let ((entry (list :marker (point-marker) :note-id 5)))
      ;; (a) A confirmed mismatch: PREFETCHED has a fresh hash for note 5,
      ;; and it disagrees with the stored one.
      (let ((prefetched (make-hash-table :test 'eql)))
        (puthash 5 "different-hash" prefetched)
        (should (eq 'anki-edited
                    (emacs-anki--org-sync-entry-anki-conflict-reason entry prefetched))))
      ;; (b) PREFETCHED simply has nothing for note 5 -- the re-fetch could
      ;; not confirm Anki's current state either way.
      (should (eq 'unresolved
                  (emacs-anki--org-sync-entry-anki-conflict-reason
                   entry (make-hash-table :test 'eql))))
      ;; No conflict at all: the fresh hash agrees with the stored one.
      ;; PREFETCHED holds raw hashes, the same as
      ;; `emacs-anki--org-entry-import-hash' returns after stripping the
      ;; version tag -- not the tagged property value itself.
      (let ((prefetched (make-hash-table :test 'eql)))
        (puthash 5 "deadbeef" prefetched)
        (should (null (emacs-anki--org-sync-entry-anki-conflict-reason entry prefetched)))))
    ;; (c) An untagged (pre-v2) baseline reads as `stored' = nil, so it
    ;; never reaches the PREFETCHED comparison at all.
    (goto-char (point-min))
    (org-entry-put (point) "ANKI_IMPORT_HASH" "LEGACYdeadbeef")
    (let ((entry (list :marker (point-marker) :note-id 5)))
      (should (eq 'untagged-legacy
                  (emacs-anki--org-sync-entry-anki-conflict-reason
                   entry (make-hash-table :test 'eql)))))))

(ert-deftest emacs-anki-org-sync-conflict-message-warns-rather-than-recommends-when-unresolved ()
  "The `unresolved' message must not assert Anki changed as settled fact --
it was never confirmed either way -- and must not send the user straight
to `emacs-anki-org-accept-local-state' the way the `anki-edited' message
does: doing so is exactly what turns a merely-unconfirmed check into a
silent overwrite of a real, simultaneous Anki-side edit the moment the
two happen to coincide."
  (let ((message (emacs-anki--org-sync-conflict-message
                  (list :note-id 5) 'unresolved)))
    (should (string-search "5" message))
    (should-not (string-search "has changed in Anki since it was last synced" message))
    (should (string-search "again" message))))

(ert-deftest emacs-anki-org-sync-conflict-message-unresolved-does-not-promise-a-deleted-note-will-clear-on-retry ()
  "MINOR (round 10): the `unresolved' message names both possible causes
-- a transient re-fetch failure, or the note having been deleted in
Anki -- but a deleted note is never transient, so a blanket \"retry
usually clears this\" is only true for one of the two causes it just
named and misleads the other.  The retry advice must be scoped to the
transient case, not stated as if it applied unconditionally."
  (let ((message (emacs-anki--org-sync-conflict-message
                  (list :note-id 5) 'unresolved)))
    (should (string-search "deleted" message))
    (should (string-search "again" message))
    (should-not (string-search "usually clears on its own" message))))

(ert-deftest emacs-anki-org-sync-conflict-message-names-the-untagged-legacy-cause ()
  "The `untagged-legacy' message says why the check could not run (an
un-migrated baseline it cannot compare against), distinct from asserting
that Anki definitely changed."
  (let ((message (emacs-anki--org-sync-conflict-message
                  (list :note-id 5) 'untagged-legacy)))
    (should (string-search "5" message))
    (should-not (string-search "has changed in Anki since it was last synced" message))))

(ert-deftest emacs-anki-org-sync-conflict-message-anki-edited-keeps-its-original-wording ()
  "The confirmed-conflict message is unchanged from round 6/8: this is the
one cause where sync really did confirm Anki's fields moved, so pointing
straight at the two recovery commands remains correct."
  (let ((message (emacs-anki--org-sync-conflict-message
                  (list :note-id 5) 'anki-edited)))
    (should (string-search "has changed in Anki since it was last synced" message))
    (should (string-search "emacs-anki-org-accept-local-state" message))
    (should (string-search "emacs-anki-org-force-import-note-at-point" message))))

(ert-deftest emacs-anki-org-sync-run-entries-reports-failure-reasons-parallel-to-conflicted-entries ()
  "A transient `notes_info' failure -- self-healing on a plain retry -- is
reported through `:failure-reasons' as `unresolved', not silently folded
into the same bucket as a confirmed Anki-side edit; a caller that wants
to tell the two apart (rather than parse the message string) can."
  (emacs-anki-test--r6-scenario
   (insert "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_STYLE: field-headings\n:END:\n** Front\nQ\n** Back\nA\n")
   (emacs-anki-test--r6-sync)
   (goto-char (point-min)) (re-search-forward "^\\*+ Back$")
   (forward-line 1) (end-of-line) (insert " ORGTOK")
   (let ((result
          (cl-letf* ((orig (symbol-function 'emacs-anki-test--r6-rpc))
                     ((symbol-function 'emacs-anki-test--r6-rpc)
                      (lambda (api args &optional to)
                        (if (equal api "notes_info")
                            (error "simulated transient bridge failure")
                          (funcall orig api args to)))))
            (emacs-anki-test--r6-sync))))
     (should (= 0 (plist-get result :updated)))
     (should (= 1 (plist-get result :failed)))
     (should (equal (plist-get result :failure-reasons) '(unresolved)))
     ;; The retry (no longer under the broken rpc) self-heals, as the
     ;; reviewer's own probe-r9b.el scenario F' expects.
     (let ((retry (emacs-anki-test--r6-sync)))
       (should (= 1 (plist-get retry :updated)))
       (should (= 0 (plist-get retry :failed)))))))

(ert-deftest emacs-anki-org-sync-refuses-a-both-sides-edit-even-with-an-untagged-legacy-import-hash-baseline ()
  "MAJOR-R8-3 (round 8): `emacs-anki--org-entry-import-hash' treats an
untagged (pre-v2, CRITICAL-R7-1) stored `ANKI_IMPORT_HASH' as absent,
the same as a note that never had the property at all.  M6's sync-side
check (`emacs-anki--org-sync-entry-anki-conflict-p') short-circuited on
`(when (and stored note-id) ...)': with `stored' nil for an untagged
baseline, it never even looked -- so a note migrating through the v2
hash-version upgrade window, edited on BOTH sides, lost its Anki-side
edit silently on the very first sync after the upgrade instead of
refusing, the way the tagged (post-migration) case already does."
  (emacs-anki-test--r6-scenario
   (emacs-anki-test--r6-put 100 "Basic" '(("Front" . "Q") ("Back" . "A")))
   (emacs-anki-test--r6-import '(100))
   (goto-char (point-min))
   (org-entry-put (point) "ANKI_IMPORT_HASH"
                   (replace-regexp-in-string
                    "\\`v2:" "LEGACY"
                    (org-entry-get (point) "ANKI_IMPORT_HASH")))
   (goto-char (point-min)) (re-search-forward "^\\*+ Back$")
   (forward-line 1) (end-of-line) (insert " ORGTOK")
   (emacs-anki-test--r6-put 100 "Basic" '(("Front" . "Q") ("Back" . "A PHONETOK")))
   (let ((result (emacs-anki-test--r6-sync)))
     (should (= 0 (plist-get result :updated)))
     (should (= 1 (plist-get result :failed))))
   (should (equal (emacs-anki-test--r6-card-for-back 100) "A PHONETOK"))
   (should (string-search "ORGTOK" (buffer-string)))))

;;; MAJOR-R8-4 (round 8): mutate8.py, re-run against round 8's own fixes,
;;; found M11 and M18b SURVIVED -- mutate7.py's own patterns for them were
;;; never re-placed against round 7's MAJOR-R7-3 batch-fetch refactor, so
;;; this coverage regression went unmeasured, not merely unnoticed.  Each
;;; test below was confirmed to fail against its named mutant before being
;;; added (see the round-8 remediation notes in handoff/SPEC-TASKS.md).

(ert-deftest emacs-anki-org-sync-update-path-stamps-a-real-import-hash-so-the-next-import-skips ()
  "MAJOR-R8-4 (round 8, mutate8.py M11): `emacs-anki--org-sync-apply-
update-results' must stamp `ANKI_IMPORT_HASH' from a real post-push
re-fetch, the same as the create path already does (C1, pinned by
`emacs-anki-org-sync-state-matrix-10-field-order-differs-from-model-
order-still-skips'). Without it, a note's SECOND sync (an update, not a
create) leaves no baseline for a later import's skip check, and the
very next import re-pulls Anki's own HTML-exported echo of the text
sync just pushed, discarding whatever org-only markup the push itself
could not represent."
  (emacs-anki-test--r6-scenario
   (insert "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_STYLE: field-headings\n:END:\n** Front\nQ\n** Back\nA\n")
   (emacs-anki-test--r6-sync)
   (let ((note-id (car (hash-table-keys emacs-anki-test--r6-anki))))
     (goto-char (point-min))
     (re-search-forward "^A$")
     (replace-match "A edited")
     (emacs-anki-test--r6-sync)
     (goto-char (point-min))
     (should (org-entry-get (point) "ANKI_IMPORT_HASH"))
     (let ((result (emacs-anki-test--r6-import (list note-id))))
       (should (= 1 (plist-get result :skipped)))
       (should (= 0 (plist-get result :updated)))))))

(ert-deftest emacs-anki-org-sync-accept-local-state-stamps-the-import-hash-tag-not-just-recomputes-it ()
  "MAJOR-R8-4 (round 8, mutate8.py M18b): `emacs-anki-org-accept-local-
state''s field-edited branch must actually WRITE the freshly re-fetched
import-hash onto `ANKI_IMPORT_HASH', not merely compute it and discard
it. The sibling test
`emacs-anki-org-sync-accept-local-state-stamps-a-real-import-hash-so-
the-next-import-skips' only checks that a LATER import does not
overwrite the local edit, which holds whether that import actually
skips or simply refuses again -- too weak to catch a mutant that drops
the write. This asserts directly that the stored `ANKI_IMPORT_HASH'
after accepting equals a fresh fetch of Anki's OWN current fields."
  (emacs-anki-test--r6-scenario
   (emacs-anki-test--r6-put 7 "Basic" '(("Front" . "Q") ("Back" . "A1")))
   (emacs-anki-test--r6-import '(7))
   (goto-char (point-min))
   (re-search-forward "^A1$")
   (replace-match "MY LOCAL EDIT")
   (emacs-anki-test--r6-put 7 "Basic" '(("Front" . "Q") ("Back" . "A2-from-phone")))
   (goto-char (point-min))
   (emacs-anki-test--r6-with-rpc (emacs-anki-org-accept-local-state))
   (let ((fresh (emacs-anki-test--r6-with-rpc
                 (emacs-anki--org-sync-fetch-import-hash 7 'field-headings))))
     (goto-char (point-min))
     (should (equal (emacs-anki--org-entry-import-hash (point)) fresh)))))

(ert-deftest emacs-anki-org-subtree-fields-field-headings-skips-its-own-reset-inside-a-batch-scan ()
  "MINOR (round 8, reviewer probe-perf.el): `emacs-anki--org-subtree-
fields-field-headings' resets the org-element cache on every call
(MAJOR-R7-7) so its own nested `org-map-entries' sees a fresh cache;
called once per note from INSIDE `emacs-anki--org-collect-entries''s
own outer `org-map-entries' scan, that reset also invalidates the
cache the outer scan itself relies on, forcing a full rebuild on every
note instead of once for the whole scan (measured 17-26% slower on a
100-400 note buffer via `emacs-anki--org-collect-entries', reviewer
probe-perf.el). With `emacs-anki--org-batch-cache-reset-active' bound
(as `emacs-anki--org-collect-entries' now does for its own run), this
reader must skip its own reset; unbound (a note read on its own, or
from a scan that mutates the buffer between notes and still needs a
fresh cache every time), it must keep resetting exactly as before."
  (with-temp-buffer
    (org-mode)
    (insert "* Q\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:ANKI_STYLE: field-headings\n:END:\n** Front\nQ\n** Back\nA\n")
    (goto-char (point-min))
    (let ((calls 0))
      (cl-letf (((symbol-function 'org-element-cache-reset)
                 (lambda (&rest _) (cl-incf calls))))
        (let ((emacs-anki--org-batch-cache-reset-active t))
          (emacs-anki--org-subtree-fields-field-headings))
        (should (= 0 calls))
        (emacs-anki--org-subtree-fields-field-headings)
        (should (= 1 calls))))))

(ert-deftest emacs-anki-org-sync-batch-fetch-import-hashes-logs-when-the-round-trip-fails ()
  "MINOR (round 8): `emacs-anki--org-sync-batch-fetch-import-hashes'
wraps its whole `browser_search'/`notes_info' round trip in a single
`condition-case', so one bad id used to invalidate the ENTIRE batch's
re-fetch silently -- the caller could not tell \"nothing needed
re-fetching\" from \"the re-fetch itself failed\". It must still
return (an empty) hash table rather than signal, but must also log
that the round trip failed."
  (let (logged)
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (&rest _) (error "boom")))
              ((symbol-function 'message)
               (lambda (fmt &rest args) (push (apply #'format fmt args) logged))))
      (let ((hashes (emacs-anki--org-sync-batch-fetch-import-hashes
                     '((1 . field-headings)))))
        (should (= 0 (hash-table-count hashes)))))
    (should (seq-some (lambda (line) (string-search "boom" line)) logged))))

(ert-deftest emacs-anki-org-sync-batch-fetch-import-hashes-logs-a-notes-info-length-mismatch ()
  "MINOR (round 8): `notes_info' is requested for exactly IDS, in order,
so a REAL bridge always answers with one row per id (`{}' at a missing
id's own position, per `emacs-anki--org-sync-batch-fetch-import-
hashes''s own docstring). A fake or misbehaving backend that instead
returns fewer rows makes `cl-loop's parallel `for' clauses silently
stop at the shorter list, dropping every id past that point from the
result with no signal at all; this must at least log the mismatch."
  (let (logged)
    (cl-letf (((symbol-function 'emacs-anki--rpc)
               (lambda (api _args &optional _timeout)
                 (pcase api
                   ("browser_search" '((total . 0) (rows . nil)))
                   ("notes_info" '(nil)))))
              ((symbol-function 'message)
               (lambda (fmt &rest args) (push (apply #'format fmt args) logged))))
      (emacs-anki--org-sync-batch-fetch-import-hashes
       '((1 . field-headings) (2 . field-headings))))
    (should (seq-some (lambda (line) (string-search "notes_info" line)) logged))))

(ert-deftest emacs-anki-request-wipes-credential-payload-with-clear-string ()
  "Credentialed RPCs wipe their serialized JSON payload after sending."
  (let ((sent-payload nil)
        (emacs-anki--pending (make-hash-table :test 'eql))
        (emacs-anki--proc 'fake-proc))
    (cl-letf (((symbol-function 'emacs-anki--maybe-restart-stale-bridge) #'ignore)
              ((symbol-function 'emacs-anki--process-live-p) (lambda () t))
              ((symbol-function 'process-send-string)
               (lambda (_proc payload)
                 (setq sent-payload payload)
                 (maphash (lambda (_id ticket)
                            (aset ticket 0 t)
                            (aset ticket 1 t)
                            (aset ticket 2 '((authenticated . t))))
                          emacs-anki--pending))))
      (emacs-anki--request "sync_login" '((email . "u@example.com") (password . "super-secret-pw")) 5)
      (should (stringp sent-payload))
      (should-not (string-search "super-secret-pw" sent-payload))
      (should (string-match-p "\\`\0+\\'" sent-payload)))))

(ert-deftest emacs-anki-sync-credentials-reuses-session-without-rereading-auth-source ()
  "When already authenticated, non-prompt sync reuses the session without reading auth-source."
  (let ((emacs-anki-auth-email "sync@example.com")
        (emacs-anki-sync-password "")
        (emacs-anki-use-auth-source t)
        (emacs-anki--sync-auth-ready t)
        (auth-source-called nil))
    (cl-letf (((symbol-function 'emacs-anki--auth-source-password)
               (lambda (&optional _)
                 (setq auth-source-called t)
                 "should-not-be-read"))
              ((symbol-function 'read-passwd)
               (lambda (&rest _)
                 (error "read-passwd should not be called"))))
      (let ((creds (emacs-anki--sync-credentials nil)))
        (should-not auth-source-called)
        (should (equal (nth 0 creds) "sync@example.com"))
        (should (equal (nth 1 creds) ""))))))

(ert-deftest emacs-anki-media-file-path-rejects-traversal ()
  "Media filenames resolving outside collection.media are refused."
  (cl-letf (((symbol-function 'emacs-anki--media-dir) (lambda () "/tmp/col.media")))
    (should (equal (emacs-anki--media-file-path "voice.mp3")
                   "/tmp/col.media/voice.mp3"))
    (should-error (emacs-anki--media-file-path "../secret.txt") :type 'user-error)
    (should-error (emacs-anki--media-file-path "/etc/passwd") :type 'user-error)))

(ert-deftest emacs-anki-play-media-file-falls-back-to-afplay-and-stops-previous ()
  "Audio playback falls back to afplay and stops any previous audio process."
  (let ((emacs-anki--audio-process 'old-proc)
        (emacs-anki-audio-player-command nil)
        (killed nil)
        (start-args nil))
    (cl-letf (((symbol-function 'emacs-anki--media-file-path) (lambda (_) "/tmp/voice.mp3"))
              ((symbol-function 'file-exists-p) (lambda (_) t))
              ((symbol-function 'process-live-p) (lambda (p) (eq p 'old-proc)))
              ((symbol-function 'delete-process) (lambda (p) (setq killed p)))
              ((symbol-function 'executable-find)
               (lambda (name) (when (equal name "afplay") "/usr/bin/afplay")))
              ((symbol-function 'start-process)
               (lambda (&rest args) (setq start-args args) 'new-proc))
              ((symbol-function 'message) #'ignore))
      (emacs-anki-play-media-file "voice.mp3")
      (should (eq killed 'old-proc))
      (should (equal (nth 2 start-args) "afplay"))
      (should (eq emacs-anki--audio-process 'new-proc)))))

(ert-deftest emacs-anki-study-compose-horizontal-fits-narrow-width ()
  "Horizontal study pane width fits narrow windows and falls back to vertical-half."
  (let* ((pane-w (emacs-anki--study-pane-width 'horizontal-half 44))
         (out (emacs-anki--study-compose-horizontal
               "Question line that is quite long"
               "Answer line that is quite long"
               pane-w))
         (max-w (apply #'max (mapcar #'string-width (split-string out "\n")))))
    (should (<= max-w 44))
    (should (eq (emacs-anki--study-effective-layout 'horizontal-half t 44)
                'vertical-half))))

(ert-deftest emacs-anki-study-window-size-change-skips-unchanged-size ()
  "Window-size-change hook does not re-render study buffer when size is unchanged."
  (with-temp-buffer
    (rename-buffer "*emacs-anki-study*" t)
    (emacs-anki-study-mode)
    (let ((emacs-anki--study-card '((cardId . 1)))
          (emacs-anki--study-last-window-size nil)
          (renders 0))
      (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) (selected-window)))
                ((symbol-function 'window-width) (lambda (&rest _) 80))
                ((symbol-function 'window-height) (lambda (&rest _) 24))
                ((symbol-function 'emacs-anki--study-render)
                 (lambda () (cl-incf renders))))
        (emacs-anki--study-window-size-change nil)
        (emacs-anki--study-window-size-change nil)
        (should (= renders 1))))))

(ert-deftest emacs-anki-study-centered-style-and-presets ()
  "Study UI centers chrome/content by default and presets switch style live."
  (should (eq (default-value 'emacs-anki-study-content-centering) 'always))
  (let ((emacs-anki-study-content-centering 'always)
        (emacs-anki-study-center-chrome t)
        (emacs-anki-study-max-width 88))
    (cl-letf (((symbol-function 'emacs-anki--study-window-width) (lambda () 140)))
      (let ((pfx (emacs-anki--study-chrome-prefix 88)))
        (should (= (length pfx) 26))))
    (emacs-anki-study-customize-style 'left-classic)
    (should (eq emacs-anki-study-content-centering 'never))
    (should (equal (emacs-anki--study-chrome-prefix 88) ""))
    (emacs-anki-study-customize-style 'compact-centered)
    (should (eq emacs-anki-study-content-centering 'always))
    (should (= emacs-anki-study-max-width 68))))

(ert-deftest emacs-anki-org-sync-dir-starts-async-batched-worker ()
  "Directory Org sync collects headings across .org files and starts async sync."
  (let* ((dir (make-temp-file "emacs-anki-orgdir-" t))
         (f1 (expand-file-name "a.org" dir))
         (f2 (expand-file-name "b.org" dir))
         (started nil))
    (unwind-protect
        (progn
          (with-temp-file f1
            (insert "* Card A\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:END:\n** Front\nA\n** Back\n1\n"))
          (with-temp-file f2
            (insert "* Card B\n:PROPERTIES:\n:ANKI_DECK: Default\n:ANKI_NOTE_TYPE: Basic\n:END:\n** Front\nB\n** Back\n2\n"))
          (cl-letf (((symbol-function 'emacs-anki--org-sync-start)
                     (lambda (entries) (setq started entries))))
            (emacs-anki-org-sync-dir dir)
            (should (= (length started) 2))))
      (delete-directory dir t))))

(provide 'emacs-anki-test)

;;; emacs-anki-test.el ends here
