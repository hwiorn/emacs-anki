;;; emacs-anki-elisp-zip.el --- Reading a stored archive -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-media-sync.allium
;;
;; Anki stores media in archives with no compression at all -- measured, not
;; assumed: every entry in the archive its sync server sent reports the
;; `stored' method, and the file contents are legible in a hex dump.  That is
;; what makes media reachable from Emacs, which can decompress gzip and
;; compress nothing.  A stored archive is a container: headers around bytes.
;;
;; This file knows nothing about Anki.  It is also the piece most likely to be
;; handed something malformed by a server having a bad day, so the half of it
;; that matters is refusing: a reader that returns the entries it parsed
;; before hitting a truncation writes real files out of a broken archive, and
;; every one of them is wrong.

;;; Code:

(define-error 'emacs-anki-elisp-zip-invalid
  "This archive cannot be read")

(defconst emacs-anki-elisp-zip--end-signature "PK\005\006"
  "The end-of-central-directory record's marker.")

(defconst emacs-anki-elisp-zip--central-signature "PK\001\002"
  "A central directory record's marker.")

(defconst emacs-anki-elisp-zip--local-signature "PK\003\004"
  "A local file header's marker.")

(defconst emacs-anki-elisp-zip--stored 0
  "The compression method meaning the bytes are stored as they are.")

;;; Numbers

(defun emacs-anki-elisp-zip--u16 (bytes offset)
  "Return the little-endian 16-bit number at OFFSET in BYTES."
  (logior (aref bytes offset) (ash (aref bytes (1+ offset)) 8)))

(defun emacs-anki-elisp-zip--u32 (bytes offset)
  "Return the little-endian 32-bit number at OFFSET in BYTES."
  (logior (emacs-anki-elisp-zip--u16 bytes offset)
          (ash (emacs-anki-elisp-zip--u16 bytes (+ offset 2)) 16)))

(defun emacs-anki-elisp-zip--need (bytes offset length what)
  "Signal unless BYTES holds LENGTH bytes from OFFSET, naming WHAT."
  (when (or (< offset 0) (> (+ offset length) (length bytes)))
    (signal 'emacs-anki-elisp-zip-invalid
            (list (format "the archive ends before its %s does" what)))))

;;; The checksum

(defvar emacs-anki-elisp-zip--crc-table nil
  "The CRC-32 lookup table, built once on first use.")

(defun emacs-anki-elisp-zip--crc-table ()
  "Return the CRC-32 table, building it if this is the first call."
  (or emacs-anki-elisp-zip--crc-table
      (setq emacs-anki-elisp-zip--crc-table
            ;; The table is returned after the loop rather than as
            ;; `dotimes' result form: that form rebinds the counter, and a
            ;; result that does not mention it compiles with a warning.
            (let ((table (make-vector 256 0)))
              (dotimes (n 256)
                (let ((c n))
                  (dotimes (_ 8)
                    (setq c (if (= 1 (logand c 1))
                                (logxor #xEDB88320 (ash c -1))
                              (ash c -1))))
                  (aset table n c)))
              table))))

