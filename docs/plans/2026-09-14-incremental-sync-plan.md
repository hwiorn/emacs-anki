# Incremental Sync Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: use `subagent-driven-dev`, or the
> planning skill's EXECUTE mode. Steps use `- [ ]` syntax for tracking.

**Status:** Tasks 1-6 done. Verified against Anki 26.8.1's own sync server: a note added by Anki's client arrives here incrementally and is searchable.

**Goal:** Keep a collection current with its server by exchanging only what changed, instead of downloading the whole thing or refusing.
**Architecture:** Seven request/response steps over the transport already built, and one transaction around every write they cause. The payloads are JSON in the shapes measured from a real client; the local collection is schema 11, whose `col` row already stores decks, notetypes and config as the same Schema-11 JSON the wire uses, so `applyChanges` is close to a pass-through.
**Tech Stack:** Emacs Lisp, built-in SQLite with transactions, `json-parse-string`.
**Spec:** `docs/research/2026-09-13-anki-sync-protocol.md`, including the 2026-09-14 capture appendix
**Allium:** `docs/requirements/2026-09-13-native-backend.allium` (the `NativeSync` rules)

---

## What the capture settled

The protocol research marked four items unknown and two as required follow-up
before implementation. A logging proxy between Anki 26.8.1 and its own sync
server, decompressing zstd, settled them with observed bytes:

```
start        REQ {"minUsn":2,"lnewer":false,"graves":null}
             RES {"cards":[],"decks":[],"notes":[]}
applyGraves  REQ {"chunk":{"cards":[...],"decks":[...],"notes":[...]}}   RES null
applyChanges REQ {"changes":{conf,crt,decks,models,tags}}   (conf/crt only if sender newer)
             RES {"decks":[[...],[...]],"models":[...],"tags":[...]}
chunk        REQ {"_pad":null}         RES {"done":true,"cards":[...],"notes":[...]}
applyChunk   REQ {"chunk":{"done":true,...}}
sanityCheck2 REQ {"client":[[new,learn,rev],cards,notes,revlog,graves,models,decks,dconf]}
             RES {"status":"ok","c":[...],"s":[...]}
finish       REQ {"_pad":null}         RES 1789313154849
```

Two facts were in no document: `chunk` and `finish` send `{"_pad":null}`, not
`{}`; and empty arrays are omitted from a chunk, so a server with nothing to
send answers `{"done":true}` alone.

Still unmeasured: how the server resolves a revlog id collision. No revlog
rows appeared in the capture. Task 4 therefore inserts review history with
conflicts ignored and says why, rather than guessing at a merge rule.

## The decision this plan rests on

**Superseded (see `docs/requirements/2026-09-14-sync-upload.allium`): this
backend now uploads local changes, so an incremental sync sends them instead of
refusing. The decision below is kept as it stood when this plan was written.**

**At the time, this backend could not upload, so it had to refuse to sync when
it had anything to upload.**

There is no study path and no editor, so a collection it holds has no local
changes — today. That will not always be true, and a sync that quietly
finishes would mark those changes as sent when nothing sent them, putting
them beyond reach of any later sync.

So the upload half is implemented as what it honestly is: empty graves, empty
changes, a single `applyChunk` saying done. And ahead of all of it, a check
that the collection holds no row with `usn = -1` — Anki's own marker for
"changed here, not yet synced". If it does, the sync refuses by name. That
check costs three queries and is the thing that keeps this correct after
somebody adds writing.

`lnewer` is sent as false for the same reason. It decides whose configuration
wins, and for a client with nothing of its own to offer the answer is the
server's.

## Scope

**In:** the seven steps, applied inside one transaction; the sanity check
honoured; the collection's stamps updated from what the server reports.

**Out:** uploading local changes, and media. Media is a separate endpoint
family (`/msync/`) and a separate plan.

## File Map

| File | Responsibility |
|---|---|
| `lisp/emacs-anki-elisp-sync.el` | The seven protocol steps: request shapes, response parsing. No SQLite. |
| `lisp/emacs-anki-elisp-sync-apply.el` | Applying what the server sent to a schema-11 collection, inside one transaction. No HTTP. |
| `lisp/emacs-anki-elisp.el` | `sync_run` routes `normal-sync-required` here instead of refusing. |
| `test/emacs-anki-elisp-sync-test.el` | Protocol shapes, against a stub transport. |
| `test/emacs-anki-elisp-sync-apply-test.el` | Writes, rollback, and the sanity check, against real collections. |
| `test/emacs-anki-elisp-sync-live-test.el` | The whole exchange against a reference server. |

The split matters: one file decides *what to send and what the answer means*,
the other decides *what to write*. Mixing them is how a protocol bug becomes
a corrupt collection.

---

