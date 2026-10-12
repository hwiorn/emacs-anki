;;; emacs-anki-ir-register.el --- IR register queue (newest-first, FIFO cap) -*- lexical-binding: t; -*-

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

;;; Commentary:
;; In-memory priority queue for note-ids just registered by LWT.
;; Newest-first; FIFO-evicted at `emacs-anki-ir-register-max-queue'.
;;
;; Spec:     docs/specs/2026-10-12-learn-texts-1b-ir-priority-queue-design.md
;; Allium:   docs/requirements/2026-10-12-learn-texts-1b-ir-priority-queue.allium

;;; Code:

(require 'cl-lib)

(defgroup emacs-anki-ir-register nil
  "IR register queue (newest-first, FIFO cap)."
  :group 'emacs-anki-ir)

(defcustom emacs-anki-ir-register-max-queue 100
  "Maximum number of note-ids kept in the IR register queue.
When the queue exceeds this cap, the oldest entry (the tail)
is dropped on the next insert.  A cap of 0 or less disables
the queue (every insert is immediately evicted)."
  :type 'integer :group 'emacs-anki-ir-register)

(defvar emacs-anki-ir-register--queue nil
  "List of note-ids just registered by LWT, newest first.
FIFO-evicted at `emacs-anki-ir-register-max-queue'.")

(defun emacs-anki-ir-register-term (note-id)
  "Insert NOTE-ID into the IR register queue (newest first).
If NOTE-ID is already in the queue, its position is preserved
(no duplicate, no move).  When the queue exceeds
`emacs-anki-ir-register-max-queue', the oldest entry (tail)
is dropped.  Returns NOTE-ID on success, or nil if NOTE-ID
is not a positive integer."
  (unless (and (integerp note-id) (> note-id 0))
    (setq note-id nil))
  (when note-id
    (if (member note-id emacs-anki-ir-register--queue)
        ;; Idempotent: keep the existing position.
        nil
      (push note-id emacs-anki-ir-register--queue)
      (let ((cap emacs-anki-ir-register-max-queue)
            (excess (- (length emacs-anki-ir-register--queue)
                       emacs-anki-ir-register-max-queue)))
        (when (and (> cap 0) (> excess 0))
          ;; Drop the oldest `excess' entries from the tail.
          (setq emacs-anki-ir-register--queue
                (cl-subseq emacs-anki-ir-register--queue 0 cap))))))
  note-id)

(defun emacs-anki-ir-register--queue ()
  "Return a copy of the current register queue (newest first).
Read-only accessor for the IR dashboard (future) and tests."
  (copy-sequence emacs-anki-ir-register--queue))

(defun emacs-anki-ir-register--reset ()
  "Clear the register queue.  Test helper."
  (interactive)
  (setq emacs-anki-ir-register--queue nil))

(defun emacs-anki-ir-register--length ()
  "Return the number of entries in the register queue.  Test helper."
  (length emacs-anki-ir-register--queue))

(provide 'emacs-anki-ir-register)
;;; emacs-anki-ir-register.el ends here
