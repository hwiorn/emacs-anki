;;; emacs-anki-enhanced-cloze-test.el --- Uncovering deletions inside one card -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-15-enhanced-cloze-in-card.allium
;; Spec:     docs/specs/2026-09-15-enhanced-cloze-in-card-design.md
;;
;; Thirty deletions against a window of twenty, so the note is always larger
;; than what is on screen.  The first witness for the cross-card record used
;; six, the window covered everything, and a real defect passed.

;;; Code:

(require 'ert)
(require 'cl-lib)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki)

(defconst emacs-anki-enhanced-cloze-test--source
  (mapconcat (lambda (idx) (format "{{c%d::Item%02d}}" idx idx))
             (number-sequence 1 30) " ")
  "Thirty deletions, each naming itself so a test can see which is shown.")

(defun emacs-anki-enhanced-cloze-test--render (active &rest options)
  "Render the front of the ACTIVE card with OPTIONS as the renderer takes them."
  (let ((case-fold-search nil))
    (emacs-anki--study-ovcloze-render-source
     emacs-anki-enhanced-cloze-test--source
     (emacs-anki--study-ovcloze-parse-config "1|list|line|20")
     active nil
     (plist-get options :revealed)
     (plist-get options :uncovered)
     (plist-get options :mask-all))))

(defmacro emacs-anki-enhanced-cloze-test--with-card (card-id active &rest body)
  "Run BODY studying card CARD-ID, an ovcloze card on deletion ACTIVE."
  (declare (indent 2))
  `(let ((emacs-anki--study-card
          `((cardId . ,,card-id)
            (cardType . "cloze")
            (clozeIndex . ,,active)
            (noteId . 900)
            (noteType . "Cloze (ovcloze)")
            (fields . (("Original" . ,emacs-anki-enhanced-cloze-test--source)
                       ("Settings" . "1|list|line|20")))))
         (emacs-anki--study-show-back nil)
         (emacs-anki--study-uncovered nil)
         (emacs-anki-study-enhanced-cloze t))
     (emacs-anki-ovcloze-forget-reveals)
     (cl-letf (((symbol-function 'emacs-anki--study-render) #'ignore))
       (unwind-protect (progn ,@body)
         (emacs-anki-ovcloze-forget-reveals)))))

(defun emacs-anki-enhanced-cloze-test--front ()
  "Render the front of the card being studied, as the study buffer would."
  (let ((case-fold-search nil))
    (emacs-anki--study-question-html "<div>x</div>")))

;;; hides-everything-on-the-front

(ert-deftest emacs-anki-enhanced-cloze-test-hides-everything-on-the-front ()
  "With mask-all, the context before the active deletion is hidden too."
  (let ((plain (emacs-anki-enhanced-cloze-test--render 10))
        (masked (emacs-anki-enhanced-cloze-test--render 10 :mask-all t)))
    ;; The overlapping style shows the deletion before the active one ...
    (should (string-search "Item09" plain))
    ;; ... and Enhanced Cloze does not.
    (should-not (string-search "Item09" masked))
    (should-not (string-search "Item10" masked))))

;;; uncovers-the-next-one / uncovers-the-answer (render level)