(defun emacs-anki-elisp-zip-crc32 (bytes)
  "Return the CRC-32 of BYTES, as the archive format defines it."
  (let ((table (emacs-anki-elisp-zip--crc-table))
        (crc #xFFFFFFFF)
        (i 0)
        (end (length bytes)))
    (while (< i end)
      (setq crc (logxor (aref table (logand (logxor crc (aref bytes i)) #xFF))
                        (ash crc -8)))
      (setq i (1+ i)))
    (logxor crc #xFFFFFFFF)))

;;; Reading

(defun emacs-anki-elisp-zip--end-record (bytes)
  "Return the offset of the end-of-central-directory record in BYTES.

Searched from the back, because the record sits last and may be followed by a
comment.  Absent means these bytes are not an archive -- which is the honest
answer for a truncated download, and a better one than the entries that
happened to arrive before the connection dropped."
  (let ((start (max 0 (- (length bytes) 65557)))
        (at (- (length bytes) 22))
        (found nil))
    (while (and (not found) (>= at start))
      (if (and (>= (- (length bytes) at) 4)
               (equal (substring bytes at (+ at 4))
                      emacs-anki-elisp-zip--end-signature))
          (setq found at)
        (setq at (1- at))))
    (unless found
      (signal 'emacs-anki-elisp-zip-invalid
              (list "these bytes carry no archive directory")))
    found))

(defun emacs-anki-elisp-zip--entry (bytes central)
  "Return the (NAME . CONTENT) the central directory record at CENTRAL names.

The data is read through the local header rather than the directory, because
the local header is the record that actually precedes the bytes, and its name
and extra fields can be longer than the directory's copy.  Both are checked
for the compression method: a disagreement between them is its own reason to
refuse."
  (emacs-anki-elisp-zip--need bytes central 46 "directory record")
  (unless (equal (substring bytes central (+ central 4))
                 emacs-anki-elisp-zip--central-signature)
    (signal 'emacs-anki-elisp-zip-invalid
            (list "a directory record does not start where it should")))
  (let* ((central-method (emacs-anki-elisp-zip--u16 bytes (+ central 10)))
         (crc (emacs-anki-elisp-zip--u32 bytes (+ central 16)))
         (size (emacs-anki-elisp-zip--u32 bytes (+ central 24)))
         (name-length (emacs-anki-elisp-zip--u16 bytes (+ central 28)))
         (local (emacs-anki-elisp-zip--u32 bytes (+ central 42))))
    (emacs-anki-elisp-zip--need bytes (+ central 46) name-length "entry name")
    (let ((name (decode-coding-string
                 (substring bytes (+ central 46) (+ central 46 name-length))
                 'utf-8 t)))
      (emacs-anki-elisp-zip--need bytes local 30 "file header")
      (unless (equal (substring bytes local (+ local 4))
                     emacs-anki-elisp-zip--local-signature)
        (signal 'emacs-anki-elisp-zip-invalid
                (list (format "the header for %s is not where the archive said"
                              name))))
      (let ((local-method (emacs-anki-elisp-zip--u16 bytes (+ local 8))))
        (unless (and (= central-method emacs-anki-elisp-zip--stored)
                     (= local-method emacs-anki-elisp-zip--stored))
          ;; Emacs can decompress gzip and nothing else, and a deflated entry
          ;; read as though it were stored produces bytes that are not the
          ;; file.  Anki stores media uncompressed, so this says the archive
          ;; is not one of Anki's rather than that this reader is unfinished.
          (signal 'emacs-anki-elisp-zip-invalid
                  (list (format "%s is stored with compression method %d, and \
this reads only uncompressed entries"
                                name (if (/= local-method
                                            emacs-anki-elisp-zip--stored)
                                         local-method
                                       central-method))))))
      (let* ((data (+ local 30
                      (emacs-anki-elisp-zip--u16 bytes (+ local 26))
                      (emacs-anki-elisp-zip--u16 bytes (+ local 28)))))
        (emacs-anki-elisp-zip--need bytes data size (format "entry %s" name))
        (let ((content (substring bytes data (+ data size))))
          (unless (= (emacs-anki-elisp-zip-crc32 content) crc)
            ;; Structurally sound and wrong, which no amount of parsing
            ;; notices.  Writing it would put a corrupt file on disk under a
            ;; name the collection trusts.
            (signal 'emacs-anki-elisp-zip-invalid
                    (list (format "%s does not match its checksum" name))))
          (cons name content))))))

(defun emacs-anki-elisp-zip-entries (bytes)
  "Return the entries of the stored archive BYTES, as (NAME . CONTENT).

CONTENT is the file's bytes.  Signals `emacs-anki-elisp-zip-invalid', saying
what was wrong, rather than returning the part that parsed."
  (unless (stringp bytes)
    (signal 'emacs-anki-elisp-zip-invalid (list "no archive to read")))
  (let* ((end (emacs-anki-elisp-zip--end-record bytes))
         (count (emacs-anki-elisp-zip--u16 bytes (+ end 10)))
         (at (emacs-anki-elisp-zip--u32 bytes (+ end 16)))
         (entries nil))
    (dotimes (_ count)
      (let ((entry (emacs-anki-elisp-zip--entry bytes at)))
        (push entry entries)
        ;; On to the next record: the fixed part plus the three variable ones.
        (setq at (+ at 46
                    (emacs-anki-elisp-zip--u16 bytes (+ at 28))
                    (emacs-anki-elisp-zip--u16 bytes (+ at 30))
                    (emacs-anki-elisp-zip--u16 bytes (+ at 32))))))
    (nreverse entries)))

;;; Writing

(defun emacs-anki-elisp-zip--put16 (value)
  "Return VALUE as two little-endian bytes."
  (unibyte-string (logand value #xFF) (logand (ash value -8) #xFF)))

(defun emacs-anki-elisp-zip--put32 (value)
  "Return VALUE as four little-endian bytes."
  (concat (emacs-anki-elisp-zip--put16 (logand value #xFFFF))
          (emacs-anki-elisp-zip--put16 (logand (ash value -16) #xFFFF))))

(defconst emacs-anki-elisp-zip--version 20
  "The format version written into a header.  Nothing here needs a later one.")

(defun emacs-anki-elisp-zip-write (entries)
  "Return a stored archive holding ENTRIES, a list of (NAME . BYTES).

Stored rather than compressed, which is both what Emacs can do and what Anki
does: its own media archives report the stored method throughout.

Entry names are written as they are given.  Anki's media archives name their
entries by index and keep the real filenames in a `_meta' entry, so the names
here are ASCII and no encoding flag is needed."
  (let ((local "")
        (central "")
        (offset 0)
        (count 0))
    (dolist (entry entries)
      (let ((name (car entry))
            (content (cdr entry)))
        (when (multibyte-string-p content)
          ;; The same trap as writing a media file: a string whose characters
          ;; are above 127 is not the bytes it looks like, and the header's
          ;; length and checksum would describe something else.
          (signal 'emacs-anki-elisp-zip-invalid
                  (list (format "%s was handed as text rather than as bytes" name))))
        (let ((crc (emacs-anki-elisp-zip-crc32 content))
              (size (length content)))
          (setq local
                (concat local
                        emacs-anki-elisp-zip--local-signature
                        (emacs-anki-elisp-zip--put16 emacs-anki-elisp-zip--version)
                        (emacs-anki-elisp-zip--put16 0)          ; flags
                        (emacs-anki-elisp-zip--put16
                         emacs-anki-elisp-zip--stored)
                        (emacs-anki-elisp-zip--put16 0)          ; time
                        (emacs-anki-elisp-zip--put16 0)          ; date
                        (emacs-anki-elisp-zip--put32 crc)
                        (emacs-anki-elisp-zip--put32 size)       ; stored, so
                        (emacs-anki-elisp-zip--put32 size)       ; both equal
                        (emacs-anki-elisp-zip--put16 (length name))
                        (emacs-anki-elisp-zip--put16 0)          ; extra
                        name content))
          (setq central
                (concat central
                        emacs-anki-elisp-zip--central-signature
                        (emacs-anki-elisp-zip--put16 emacs-anki-elisp-zip--version)
                        (emacs-anki-elisp-zip--put16 emacs-anki-elisp-zip--version)
                        (emacs-anki-elisp-zip--put16 0)          ; flags
                        (emacs-anki-elisp-zip--put16
                         emacs-anki-elisp-zip--stored)
                        (emacs-anki-elisp-zip--put16 0)          ; time
                        (emacs-anki-elisp-zip--put16 0)          ; date
                        (emacs-anki-elisp-zip--put32 crc)
                        (emacs-anki-elisp-zip--put32 size)
                        (emacs-anki-elisp-zip--put32 size)
                        (emacs-anki-elisp-zip--put16 (length name))
                        (emacs-anki-elisp-zip--put16 0)          ; extra
                        (emacs-anki-elisp-zip--put16 0)          ; comment
                        (emacs-anki-elisp-zip--put16 0)          ; disk
                        (emacs-anki-elisp-zip--put16 0)          ; internal
                        (emacs-anki-elisp-zip--put32 0)          ; external
                        (emacs-anki-elisp-zip--put32 offset)
                        name))
          (setq offset (+ offset 30 (length name) size))
          (setq count (1+ count)))))
    (concat local central
            emacs-anki-elisp-zip--end-signature
            (emacs-anki-elisp-zip--put16 0)                      ; this disk
            (emacs-anki-elisp-zip--put16 0)                      ; disk with cd
            (emacs-anki-elisp-zip--put16 count)
            (emacs-anki-elisp-zip--put16 count)
            (emacs-anki-elisp-zip--put32 (length central))
            (emacs-anki-elisp-zip--put32 offset)
            (emacs-anki-elisp-zip--put16 0))))                   ; comment

(provide 'emacs-anki-elisp-zip)
;;; emacs-anki-elisp-zip.el ends here
