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
;; The per-backend primary methods live on *internal* registry
;; generics (`emacs-anki-lwt-dict-load--parse-fn' and
;; `emacs-anki-lwt-dict-lookup--raw'); the public generics
;; `:around' methods resolve the default backend and dispatch
;; through the registry.  This split is required by `cl-lib': an
;; `:around' method that takes `&optional BACKEND' and calls
;; `cl-call-next-method' with no arguments is forced by the
;; original call's argument vector to pass 0 args to the primary,
;; which then fails `wrong-number-of-arguments' when the primary
;; expects 1.  Calling the registry generic (a fresh dispatch
;; with the resolved backend as the only argument) sidesteps the
;; call-context propagation and keeps the registration surface
;; as ordinary `cl-defmethod' forms on the registry.

;;; Code:

(require 'cl-lib)
(require 'emacs-anki-backend)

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
  "Internal hash from surface form to a list of entry alists.
Set by `emacs-anki-lwt-dict-load' (which appends new entries
to the list when several rows share a form) and by the
test-only `emacs-anki-lwt-dict--install-fixture'.  Consulted
by `emacs-anki-lwt-dict-lookup', which returns the list.")

(defvar emacs-anki-lwt-dict--refused 0
  "Last load's refused-line count.")

(cl-defgeneric emacs-anki-lwt-dict-load--parse-fn (backend)
  "Registry of per-line parse functions.  Returns a function
that takes a single line and returns an entry alist or nil.
Custom backends add a `cl-defmethod' here, not on
`emacs-anki-lwt-dict-load'.")

(cl-defgeneric emacs-anki-lwt-dict-load (&optional backend)
  "Load the dictionary for BACKEND (default: `emacs-anki-lwt-dict-backend').
Returns a cons cell (ENTRIES . REFUSED) where ENTRIES is a
list of entry alists and REFUSED is the number of lines
the parser refused.

Signals `emacs-anki-unsupported' if `emacs-anki-lwt-dict-source' is
nil or the path is not readable, or if no `cl-defmethod' is
registered on `emacs-anki-lwt-dict-load--parse-fn' for the
chosen backend.")

(cl-defmethod emacs-anki-lwt-dict-load :around (&optional backend)
  "Validate the source path, default BACKEND from the defcustom
to drive the per-line parser from the registry, and signal
`emacs-anki-unsupported' if no registry method is registered.
This :around owns the file I/O loop, the refused-line counter,
the surface hash table, and the public (ENTRIES . REFUSED)
return shape."
  (unless (and emacs-anki-lwt-dict-source
               (file-readable-p emacs-anki-lwt-dict-source))
    (signal 'emacs-anki-unsupported
            (list (format "emacs-anki-lwt-dict: source not set or unreadable; configure `emacs-anki-lwt-dict-source'")
                  :source emacs-anki-lwt-dict-source
                  :variable 'emacs-anki-lwt-dict-source
                  :backend (or backend emacs-anki-lwt-dict-backend))))
  (let ((backend (or backend emacs-anki-lwt-dict-backend)))
    (condition-case nil
        (let* ((parse-fn (emacs-anki-lwt-dict-load--parse-fn backend))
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
              (let ((existing (gethash form emacs-anki-lwt-dict--hash)))
                (puthash form
                         (if existing
                             (append existing (list entry))
                           (list entry))
                         emacs-anki-lwt-dict--hash))))
          (cons (nreverse entries) refused))
      ((cl-no-next-method cl-no-applicable-method)
       (signal 'emacs-anki-unsupported
               (list (format "emacs-anki-lwt-dict: no cl-defmethod for backend %S"
                             backend)
                     :backend backend
                     :variable 'emacs-anki-lwt-dict-backend
                     :method 'emacs-anki-lwt-dict-load))))))

;; Primary marker: `:around' always returns before reaching here.
;; The marker exists so `cl-defgeneric' finds at least one primary
;; and does not raise `cl-no-primary-method' on 0-arg calls.
(cl-defmethod emacs-anki-lwt-dict-load (&optional backend)
  (error "emacs-anki-lwt-dict: internal: :around should have returned (backend=%S)"
         backend))

(cl-defmethod emacs-anki-lwt-dict-load--parse-fn ((_ (eql tsv)))
  "Return the per-line parse function for the TSV backend.
The :around method of `emacs-anki-lwt-dict-load' drives the
file I/O and counts refused lines."
  #'emacs-anki-lwt-dict--parse-tsv-line)

(cl-defmethod emacs-anki-lwt-dict-load--parse-fn ((_ (eql edict)))
  "Return the per-line parse function for the EDICT (JMDict) backend.
The :around method of `emacs-anki-lwt-dict-load' drives the
file I/O and counts refused lines."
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

(cl-defgeneric emacs-anki-lwt-dict-lookup--raw (surface backend)
  "Registry of raw lookup operations.  Returns the per-backend
raw value: nil when the surface is absent, a list of entry
alists when several senses share a surface, or a single entry
alist for backends that produce a singleton.  The public
`emacs-anki-lwt-dict-lookup' normalizes the shape to a list
of entries or nil.  Custom backends add a `cl-defmethod' here,
not on `emacs-anki-lwt-dict-lookup'.")

(cl-defgeneric emacs-anki-lwt-dict-lookup (surface &optional backend)
  "Look up SURFACE in the dictionary for BACKEND.
BACKEND defaults to `emacs-anki-lwt-dict-backend'.
Returns a list of entry alists, or nil if the surface is not found.
A list is returned (possibly singleton) so the caller can iterate
every sense of a surface; production loads append, and the
test-only fixture installer groups by surface.

Signals `emacs-anki-unsupported' when no `cl-defmethod' is
registered on `emacs-anki-lwt-dict-lookup--raw' for the chosen
backend.")

(cl-defmethod emacs-anki-lwt-dict-lookup :around (surface &optional backend)
  "Default BACKEND from the defcustom, signal
`emacs-anki-unsupported' if no registry method is registered,
and normalize the registry method's return value to the public
`list of entries or nil' contract.

The registry method may return:
  - nil                                   (no entry; returned as nil)
  - a list of entry alists                (returned as-is)
  - a single entry alist or other value   (wrapped in a 1-element list)

The wrap is so the LWT renderer can always iterate the result
with `dolist' without branching on the underlying backend's
shape.  tsv and edict backends return lists (hash contents);
custom backends may return either shape, the contract is
normalized here."
  (let* ((backend (or backend emacs-anki-lwt-dict-backend))
         (raw (condition-case nil
                  (emacs-anki-lwt-dict-lookup--raw surface backend)
                ((cl-no-next-method cl-no-applicable-method)
                 (signal 'emacs-anki-unsupported
                         (list (format "emacs-anki-lwt-dict: no cl-defmethod for backend %S"
                                       backend)
                               :backend backend
                               :variable 'emacs-anki-lwt-dict-backend
                               :method 'emacs-anki-lwt-dict-lookup))))))
    (cond
     ((null raw) nil)
     ;; A cons whose first element is also a cons is a list of
     ;; entry alists.  A single alist entry is a cons whose
     ;; first element is a key (atom, not cons).
     ((and (consp raw) (consp (car raw))) raw)
     (t (list raw)))))

;; Primary marker: `:around' always returns before reaching here.
;; The marker exists so `cl-defgeneric' finds at least one primary
;; and does not raise `cl-no-primary-method' on 0-arg calls.
(cl-defmethod emacs-anki-lwt-dict-lookup (_surface &optional backend)
  (error "emacs-anki-lwt-dict: internal: :around should have returned (backend=%S)"
         backend))

(defun emacs-anki-lwt-dict--ensure-loaded (backend)
  "Load `emacs-anki-lwt-dict-source' for BACKEND when no dictionary is in memory.
Signals a `user-error' naming `emacs-anki-lwt-dict-source' when it is
unset, so the first lookup either works or says what to configure."
  (unless emacs-anki-lwt-dict--hash
    (unless emacs-anki-lwt-dict-source
      (user-error "LWT dictionary not loaded: set `emacs-anki-lwt-dict-source' to a dictionary file"))
    (emacs-anki-lwt-dict-load backend)))

;;;###autoload
(defun emacs-anki-lwt-dict-reload ()
  "Read `emacs-anki-lwt-dict-source' into memory, replacing any loaded dictionary.
Reports how many entries were read and how many lines were refused.
`emacs-anki-lwt-dict-load' does the work; it is a generic function, which
Emacs does not allow to be interactive, so this is the command."
  (interactive)
  (let ((result (emacs-anki-lwt-dict-load)))
    (message "LWT dictionary loaded (entries: %d, refused lines: %d)"
             (length (car result)) (cdr result))))

(cl-defmethod emacs-anki-lwt-dict-lookup--raw (surface (_ (eql tsv)))
  "Hash lookup for the TSV backend."
  (emacs-anki-lwt-dict--ensure-loaded 'tsv)
  (gethash surface emacs-anki-lwt-dict--hash))

(cl-defmethod emacs-anki-lwt-dict-lookup--raw (surface (_ (eql edict)))
  "Hash lookup for the EDICT backend."
  (emacs-anki-lwt-dict--ensure-loaded 'edict)
  (gethash surface emacs-anki-lwt-dict--hash))

;; --- test-only fixture installer -----------------------------------
;;
;; Tests set `emacs-anki-lwt-dict--test-mode' to non-nil before
;; calling `emacs-anki-lwt-dict--install-fixture', which replaces
;; the internal hash with a hand-rolled list of entries.  In
;; production the hash is populated by `emacs-anki-lwt-dict-load';
;; the installer is the seam for tests that need multiple entries
;; for the same surface (a shape production loads build but tests
;; reproduce more cheaply without the file I/O).

(defvar emacs-anki-lwt-dict--test-mode nil
  "Non-nil enables `emacs-anki-lwt-dict--install-fixture'.
Tests set this to t before calling the installer; production
leaves it nil.  The installer signals an error when this is
nil so the helper is inert in production.")

(defun emacs-anki-lwt-dict--install-fixture (cells)
  "Test-only.  Replace the internal hash with a hand-rolled
fixture.  CELLS is a list of (SURFACE . ENTRY-ALIST) pairs.
Entries that share a surface are combined into a single list,
matching the shape that `emacs-anki-lwt-dict-load' produces
when two rows register the same form.

Signals an error when `emacs-anki-lwt-dict--test-mode' is
nil, so calling this in production fails loudly instead of
silently clobbering the loaded dictionary."
  (unless emacs-anki-lwt-dict--test-mode
    (error "emacs-anki-lwt-dict--install-fixture is a test-only helper; set `emacs-anki-lwt-dict--test-mode' to t before calling"))
  (setq emacs-anki-lwt-dict--hash (make-hash-table :test 'equal))
  (dolist (cell cells)
    (let* ((surface (car cell))
           (entry (cdr cell))
           (existing (gethash surface emacs-anki-lwt-dict--hash)))
      (puthash surface
               (if existing
                   (append existing (list entry))
                 (list entry))
               emacs-anki-lwt-dict--hash))))

(provide 'emacs-anki-lwt-dict)
;;; emacs-anki-lwt-dict.el ends here
