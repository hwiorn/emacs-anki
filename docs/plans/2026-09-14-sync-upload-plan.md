# Sync Upload Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: use `subagent-driven-dev`, or the
> planning skill's EXECUTE mode. Steps use `- [x]` syntax for tracking.

**Status:** All eight tasks done.  Verified against Anki 26.8.1's own sync
server: a card answered in Emacs reaches the server, a second client sees the
review, and a second sync sends exactly the rows the second answer touched.

**Goal:** Send the rows a collection holds that no server has, so studying in
Emacs no longer leaves the collection unsyncable.
**Architecture:** A new read-only module produces the payloads; the protocol
file gains the arguments it needs to carry them; the writer gains the stamping
that follows a successful send. HTTP stays outside the transaction.
**Tech Stack:** Emacs Lisp, built-in SQLite, `json-serialize`.
**Spec:** `docs/specs/2026-09-14-sync-upload-design.md`
**Research:** `docs/research/2026-09-14-sync-upload.md`
**Allium:** `docs/requirements/2026-09-14-sync-upload.allium`

---

## File Map

| File | Responsibility |
|---|---|
| `lisp/emacs-anki-elisp-sync-collect.el` | **New.** Read the collection, produce upload payloads. No HTTP, no writes. |
| `lisp/emacs-anki-elisp-sync.el` | The seven steps; `lnewer`, a changes payload, a chunk payload. |
| `lisp/emacs-anki-elisp-sync-apply.el` | Stamping the rows that were sent. |
| `lisp/emacs-anki-elisp-sched.el` | `revlog.factor`, now that it is measured. |
| `lisp/emacs-anki-elisp.el` | Order the steps; narrow the refusal. |
| `test/emacs-anki-elisp-sync-collect-test.el` | **New.** Payload shapes against real fixtures. |
| `test/emacs-anki-elisp-sync-live-test.el` | The round trip a second client can see. |

---

## Task 1: `revlog.factor` is the difficulty, not zero

The scheduler writes 0 there with a comment saying the value was not
established by measurement. It is now: `round(100 * (10d - 1) / 9)`, checked
against eight reviews in the research note.

**Files:** Modify `lisp/emacs-anki-elisp-sched.el`; test in
`test/emacs-anki-elisp-sched-test.el`

- [x] **Step 1: Write the failing test**

```elisp
(ert-deftest emacs-anki-elisp-sched-test-the-review-carries-the-difficulty ()
  "`revlog.factor' holds the card's difficulty, rescaled as Anki rescales it."
  ;; Measured: d=1.0 -> 100, d=2.118 -> 224, d=6.413 -> 701.
  (should (= (aref (emacs-anki-elisp-sched-revlog-row
                    :card-id 1 :rating :good :at-ms 0 :interval-seconds 600
                    :difficulty 2.118)
                   6)
             224)))
