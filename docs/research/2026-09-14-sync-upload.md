# What a client sends when it has something to upload

**Measured against Anki 26.8.1** talking to its own bundled sync server
through a zstd-decompressing logging proxy. The client was synced to the
server first, then given the changes an Emacs user would make between syncs
-- a note added, a card answered, a note deleted, a deck created, later a tag
added and a notetype renamed -- and synced again. Every payload below is a
transcript.

The download half was measured in
`docs/research/2026-09-13-anki-sync-protocol.md`. This is the other half.

## The exchange, with something to send

```
meta         RES {"mod":…,"scm":…,"usn":1,"ts":…,"cont":true,"empty":false}
start        REQ {"minUsn":1,"lnewer":true,"graves":null}
             RES {"cards":[],"decks":[],"notes":[]}
applyGraves  REQ {"chunk":{"cards":[<id>],"decks":[],"notes":[<id>]}}   RES null
applyChanges REQ {"changes":{"models":[…],"decks":[[…],[…]],"tags":[…],
                             "conf":{…},"crt":1789326000}}
             RES {"models":[],"decks":[[],[]],"tags":[]}
chunk        REQ {"_pad":null}      RES {"done":true}
applyChunk   REQ {"chunk":{"done":true,"revlog":[[…]],"cards":[[…]],"notes":[[…]]}}
             RES null
sanityCheck2 REQ {"client":[[0,0,0],4,4,1,2,6,3,1]}
             RES {"status":"ok","c":[…],"s":[…]}
finish       REQ {"_pad":null}      RES 1789349175528
```

## The usn rule, which is the whole thing

`meta` reports the server's `usn`. Everything follows from it:

* `start` sends that number as `minUsn`;
* every row and object the client uploads carries **that same number** as its
  own `usn` -- not -1, and not the next one;
* after `finish`, the local `col.usn` becomes **that number plus one**, and
  the rows that were -1 are stamped with the server's number.

Observed twice, in consecutive syncs of the same collection:

| | server `usn` at `meta` | uploaded rows carry | local `col.usn` after |
|---|---|---|---|
| first upload | 1 | 1 | 2 |
| second upload | 2 | 2 | 3 |

## `lnewer` is not always false

The download-only client sent `lnewer:false` because it had nothing to
offer. A client with local changes sends **true**, and `applyChanges` then
carries `conf` and `crt` as well. That is the same rule read from the other
side: `lnewer` says whose configuration wins.

## Deletions travel in `applyGraves`, not in `start`

`start` carried `"graves":null` in every capture, including the ones where
the client had two pending deletions. The deletions went in the following
`applyGraves` call, as **arrays of ids** grouped by kind:

```
{"chunk":{"cards":[1789349174771],"decks":[],"notes":[1789349174770]}}
```

`applyGraves` is not called at all when nothing is pending: the second
capture goes straight from `start` to `applyChanges`.

**Local graves are kept, not deleted.** After the sync the two rows were
still there, stamped with the server's usn. The next sync counted them again
in its sanity check and the server did not mind -- see below.

## The rows, as positional arrays

`applyChunk` sends the same shapes the download side receives:

```
cards  [id,nid,did,ord,mod,usn,type,queue,due,ivl,factor,reps,lapses,
        left,odue,odid,flags,data]                              18 values
notes  [id,guid,mid,mod,usn,tags,flds,sfld,csum,flags,data]      11 values
revlog [id,cid,usn,ease,ivl,lastIvl,factor,time,type]             9 values
```

`sfld` and `csum` go out as empty strings, exactly as they arrive on the
download side. The server recomputes them.

`done` rides in the same object as the rows. One chunk carrying everything
and `"done":true` is a complete upload.

## `applyChanges`, field by field

* `models` -- whole notetype objects, the changed ones only
* `decks` -- a two-element array: `[[decks…],[deck configurations…]]`
* `tags` -- **plain strings**, `["korean","vocab::core"]`, not objects
* `conf` -- the whole collection configuration object
* `crt` -- the collection's creation second

In schema 11 all of these live in the `col` row, and each deck, notetype and
deck configuration carries its own `usn`. The changed ones are the ones at
-1. Tags are stored as an object mapping name to usn -- `{"korean":-1}` --
so the changed tags are its keys at -1, sent as bare names.

## The sanity check ignores the grave count

The client sent `graves: 2` and the server answered with 0 in both its own
column and in its corrected view of the client's:

```
REQ {"client":[[0,0,0],4,4,1,2,6,3,1]}
RES {"status":"ok","c":[[0,0,0],4,4,1,0,6,3,1],"s":[[0,0,0],4,4,1,0,6,3,1]}
```

Status was `ok`. The server normalises that position away before comparing,
which it has to, because the client keeps its graves and the server does not.

## `revlog.factor` under FSRS is not zero

Recorded as unmeasured when the scheduler was written, so it was left at 0.
It is measurable, and it is the card's difficulty rescaled:

```
factor = round(100 * (10 * difficulty - 1) / 9)
```

Eight reviews, four ratings, difficulties from 1.0 to 6.413:

| difficulty | factor | formula |
|---|---|---|
| 6.4130 | 701 | 701 |
| 5.1120 | 557 | 557 |
| 2.1180 | 224 | 224 |
| 1.0000 | 100 | 100 |
| 6.4020 | 700 | 700 |
| 5.2000 | 567 | 567 |

So d=1 maps to 100 and d=10 to 1100.

## A correction worth keeping

The live collection's `graves` table is `(oid, type, usn)` with a primary key
and `WITHOUT ROWID`. That is **schema 18**. Downgraded to schema 11 -- which
is the only thing this backend reads -- it is `(usn, oid, type)` with no key,
which is what the project's fixtures already declare. Reading the column
order off a collection Anki currently has open says nothing about the one on
disk for us.