(ert-deftest emacs-anki-enhanced-cloze-test-uncovered-deletions-show ()
  "An uncovered number shows its content; its neighbours stay hidden.

The window around deletion 10 starts at 9, so the uncovered neighbour is
chosen inside it: uncovering is about what is on screen."
  (let ((out (emacs-anki-enhanced-cloze-test--render 10 :mask-all t :uncovered '(12 10))))
    (should (string-search "Item12" out))
    (should (string-search "Item10" out))
    (should-not (string-search "Item11" out))
    (should-not (string-search "Item13" out))))

;;; uncovers-the-next-one (command level)

(ert-deftest emacs-anki-enhanced-cloze-test-v-uncovers-in-reading-order ()
  "`v' uncovers the first hidden deletion on screen, skipping the card's own."
  (emacs-anki-enhanced-cloze-test--with-card 501 10
    (let ((first-shown (with-temp-buffer
                         (emacs-anki-enhanced-cloze-test--front))))
      (should-not (string-search "Item09" first-shown)))
    (emacs-anki-study-uncover-next)
    (let* ((uncovered (emacs-anki--study-uncovered-for emacs-anki--study-card))
           (range (emacs-anki--study-ovcloze-window-range 30 10 20 1)))
      ;; The first deletion on screen, not merely some deletion: skipping one
      ;; would pass a check that only counted.
      (should (equal uncovered (list (1+ (car range)))))
      (should-not (memql 10 uncovered)))
    (let ((before (car (emacs-anki--study-uncovered-for emacs-anki--study-card))))
      (emacs-anki-study-uncover-next)
      (let ((after (seq-difference (emacs-anki--study-uncovered-for emacs-anki--study-card)
                                   (list before))))
        (should (= (length after) 1))
        (should (> (car after) before))))
    (should (string-search (format "Item%02d"
                                   (car (emacs-anki--study-uncovered-for emacs-anki--study-card)))
                           (emacs-anki-enhanced-cloze-test--front)))))

(ert-deftest emacs-anki-enhanced-cloze-test-V-uncovers-the-cards-own ()
  "`V' shows the card's own deletion on the front, without turning the card."
  (emacs-anki-enhanced-cloze-test--with-card 502 10
    (should-not (string-search "Item10" (emacs-anki-enhanced-cloze-test--front)))
    (emacs-anki-study-uncover-answer)
    (should (string-search "Item10" (emacs-anki-enhanced-cloze-test--front)))
    (should-not emacs-anki--study-show-back)))

;;; stays-inside-the-window

(ert-deftest emacs-anki-enhanced-cloze-test-stays-inside-the-window ()
  "`v' never uncovers a deletion the window left out, and says when none remain."
  (emacs-anki-enhanced-cloze-test--with-card 503 10
    (let (said)
      (cl-letf (((symbol-function 'message)
                 (lambda (fmt &rest args) (push (apply #'format fmt args) said))))
        (dotimes (_ 40) (emacs-anki-study-uncover-next)))
      (let ((uncovered (emacs-anki--study-uncovered-for emacs-anki--study-card))
            (range (emacs-anki--study-ovcloze-window-range 30 10 20 1)))
        (should uncovered)
        (should (seq-every-p (lambda (n) (and (> n (car range)) (<= n (cdr range))))
                             uncovered))
        (should-not (memql 10 uncovered)))
      (should (seq-some (lambda (line) (string-search "Nothing left to uncover" line))
                        said)))))

;;; forgets-on-a-new-card

(ert-deftest emacs-anki-enhanced-cloze-test-forgets-on-a-new-card ()
  "What was uncovered belongs to one card; another card starts with nothing."
  (emacs-anki-enhanced-cloze-test--with-card 504 10
    (emacs-anki-study-uncover-answer)
    (should (emacs-anki--study-uncovered-for emacs-anki--study-card))
    (setf (alist-get 'cardId emacs-anki--study-card) 505)
    (should-not (emacs-anki--study-uncovered-for emacs-anki--study-card))
    (should-not (string-search "Item10" (emacs-anki-enhanced-cloze-test--front)))))

(ert-deftest emacs-anki-enhanced-cloze-test-forgets-when-the-same-card-comes-back ()
  "A card shown again -- after undo, or again in relearning -- starts hidden.

The re-review reproduced it: uncover card 504's answer, move on, and when 504
came back its answer was already on the front.  The same id is a different
showing, and `study_next' is how every showing arrives."
  (emacs-anki-enhanced-cloze-test--with-card 504 10
    (emacs-anki-study-uncover-answer)
    (should (string-search "Item10" (emacs-anki-enhanced-cloze-test--front)))
    (let ((same-card (copy-tree emacs-anki--study-card)))
      (cl-letf (((symbol-function 'emacs-anki--rpc) (lambda (&rest _) same-card)))
        (emacs-anki-study-next)))
    (should-not (emacs-anki--study-uncovered-for emacs-anki--study-card))
    (should-not (string-search "Item10" (emacs-anki-enhanced-cloze-test--front)))))

(ert-deftest emacs-anki-enhanced-cloze-test-keeps-uncovered-while-the-card-stays ()
  "Changing the card in place -- a flag set, markers added for rendering --
keeps what was uncovered, even when that makes a new list head.

Keying the state to the card object's identity lost it in exactly that case:
a card missing its marker keys got a fresh head when they were added."
  (emacs-anki-enhanced-cloze-test--with-card 507 10
    (emacs-anki-study-uncover-answer)
    (setq emacs-anki--study-card (cons '(flag . 1) emacs-anki--study-card))
    (should (equal (emacs-anki--study-uncovered-for emacs-anki--study-card) '(10)))
    (should (string-search "Item10" (emacs-anki-enhanced-cloze-test--front)))))

(ert-deftest emacs-anki-enhanced-cloze-test-v-on-the-back-agrees-with-the-screen ()
  "On the back, `v' uncovers something the back is hiding, never what it shows.

The back does not mask everything, so the deletions just before the card's
own are already visible there.  `v' used the front's rule and recorded one
of those, and the key press changed nothing on screen."
  (emacs-anki-enhanced-cloze-test--with-card 506 10
    (let ((emacs-anki--study-show-back t))
      (emacs-anki-study-uncover-next)
      (let ((number (car (emacs-anki--study-uncovered-for emacs-anki--study-card))))
        (should number)
        (should-not (string-search
                     (format "Item%02d" number)
                     (let ((case-fold-search nil))
                       (emacs-anki--study-ovcloze-render-source
                        emacs-anki-enhanced-cloze-test--source
                        (emacs-anki--study-ovcloze-parse-config "1|list|line|20")
                        10 t nil nil nil))))))))

(ert-deftest emacs-anki-enhanced-cloze-test-v-on-the-back-skips-answered-deletions ()
  "On the back, deletions answered on earlier cards are already shown, so `v'
passes over them as the screen does."
  (emacs-anki-enhanced-cloze-test--with-card 508 10
    (let ((emacs-anki--study-show-back t))
      ;; Just after the card's own, inside the window and past its context,
      ;; so only the answered record makes them visible.
      (emacs-anki-ovcloze-record-reveal 900 11)
      (emacs-anki-ovcloze-record-reveal 900 12)
      (let ((range (emacs-anki--study-ovcloze-window-range 30 10 20 1)))
        (should (<= (car range) 10))
        (should (>= (cdr range) 12)))
      (dotimes (_ 3) (emacs-anki-study-uncover-next))
      (should-not (seq-intersection
                   (emacs-anki--study-uncovered-for emacs-anki--study-card)
                   '(11 12))))))

;;; leaves-the-default-alone

(ert-deftest emacs-anki-enhanced-cloze-test-leaves-the-default-alone ()
  "With the option off, context and the cross-card record behave as before."
  (emacs-anki-enhanced-cloze-test--with-card 506 10
    (let ((emacs-anki-study-enhanced-cloze nil))
      (emacs-anki-ovcloze-record-reveal 900 1)
      (let ((front (emacs-anki-enhanced-cloze-test--front)))
        (should (string-search "Item09" front))
        (should (string-search "Item01" front))
        (should-not (string-search "Item10" front))))))

;;; context-window-boundary

(ert-deftest emacs-anki-enhanced-cloze-test-context-reaches-exactly-n-back ()
  "With context 1 on card 4 of 5, item 3 shows on the front and item 2 does not.

The context is the N deletions just before the active one.  One more than
that leaks a deletion the reader has not earned on this card."
  (let* ((case-fold-search nil)
         (source (mapconcat (lambda (idx) (format "{{c%d::Item%02d}}" idx idx))
                            (number-sequence 1 5) " "))
         (front (emacs-anki--study-ovcloze-render-source
                 source (emacs-anki--study-ovcloze-parse-config "1|list|line|20")
                 4 nil)))
    (should (string-search "Item03" front))
    (should-not (string-search "Item02" front))
    (should-not (string-search "Item01" front))
    (should-not (string-search "Item04" front))))

;;; refuses-other-cards

(ert-deftest emacs-anki-enhanced-cloze-test-refuses-other-cards ()
  "On a card that is not an overlapping cloze, both commands refuse by name."
  (let ((emacs-anki--study-card '((cardId . 507) (noteType . "Basic")
                                  (fields . (("Front" . "f")))))
        (emacs-anki--study-uncovered nil))
    (dolist (command '(emacs-anki-study-uncover-next emacs-anki-study-uncover-answer))
      (let ((err (should-error (funcall command) :type 'user-error)))
        (should (string-search "overlapping cloze" (error-message-string err)))))))

(ert-deftest emacs-anki-enhanced-cloze-test-keys-are-bound ()
  "`v' and `V' reach the commands in study mode."
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "v"))
              #'emacs-anki-study-uncover-next))
  (should (eq (lookup-key emacs-anki-study-mode-map (kbd "V"))
              #'emacs-anki-study-uncover-answer)))

(provide 'emacs-anki-enhanced-cloze-test)
;;; emacs-anki-enhanced-cloze-test.el ends here