## Task 1: Refuse when there is something to upload

**Files:** Modify `lisp/emacs-anki-elisp.el`; test in `test/emacs-anki-elisp-test.el`

- [x] **Step 1: Write the failing tests**

```elisp
(ert-deftest emacs-anki-elisp-test-pending-local-changes-block-a-sync ()
  "A collection with unsent changes refuses rather than syncing them away."
  ;; A card with usn = -1 is Anki's marker for "changed here, not yet synced".
  (let ((path (emacs-anki-elisp-test--collection-with-pending-change)))
    (should (emacs-anki-elisp--pending-local-changes-p))))
```

- [x] **Step 2: Run — must fail**
- [x] **Step 3: Implement** `emacs-anki-elisp--pending-local-changes-p`, checking
      `cards`, `notes` and `graves` for `usn = -1`, and call it from `sync_run`
      before any request goes out.
- [x] **Step 4: Run — must pass**
- [x] **Step 5: Commit** `feat(sync): refuse a sync that would strand local changes`

## Task 2: The protocol steps

- [x] Tests, against a stub transport: `start` sends `minUsn` and `lnewer` and
      returns the server's graves; `applyGraves` wraps its payload in `chunk`
      and tolerates a `null` reply; `applyChanges` sends no `conf` or `crt`
      when `lnewer` is false; `chunk` sends `{"_pad":null}` and a reply with no
      arrays is a done chunk with nothing in it; `finish` parses a bare JSON
      number.
- [x] Implement the seven functions in `emacs-anki-elisp-sync.el`.
- [x] Commit `feat(sync): the seven incremental steps, in the shapes measured`

## Task 3: Applying graves and changes

- [x] Tests: a grave removes the card and note it names and leaves others
      alone; a deck grave removes it from the `col` row's deck JSON; the
      notetypes, decks, deck config, tags, config and creation time the server
      sends replace what was there; a server that sends no `conf` leaves the
      local `conf` untouched rather than clearing it.
- [x] Implement in `emacs-anki-elisp-sync-apply.el`.
- [x] Commit `feat(sync): apply the deletions and configuration a server sends`

## Task 4: Applying chunks

- [x] Tests: an 18-element card row and an 11-element note row are written with
      every column in the right place, verified by reading the columns back by
      name; a note's fields survive the U+001F join and its tags keep their
      surrounding spaces; a row already present is replaced, not duplicated; a
      revlog id already present is left alone rather than failing the sync.
- [x] Implement the row writers. `sfld` and `csum` arrive empty by protocol,
      so they are computed locally: `sfld` is the first field, `csum` the
      first eight hex digits of its SHA-1, which is what Anki stores.
- [x] Commit `feat(sync): write the cards, notes and reviews a server sends`

## Task 5: One transaction, and the sanity check

- [x] Tests: an error raised while applying leaves the collection byte-identical
      to what it was; a sanity check the server calls bad rolls back and reports
      that a full download is needed; a good one commits; the stamps afterwards
      are the ones the server reported.
- [x] Implement the transaction wrapper and `finish` handling.
- [x] Commit `feat(sync): apply a sync whole, or not at all`

## Task 6: Wire it to `sync_run`

- [x] Tests: `normal-sync-required` runs the incremental exchange instead of
      refusing; the reply says what happened; a failure still raises.
- [x] Commit `feat(sync): keep a collection current without downloading it again`

## Review gate

After Tasks 4 and 6: full suite, byte-compile, and the live tests with

```bash
EMACS_ANKI_REQUIRE_LIVE_SYNC=1 EMACS_ANKI_TEST_SYNC_ENDPOINT=http://127.0.0.1:28451/ ...
```

so the gate fails rather than skips. The live test for this plan must do the
round trip that matters: a second client pushes a note, this backend pulls it,
and the note is readable locally afterwards.

## What the live test caught that the stubs did not

`applyChanges` carries only what **changed**. The first implementation stored
what arrived as the whole set, which deleted every deck and notetype the
server had no reason to mention. The stubbed tests passed because they sent
empty lists; the live sync reported seven decks on the server against one
here, and the sanity check refused — doing exactly what it is for.

Underneath it was a second problem worth recording: `emacs-anki-elisp-db`
parses the `col` row's JSON with arrays as lists, which reads comfortably and
does not round-trip. `json-serialize` cannot tell a list of objects from an
object and signals on the first nested array. The write path now asks for
arrays as vectors.

## Known gaps

- Upload is still not implemented, and Task 1 is what keeps that honest.
- Media sync is not implemented.
- The revlog conflict rule is unmeasured; review history arriving with an id
  already present is kept as-is rather than overwritten.
- A sanity-check failure reports that a full download is needed but does not
  perform one: choosing to discard the local copy stays the user's decision.