```

- [x] **Step 2: Run — must fail** (the row carries 0)
- [x] **Step 3: Implement** `:difficulty` in `emacs-anki-elisp-sched-revlog-row`,
      and pass `(plist-get scheduled :difficulty)` from the study path.
- [x] **Step 4: Run — must pass**
- [x] **Step 5: Commit** `fix(sched): write the ease factor Anki writes under FSRS`

## Task 2: Collect the deletions

**Files:** Create `lisp/emacs-anki-elisp-sync-collect.el`; test in
`test/emacs-anki-elisp-sync-collect-test.el`

- [x] **Step 1: Write the failing test**

```elisp
(ert-deftest emacs-anki-elisp-sync-collect-test-graves-group-by-kind ()
  "Pending deletions are grouped as the protocol groups them."
  ;; Schema 11 graves are (usn, oid, type); type 0 is a card, 1 a note, 2 a deck.
  (emacs-anki-elisp-sync-collect-test--with db
    (emacs-anki-elisp-sync-collect-test--grave db -1 10 0)
    (emacs-anki-elisp-sync-collect-test--grave db -1 20 1)
    (emacs-anki-elisp-sync-collect-test--grave db  7 30 0)
    (let ((graves (emacs-anki-elisp-sync-collect-graves db)))
      (should (equal (append (alist-get 'cards graves) nil) '(10)))
      (should (equal (append (alist-get 'notes graves) nil) '(20)))
      (should (equal (append (alist-get 'decks graves) nil) nil)))))
```

- [x] **Step 2: Run — must fail**
- [x] **Step 3: Implement** `emacs-anki-elisp-sync-collect-graves`, returning
      vectors so `json-serialize` writes arrays.
- [x] **Step 4: Run — must pass**
- [x] **Step 5: Commit** `feat(sync): collect the deletions this collection owes a server`

## Task 3: Collect the rows

- [x] Tests: a card at -1 is collected as its eighteen columns with `usn`
      replaced by the server's number; a card already carrying a number is not
      collected; a note keeps its U+001F-joined fields and goes out with `sfld`
      and `csum` as empty strings, which is what the protocol carries; a review
      at -1 is collected; rows are split into batches no larger than the limit
      and only the last batch says `done`; a row the server's graves name is
      not collected.
- [x] Implement `emacs-anki-elisp-sync-collect-chunks (db usn &rest options)`
      taking `:excluding` and `:batch-size`.
- [x] Commit `feat(sync): collect the rows this collection has not sent`

## Task 4: Collect the configuration

- [x] Tests: a deck at `usn -1` is collected and one at 0 is not; the same for
      notetypes and deck configurations; decks go out as the two-element array
      `[[decks][dconf]]`; tags are collected as bare names from the keys at -1;
      `conf` and `crt` are present when this side is newer and absent when it
      is not; every collected object carries the server's usn rather than -1.
- [x] Implement `emacs-anki-elisp-sync-collect-changes (db usn &rest options)`
      taking `:newer`.
- [x] Commit `feat(sync): collect the notetypes, decks and tags changed here`

## Task 5: Carry them over the wire

- [x] Tests, against the stub transport: `start` sends `lnewer` true when told
      to; `applyChanges` sends what it is given, including `conf` and `crt`;
      `applyChunk` sends rows and `done` in one object; a chunk that is not the
      last says `done` false.
- [x] Change `emacs-anki-elisp-sync-start` to take `lnewer`,
      `emacs-anki-elisp-sync-exchange-changes` to take the payload, and replace
      `emacs-anki-elisp-sync-send-chunk-done` with
      `emacs-anki-elisp-sync-send-chunk`.
- [x] Commit `feat(sync): carry local changes in the steps that already exist`

## Task 6: Stamp what was sent

- [x] Tests: after stamping, rows that were -1 carry the server's number in
      cards, notes, revlog and graves; rows that already carried a number are
      untouched; decks, notetypes, deck configurations and tags at -1 in the
      `col` row carry it too; the collection's own usn is the server's plus
      one; an error partway leaves every row at -1.
- [x] Implement `emacs-anki-elisp-sync-apply-stamp-uploaded (db usn)`.
- [x] Commit `feat(sync): stamp the rows a server has taken`

## Task 7: Order the steps, and narrow the refusal

- [x] Tests: an incremental sync with pending rows proceeds rather than
      refusing; a full download with pending rows still refuses, naming the
      count; the reply reports how many rows went up as well as how many came
      down; a failure during stamping leaves every row at -1.
- [x] Change `emacs-anki-elisp--sync-incrementally` to collect, send and stamp;
      move the pending-rows guard onto the full-download path.
- [x] Commit `feat(sync): send what this collection holds and no server has`

## Task 8: The round trip

- [x] A live test against Anki's own sync server, demanded rather than skipped:
      this backend studies a card and adds nothing else, syncs, and **a second
      client pulls the review down**. Asserting that the request was accepted
      is not the same as asserting that the data arrived, and only the second
      client can tell the difference.
- [x] Commit `test(sync): prove an upload arrives, from the other side`

---

## Review gate

After Tasks 3, 6 and 8: full suite, byte-compile with warnings as errors, and
the live tests with `EMACS_ANKI_REQUIRE_LIVE_SYNC=1` so the gate fails rather
than skips.

## Known gaps

- Media does not travel; a note referencing an image syncs as text alone.
- Conflict resolution is the server's merge by id plus the sanity check. Two
  clients editing the same note between syncs is resolved by whoever syncs
  last, which is what the protocol does.
- The collection is read between requests rather than inside the transaction.
  One Emacs process holds one handle, so nothing moves underneath; a second
  writer would break that assumption, and the backend already refuses to run
  beside desktop Anki.
