# Bringing the media files down

**Research:** `docs/research/2026-09-13-anki-sync-protocol.md` (media section),
and the probes recorded below
**Contract:** `docs/requirements/2026-09-13-native-backend.allium`

## Why now

The collection syncs both ways. Media does not, and a collection full of
images is the ordinary case rather than the exceptional one: every Image
Occlusion note, every screenshot, every diagram. Today those cards arrive
with their text and their `<img src="...">` pointing at nothing.

The frontend already looks for them. `emacs-anki--media-base-url` resolves
`<collection dir>/collection.media/`, so a file put there is a file the card
displays. Nothing else has to change for the images to appear.

## The feasibility question, answered

Media was left out because `.apkg` import and export are impossible here --
both are deflate-compressed zips and Emacs can decompress gzip but compress
nothing. That reasoning does not carry over, and the difference was measured
rather than assumed:

* **The media zip is stored, not compressed.** `zipfile` reports
  `compress_type=0` for every entry, and the payload is legible in a hex
  dump. A stored zip is a container: headers around bytes.
* **The server accepts this backend's uncompressed request path on
  `/msync/`.** Probed with the backend's own transport against Anki 26.8.1's
  sync server: `begin`, `mediaChanges` and `mediaSanity` all answered 200
  with JSON.
* **A binary response survives the trip.** `downloadFiles` came back as 589
  bytes that Python reads as a zip and whose first entry begins
  `\x89PNG\r\n\x1a\n` -- the real signature, byte for byte.

So this is implementable with no external program and no new dependency.

## Scope

**In:** bringing media down -- the local media database, the media folder,
and the `begin` / `mediaChanges` / `downloadFiles` / `mediaSanity` exchange.
Deletions the server reports are applied locally.

**Also in, added 2026-09-14: uploading media.** This was first scoped out on
the grounds that nothing in this backend creates a media file, so an upload
path would have no caller. That reasoning missed the ordinary case: **people
put files into `collection.media` by hand.** Dropping an image into the
folder and expecting it to reach the other devices is how Anki is used, and
it needs no editor. The user asked for it, and they were right to.

It adds a zip writer -- the same stored format, written instead of read -- and
a scan of the folder against the record of what was last seen there.

**Still out:** nothing. Media now travels both ways, and what does not travel
is named under Known Gaps in the plan.

## Architecture

| File | Responsibility | New? |
|---|---|---|
| `emacs-anki-elisp-zip.el` | Read and write a stored zip. | **new** |
| `emacs-anki-elisp-media.el` | The media database and the folder. No requests. | **new** |
| `emacs-anki-elisp-sync.el` | The `msync/` steps and the `{"data":…}` unwrapping | changed |
| `emacs-anki-elisp.el` | Order the steps; run media after the collection | changed |

*(Written as "the media module owns the exchange", and built the other way:
the four `msync/` steps went next to the other protocol steps and the media
module kept only the database and the folder.  Putting HTTP beside SQL in one
file is the split this project has kept everywhere else, and there was no
reason for media to be the exception.)*

The zip reader is its own file because it knows nothing about Anki. It is
also the piece most likely to be handed a malformed archive by a server
having a bad day, and a file that does one thing is a file whose failure
modes can be enumerated.

## What goes up

Everything in the media folder that the record does not already account for:
a file that is not in it, or one whose bytes have changed. And everything the
record holds that is no longer on disk, which is a deletion.

The archive is the same stored format, with one difference that has to be
right: `_meta` on the way up is **an array of pairs**, `[[filename, entry
name], ...]`, where a null entry name means the file was deleted. On the way
down it is an object mapping entry name to filename. Both are called `_meta`;
using the wrong one gets HTTP 400.

## What the exchange looks like

Measured, including the `JsonResult` wrapper every media reply carries:

```
begin          {"v":"<client>"}      -> {"data":{"usn":2,"sk":"<hostKey>"},"err":""}
mediaChanges   {"lastUsn":0}         -> {"data":[[fname,usn,sha1],…],"err":""}
downloadFiles  {"files":[fname,…]}   -> a stored zip, at most 25 files
mediaSanity    {"local":2}           -> {"data":"OK","err":""}
```

`err` non-empty is the server's own words and is reported as such, which is
the existing `reports-refusal-reason` rule applied to a second endpoint
family.

A `sha1` of null in `mediaChanges` means the file was deleted. The local copy
goes with it.

## The local database

`collection.media.db2`, beside the collection, with the schema Anki uses:

```sql
CREATE TABLE media (fname text NOT NULL PRIMARY KEY, csum text,
                    mtime int NOT NULL, dirty int NOT NULL) without rowid;
CREATE TABLE meta (dirMod int, lastUsn int);
```

`lastUsn` is what makes the next media sync incremental. `csum` is the file's
SHA-1 as hex, and null marks a deletion. `dirty` marks a local change --
written as 0 by everything here, because nothing here changes media, and kept
because the upload half reads it.

## Failure is not shared with the collection

**A media failure does not fail the collection sync.** The collection is the
valuable half: losing a review is losing study history, while a missing image
is a card that renders with a gap. So the media exchange runs after the
collection sync has committed, and its failure is reported in the reply
rather than raised over the top of a sync that worked.

The reverse is not true: a collection sync that fails skips media entirely,
because the file list to fetch comes from a collection that is now unknown.

## Error handling

* A zip that cannot be parsed is refused by name, and no file is written from
  it. Half-written media is worse than none: the checksum would match nothing
  and the next sync would fetch it again forever.
* Each file's SHA-1 is checked against what `mediaChanges` promised before it
  is kept. A file that does not match is not written, and the mismatch is
  reported.
* A filename containing a path separator is refused rather than written.
  The server is supposed to reject those, and a client that trusts it to have
  done so is a client that writes outside its media folder when it does not.
* `mediaSanity` disagreeing means the local database and the server have
  diverged. The database is cleared so the next sync rebuilds it, which is
  what Anki does, and the user is told.

## Testing

* The zip reader against real archives captured from the server, including
  the `_meta` entry and multi-file archives, and against truncated and
  malformed ones.
* The database against a real file: a deletion removes the row and the file,
  `lastUsn` advances, and a checksum mismatch writes nothing.
* A filename with `../` in it is refused.
* Live, against Anki's own sync server: a client pushes a collection with an
  image, this backend syncs, and **the file is on disk with the right bytes**
  -- compared against the original, not merely present.
