# What a client sends when it has media to upload

**Measured against Anki 26.8.1** through the same logging proxy the download
half was captured with, and then probed directly with this backend's own
transport.

## The exchange

```
uploadChanges  <- a stored zip, as the request body
               -> {"data":[<files processed>, <server usn>],"err":""}
```

Captured from Anki uploading two files:

```
entry '0'      stored, 220 bytes     (note.txt)
entry '1'      stored,  75 bytes     (pic.png)
entry '_meta'  stored,  34 bytes
_meta = [["note.txt","0"],["pic.png","1"]]
response = {"data":[2,2],"err":""}
```

## The two `_meta` shapes are not the same

This is the thing worth having measured, because both directions call the
entry `_meta` and they carry different types:

| direction | `_meta` |
|---|---|
| download | `{"0":"pic.png","1":"note.txt"}` -- an object, index to name |
| upload | `[["note.txt","0"],["pic.png","1"]]` -- an array of pairs |

In the upload form the second element is the entry's name inside the
archive, and **null there means the file was deleted**. A client that reused
the download shape gets HTTP 400, which is what happened when this was probed
the lazy way.

## The framing carries

Sending Anki's own captured upload archive through this backend's
uncompressed multipart transport was accepted:

```
HTTP 200 -> {"data":[2,2],"err":""}
```

So the 400 above was about the archive's contents rather than about how this
backend wraps a request -- a distinction worth establishing before writing a
zip writer to fix the wrong problem.

## Limits that apply

From the protocol research, and unchanged here: at most 25 files per archive,
a target of 2.5 MB per archive, 100 MiB per file, and filenames must be NFC
with no path separator. The server rejects the last two.
