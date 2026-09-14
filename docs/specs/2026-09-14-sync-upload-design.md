# Sending local changes to the server

**Spec:** `docs/research/2026-09-14-sync-upload.md` (measured payloads)
**Contract:** `docs/requirements/2026-09-13-native-backend.allium`

## Why now

Studying works, and studying is the thing that makes a collection unsyncable.
Every card answered and every review written carries `usn = -1`, and the
backend refuses to sync rather than mark them as sent when nothing sent them.
That refusal is correct and it is also a dead end: the backend exists for
people who cannot install Anki, so "sync it with Anki instead" is not a way
out. Uploading is the way out.

## Scope

**In:** cards, notes, review log, deletions, and the notetypes, decks, deck
configurations, tags, collection configuration and creation time that live in
the `col` row. The usn bookkeeping that makes a second sync correct.

**Out:** media, which is a separate endpoint family (`/msync/`). Conflict
resolution beyond what the protocol itself does: the server merges by id, and
where it does not, the sanity check refuses and a full download is the
answer, as it already is.

## Architecture

Three files already divide the work and the division has held:
`sync.el` speaks the protocol and touches no database, `sync-apply.el` writes
and makes no requests. Upload needs a third thing -- deciding *what to send*,
which is a read of the collection and neither of the other two.

| File | Responsibility | New? |
|---|---|---|
| `sync-collect.el` | Read the collection, produce the payloads | **new** |
| `sync.el` | The seven steps; gains the arguments upload needs | changed |
| `sync-apply.el` | Writes; gains the stamping that follows a send | changed |
| `emacs-anki-elisp.el` | Orders the steps | changed |

Putting collection in the writer would give one file both halves of the
collection's state and make an upload bug indistinguishable from a download
one. Putting it in the protocol file would put SQL next to HTTP, which is the
split that stopped a protocol bug from becoming a corrupt collection.

## What gets sent

Everything at `usn = -1`, which is Anki's own marker:

* `cards`, `notes`, `revlog` -- rows, as the positional arrays the protocol
  uses, with `usn` replaced by the server's current number;
* `graves` -- ids grouped into `cards`, `notes` and `decks` by their `type`
  column, sent through `applyGraves`, which is skipped when there are none;
* `decks`, `models`, `dconf` -- the objects in the `col` row JSON whose own
  `usn` is -1;
* `tags` -- the keys of the `col` row's tag object whose value is -1, sent as
  bare names;
* `conf` and `crt` -- whole, and only when this side is the newer one.

## The usn rule

Measured, and the reason a second sync works:

```
server usn from meta   ->  sent on every uploaded row and object
                       ->  written over the -1s locally, after finish
server usn + 1         ->  the collection's own usn, after finish
```

Nothing invents a number. `minUsn` in `start` is the same server usn.

## Ordering

HTTP stays outside the transaction. Holding the collection open across a
request was fixed once already and is not being reintroduced.

```
1  meta                                    (already)
2  start        -> the server's deletions
3  applyGraves  <- ours, when there are any
4  applyChanges <- ours; -> the server's
5  chunk        -> the server's rows, until done
6  applyChunk   <- ours, in bounded chunks, until done
--- transaction opens ---
7  apply the server's deletions, changes and rows
8  stamp the rows that were -1 with the server's usn
9  sanityCheck2, finish, and the collection's new stamps
--- transaction commits ---
```

Step 6 excludes any row the server's deletions in step 2 remove. Uploading a
note the server has just deleted would resurrect it, and the collection would
disagree with the server about a note that no longer exists.

Collecting (a read) happens between the requests rather than inside the
transaction. One Emacs process holds one handle on the collection, so nothing
else moves underneath; that assumption is worth stating because it is the
only thing making a read outside the transaction safe.

## `lnewer`

Sent as false today, always, with a comment saying this backend never has a
newer configuration. That stops being true the moment it can upload. It
becomes `local mod > server mod`, which is what it means.

## The refusal narrows rather than disappears

Today any sync is refused when local changes are pending. That guard should
not simply go: **a full download still discards them.** So it moves from "any
sync" to "a sync that would throw local changes away", which is the full
download path. An incremental sync now carries them instead of refusing.

## Error handling

* A failure before `finish` leaves the rows at -1. The next sync sends them
  again; the server merges by id, so a resend is not a duplicate. This is the
  safe direction to fail in and is why stamping happens after `finish`.
* A failure after `finish` but during stamping rolls the transaction back,
  which also leaves the rows at -1. The server has them and will be told
  again; the same merge-by-id applies.
* The sanity check refusing still rolls everything back, unchanged.
* Chunks are bounded the way the download's are. A server that never
  acknowledges cannot make this loop forever, and a collection with more rows
  than the bound reports rather than silently sending part of itself.

## Testing

* Collection shapes against real schema-11 fixtures, including a deck, a
  notetype and a tag at -1, and graves of each type.
* The stamping: rows at -1 become the server's usn; rows already carrying a
  number are left alone; the collection's usn becomes the server's plus one.
* A row the server deleted is not uploaded.
* Rollback: a failure during stamping leaves every row at -1.
* Live, against Anki's own sync server, and the assertion that matters is not
  that the request was accepted: **a second client must see what was
  uploaded.** Anki's client pulls it down and the note is there.

## What stays broken until media exists

A note whose field references an image syncs as text. The image does not
travel. That is unchanged by this work and is stated so nobody reads
"uploading works" as more than it is.
