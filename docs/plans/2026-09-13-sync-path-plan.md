# AnkiWeb Sync Over the Uncompressed Path — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: use `subagent-driven-dev`, or the
> planning skill's EXECUTE mode. Steps use `- [ ]` syntax for tracking.

**Goal:** Let the pure Emacs backend obtain and keep a collection from a sync server, with no Python, no Anki install, and no compression library.

**Naming:** "legacy" here is the *request shape*, not the server. AnkiWeb is current and live; what is old is sync version 10's multipart encoding, which Anki's server still answers and which is the only shape Emacs can produce.

**Status:** Tasks 1-6 done. Login, meta and full download work, verified against Anki 26.8.1's own sync server. Incremental sync, upload and media remain.
**Architecture:** One transport function builds Anki's legacy multipart body and posts it with `url.el`; every protocol step is a plain JSON request through it. The legacy path (`c=0`, no `anki-sync` header) is uncompressed in both directions and hands back **schema 11**, which is the schema this backend already owns. Nothing in the stack needs zstd or protobuf.
**Tech Stack:** Emacs Lisp, `url.el`, `json-parse-string`, built-in SQLite, `auth-source`.
**Spec:** `docs/research/2026-09-13-anki-sync-protocol.md`
**Allium:** `docs/requirements/2026-09-13-native-backend.allium` (the `NativeSync` rules)

---

## What is measured, and what is still unknown

The research settled the protocol from Anki's source but left the decisive
question open: whether the legacy path actually works. It does. Measured
2026-09-13 against Anki 26.8.1's own sync server, started from the bundle:

```bash
SYNC_USER1=probe:probe SYNC_BASE=<dir> SYNC_PORT=28451 SYNC_HOST=127.0.0.1 \
  PYTHONPATH=refs/anki-linux/app_packages \
  refs/anki-linux/python/bin/python3 -c \
  'from anki.syncserver import run_sync_server; run_sync_server()'
```

| Question the research left open | Measured result |
|---|---|
| Does a multipart request with no `anki-sync` header work? | Yes. `hostKey` returned `{"key":"..."}` at HTTP 200. |
| Does `c=0` really mean an uncompressed body? | Yes, request and response both. No zstd anywhere. |
| Does the legacy path hand back schema 11? | Yes. `download` returned a 151,552-byte `.anki2` at `ver 11` with exactly `col/notes/cards/revlog/graves`. |
| Does `meta` mix camelCase and snake_case as the source suggested? | Yes: `hostNum` and `media_usn` in one object. |
| Can `url.el` carry this without corrupting bytes? | Yes. Same byte count as curl, unibyte, `SQLite format 3` intact. No curl subprocess needed. |

**Still unknown, and it is the one that decides whether this reaches users:**
whether *production AnkiWeb* accepts the legacy path. sync.ankiweb.net is
closed source and may have dropped old clients. `scripts/verify-ankiweb-sync-path.el`
settles it, and only the account holder can run it. Until it has been run, the
backend refuses to talk to AnkiWeb rather than sending credentials to a server
that may reject the protocol — contract rule `refuses-unverified-server`.

A self-hosted server is not subject to that gate: it is the server the user
chose, and this plan's own testing runs against one.

## Scope

**In:** login, meta, and full download -- everything needed for the backend to
*get* a collection, which today it cannot do at all.

**Out, deliberately:** incremental sync (`start`/`applyGraves`/`applyChanges`/
`chunk`/`applyChunk`/`sanityCheck2`/`finish`), upload, and media. Each is a
plan of its own. Upload especially: it replaces the server's copy, and this
backend has no undo. Download-first is also the contract's own rule
(`downloads-before-uploading`).

That boundary is honest about what the user gets: a collection they can read
in Emacs, refreshed by downloading again. Not yet a two-way sync.

## File Map

| File | Responsibility |
|---|---|
| `lisp/emacs-anki-elisp-sync.el` | Legacy multipart transport, the protocol steps built on it, and the endpoint gate. No SQLite, no UI. |
| `lisp/emacs-anki-elisp.el` | Serves `sync_login`, `sync_start`, `sync_run` by calling the above. |
| `scripts/verify-ankiweb-sync-path.el` | Uses the production transport instead of its own copy, so the probe proves the code that will run. |
| `test/emacs-anki-elisp-sync-test.el` | Protocol tests with a stub transport -- no network. |
| `test/emacs-anki-elisp-sync-live-test.el` | The same flow against a local reference server, skipped when one is not running. |

---

## Task 1: The transport

**Files:** Create `lisp/emacs-anki-elisp-sync.el`, `test/emacs-anki-elisp-sync-test.el`

- [x] **Step 1: Write the failing tests**

