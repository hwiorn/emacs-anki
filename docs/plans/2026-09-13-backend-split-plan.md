# Backend split: `anki-native` and a pure-Emacs `emacs-anki`

**Research:** `docs/research/2026-09-13-anki-sync-protocol.md`,
`2026-09-13-elisp-backend-feasibility.md`, `2026-09-13-alt-anki-implementations.md`
**Allium (repairs already done):** `docs/requirements/2026-09-13-verified-defect-repairs.allium`
**Allium:** `docs/requirements/2026-09-13-native-backend.allium`
**Implementation plan:** `docs/plans/2026-09-13-native-backend-plan.md`

## Why

`emacs-anki` can only talk to a collection through the official `anki` Python
package. In an environment with no X and no ability to install system packages,
that dependency is the thing that blocks the whole program. The goal is a second
backend that needs nothing but Emacs.

## Decisions taken

| Decision | Choice | Recorded |
|---|---|---|
| Shape of the second backend | Pure Emacs Lisp, no Python at all | user, 2026-09-13 |
| Licence | AGPL-3.0-or-later (`LICENSE`, added) | user, 2026-09-13 |
| AnkiWeb legacy-protocol check | Script written here, run by the user | user, 2026-09-13 |
| First implementation slice | The four verified defects (done, `51738a9`) | user, 2026-09-13 |

## What the research settled

**The sync wire format is JSON, not protobuf.** `SyncRequest`/`SyncResponse`
serialise with `serde_json`. The `sync.proto` definitions are backend-to-frontend
IPC and never reach the network. Cross-checked by extracting protocol strings
(`sync/hostKey`, `applyGraves`, `sanityCheck2`, `msync/mediaChanges`,
`anki-sync`, `anki-original-size`, `sync.ankiweb.net`) directly from the shipped
`_rsbridge.so`; all seven are present.

**The only hard blocker is zstd, and the legacy path avoids it.** Emacs has
`zlib-decompress-region` and no compressor at all, in Lisp or otherwise. Sync
version 11 compresses both directions with zstd. But a request with no
`anki-sync` header falls back to multipart, where the form field `c=0` means an
uncompressed body, and the server then answers uncompressed too. Current Anki
`main` still declares `SYNC_VERSION_MIN = 8`, so this is a maintained path rather
than a leftover.

**`unicase` does not apply to the path we chose.** The feasibility study found
that six tables — `notetypes`, `decks`, `deck_config`, `fields`, `templates`,
`tags` — carry a collation the Rust backend registers, which Emacs's SQLite
cannot resolve, and that `sqlite-load-extension` is blocked by an allowlist.
That would be fatal. It is not, because **those six tables are schema-18
constructs**. Schema 11 has five tables — `col`, `notes`, `cards`, `revlog`,
`graves` — and its DDL contains no `COLLATE` clause at all; notetypes, decks and
deck config live as JSON text inside the single `col` row. Verified end to end:
a schema-11 collection was created and written in every table from `emacs -Q`,
with the `\x1f` field separator surviving the round trip, and the `tags` table
absent as expected.

Since the legacy sync path is the one that hands back schema 11, the schema
choice and the compression escape hatch are the same decision, and it removes
both blockers at once.

**kian is Anki 2.1.2 pylib, vendored.** `sync.py`, `schedv2.py`, `storage.py`
and `consts.py` are byte-identical to upstream. That makes it a readable
reference for the protocol rather than a second implementation to compare
against — and the last pure-Python release is **2.1.16**, since 2.1.17 introduced
`rsbackend.py`. We are not vendoring it, but it is the clearest available
specification of schema 11 and of the legacy request format, and it already
answered one of the sync study's blocking unknowns: the exact `NotetypeSchema11`
and `DeckSchema11` JSON shapes are its `defaultModel`, `defaultField` and
`defaultDeck` structures.

## The one unknown that matters

`sync.ankiweb.net` is closed source. Everything above says the reference server
accepts sync version 9/10; nothing proves the production server does.

