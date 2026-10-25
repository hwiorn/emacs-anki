;;; emacs-anki-elisp-media.el --- The media folder and what is in it -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-media-sync.allium
;; Spec:     docs/specs/2026-09-14-media-sync-design.md
;;
;; A collection's media lives in `collection.media' beside the collection
;; file, and what is in there is tracked in `collection.media.db2' -- both
;; names Anki chose, because the frontend already resolves the first and Anki
;; already reads the second.
;;
;; The schema is Anki's, from `media/database/client/schema.sql'.  `dirty'
;; marks a file changed here and not yet sent; everything a sync writes sets it
;; to 0.  A file a client writes (`emacs-anki-elisp-media-write') is not
;; recorded at all: the upload scan finds a file the record does not know.  The
;; column is kept because a column invented later would not be one Anki
;; recognises.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'emacs-anki-elisp-zip)
(require 'ucs-normalize)

(define-error 'emacs-anki-elisp-media-refused
  "This media file was not written")

(cl-defstruct (emacs-anki-elisp-media (:constructor emacs-anki-elisp-media--make)
                                      (:copier nil))
  "An open media record and the folder it describes."
  handle directory record-path)

(defun emacs-anki-elisp-media--beside (collection-path suffix)
  "Return the path beside COLLECTION-PATH whose name ends in SUFFIX.
Anki names both after the collection file, so a second collection in the same
directory keeps its own."
  (let* ((directory (file-name-directory (expand-file-name collection-path)))
         (base (file-name-sans-extension
                (file-name-nondirectory collection-path))))
    (expand-file-name (concat base suffix) directory)))

(defun emacs-anki-elisp-media-open (collection-path)
  "Open the media record beside COLLECTION-PATH, creating what is missing."
  (let* ((directory (file-name-as-directory
                     (emacs-anki-elisp-media--beside collection-path ".media")))
         (record (emacs-anki-elisp-media--beside collection-path ".media.db2"))
         (fresh (not (file-exists-p record)))
         (handle (progn (make-directory directory t) (sqlite-open record))))
    (when fresh
      ;; Anki's own schema, so a collection this backend has synced is one
      ;; Anki can pick up without rebuilding.
      (sqlite-execute handle "create table media (fname text not null primary key, \
csum text, mtime int not null, dirty int not null) without rowid")
      (sqlite-execute handle
                      "create index idx_media_dirty on media (dirty) where dirty = 1")
      (sqlite-execute handle "create table meta (dirMod int, lastUsn int)")
      (sqlite-execute handle "insert into meta values (0, 0)"))
    (emacs-anki-elisp-media--make :handle handle
                                  :directory directory
                                  :record-path record)))

(defun emacs-anki-elisp-media-close (media)
  "Close MEDIA's record."
  (when (emacs-anki-elisp-media-handle media)
    (sqlite-close (emacs-anki-elisp-media-handle media))
    (setf (emacs-anki-elisp-media-handle media) nil)))

;;; The update number

(defun emacs-anki-elisp-media-last-usn (media)
  "Return the update number MEDIA last reached, or 0.

This is what makes the next media sync incremental: without it every file in
the collection is fetched again on every run."
  (or (caar (sqlite-select (emacs-anki-elisp-media-handle media)
                           "select lastUsn from meta"))
      0))

(defun emacs-anki-elisp-media-set-last-usn (media usn)
  "Record USN as the point MEDIA has reached."
  (sqlite-execute (emacs-anki-elisp-media-handle media)
                  "update meta set lastUsn = ?" (list usn)))

;;; What is held

(defun emacs-anki-elisp-media-count (media)
  "Return how many files MEDIA holds.
Deletions are recorded with no checksum and are not files."
  (or (caar (sqlite-select (emacs-anki-elisp-media-handle media)
                           "select count(*) from media where csum is not null"))
      0))

(defun emacs-anki-elisp-media-checksum (media name)
  "Return the checksum MEDIA recorded for NAME, or nil."
  (caar (sqlite-select (emacs-anki-elisp-media-handle media)
                       "select csum from media where fname = ?" (list name))))

(defun emacs-anki-elisp-media-forget-all (media)
  "Clear MEDIA's record, leaving the files alone.

What the server disagreed about is what this backend believes it holds, not
what is on disk.  The files are the user's; the record is this backend's
bookkeeping, and it is the bookkeeping that gets rebuilt."
  (sqlite-execute (emacs-anki-elisp-media-handle media) "delete from media")
  (emacs-anki-elisp-media-set-last-usn media 0))

;;; Names

(defconst emacs-anki-elisp-media--unsafe
  '("/" "\\" "\0")
  "What a media filename may not contain.

The server rejects these too.  A client that relies on it having done so is
the client that writes outside its media folder on the day it did not.")

(defun emacs-anki-elisp-media-safe-name-p (name)
  "Return non-nil when NAME is a media filename this will write."
  (and (stringp name)
       (not (string-empty-p name))
       (not (member name '("." "..")))
       (not (cl-some (lambda (bad) (string-search bad name))
                     emacs-anki-elisp-media--unsafe))))

(defun emacs-anki-elisp-media--path (media name)
  "Return where NAME belongs in MEDIA, or signal that it does not belong."
  (unless (emacs-anki-elisp-media-safe-name-p name)
    (signal 'emacs-anki-elisp-media-refused
            (list (format "%S is not a name this will write into the media folder"
                          name))))
  (expand-file-name name (emacs-anki-elisp-media-directory media)))

;;; Writing

(defun emacs-anki-elisp-media-store (media name bytes checksum)
  "Write BYTES as NAME in MEDIA, if they are what CHECKSUM says.

BYTES is a unibyte string -- what an archive yields.

A file that does not match is not written at all.  Keeping it would put a
file on disk under a name the collection trusts, whose checksum matches
nothing, so every later sync would fetch it again and find the same thing."
  (let ((path (emacs-anki-elisp-media--path media name)))
    ;; Bytes, not text.  A multibyte string's characters above 127 are not
    ;; the bytes a caller holding it believes they are, and its checksum was
    ;; taken from the same wrong string -- so the check below would agree and
    ;; the file on disk would be neither what arrived nor what was verified.
    (when (multibyte-string-p bytes)
      (signal 'emacs-anki-elisp-media-refused
              (list (format "%s was handed as text rather than as bytes" name))))
    (unless (equal (secure-hash 'sha1 bytes) checksum)
      (signal 'emacs-anki-elisp-media-refused
              (list (format "%s is not the file the server described" name))))
    (let ((coding-system-for-write 'binary))
      (with-temp-file path
        (set-buffer-multibyte nil)
        (insert bytes)))
    (sqlite-execute
     (emacs-anki-elisp-media-handle media)
     "insert or replace into media (fname, csum, mtime, dirty) values (?,?,?,0)"
     (list name checksum (truncate (float-time))))
    path))

;;; Writing a file as a client does

(defconst emacs-anki-elisp-media--disallowed "[][<>:\"/?*^\\|\0-\37\177]"
  "The characters Anki removes from a media filename.
Measured against Anki 26.8.1: these and nothing else, so `#', `%', `&', `$',
the C1 controls, zero width space and ideographic space all stay.")

(defconst emacs-anki-elisp-media--max-name-bytes 120
  "The longest filename, in bytes, Anki leaves alone.")

(defun emacs-anki-elisp-media--bytes (text)
  "Return how many bytes TEXT takes as UTF-8."
  (length (encode-coding-string text 'utf-8 t)))

(defun emacs-anki-elisp-media--split-name (name)
  "Return NAME as (STEM . EXTENSION), the extension keeping its dot.
A name that only begins with a dot has no extension."
  (let ((dot (let ((at nil) (start 0))
               (while (string-match "\\." name start)
                 (setq at (match-beginning 0) start (match-end 0)))
               at)))
    (if (and dot (> dot 0))
        (cons (substring name 0 dot) (substring name dot))
      (cons name ""))))

(defun emacs-anki-elisp-media--stem-limit (extension)
  "Return how many bytes of stem Anki keeps beside EXTENSION in a long name.

`120 - 2 - (the extension's length without its dot)', which leaves 119 bytes
with an extension and 118 without -- measured at both lengths and at several
extensions.  An extension long enough for that to leave no stem is not handled;
Anki cuts those differently and it is unmeasured."
  (- emacs-anki-elisp-media--max-name-bytes 2
     (max 0 (1- (emacs-anki-elisp-media--bytes extension)))))

(defun emacs-anki-elisp-media--cut (stem limit)
  "Return STEM cut on a character boundary to at most LIMIT bytes."
  (while (> (emacs-anki-elisp-media--bytes stem) limit)
    (setq stem (substring stem 0 -1)))
  stem)

(defun emacs-anki-elisp-media--truncate-name (name)
  "Return NAME, or what Anki keeps of it when it is longer than 120 bytes."
  (if (<= (emacs-anki-elisp-media--bytes name)
          emacs-anki-elisp-media--max-name-bytes)
      name
    (let ((parts (emacs-anki-elisp-media--split-name name)))
      (concat (emacs-anki-elisp-media--cut
               (car parts) (emacs-anki-elisp-media--stem-limit (cdr parts)))
              (cdr parts)))))

(defun emacs-anki-elisp-media-normalize-name (name)
  "Return the name Anki's `media.write_data' stores a file given as NAME under.

NFC, then the disallowed characters removed, then lowercase -- Anki lowercases
every media filename, which a client that links `Photo.JPG' from a note finds
out the hard way -- then `_' after a Windows device name standing alone before
the first dot, `_' on the end of a name ending in a dot or a space, and the cut
for a name past 120 bytes.  Each rule and the cases that tell it apart were
measured against Anki 26.8.1."
  (let* ((name (replace-regexp-in-string
                emacs-anki-elisp-media--disallowed ""
                (ucs-normalize-NFC-string name) t t))
         (name (downcase name))
         (name (replace-regexp-in-string
                "\\`\\(con\\|prn\\|aux\\|nul\\|com[1-9]\\|lpt[1-9]\\)\\(\\.\\|\\'\\)"
                "\\1_\\2" name))
         (name (if (string-match-p "[. ]\\'" name) (concat name "_") name)))
    (emacs-anki-elisp-media--truncate-name name)))

(defun emacs-anki-elisp-media--name-with-checksum (name checksum)
  "Return NAME with CHECKSUM between its stem and its extension.

When that is past 120 bytes the stem gives way and the checksum stays --
measured: a 119-byte name that collides becomes 76 characters, the checksum
and the extension, not 117 characters with the checksum cut off."
  (let* ((parts (emacs-anki-elisp-media--split-name name))
         (suffix (concat "-" checksum))
         (candidate (concat (car parts) suffix (cdr parts))))
    (if (<= (emacs-anki-elisp-media--bytes candidate)
            emacs-anki-elisp-media--max-name-bytes)
        candidate
      (concat (emacs-anki-elisp-media--cut
               (car parts) (- (emacs-anki-elisp-media--stem-limit (cdr parts))
                              (emacs-anki-elisp-media--bytes suffix)))
              suffix (cdr parts)))))

(defun emacs-anki-elisp-media-write (media name bytes)
  "Write BYTES into MEDIA's folder under NAME as Anki does; return the name used.

NAME is normalized by `emacs-anki-elisp-media-normalize-name'.  BYTES are
written as they are, which is why a multibyte string is refused: the caller
holds text, and its characters are not bytes.  The same bytes under a name the
folder already holds are not written again.  Different bytes do not replace
it: they are written under the name with their SHA-1 added before the
extension, and the first file is left as it was.

Nothing is recorded.  The scan that decides what a sync sends finds a file the
record does not know, so a file written here goes up with the next sync without
this function marking it."
  (when (multibyte-string-p bytes)
    (signal 'emacs-anki-elisp-media-refused
            (list (format "%s was handed as text rather than as bytes" name))))
  (let* ((fixed (emacs-anki-elisp-media-normalize-name name))
         (path (emacs-anki-elisp-media--path media fixed))
         (stored fixed))
    (when (and (file-exists-p path)
               (not (equal (emacs-anki-elisp-media--file-bytes path) bytes)))
      (setq stored (emacs-anki-elisp-media--name-with-checksum
                    fixed (secure-hash 'sha1 bytes))
            path (emacs-anki-elisp-media--path media stored)))
    (unless (file-exists-p path)
      (let ((coding-system-for-write 'binary))
        (with-temp-file path
          (set-buffer-multibyte nil)
          (insert bytes))))
    stored))

(defun emacs-anki-elisp-media-note-sent (media name checksum)
  "Record that NAME, already in MEDIA's folder, has reached a server.

Separate from storing, which writes the file: this one is for a file that was
here first.  Without it the next scan finds the same file undescribed and
uploads it again, on every sync, forever."
  (sqlite-execute
   (emacs-anki-elisp-media-handle media)
   "insert or replace into media (fname, csum, mtime, dirty) values (?,?,?,0)"
   (list name checksum
         (emacs-anki-elisp-media--mtime
          (expand-file-name name (emacs-anki-elisp-media-directory media))))))

(defun emacs-anki-elisp-media-remove (media name)
  "Remove NAME from MEDIA, on disk and in the record.

A deletion for a file this machine never had is not an error: the server
reports every deletion since the last update number, including files this
collection never downloaded."
  (when (emacs-anki-elisp-media-safe-name-p name)
    (let ((path (expand-file-name name (emacs-anki-elisp-media-directory media))))
      (when (file-exists-p path)
        (delete-file path)))
    (sqlite-execute (emacs-anki-elisp-media-handle media)
                    "delete from media where fname = ?" (list name))))

;;; What changed here

(defun emacs-anki-elisp-media--file-bytes (path)
  "Return the bytes of PATH."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally path)
    (buffer-string)))

(defun emacs-anki-elisp-media--mtime (path)
  "Return PATH's modification time as whole seconds."
  (truncate (float-time (file-attribute-modification-time
                         (file-attributes path)))))

(defun emacs-anki-elisp-media--recorded (media)
  "Return what MEDIA's record holds, as (NAME CHECKSUM MTIME) rows."
  (sqlite-select (emacs-anki-elisp-media-handle media)
                 "select fname, csum, mtime from media where csum is not null"))

(defun emacs-anki-elisp-media-local-changes (media)
  "Return what MEDIA's folder holds that no server has, as (NAME . CHECKSUM).

A nil checksum is a deletion: the record holds the file and the folder no
longer does.

A file whose recorded modification time still matches, and is older than the
current second, is taken as unchanged without being read.  Hashing everything
on every sync is correct and slow -- a collection with a thousand images would
read all of them to learn that none had changed -- and the recorded time is
why Anki's schema carries the column.

Anything in the folder that is not a plain file with a name a sync could have
produced is skipped rather than refused, so one odd entry does not stop the
rest from going."
  (let* ((directory (emacs-anki-elisp-media-directory media))
         (recorded (emacs-anki-elisp-media--recorded media))
         (known (make-hash-table :test #'equal))
         (changes nil))
    (dolist (row recorded)
      (puthash (nth 0 row) (cons (nth 1 row) (nth 2 row)) known))
    ;; Sorted: the order files are uploaded in is then the same on every run
    ;; and on every machine, which makes an archive something that can be
    ;; compared against an expectation rather than only inspected.
    (dolist (name (and (file-directory-p directory)
                       (directory-files directory)))
      (let ((path (expand-file-name name directory)))
        (when (and (emacs-anki-elisp-media-safe-name-p name)
                   (file-regular-p path))
          (let* ((entry (gethash name known))
                 (mtime (emacs-anki-elisp-media--mtime path)))
            (if (and entry (equal (cdr entry) mtime)
                     ;; A file whose time is the current second is not
                     ;; trusted: recorded and replaced inside one second look
                     ;; identical to the clock, and a script that writes a
                     ;; file, syncs, and writes it again does exactly that.
                     ;; Everything older takes the cheap path.
                     (< mtime (truncate (float-time))))
                ;; Untouched since it was recorded.
                (remhash name known)
              (let ((checksum (secure-hash
                               'sha1 (emacs-anki-elisp-media--file-bytes path))))
                (if (and entry (equal (car entry) checksum))
                    ;; Touched but not changed -- a copy back over itself, say.
                    ;; Bring the recorded time up to date so the next sync can
                    ;; take the cheap path again.
                    (progn
                      (sqlite-execute (emacs-anki-elisp-media-handle media)
                                      "update media set mtime = ? where fname = ?"
                                      (list mtime name))
                      (remhash name known))
                  (push (cons name checksum) changes)
                  (remhash name known))))))))
    ;; Whatever the record still claims is no longer on disk.
    (maphash (lambda (name _entry) (push (cons name nil) changes)) known)
    (nreverse changes)))

;;; Packing them to send

(defun emacs-anki-elisp-media-archive (media changes)
  "Return the archive carrying CHANGES out of MEDIA's folder.

CHANGES is what `emacs-anki-elisp-media-local-changes' answers.  Files are
entered under their index and named in `_meta', which on the way up is an
array of [filename, entry name] pairs.  A deletion is a pair whose second
element is null and carries no entry at all -- an entry with no bytes would
be an empty file, which is a different thing and one the other devices would
then show.

The download direction's `_meta' is an object rather than an array.  Using
that shape here is answered with HTTP 400, so the two are kept apart on
purpose."
  (let ((entries nil)
        (meta nil)
        (index 0))
    (dolist (change changes)
      (let ((name (car change))
            (checksum (cdr change)))
        (if (null checksum)
            (push (vector name nil) meta)
          (let ((label (number-to-string index)))
            (push (cons label (emacs-anki-elisp-media--file-bytes
                               (emacs-anki-elisp-media--path media name)))
                  entries)
            (push (vector name label) meta)
            (setq index (1+ index))))))
    (emacs-anki-elisp-zip-write
     (append (nreverse entries)
             (list (cons "_meta"
                         ;; Encoded, because an archive carries bytes and
                         ;; `json-serialize' answers with text -- multibyte
                         ;; even when every character in it is ASCII.
                         ;;
                         ;; Without the copy: `encode-coding-string' with its
                         ;; NOCOPY argument hands back the very string it was
                         ;; given when there is nothing to convert, which for
                         ;; an all-ASCII name is still the multibyte one.
                         (encode-coding-string
                          (json-serialize (vconcat (nreverse meta))
                                          ;; nil is the JSON null here, which
                                          ;; is what marks a deletion.
                                          :null-object nil)
                          'utf-8)))))))

(provide 'emacs-anki-elisp-media)
;;; emacs-anki-elisp-media.el ends here
