;;; emacs-anki-lwt-dict.el --- Dictionary reader for Learn-with-Texts -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-10-11-lwt-learning-with-texts.allium
;; Spec:     docs/specs/2026-10-11-lwt-learning-with-texts-design.md
;; Plan:     docs/plans/2026-10-11-lwt-learning-with-texts-plan.md
;;
;; Pure-Elisp dictionary reader. v1 ships two backends:
;; - `edict' (JMDict line format: 食べる [たべる] /gloss/gloss/)
;; - `tsv'  (word<TAB>reading<TAB>translation<TAB>context)
;;
;; Public surface (v1):
;;   `emacs-anki-lwt-dict-load'      -> (ENTRIES . REFUSED)
;;   `emacs-anki-lwt-dict-lookup'    -> entry-alist or nil
;;   `emacs-anki-lwt-dict-source'    (defcustom path)
;;   `emacs-anki-lwt-dict-backend'   (defcustom symbol, default `edict')
;;
;; Both `emacs-anki-lwt-dict-load' and `emacs-anki-lwt-dict-lookup'
;; are `cl-defgeneric'.  An `:around' method on each defaults the
;; optional BACKEND argument from the defcustom and signals
;; `emacs-anki-unsupported' when no primary `cl-defmethod' matches.
;; Custom backends register their own methods without editing
;; this file.
;;
;; The `:around' method recurses with the resolved backend rather
;; than calling `cl-call-next-method' with explicit arguments.
;; Under Emacs's `cl-lib', `cl-call-next-method' with explicit
;; arguments does not re-dispatch; the original (potentially
;; default-less) arguments are used, and the eql specializer on
;; the optional backend parameter does not match.  The recursive
;; call forces a fresh dispatch where the specializer matches.

;;; Code:

(require 'cl-lib)

(defgroup emacs-anki-lwt-dict nil
  "Dictionary reader for Learn-with-Texts (LWT)."
  :group 'emacs-anki)

(defcustom emacs-anki-lwt-dict-source nil
  "Path to a user-supplied dictionary file.
Format is determined by `emacs-anki-lwt-dict-backend'.
nil means the dictionary is not loaded; lookups signal an error."
  :type '(choice (const :tag "Not configured" nil)
                 file)
  :group 'emacs-anki-lwt-dict)

(defcustom emacs-anki-lwt-dict-backend 'edict
  "Dictionary backend. One of `edict' (JMDict) or `tsv'.
Custom backends add a `cl-defmethod' for
`emacs-anki-lwt-dict-load' and `emacs-anki-lwt-dict-lookup'."
  :type '(choice (const :tag "EDICT (JMDict line format)" edict)
                 (const :tag "TSV (word TAB reading TAB translation TAB context)" tsv))
  :group 'emacs-anki-lwt-dict)

