;;; emacs-anki-elisp-media-test.el --- The media folder and its record -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-media-sync.allium
;; Spec:     docs/specs/2026-09-14-media-sync-design.md
;;
;; What a client writes when it trusts a server too far is most of what these
;; tests are about.  The server is supposed to reject a filename carrying a
;; path separator, and a client that relies on it having done so is the
;; client that writes outside its own media folder on the day it did not.

;;; Code:

(require 'ert)
(require 'cl-lib)
(defconst emacs-anki-elisp-media-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "lisp/vendor" "test"))
  (add-to-list 'load-path (expand-file-name dir emacs-anki-elisp-media-test--root)))
(require 'emacs-anki-elisp-media)
(require 'emacs-anki-elisp-zip)
(require 'json)

(defmacro emacs-anki-elisp-media-test--with (media &rest body)
  "Bind MEDIA to a media record beside a collection in a fresh directory."
  (declare (indent 1))
  `(let* ((dir (make-temp-file "emacs-anki-media" t))
          (collection (expand-file-name "collection.anki2" dir))
          (,media (emacs-anki-elisp-media-open collection)))
     (unwind-protect (progn ,@body)
       (emacs-anki-elisp-media-close ,media)
       (delete-directory dir t))))

;;; The record

(ert-deftest emacs-anki-elisp-media-test-opening-makes-the-folder-and-the-record ()
  "Opening creates the media folder and the database Anki keeps beside it."
  (emacs-anki-elisp-media-test--with media
    (should (file-directory-p (emacs-anki-elisp-media-directory media)))
    (should (string-suffix-p "collection.media"
                             (directory-file-name
                              (emacs-anki-elisp-media-directory media))))
    (should (file-exists-p (emacs-anki-elisp-media-record-path media)))
    (should (string-suffix-p "collection.media.db2"
                             (emacs-anki-elisp-media-record-path media)))))

(ert-deftest emacs-anki-elisp-media-test-the-update-number-starts-at-zero ()
  "A collection that has never synced media asks from the beginning."
  (emacs-anki-elisp-media-test--with media
    (should (= (emacs-anki-elisp-media-last-usn media) 0))))

(ert-deftest emacs-anki-elisp-media-test-the-update-number-survives-a-reopen ()
  "The number is what makes the next media sync incremental.

Kept in the file rather than in memory, because a sync that forgot it would
download every file in the collection again on every run."
  (let* ((dir (make-temp-file "emacs-anki-media" t))
         (collection (expand-file-name "collection.anki2" dir))
         (media (emacs-anki-elisp-media-open collection)))
    (unwind-protect
        (progn
          (emacs-anki-elisp-media-set-last-usn media 42)
          (emacs-anki-elisp-media-close media)
          (setq media (emacs-anki-elisp-media-open collection))
          (should (= (emacs-anki-elisp-media-last-usn media) 42)))
      (emacs-anki-elisp-media-close media)
      (delete-directory dir t))))

;;; Writing

(ert-deftest emacs-anki-elisp-media-test-a-file-is-written-with-its-bytes ()
  "A file whose checksum matches is written, byte for byte."
  (emacs-anki-elisp-media-test--with media
    ;; `unibyte-string', not `string': the latter makes a multibyte string
    ;; out of anything above 127, and what comes out of an archive is bytes.
    (let ((bytes (unibyte-string 137 80 78 71 13 10 26 10 0 255 128)))
      (emacs-anki-elisp-media-store media "pic.png" bytes
                                    (secure-hash 'sha1 bytes))
      (let ((path (expand-file-name "pic.png"
                                    (emacs-anki-elisp-media-directory media))))
        (should (file-exists-p path))
        (with-temp-buffer
          (set-buffer-multibyte nil)
          (insert-file-contents-literally path)
          (should (equal (buffer-string) bytes)))))))

(ert-deftest emacs-anki-elisp-media-test-text-that-is-not-bytes-is-refused ()
  "A multibyte string is refused rather than written as whatever it encodes to.

An archive yields bytes.  A caller holding text instead has a string whose
characters above 127 are not the bytes it thinks they are, and writing it
produces a file that is neither what was downloaded nor what was checked --
and the checksum agrees, because it was taken from the same wrong string."
  (emacs-anki-elisp-media-test--with media
    (let ((text (string 137 80 78 71)))
      (should (multibyte-string-p text))
      (should-error (emacs-anki-elisp-media-store media "pic.png" text
                                                  (secure-hash 'sha1 text))
                    :type 'emacs-anki-elisp-media-refused))))

(ert-deftest emacs-anki-elisp-media-test-a-stored-file-is-recorded ()
  "Storing records the name and checksum, so the next sync knows it is here."
  (emacs-anki-elisp-media-test--with media
    (let ((bytes "hello"))
      (emacs-anki-elisp-media-store media "note.txt" bytes
                                    (secure-hash 'sha1 bytes))
      (should (equal (emacs-anki-elisp-media-checksum media "note.txt")
                     (secure-hash 'sha1 bytes)))
      (should (= (emacs-anki-elisp-media-count media) 1)))))

(ert-deftest emacs-anki-elisp-media-test-a-file-that-does-not-match-is-not-written ()
  "A downloaded file whose checksum differs is refused, and nothing is written.

Keeping it would put a file on disk under a name the collection trusts, and
its checksum would match nothing, so every later sync would fetch it again."
  (emacs-anki-elisp-media-test--with media
    (should-error (emacs-anki-elisp-media-store
                   media "pic.png" "actual bytes"
                   (secure-hash 'sha1 "what the server promised"))
                  :type 'emacs-anki-elisp-media-refused)
    (should-not (file-exists-p
                 (expand-file-name "pic.png"
                                   (emacs-anki-elisp-media-directory media))))
    (should (= (emacs-anki-elisp-media-count media) 0))))

(ert-deftest emacs-anki-elisp-media-test-a-name-that-escapes-the-folder-is-refused ()
  "A filename carrying a path separator is refused before anything is opened.

The server is supposed to reject these.  A client that relies on it having
done so writes outside its media folder on the day it did not."
  (emacs-anki-elisp-media-test--with media
    (dolist (name '("../escape.txt" "sub/dir.txt" "/absolute.txt"
                    "..\\windows.txt" "." ".." ""))
      (should-error (emacs-anki-elisp-media-store media name "x"
                                                  (secure-hash 'sha1 "x"))
                    :type 'emacs-anki-elisp-media-refused))
    (should (= (emacs-anki-elisp-media-count media) 0))))

(ert-deftest emacs-anki-elisp-media-test-an-ordinary-name-is-allowed ()
  "The refusal is about separators, not about punctuation in general."
  (emacs-anki-elisp-media-test--with media
    (dolist (name '("pic.png" "a b.jpg" "한글.png" "dots.in.name.txt"
                    "paren(1).mp3" "-leading-dash.png"))
      (emacs-anki-elisp-media-store media name "x" (secure-hash 'sha1 "x")))
    (should (= (emacs-anki-elisp-media-count media) 6))))

;;; Removing

(ert-deftest emacs-anki-elisp-media-test-a-deleted-file-goes-from-disk-and-record ()
  "A file the server reports as deleted stops being here.

A card that went on showing an image the collection no longer has would be
showing something nobody else can see."
  (emacs-anki-elisp-media-test--with media
    (let ((bytes "hello"))
      (emacs-anki-elisp-media-store media "gone.txt" bytes
                                    (secure-hash 'sha1 bytes)))
    (emacs-anki-elisp-media-remove media "gone.txt")
    (should-not (file-exists-p
                 (expand-file-name "gone.txt"
                                   (emacs-anki-elisp-media-directory media))))
    (should (= (emacs-anki-elisp-media-count media) 0))))

(ert-deftest emacs-anki-elisp-media-test-removing-what-is-not-here-is-quiet ()
  "A deletion for a file this machine never had is not an error.

The server reports every deletion since the last update number, including
files this collection never downloaded."
  (emacs-anki-elisp-media-test--with media
    (emacs-anki-elisp-media-remove media "never-had.txt")
    (should (= (emacs-anki-elisp-media-count media) 0))))

(ert-deftest emacs-anki-elisp-media-test-forgetting-clears-the-record-not-the-files ()
  "A bad sanity check clears the record so the next sync rebuilds it.

The files stay: they are the user's, and the disagreement is about what this
backend believes it has, not about what is on disk."
  (emacs-anki-elisp-media-test--with media
    (emacs-anki-elisp-media-store media "keep.txt" "x" (secure-hash 'sha1 "x"))
    (emacs-anki-elisp-media-set-last-usn media 9)
    (emacs-anki-elisp-media-forget-all media)
    (should (= (emacs-anki-elisp-media-last-usn media) 0))
    (should (= (emacs-anki-elisp-media-count media) 0))
    (should (file-exists-p
             (expand-file-name "keep.txt"
                               (emacs-anki-elisp-media-directory media))))))

;;; What the folder gained and lost

(defun emacs-anki-elisp-media-test--drop (media name content)
  "Put a file called NAME into MEDIA's folder without recording it.
What a user does when they copy an image in by hand."
  (let ((coding-system-for-write 'binary))
    (with-temp-file (expand-file-name name
                                      (emacs-anki-elisp-media-directory media))
      (set-buffer-multibyte nil)
      (insert content))))

(ert-deftest emacs-anki-elisp-media-test-a-file-put-there-by-hand-is-noticed ()
  "A file in the folder that the record does not describe is one to send.

This is the case media upload exists for: nothing in this backend creates an
image, and people put them in the folder themselves."
  (emacs-anki-elisp-media-test--with media
    (emacs-anki-elisp-media-test--drop media "dropped.png" "bytes")
    (let ((changes (emacs-anki-elisp-media-local-changes media)))
      (should (equal (mapcar #'car changes) '("dropped.png")))
      (should (equal (cdr (car changes)) (secure-hash 'sha1 "bytes"))))))

(ert-deftest emacs-anki-elisp-media-test-a-changed-file-is-noticed ()
  "A file whose bytes differ from the recorded checksum is one to send again.

Replaced inside the same second it was recorded, which is the case the
modification time cannot see: to the clock the two writes are identical.  A
script that writes a file, syncs, and writes it again does this every time."
  (emacs-anki-elisp-media-test--with media
    (emacs-anki-elisp-media-store media "pic.png" "old" (secure-hash 'sha1 "old"))
    (emacs-anki-elisp-media-test--drop media "pic.png" "new")
    (let ((changes (emacs-anki-elisp-media-local-changes media)))
      (should (equal (mapcar #'car changes) '("pic.png")))
      (should (equal (cdr (car changes)) (secure-hash 'sha1 "new"))))))

(ert-deftest emacs-anki-elisp-media-test-an-unchanged-file-is-left-alone ()
  "A file the record already describes is not uploaded again.

Sending every file on every sync would work and would also mean a collection
with a thousand images uploads all of them each time."
  (emacs-anki-elisp-media-test--with media
    (emacs-anki-elisp-media-store media "pic.png" "same" (secure-hash 'sha1 "same"))
    (should (null (emacs-anki-elisp-media-local-changes media)))))

(ert-deftest emacs-anki-elisp-media-test-a-file-deleted-here-is-noticed ()
  "A file the record holds that is gone from disk is a deletion to send."
  (emacs-anki-elisp-media-test--with media
    (emacs-anki-elisp-media-store media "gone.png" "x" (secure-hash 'sha1 "x"))
    (delete-file (expand-file-name "gone.png"
                                   (emacs-anki-elisp-media-directory media)))
    (let ((changes (emacs-anki-elisp-media-local-changes media)))
      (should (equal (mapcar #'car changes) '("gone.png")))
      ;; No checksum: that is what a deletion is.
      (should (null (cdr (car changes)))))))

(ert-deftest emacs-anki-elisp-media-test-a-name-the-folder-should-not-hold-is-skipped ()
  "A file whose name could not have come from a sync is not uploaded.

The server would refuse it, and refusing here means the rest of the batch
still goes rather than the whole sync stopping on one odd filename."
  (emacs-anki-elisp-media-test--with media
    (emacs-anki-elisp-media-test--drop media "fine.png" "x")
    ;; A directory in the media folder is not a media file.
    (make-directory (expand-file-name "subdir"
                                      (emacs-anki-elisp-media-directory media)))
    (should (equal (mapcar #'car (emacs-anki-elisp-media-local-changes media))
                   '("fine.png")))))

(ert-deftest emacs-anki-elisp-media-test-changes-are-found-without-rehashing-everything ()
  "A file whose recorded modification time still matches is trusted.

Hashing every file on every sync is correct and slow; a collection with a
thousand images would read all of them to discover that none had changed.
The recorded time is what makes that unnecessary, and it is why Anki's schema
has the column."
  (emacs-anki-elisp-media-test--with media
    (emacs-anki-elisp-media-store media "pic.png" "same" (secure-hash 'sha1 "same"))
    ;; Put the record a second into the past, which is where every file that
    ;; was not written this instant already is.
    (sqlite-execute (emacs-anki-elisp-media-handle media)
                    "update media set mtime = mtime - 10")
    (set-file-times (expand-file-name "pic.png"
                                      (emacs-anki-elisp-media-directory media))
                    (time-subtract (current-time) 10))
    (let ((hashed 0))
      (cl-letf* ((original (symbol-function 'secure-hash))
                 ((symbol-function 'secure-hash)
                  (lambda (&rest args) (cl-incf hashed) (apply original args))))
        (emacs-anki-elisp-media-local-changes media))
      (should (= hashed 0)))))

;;; Packing them to send

(ert-deftest emacs-anki-elisp-media-test-an-archive-names-files-in-its-meta ()
  "The archive carries the files by index and their names in `_meta'.

Measured from Anki: entries are called \"0\", \"1\", and `_meta' is an array
of [filename, entry name] pairs -- not the object the download direction
uses, which the server answers with HTTP 400."
  (emacs-anki-elisp-media-test--with media
    (emacs-anki-elisp-media-test--drop media "a.png" "alpha")
    (emacs-anki-elisp-media-test--drop media "b.png" "beta")
    (let* ((changes (emacs-anki-elisp-media-local-changes media))
           (archive (emacs-anki-elisp-media-archive media changes))
           (entries (emacs-anki-elisp-zip-entries archive))
           (meta (json-parse-string (cdr (assoc "_meta" entries))
                                    :array-type 'list :null-object nil)))
      (should (equal (cdr (assoc "0" entries)) "alpha"))
      (should (equal (cdr (assoc "1" entries)) "beta"))
      (should (equal meta '(("a.png" "0") ("b.png" "1")))))))

(ert-deftest emacs-anki-elisp-media-test-a-name-outside-ascii-survives ()
  "A filename with non-Latin characters travels as UTF-8 bytes.

`_meta' is JSON, and JSON holding such a name is multibyte text.  Put into
the archive unencoded it would declare a length for something else, and the
server would read a name that is not the file's."
  (emacs-anki-elisp-media-test--with media
    (emacs-anki-elisp-media-test--drop media "한글.png" "x")
    (let* ((changes (emacs-anki-elisp-media-local-changes media))
           (archive (emacs-anki-elisp-media-archive media changes))
           (raw (cdr (assoc "_meta" (emacs-anki-elisp-zip-entries archive)))))
      (should-not (multibyte-string-p raw))
      (should (equal (json-parse-string (decode-coding-string raw 'utf-8 t)
                                        :array-type 'list :null-object nil)
                     '(("한글.png" "0")))))))

(ert-deftest emacs-anki-elisp-media-test-a-deletion-carries-no-entry ()
  "A deletion is a `_meta' pair whose second element is null, and no entry.

That null is the whole signal.  A deletion sent as an entry with no bytes is
an empty file, which is a different thing and one the other devices would
then show."
  (emacs-anki-elisp-media-test--with media
    (emacs-anki-elisp-media-store media "gone.png" "x" (secure-hash 'sha1 "x"))
    (delete-file (expand-file-name "gone.png"
                                   (emacs-anki-elisp-media-directory media)))
    (let* ((changes (emacs-anki-elisp-media-local-changes media))
           (archive (emacs-anki-elisp-media-archive media changes))
           (entries (emacs-anki-elisp-zip-entries archive))
           (meta (json-parse-string (cdr (assoc "_meta" entries))
                                    :array-type 'list :null-object nil)))
      (should (equal (mapcar #'car entries) '("_meta")))
      (should (equal meta '(("gone.png" nil)))))))

;;; Writing a file as a client does

(defconst emacs-anki-elisp-media-test--normalized-names
  ;; Every pair was measured against Anki 26.08.1's `media.write_data' on
  ;; Linux, which is what the bridge calls.  Anki lowercases the whole name,
  ;; removes `[]<>:"/?*^\\|' and the ASCII controls, appends `_' to a name
  ;; ending in a dot or space, and appends `_' after a Windows device name
  ;; that is the whole name or all of it before the first dot.  `com0',
  ;; `lpt0' and `com10' are not device names there, so they stay as they are.
  `(("Hello.PNG" . "hello.png")
    ("a:b*c?.txt" . "abc.txt")
    ("a[b]<c>\"d\\e/f^g|h" . "abcdefgh")
    ("a\1b.txt" . "ab.txt")
    ("a\177b.txt" . "ab.txt")
    ("a#b%c&d{e}f$g!h'i@j`k+l=m~n;o,p(q).txt" . "a#b%c&d{e}f$g!h'i@j`k+l=m~n;o,p(q).txt")
    ("a\u0085b.txt" . "a\u0085b.txt")
    ("a​b.txt" . "a​b.txt")
    ("a　b.txt" . "a　b.txt")
    ("a b.txt" . "a b.txt")
    ("-lead" . "-lead")
    (".hidden" . ".hidden")
    ("trail." . "trail._")
    ("trail.." . "trail.._")
    ("trail " . "trail _")
    (" " . " _")
    ("." . "._")
    (".." . ".._")
    ("CON.txt" . "con_.txt")
    ("con" . "con_")
    ("NUL" . "nul_")
    ("PRN" . "prn_")
    ("Aux" . "aux_")
    ("aux.x" . "aux_.x")
    ("com1.png" . "com1_.png")
    ("Com5.PNG" . "com5_.png")
    ("lpt9.png" . "lpt9_.png")
    ("con.tar.gz" . "con_.tar.gz")
    ("con." . "con_._")
    ("COM0.txt" . "com0.txt")
    ("lpt0" . "lpt0")
    ("com10.txt" . "com10.txt")
    ("Con2" . "con2")
    ("CONX" . "conx")
    ("XCON" . "xcon")
    ("nul .txt" . "nul .txt")
    ("CLOCK$" . "clock$")
    ("é.txt" . "é.txt")
    ;; Longer than 120 bytes: cut so the extension survives, to 119 bytes
    ;; with one and 118 without; 120 and under are left alone.
    (,(concat (make-string 118 ?a) ".p") . ,(concat (make-string 118 ?a) ".p"))
    (,(concat (make-string 119 ?a) ".p") . ,(concat (make-string 117 ?a) ".p"))
    (,(concat (make-string 130 ?a) ".p") . ,(concat (make-string 117 ?a) ".p"))
    (,(concat (make-string 117 ?c) ".png") . ,(concat (make-string 115 ?c) ".png"))
    (,(make-string 120 ?b) . ,(make-string 120 ?b))
    (,(make-string 121 ?b) . ,(make-string 118 ?b))
    (,(concat (make-string 39 ?한) ".png") . ,(concat (make-string 38 ?한) ".png"))
    (,(concat (make-string 38 ?한) "a.png") . ,(concat (make-string 38 ?한) "a.png")))
  "A name as given, and the name Anki writes it under.")

(ert-deftest emacs-anki-elisp-media-test-names-are-normalized-as-anki-writes-them ()
  (dolist (pair emacs-anki-elisp-media-test--normalized-names)
    (should (equal (list (car pair) (emacs-anki-elisp-media-normalize-name (car pair)))
                   (list (car pair) (cdr pair))))))

(ert-deftest emacs-anki-elisp-media-test-write-keeps-every-byte ()
  "All 256 byte values, a NUL and both line endings come back exactly.
Nothing may be decoded, re-encoded or newline-converted on the way to disk."
  (emacs-anki-elisp-media-test--with media
    (let ((bytes (apply #'unibyte-string (number-sequence 0 255))))
      (should (equal (emacs-anki-elisp-media-write media "all.bin" bytes) "all.bin"))
      (should (equal (emacs-anki-elisp-media--file-bytes
                      (expand-file-name "all.bin" (emacs-anki-elisp-media-directory media)))
                     bytes)))
    (let ((crlf (unibyte-string ?a 13 10 0 ?b 13 ?c 10)))
      (emacs-anki-elisp-media-write media "eol.bin" crlf)
      (should (equal (emacs-anki-elisp-media--file-bytes
                      (expand-file-name "eol.bin" (emacs-anki-elisp-media-directory media)))
                     crlf)))))

(ert-deftest emacs-anki-elisp-media-test-write-refuses-text-rather-than-bytes ()
  "A multibyte string is text, and writing its characters as if they were
bytes would put on disk something neither written nor read."
  (emacs-anki-elisp-media-test--with media
    (should-error (emacs-anki-elisp-media-write media "t.txt" "한글")
                  :type 'emacs-anki-elisp-media-refused)
    (should-not (file-exists-p (expand-file-name
                                "t.txt" (emacs-anki-elisp-media-directory media))))))

(ert-deftest emacs-anki-elisp-media-test-write-names-a-collision-by-checksum ()
  "The same bytes under a name already held are not written twice; different
bytes under it get the checksum appended -- `a-<sha1>.txt' -- and leave the
first file alone, as Anki does."
  (emacs-anki-elisp-media-test--with media
    (let ((dir (emacs-anki-elisp-media-directory media)))
      (should (equal (emacs-anki-elisp-media-write media "a.txt" "x") "a.txt"))
      (should (equal (emacs-anki-elisp-media-write media "a.txt" "x") "a.txt"))
      (should (equal (directory-files dir nil "\\`[^.]") '("a.txt")))
      (should (equal (emacs-anki-elisp-media-write media "a.txt" "y")
                     "a-95cb0bfd2977c761298d9624e4b4d4c72a39974a.txt"))
      (should (equal (emacs-anki-elisp-media--file-bytes (expand-file-name "a.txt" dir))
                     "x"))
      (should (equal (emacs-anki-elisp-media--file-bytes
                      (expand-file-name "a-95cb0bfd2977c761298d9624e4b4d4c72a39974a.txt" dir))
                     "y")))))

(ert-deftest emacs-anki-elisp-media-test-a-collision-name-is-cut-to-length ()
  "The checksum is added first and the whole name is cut after, so a long name
that collides still fits: measured, 76 characters, the checksum and `.p'."
  (emacs-anki-elisp-media-test--with media
    (emacs-anki-elisp-media-write media (concat (make-string 119 ?y) ".p") "1")
    (let ((name (emacs-anki-elisp-media-write
                 media (concat (make-string 120 ?y) ".p") "2")))
      (should (equal name (concat (make-string 76 ?y) "-"
                                  (secure-hash 'sha1 "2") ".p")))
      (should (= (length name) 119)))))

(ert-deftest emacs-anki-elisp-media-test-a-written-file-is-sent-by-the-next-sync ()
  "Nothing is recorded as sent for a file written here, so the scan that
decides what to upload finds it -- including one written over an earlier
version of itself."
  (emacs-anki-elisp-media-test--with media
    (emacs-anki-elisp-media-write media "new.png" "one")
    (should (equal (emacs-anki-elisp-media-local-changes media)
                   `(("new.png" . ,(secure-hash 'sha1 "one")))))))

(ert-deftest emacs-anki-elisp-media-test-write-never-leaves-the-folder ()
  "A name carrying separators is cleaned by normalizing, and what is left is
checked again against the folder before anything is written."
  (emacs-anki-elisp-media-test--with media
    (should (equal (emacs-anki-elisp-media-write media "../../escape.txt" "x")
                   "....escape.txt"))
    (should (file-exists-p (expand-file-name
                            "....escape.txt" (emacs-anki-elisp-media-directory media))))
    (should-not (file-exists-p (expand-file-name
                                "....escape.txt"
                                (file-name-directory
                                 (directory-file-name
                                  (emacs-anki-elisp-media-directory media))))))))

(provide 'emacs-anki-elisp-media-test)
;;; emacs-anki-elisp-media-test.el ends here