```elisp
(ert-deftest emacs-anki-elisp-sync-test-multipart-shape ()
  "The body is Anki's own legacy multipart, and says the payload is uncompressed."
  (let ((body (emacs-anki-elisp-sync--multipart '(("k" . "KEY")) "{\"v\":10}")))
    (should-not (multibyte-string-p body))
    (should (string-match-p "name=\"c\"\r\n\r\n0\r\n" body))
    (should (string-match-p "name=\"k\"\r\n\r\nKEY\r\n" body))
    (should (string-match-p "name=\"data\"" body))
    (should (string-match-p "{\"v\":10}" body))))

(ert-deftest emacs-anki-elisp-sync-test-server-message-reaches-the-user ()
  "A refusal carries the server's own words, not a generic failure."
  (let ((emacs-anki-elisp-sync--transport
         (lambda (&rest _) (cons 403 "your client is too old"))))
    (let ((err (should-error (emacs-anki-elisp-sync--post "meta" nil "{}")
                             :type 'emacs-anki-sync-failed)))
      (should (string-match-p "too old" (format "%s" err))))))
```

- [x] **Step 2: Run — must fail** (`emacs-anki-elisp-sync--multipart` undefined)
- [x] **Step 3: Implement** `--multipart`, `--post` and the `emacs-anki-sync-failed`
      error. `--post` goes through the indirection `emacs-anki-elisp-sync--transport`
      so every later test can run without a network. The credential-safety
      measures already in the probe script move here: the assembled body is
      cleared, the reply buffer is killed on every path, and no error carries
      the body.
- [x] **Step 4: Run — must pass**
- [x] **Step 5: Commit** `feat(sync): legacy multipart transport that needs no compression`

## Task 2: Login

- [x] Tests: `hostKey` returns the key from `{"key":...}`; a rejected login
      reports the server's message and returns no key; the password appears in
      neither the returned value nor any error.
- [x] Implement `emacs-anki-elisp-sync-login`, taking credentials as arguments
      rather than reading them, so the function that holds a password has no
      other reason to exist and the caller decides where it came from.
- [x] Commit `feat(sync): obtain a host key over the legacy path`

## Task 3: Meta, and what it decides

- [x] Tests: the response's `mod`, `scm`, `usn`, `empty` and `cont` are read;
      `cont` false stops with the server's `msg`; a clock difference over 300
      seconds stops with that named as the reason, because the server will
      reject the sync anyway and the user can fix a clock.
- [x] Implement `emacs-anki-elisp-sync-meta` and
      `emacs-anki-elisp-sync--decide`, returning one of `no-changes`,
      `full-download`, `full-sync-required` or `normal-sync-required`.
      The last two are recognised and **named to the user as unimplemented**
      rather than approximated.
- [x] Commit `feat(sync): read server meta and decide what the sync needs`

## Task 4: Full download

- [x] Tests: the body is written to the configured collection path only after
      it is checked to be a SQLite file at schema 11; a short or non-SQLite
      body is refused and the existing collection is left untouched; the
      download is written to a temporary file and renamed, so an interrupted
      transfer cannot leave a half-collection in place; `ls` is set to `mod`
      as Anki does after a download.
- [x] Implement `emacs-anki-elisp-sync-download`.
- [x] Commit `feat(sync): fetch a collection the backend can own`

## Task 5: The endpoint gate and the API surface

- [x] Tests: with the endpoint left at AnkiWeb and no recorded probe result,
      `sync_run` refuses **before** any request is made and names the probe
      script; with a self-hosted endpoint it proceeds; `sync_login` and
      `sync_start` route to the functions above; `sync_run` on a backend
      holding no collection downloads rather than uploads.
- [x] Implement `emacs-anki-sync-endpoint`,
      `emacs-anki-sync-ankiweb-verified` and the three API entries.
- [x] Commit `feat(sync): serve sync_login, sync_start and sync_run`

## Task 6: The probe script uses the real transport

- [x] Tests: the script loads in `emacs -Q` and its transport is the production
      one, so a change to the transport cannot leave the probe testing
      something else.
- [x] Rewrite the script over `emacs-anki-elisp-sync--post`, keeping its
      read-only promise and its four credential-safety layers.
- [x] Commit `refactor(sync): probe AnkiWeb through the code that will sync`

## Review gate

After Task 4 and again after Task 6: full suite, byte-compile, and the live
test against a local reference server started as shown above.

The live file skips itself when nothing is listening, so the suite stays green
offline. A skipped run is not evidence, and "start the server" written in a
plan enforces nothing, so the gate is run with both variables set:

```bash
EMACS_ANKI_REQUIRE_LIVE_SYNC=1 \
EMACS_ANKI_TEST_SYNC_ENDPOINT=http://127.0.0.1:28451/ \
  emacs -Q --batch -L lisp -L test -l ert $(for f in test/*-test.el; do \
    printf ' -l %s' "$f"; done) -f ert-run-tests-batch-and-exit
```

With the first variable set the live tests fail rather than skip when no
server answers, so a green run proves the gate actually ran.

## Known gaps

- Incremental sync is not implemented. A collection is refreshed by
  downloading it again, which discards local changes; `sync_run` says so
  before doing it.
- Upload is not implemented, so a collection edited in Emacs cannot be sent
  back. Nothing in this phase can lose server data, which is the point of
  starting here.
- Media sync is not implemented; image and audio references resolve only if
  the files are already present.
- 2FA accounts are unhandled. `hostKey` takes a plain username and password,
  and what AnkiWeb does for a 2FA account is unknown. The probe script will
  show it as a login failure with the server's own message.
