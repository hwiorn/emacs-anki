;;; emacs-anki-elisp-zip-test.el --- Reading a stored archive -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-media-sync.allium
;; Spec:     docs/specs/2026-09-14-media-sync-design.md
;;
;; `test/data/media-download.zip' is not a constructed fixture.  It is the
;; 589 bytes Anki 26.8.1's own sync server sent in answer to a
;; `downloadFiles' request, kept because an archive a server really produced
;; is the only one whose quirks are the ones that matter.
;;
;; Half of these tests are about refusing.  A reader that returns the entries
;; it managed to parse before hitting a truncation writes real files out of a
;; broken archive, and every one of them is wrong.

;;; Code:

(require 'ert)
(defconst emacs-anki-elisp-zip-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "lisp/vendor" "test"))
  (add-to-list 'load-path (expand-file-name dir emacs-anki-elisp-zip-test--root)))
(require 'emacs-anki-elisp-zip)

(defun emacs-anki-elisp-zip-test--bytes (name)
  "Return the bytes of test data file NAME."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally
     (expand-file-name (concat "test/data/" name) emacs-anki-elisp-zip-test--root))
    (buffer-string)))

(ert-deftest emacs-anki-elisp-zip-test-reads-the-archive-a-server-sent ()
  "A real download archive is read entry by entry.

Two files and the `_meta' map naming them, exactly as the server sent them."
  (let ((entries (emacs-anki-elisp-zip-entries
                  (emacs-anki-elisp-zip-test--bytes "media-download.zip"))))
    (should (equal (sort (mapcar #'car entries) #'string<) '("0" "1" "_meta")))
    (should (equal (cdr (assoc "_meta" entries))
                   "{\"0\":\"pic.png\",\"1\":\"note.txt\"}"))))

(ert-deftest emacs-anki-elisp-zip-test-the-bytes-survive ()
  "An entry's bytes come out as they went in, including the leading 0x89.

A PNG begins with a byte above 127.  A reader that let the archive through a
multibyte decoder anywhere would mangle exactly that byte and leave the rest
looking fine."
  (let* ((entries (emacs-anki-elisp-zip-entries
                   (emacs-anki-elisp-zip-test--bytes "media-download.zip")))
         (png (cdr (assoc "0" entries))))
    (should (= (length png) 75))
    (should (equal (append (substring png 0 8) nil)
                   '(137 80 78 71 13 10 26 10)))
    ;; And the end, because a reader that drops the last byte of every entry
    ;; passes every test that only looks at the beginning.  A PNG closes with
    ;; its IEND chunk and that chunk's own checksum, so the last eight bytes
    ;; are fixed by the format rather than by this file.
    (should (equal (append (substring png -8) nil)
                   '(73 69 78 68 174 66 96 130)))))

(ert-deftest emacs-anki-elisp-zip-test-sizes-match-the-directory ()
  "Every entry is exactly as long as the archive said it would be."
  (let ((entries (emacs-anki-elisp-zip-entries
                  (emacs-anki-elisp-zip-test--bytes "media-download.zip"))))
    (should (= (length (cdr (assoc "0" entries))) 75))
    (should (= (length (cdr (assoc "1" entries))) 220))
    (should (= (length (cdr (assoc "_meta" entries))) 30))))

;;; Refusing

(ert-deftest emacs-anki-elisp-zip-test-a-truncated-archive-is-refused ()
  "Cutting the archive short refuses it rather than yielding what survived.

The entries before the cut are real and readable, which is the trap: a reader
that returns them writes files out of an archive that never finished
arriving."
  (let ((whole (emacs-anki-elisp-zip-test--bytes "media-download.zip")))
    (should-error (emacs-anki-elisp-zip-entries
                   (substring whole 0 (- (length whole) 40)))
                  :type 'emacs-anki-elisp-zip-invalid)))

(ert-deftest emacs-anki-elisp-zip-test-something-that-is-not-an-archive-is-refused ()
  "Bytes with no end record are refused by name, not parsed hopefully."
  (should-error (emacs-anki-elisp-zip-entries "not a zip at all")
                :type 'emacs-anki-elisp-zip-invalid)
  (should-error (emacs-anki-elisp-zip-entries "")
                :type 'emacs-anki-elisp-zip-invalid))

(ert-deftest emacs-anki-elisp-zip-test-a-compressed-entry-is-refused-by-name ()
  "An entry that is deflated is refused, saying so.

Emacs can decompress gzip and nothing else, and a deflated entry read as
though it were stored produces bytes that are not the file.  Anki stores
media uncompressed, so this says the archive is not one of Anki's rather than
that the reader is incomplete."
  (let* ((whole (emacs-anki-elisp-zip-test--bytes "media-download.zip"))
         ;; The compression method sits at offset 8 of a local header and 10
         ;; of a central directory record.  Method 8 is deflate.
         (deflated (copy-sequence whole)))
    (aset deflated 8 8)
    (let ((err (should-error (emacs-anki-elisp-zip-entries deflated)
                             :type 'emacs-anki-elisp-zip-invalid)))
      (should (string-match-p "compress" (format "%S" err))))))

(ert-deftest emacs-anki-elisp-zip-test-a-corrupt-entry-is-refused ()
  "An entry whose checksum does not match its bytes is refused.

The archive is well formed and the bytes are wrong, which no amount of
structural parsing notices.  Writing that file would put a corrupt image on
disk under a name the collection trusts."
  (let* ((whole (emacs-anki-elisp-zip-test--bytes "media-download.zip"))
         (damaged (copy-sequence whole)))
    ;; Flip a byte inside the first entry's data, past its 30-byte header and
    ;; one-character name.
    (aset damaged 40 (logxor (aref damaged 40) 255))
    (should-error (emacs-anki-elisp-zip-entries damaged)
                  :type 'emacs-anki-elisp-zip-invalid)))

(ert-deftest emacs-anki-elisp-zip-test-the-checksum-is-the-real-one ()
  "The reader computes CRC-32 the way the format defines it.

Checked against values the format's own test vector fixes, because a
checksum routine that is wrong in a consistent way agrees with itself on
every archive it made and with nobody else's."
  (should (= (emacs-anki-elisp-zip-crc32 "") 0))
  (should (= (emacs-anki-elisp-zip-crc32 "a") #xE8B7BE43))
  (should (= (emacs-anki-elisp-zip-crc32 "abc") #x352441C2))
  (should (= (emacs-anki-elisp-zip-crc32 "123456789") #xCBF43926)))

;;; Writing

(ert-deftest emacs-anki-elisp-zip-test-what-is-written-can-be-read ()
  "An archive this writes is one this reads, with the bytes intact."
  (let* ((png (unibyte-string 137 80 78 71 13 10 26 10 0 255))
         (archive (emacs-anki-elisp-zip-write
                   `(("0" . ,png) ("_meta" . "[[\"pic.png\",\"0\"]]"))))
         (entries (emacs-anki-elisp-zip-entries archive)))
    (should (equal (mapcar #'car entries) '("0" "_meta")))
    (should (equal (cdr (assoc "0" entries)) png))
    (should (equal (cdr (assoc "_meta" entries)) "[[\"pic.png\",\"0\"]]"))))

(ert-deftest emacs-anki-elisp-zip-test-a-written-archive-looks-like-one ()
  "The bytes are an archive's bytes, not merely ones this reader accepts.

Asserted on the header rather than on the round trip: a writer and a reader
that agree with each other and with nobody else pass every round-trip test
there is, and Anki's server refuses the result."
  (let ((archive (emacs-anki-elisp-zip-write '(("a" . "xy")))))
    (should (equal (substring archive 0 4) "PK\003\004"))
    ;; Stored, with no flags set.
    (should (= (aref archive 8) 0))
    (should (= (aref archive 9) 0))
    (should (= (aref archive 6) 0))
    ;; The sizes are the real ones, both of them, because stored means equal.
    (should (= (aref archive 18) 2))
    (should (= (aref archive 22) 2))
    ;; And it ends with an end-of-central-directory record.
    (should (string-match-p "PK\005\006" archive))))

(ert-deftest emacs-anki-elisp-zip-test-a-written-entry-carries-its-checksum ()
  "Each entry's recorded checksum is the checksum of its bytes.

A writer that puts zero there produces an archive every reader refuses --
including this one, which is how the test would notice, and Anki's server,
which is how a user would."
  (let* ((content "hello media")
         (archive (emacs-anki-elisp-zip-write `(("0" . ,content)))))
    ;; The local header's checksum field, at offset 14.
    (should (= (logior (aref archive 14)
                       (ash (aref archive 15) 8)
                       (ash (aref archive 16) 16)
                       (ash (aref archive 17) 24))
               (emacs-anki-elisp-zip-crc32 content)))))

(ert-deftest emacs-anki-elisp-zip-test-an-empty-archive-is-still-an-archive ()
  "Nothing to send still produces something a server can read."
  (let ((archive (emacs-anki-elisp-zip-write nil)))
    (should (equal (emacs-anki-elisp-zip-entries archive) nil))))

(ert-deftest emacs-anki-elisp-zip-test-writing-takes-bytes-not-text ()
  "A multibyte string is refused rather than written as whatever it encodes to.

The same trap as writing a media file: a string whose characters are above
127 is not the bytes it looks like, and the archive would carry a length and
a checksum for something else."
  (should-error (emacs-anki-elisp-zip-write `(("0" . ,(string 137 80))))
                :type 'emacs-anki-elisp-zip-invalid))

(provide 'emacs-anki-elisp-zip-test)
;;; emacs-anki-elisp-zip-test.el ends here
