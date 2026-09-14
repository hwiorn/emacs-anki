# Media Download Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: use `subagent-driven-dev`, or the
> planning skill's EXECUTE mode. Steps use `- [x]` syntax for tracking.

**Status:** All eleven tasks done.  Verified against Anki 26.8.1's own sync
server in both directions: an image another client uploaded arrives here byte
for byte, and one copied into this folder reaches Anki's own client.  Verified against Anki 26.8.1's own sync
server: an image another client uploaded arrives here byte for byte.

**Goal:** Bring a collection's media files down, so a card that references an
image shows one.
**Architecture:** A zip reader that knows nothing about Anki, a media module
that owns the database and the folder, and four more protocol steps on the
transport that already exists. Media runs after the collection sync and its
failure does not become the collection's.
**Tech Stack:** Emacs Lisp, built-in SQLite, `url.el`.
**Spec:** `docs/specs/2026-09-14-media-sync-design.md`
**Allium:** `docs/requirements/2026-09-14-media-sync.allium`

---

## File Map

| File | Responsibility |
|---|---|
| `lisp/emacs-anki-elisp-zip.el` | **New.** Read a stored zip. Knows nothing about Anki. |
| `lisp/emacs-anki-elisp-media.el` | **New.** The media database, the folder, and the exchange. |
| `lisp/emacs-anki-elisp-sync.el` | The `msync/` URL and the `{"data":…,"err":…}` unwrapping. |
| `lisp/emacs-anki-elisp.el` | Run a media sync after a collection sync. |
| `test/emacs-anki-elisp-zip-test.el` | **New.** Real archives, and malformed ones. |
| `test/emacs-anki-elisp-media-test.el` | **New.** The database, the folder, the refusals. |
| `test/data/media-download.zip` | **New.** An archive the server actually sent. |
| `test/emacs-anki-elisp-sync-live-test.el` | The file arrives, with the right bytes. |

---

## Task 1: Read a stored zip

**Files:** Create `lisp/emacs-anki-elisp-zip.el`, `test/emacs-anki-elisp-zip-test.el`,
`test/data/media-download.zip`

- [x] **Step 1: Write the failing test**