`scripts/verify-ankiweb-legacy-sync.el` settles it with a real account. It is
read-only — a `hostKey` call and a `meta` call, no upload, no download — and it
reads credentials from `auth-source` or an unechoed prompt, never storing or
printing them. It also proves `url.el` can issue the exact multipart request,
which the backend needs anyway. Its multipart body was checked byte for byte
against Anki's own `_buildPostData`.

```
emacs -Q --batch -l scripts/verify-ankiweb-legacy-sync.el
```

Its verdict decides Phase 3:

- **accepts** — proceed as planned, no external binaries.
- **rejects** — sync version 11 is required, which means shelling out to a
  `zstd` binary and decoding schema-18 protobuf blobs. The feasibility study
  found a 40-line wire-format codec round-trips all 33 real Anki blobs byte for
  byte, so this is extra work rather than a wall — but it changes the dependency
  story, and the user should decide again at that point.

## Architecture

Every call already funnels through one function. `emacs-anki--rpc`
(`lisp/emacs-anki.el`) has 63 call sites, and `emacs-anki--request` beneath it is
the sole place the bridge process is touched. The existing test suite already
mocks at exactly this boundary. So the backend switch goes in there and **no call
site changes**.

```
emacs-anki--rpc  ─┬─ 'anki-native → emacs-anki--request      (Python bridge, today)
                  └─ 'emacs-anki  → emacs-anki-native-dispatch (new, pure Lisp)
```

Rules:

- **Freeze the existing 47 API names as the contract.** Defining a new one means
  making two backends agree with a specification that has never run.
- **An unimplemented API is an explicit error, never a silent fallback.** A
  fallback would let a Python process and an Emacs SQLite handle hold the same
  collection open at once, which is a corruption path, not a convenience.
- New files: `emacs-anki-backend.el` (dispatch), `-native-db.el` (schema 11 over
  built-in SQLite), `-native-sched.el` (SM-2), `-native-sync.el` (legacy sync),
  `-native.el` (API surface). `emacs-anki.el` gains requires and the dispatch.

## Phases

Each phase ships on its own and is reversible.

1. **Dispatch, no behaviour change.** Introduce `emacs-anki-backend`, defaulting
   to `anki-native`. Every API still reaches the Python bridge. Tests assert the
   default path is untouched and that an unknown backend errors clearly.
2. **Read-only native.** `config_get`, `deck_tree_flat`, `browser_search`,
   `stats_report` served from a schema-11 collection by Emacs alone. Nothing
   writes. Compare output against the bridge on the same file.
3. **Sync.** Gated on the probe's verdict. `hostKey`, `meta`, then the download
   path first, because a full download cannot corrupt a remote collection.
4. **Study loop writes.** `study_next`, `study_answer`, SM-2 in Lisp. The
   feasibility study measured a due-queue read at 0.3 ms over 50,000 cards, so
   the loop is not the risk; correctness of the scheduler is.
5. **Note and card CRUD.** Last, because it is the largest surface and the one
   where a wrong write is hardest to notice.

## Contract

Phase 1 is dispatch plumbing with no observable change. Phase 2 onward changes
what a user observes, and is paired with
`docs/requirements/2026-09-13-native-backend.allium`, written 2026-09-13. The
step-by-step plan built on it is `docs/plans/2026-09-13-native-backend-plan.md`.

That contract also settles a question this document left open. The feasibility
study's `unicase` blocker applies to schema 18, not to the schema 11 this
backend owns, so deck and notetype creation — listed as impossible there — are
possible here: on schema 11 they are JSON inside the `col` row.

## Risks carried forward

- **AnkiWeb may reject legacy sync.** Unresolved until the probe runs. Everything
  downstream of Phase 3 depends on it.
- **Schema 11 to 18 round trip.** Opening a schema-11 collection in desktop Anki
  upgrades it and changes `scm`, which forces a full sync. Whether data only
  expressible in schema 18 (FSRS state in `cards.data`, newer deck config)
  survives the trip is unverified.
- **`url.el` with large binary bodies.** Verified at 64 KB with exact
  `Content-Length`; multi-hundred-megabyte uploads were never measured.
  Delegating full upload to `curl` is the fallback.
- **A second writer.** Nothing yet prevents the Python bridge and the native
  backend holding the same collection open. Phase 2 must add a lock before any
  write lands in Phase 4.