(defvar emacs-anki-lwt-dict--hash nil
  "Internal hash from surface form to entry alist.
Set by `emacs-anki-lwt-dict-load'; consulted by
`emacs-anki-lwt-dict-lookup'.")

(defvar emacs-anki-lwt-dict--refused 0
  "Last load's refused-line count.")

(cl-defgeneric emacs-anki-lwt-dict-load (&optional backend)
  "Load the dictionary for BACKEND (default: `emacs-anki-lwt-dict-backend').
Returns a cons cell (ENTRIES . REFUSED) where ENTRIES is a
list of entry alists and REFUSED is the number of lines
the parser refused.

Signals `emacs-anki-unsupported' if `emacs-anki-lwt-dict-source' is
nil or the path is not readable, or if no `cl-defmethod' is
registered for the chosen backend.")

(cl-defmethod emacs-anki-lwt-dict-load :around (&optional backend)
  "Validate the source path, default BACKEND from the defcustom
by re-calling, and signal `emacs-anki-unsupported' if the
recursion finds no primary method.  On a successful dispatch,
the primary returns the per-line parse function; this :around
owns the file I/O loop, the refused-line counter, the surface
hash table, and the public (ENTRIES . REFUSED) return shape."
  (unless (and emacs-anki-lwt-dict-source
               (file-readable-p emacs-anki-lwt-dict-source))
    (signal 'emacs-anki-unsupported
            (list (format "emacs-anki-lwt-dict: source not set or unreadable; configure `emacs-anki-lwt-dict-source'")
                  :source emacs-anki-lwt-dict-source
                  :variable 'emacs-anki-lwt-dict-source
                  :backend (or backend emacs-anki-lwt-dict-backend))))
  (if backend
      (condition-case nil
          (let* ((parse-fn (cl-call-next-method))
                 (entries '())
                 (refused 0))
            (with-temp-buffer
              (insert-file-contents emacs-anki-lwt-dict-source)
              (goto-char (point-min))
              (while (not (eobp))
                (let* ((line-end (line-end-position))
                       (line (buffer-substring-no-properties (point) line-end))
                       (parsed (funcall parse-fn line)))
                  (if parsed
                      (push parsed entries)
                    (unless (string= line "")
                      (setq refused (1+ refused))))
                  (forward-line 1))))
            (setq emacs-anki-lwt-dict--hash (make-hash-table :test 'equal)
                  emacs-anki-lwt-dict--refused refused)
            (dolist (entry entries)
              (dolist (form (alist-get :forms entry))
                (puthash form entry emacs-anki-lwt-dict--hash)))
            (cons (nreverse entries) refused))
        (cl-no-next-method
         (signal 'emacs-anki-unsupported
                 (list (format "emacs-anki-lwt-dict: no cl-defmethod for backend %S"
                               backend)
                       :backend backend
                       :variable 'emacs-anki-lwt-dict-backend
                       :method 'emacs-anki-lwt-dict-load))))
    (emacs-anki-lwt-dict-load emacs-anki-lwt-dict-backend)))

(cl-defmethod emacs-anki-lwt-dict-load ((_ (eql tsv)))
  "Return the per-line parse function for the TSV backend.
The :around method drives the file I/O and counts refused lines."
  #'emacs-anki-lwt-dict--parse-tsv-line)

(cl-defmethod emacs-anki-lwt-dict-load ((_ (eql edict)))
  "Return the per-line parse function for the EDICT (JMDict) backend.
The :around method drives the file I/O and counts refused lines."
  #'emacs-anki-lwt-dict--parse-edict-line)

(defun emacs-anki-lwt-dict--parse-tsv-line (line)
  "Parse a single TSV line. Returns an alist or nil if malformed."
  (let ((fields (split-string line "\t")))
    (if (= (length fields) 4)
        (let ((word (nth 0 fields)))
          (list (cons :word word)
                (cons :reading (nth 1 fields))
                (cons :translation (nth 2 fields))
                (cons :context (nth 3 fields))
                (cons :forms (list word))))
      nil)))

(defun emacs-anki-lwt-dict--parse-edict-line (line)
  "Parse one EDICT (JMDict) line. Returns an alist or nil if malformed.
A well-formed line has zero or more space-separated word forms,
followed by `[reading]', followed by `/gloss/' segments."
  (let ((bracket-open (string-match "\\[" line))
        (bracket-close (string-match "\\]" line)))
    (if (and bracket-open bracket-close (> bracket-close bracket-open))
        (let* ((forms (split-string (substring line 0 bracket-open) " " t " "))
               (reading (substring line (1+ bracket-open) bracket-close))
               (glosses-raw (split-string (substring line (1+ bracket-close)) "/" t " "))
               (translation (mapconcat #'emacs-anki-lwt-dict--edict-clean-gloss
                                        glosses-raw
                                        " | ")))
          (list (cons :word (car forms))
                (cons :reading reading)
                (cons :translation translation)
                (cons :forms forms)))
      nil)))

(defun emacs-anki-lwt-dict--edict-clean-gloss (raw)
  "Strip the leading JMDict sense marker from RAW.
The marker is the parenthesized part at the start, e.g. (v1,vt).
When the marker is absent, the gloss is returned unchanged."
  (if (string-match ") " raw)
      (substring raw (match-end 0))
    raw))

(cl-defgeneric emacs-anki-lwt-dict-lookup (surface &optional backend)
  "Look up SURFACE in the dictionary for BACKEND.
BACKEND defaults to `emacs-anki-lwt-dict-backend'.
Returns the entry alist, or nil if the surface is not found.

Signals `emacs-anki-unsupported' when no `cl-defmethod' is
registered for the chosen backend.")

(cl-defmethod emacs-anki-lwt-dict-lookup :around (surface &optional backend)
  "Default BACKEND from the defcustom by re-calling, and
signal `emacs-anki-unsupported' if the recursion finds no
primary method."
  (if backend
      (condition-case nil
          (cl-call-next-method)
        (cl-no-next-method
         (signal 'emacs-anki-unsupported
                 (list (format "emacs-anki-lwt-dict: no cl-defmethod for backend %S"
                               backend)
                     :backend backend
                     :variable 'emacs-anki-lwt-dict-backend
                     :method 'emacs-anki-lwt-dict-lookup))))
    (emacs-anki-lwt-dict-lookup surface emacs-anki-lwt-dict-backend)))

(cl-defmethod emacs-anki-lwt-dict-lookup (surface (_ (eql tsv)))
  "Hash lookup for the TSV backend."
  (unless emacs-anki-lwt-dict--hash
    (error "emacs-anki-lwt-dict: dictionary not loaded; call `emacs-anki-lwt-dict-load' first"))
  (gethash surface emacs-anki-lwt-dict--hash))

(cl-defmethod emacs-anki-lwt-dict-lookup (surface (_ (eql edict)))
  "Hash lookup for the EDICT backend."
  (unless emacs-anki-lwt-dict--hash
    (error "emacs-anki-lwt-dict: dictionary not loaded; call `emacs-anki-lwt-dict-load' first"))
  (gethash surface emacs-anki-lwt-dict--hash))

(provide 'emacs-anki-lwt-dict)
;;; emacs-anki-lwt-dict.el ends here