```elisp
(ert-deftest emacs-anki-elisp-zip-test-reads-the-archive-a-server-sent ()
  "A real download archive is read entry by entry.
Captured from Anki 26.8.1's sync server: two files and a `_meta' map."
  (let ((entries (emacs-anki-elisp-zip-entries
                  (emacs-anki-elisp-zip-test--bytes "media-download.zip"))))
    (should (equal (sort (mapcar #'car entries) #'string<) '("0" "1" "_meta")))
    (should (equal (cdr (assoc "_meta" entries))
                   "{\"0\":\"pic.png\",\"1\":\"note.txt\"}"))
    ;; The PNG signature, byte for byte.
    (should (equal (substring (cdr (assoc "0" entries)) 0 4)
                   (string 137 80 78 71)))))
```

- [x] **Step 2: Run — must fail** (no such module)
- [x] **Step 3: Implement** `emacs-anki-elisp-zip-entries`, reading the central
      directory from the end-of-central-directory record and returning
      `(NAME . BYTES)` for each stored entry.
- [x] **Step 4: Run — must pass**
- [x] **Step 5: Commit** `feat(zip): read a stored archive`

## Task 2: Refuse what cannot be read

- [x] Tests: a truncated archive is refused by name rather than yielding the
      entries before the truncation; an archive whose end record is missing is
      refused; an entry stored with a compression method other than `stored`
      is refused naming the method, because Emacs cannot inflate one; an
      entry whose CRC-32 does not match its bytes is refused.
- [x] Implement the refusals and `emacs-anki-elisp-zip--crc32`.
- [x] Commit `feat(zip): refuse an archive rather than half-read it`

## Task 3: The media database

- [x] Tests: opening creates `collection.media.db2` with Anki's own schema
      and a `meta` row; `lastUsn` starts at 0 and survives a reopen; recording
      a file stores its name, SHA-1 and modification time; recording a
      deletion stores a null checksum; the folder is created beside the
      collection if it is not there.
- [x] Implement `emacs-anki-elisp-media-open`, `-close`, `-last-usn`,
      `-set-last-usn`, `-record`, `-forget`, `-count`.
- [x] Commit `feat(media): the database Anki keeps beside a collection`

## Task 4: The exchange

- [x] Tests, against a stub transport: `begin` sends the client version and
      returns the server's usn; a reply carrying `err` is raised with the
      server's own words; `mediaChanges` returns the triples it was sent;
      `downloadFiles` asks for at most twenty-five names at a time.
- [x] Implement `emacs-anki-elisp-sync-media-post` -- the `msync/` URL and the
      `{"data":…,"err":…}` unwrapping -- and the four steps.
- [x] Commit `feat(sync): the four steps that carry media`

## Task 5: Writing the files, and refusing to

- [x] Tests: a file whose SHA-1 matches what `mediaChanges` announced is
      written into the folder with its bytes intact; one that does not match
      is not written and the mismatch is reported; a name containing `/` or
      `..` is refused before anything is opened; a file the server reports as
      deleted is removed from the folder and from the database; `lastUsn`
      afterwards is the highest the server reported.
- [x] Implement `emacs-anki-elisp-media-sync`.
- [x] Commit `feat(media): write what the server sent, and only that`

## Task 6: Run it after the collection, and not instead of it

- [x] Tests: a successful collection sync is followed by a media sync and the
      reply says how many files arrived; a media failure leaves the collection
      sync's reply standing and reports the media error beside it; a failed
      collection sync attempts no media exchange at all; a bad `mediaSanity`
      clears the local media database and says so.
- [x] Wire into `emacs-anki-elisp--sync-run`.
- [x] Commit `feat(sync): bring the media down after the collection`

## Task 7: The file is really there

- [x] A live test, demanded rather than skipped: Anki's own client pushes a
      collection holding a real PNG, this backend syncs, and the file on disk
      is **compared byte for byte against the original**. Present is not the
      same as correct, and a zip reader that drops the last byte of every
      entry passes "the file exists".
- [x] Commit `test(media): compare the bytes, not the filename`

## Task 8: Write a stored archive

**Files:** Modify `lisp/emacs-anki-elisp-zip.el`, `test/emacs-anki-elisp-zip-test.el`

- [x] **Step 1: Write the failing test**

```elisp
(ert-deftest emacs-anki-elisp-zip-test-what-is-written-can-be-read ()
  "An archive this writes is one this reads, with the bytes intact."
  (let* ((png (unibyte-string 137 80 78 71 0 255))
         (archive (emacs-anki-elisp-zip-write `(("0" . ,png) ("_meta" . "[]"))))
         (entries (emacs-anki-elisp-zip-entries archive)))
    (should (equal (cdr (assoc "0" entries)) png))
    (should (equal (cdr (assoc "_meta" entries)) "[]"))))
```

- [x] **Step 2: Run — must fail**
- [x] **Step 3: Implement** `emacs-anki-elisp-zip-write`, emitting local
      headers, stored data, a central directory and an end record.
- [x] **Step 4: Run — must pass, and Python must read the archive too**
- [x] **Step 5: Commit** `feat(zip): write a stored archive`

## Task 9: Notice what the folder gained and lost

- [x] Tests: a file in the folder that the record does not describe is
      reported as added; one whose bytes differ from the recorded checksum is
      reported as changed; one the record holds that is gone from disk is
      reported as deleted; a file the record already describes exactly is not
      reported at all; a name the folder should not hold is skipped rather
      than uploaded.
- [x] Implement `emacs-anki-elisp-media-local-changes`.
- [x] Commit `feat(media): notice what the folder gained and lost`

## Task 10: Send them

- [x] Tests, against a stub transport: the archive carries the files and a
      `_meta` of pairs; a deletion travels as a pair whose second element is
      null; no more than the server's limit go in one archive; the reply's
      file count and update number are returned.
- [x] Implement `emacs-anki-elisp-sync-media-upload` and the upload pass in
      the orchestrator, after the download pass and before the sanity check.
- [x] Commit `feat(media): send what this folder holds and no server has`

## Task 11: The image really arrives on the other side

- [x] A live test, demanded rather than skipped: a file is put into this
      backend's media folder, a sync runs, and **Anki's own client pulls it
      down and the bytes match**. The mirror of Task 7, from the other
      direction.
- [x] Commit `test(media): prove an upload arrives, from the other side`

---

## Review gate

After Tasks 2, 5 and 7: full suite, byte-compile with warnings as errors, and
the live tests with `EMACS_ANKI_REQUIRE_LIVE_SYNC=1` so the gate fails rather
than skips.

## Known gaps

- Media upload covers files put into the folder by hand, which is how media
  reaches a collection without an editor. It does not scan note fields to
  find media that is referenced but absent; a file nothing references is
  still uploaded, and a reference with no file is still a broken image.
- A file larger than Emacs can comfortably hold in a string is read whole.
  Anki's own limit is 100 MiB per file and 2.5 MB per archive, so an archive
  stays small; a single very large file would not.
- `collection.media.db2` is created by this backend rather than migrated from
  one Anki wrote. Anki's own is WAL-mode and this one is not, which Anki
  tolerates but which is a difference worth knowing before blaming a sync.
