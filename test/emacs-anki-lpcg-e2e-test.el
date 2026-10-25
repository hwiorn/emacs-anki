;;; emacs-anki-lpcg-e2e-test.el --- LPCG re-push over a real collection -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; The push tests in emacs-anki-test.el stub `emacs-anki--rpc', so they show
;; the order of the calls, not that a collection ends up with the right
;; notes.  This one pushes a poem through the pure Elisp backend into a
;; collection Anki wrote, edits it, and reads the result back through Anki:
;; the notes a re-push keeps must be the same notes, with their reviews.
;; See `emacs-anki-real-collection.el' for the skip rules.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'org)
(require 'emacs-anki)
(require 'emacs-anki-lpcg)
(require 'emacs-anki-real-collection)

(defvar emacs-anki-lpcg-e2e-test--messages nil
  "The messages the pushes made, newest first.")

(defun emacs-anki-lpcg-e2e-test--poem (lines ids)
  "Return an LPCG heading over LINES that already owns the note IDS."
  (concat "* Poem\n:PROPERTIES:\n:ANKI_STYLE: lpcg\n:ANKI_NOTE_TYPE: LPCG 1.0\n"
          ":ANKI_DECK: Default\n:ANKI_OVERLAP_MODE: list\n"
          ":ANKI_OVERLAP_LINE_END: line\n:ANKI_OVERLAP_CONTEXT: 1\n"
          (if ids
              (format ":ANKI_LPCG_NOTE_IDS: %s\n"
                      (mapconcat #'number-to-string ids ","))
            "")
          ":END:\n"
          (mapconcat (lambda (line) (format "- %s\n" line)) lines "")))

(defun emacs-anki-lpcg-e2e-test--push (lines ids &optional confirm)
  "Push a poem of LINES that owns the note IDS; return its ids afterwards.
CONFIRM is the answer to the question about dropping notes.  Return
\(IDS . PROMPTS), or signal what the push signalled."
  (let ((emacs-anki-org-export-note-fields-on-push nil)
        prompts)
    (with-temp-buffer
      (insert (emacs-anki-lpcg-e2e-test--poem lines ids))
      (org-mode)
      (goto-char (point-min))
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (prompt) (push prompt prompts) confirm))
                ((symbol-function 'message)
                 (lambda (&rest args)
                   (push (apply #'format-message args)
                         emacs-anki-lpcg-e2e-test--messages))))
        (emacs-anki-org-push-subtree))
      (goto-char (point-min))
      (cons (mapcar #'string-to-number
                    (split-string (org-entry-get (point) "ANKI_LPCG_NOTE_IDS")
                                  ","))
            (nreverse prompts)))))

(defun emacs-anki-lpcg-e2e-test--lines (ids)
  "Return the Line field of each of the notes IDS that exists, in order."
  (delq nil
        (mapcar (lambda (row)
                  (and row (alist-get 'value
                                      (alist-get 'Line (alist-get 'fields row)))))
                (emacs-anki--rpc "notes_info" `((notes . ,ids))))))

(defun emacs-anki-lpcg-e2e-test--review-all ()
  "Give every card in the collection a review, as studying it would."
  (sqlite-execute (emacs-anki-elisp-db-handle (emacs-anki-elisp--db))
                  "update cards set reps = 4"))

(ert-deftest emacs-anki-lpcg-e2e-test-repush-keeps-the-reviewed-notes ()
  "Growing and shrinking a poem keeps the notes it still has, with their reviews."
  (emacs-anki-real-collection-with path
    (let* ((first (emacs-anki-lpcg-e2e-test--push '("Alpha" "Beta" "Gamma") nil))
           (ids (car first)))
      (should (= (length ids) 3))
      (emacs-anki-lpcg-e2e-test--review-all)
      ;; One more line, and a typo fixed in the second.
      (let* ((grown (emacs-anki-lpcg-e2e-test--push
                     '("Alpha" "Beta!" "Gamma" "Delta") ids))
             (grown-ids (car grown)))
        (should (= (length grown-ids) 4))
        (should (equal (cl-subseq grown-ids 0 3) ids))
        (should (equal (emacs-anki-lpcg-e2e-test--lines grown-ids)
                       '("Alpha" "Beta!" "Gamma" "Delta")))
        ;; Declining the drop changes nothing.
        (should-error (emacs-anki-lpcg-e2e-test--push '("Alpha" "Beta!") grown-ids nil)
                      :type 'user-error)
        (should (equal (emacs-anki-lpcg-e2e-test--lines grown-ids)
                       '("Alpha" "Beta!" "Gamma" "Delta")))
        ;; Accepting it drops the two notes past the second line.
        (let ((shrunk (emacs-anki-lpcg-e2e-test--push '("Alpha" "Beta!") grown-ids t)))
          (should (equal (car shrunk) (cl-subseq ids 0 2)))
          (should (string-match-p "2 surplus" (car (cdr shrunk))))
          (should (string-match-p "1 reviewed" (car (cdr shrunk))))))
      (emacs-anki-elisp-close)
      (should (equal (emacs-anki-real-collection-query
                      path "select nid, reps from cards order by nid")
                     (list (list (nth 0 ids) 4) (list (nth 1 ids) 4)))))))

(defun emacs-anki-lpcg-e2e-test--delete-in-anki (ids)
  "Delete the notes IDS, as deleting them in Anki would."
  (emacs-anki--rpc "notes_delete" `((noteIds . ,(vconcat ids)))))

(ert-deftest emacs-anki-lpcg-e2e-test-repush-recreates-a-note-deleted-in-anki ()
  "A line whose note was deleted in Anki gets a new note, the others keep theirs.
The recorded id of the deleted note no longer names anything, so editing it
fails; the push must make that line's note again, record the new id at the
same place, leave the other lines' notes and reviews alone, and say which id
was gone.  A new note may take the id the deleted one had, which is only a
millisecond, so the reviews tell the notes apart.  Deleting the first, the middle and the last note each leave the
poem whole."
  (dolist (gone '((0) (1) (2) (0 2)))
    (emacs-anki-real-collection-with path
      (let* ((emacs-anki-lpcg-e2e-test--messages nil)
             (ids (car (emacs-anki-lpcg-e2e-test--push '("Alpha" "Beta" "Gamma") nil)))
             (gone-ids (mapcar (lambda (index) (nth index ids)) gone)))
        (emacs-anki-lpcg-e2e-test--review-all)
        (emacs-anki-lpcg-e2e-test--delete-in-anki gone-ids)
        (let* ((again (car (emacs-anki-lpcg-e2e-test--push
                            '("Alpha" "Beta" "Gamma") ids)))
               (message-text (car emacs-anki-lpcg-e2e-test--messages)))
          (should (= (length again) 3))
          (dotimes (index 3)
            (unless (memq index gone)
              (should (= (nth index again) (nth index ids)))))
          (should (equal (emacs-anki-lpcg-e2e-test--lines again)
                         '("Alpha" "Beta" "Gamma")))
          (dolist (id gone-ids)
            (should (string-match-p (number-to-string id) message-text)))
          (should (string-match-p "no longer" message-text))
          (emacs-anki-elisp-close)
          (should (equal (emacs-anki-real-collection-query
                          path "select nid, reps from cards order by nid")
                         (sort (cl-loop for index below 3
                                        collect (list (nth index again)
                                                      (if (memq index gone) 0 4)))
                               (lambda (a b) (< (car a) (car b)))))))))))

(ert-deftest emacs-anki-lpcg-e2e-test-repush-over-a-zero-entry-does-not-blame-anki ()
  "A recorded 0 is a line that never got a note, not one Anki lost.
The push makes the note and its message says nothing of lost notes, or of an
id 0; a note Anki really lost, recorded beside the 0, is still named."
  (emacs-anki-real-collection-with path
    (let* ((emacs-anki-lpcg-e2e-test--messages nil)
           (ids (car (emacs-anki-lpcg-e2e-test--push '("Alpha" "Beta" "Gamma") nil))))
      ;; The middle line has no note, as after a push that failed there.
      (emacs-anki-lpcg-e2e-test--delete-in-anki (list (nth 1 ids)))
      (let ((again (car (emacs-anki-lpcg-e2e-test--push
                         '("Alpha" "Beta" "Gamma")
                         (list (nth 0 ids) 0 (nth 2 ids))))))
        (should (= (length again) 3))
        (should (cl-every #'cl-plusp again))
        (should (equal (emacs-anki-lpcg-e2e-test--lines again) '("Alpha" "Beta" "Gamma")))
        (should (equal (car emacs-anki-lpcg-e2e-test--messages)
                       "LPCG heading pushed as 3 line notes"))
        ;; Now Anki really loses the first and last notes, with the 0 between.
        (emacs-anki-lpcg-e2e-test--delete-in-anki (list (nth 0 again) (nth 2 again)))
        (let ((third (car (emacs-anki-lpcg-e2e-test--push
                           '("Alpha" "Beta" "Gamma")
                           (list (nth 0 again) 0 (nth 2 again))))))
          (should (= (length third) 3))
          (should (equal (car emacs-anki-lpcg-e2e-test--messages)
                         (format "LPCG heading pushed as 3 line notes; Anki no longer had the notes %d, %d, so their lines got new ones"
                                 (nth 0 again) (nth 2 again)))))))))

(ert-deftest emacs-anki-lpcg-e2e-test-repush-forgets-a-surplus-note-deleted-in-anki ()
  "A note past the shortened poem that is already gone is dropped from the record.
Nothing is left to delete, and the push neither fails nor loses the lines."
  (emacs-anki-real-collection-with path
    (let* ((ids (car (emacs-anki-lpcg-e2e-test--push '("Alpha" "Beta" "Gamma") nil))))
      (emacs-anki-lpcg-e2e-test--delete-in-anki (last ids))
      (let ((again (emacs-anki-lpcg-e2e-test--push '("Alpha" "Beta") ids t)))
        (should (equal (car again) (cl-subseq ids 0 2)))
        (should (equal (emacs-anki-lpcg-e2e-test--lines (car again))
                       '("Alpha" "Beta")))))))

(provide 'emacs-anki-lpcg-e2e-test)
;;; emacs-anki-lpcg-e2e-test.el ends here
