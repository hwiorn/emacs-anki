# Backends, Sync Protocol, and Credential Security

`emacs-anki` supports two interchangeable backends behind a unified 52-API contract (`lisp/emacs-anki-backend.el`):

| Feature | `'emacs-anki` (Default — Pure Elisp) | `'anki-native` (Python Bridge) |
|---------|--------------------------------------|--------------------------------|
| External dependencies | None (Emacs 29+ built-in SQLite) | Python 3 + `pip install anki` |
| Collection schema | Schema 11 (auto-initialized on first launch) | Schema 18 & Schema 11 |
| Scheduler | Built-in FSRS (`lisp/vendor/fsrs.el`) | Official Anki `rslib` scheduler |
| Supported APIs | **38 / 52** (decks, study, undo, browser, editing, flags/bury/forget/reschedule, stats, Org sync, IR, Sync v11/v10) | **52 / 52** (adds `.apkg`/`.colpkg` import/export, filtered decks, Anki add-on plugins) |
| Sync protocol | Sync **v11** (Direct POST + `anki-sync` header + `zstd`) & **v10** (uncompressed multipart) | Official Anki sync engine |

Only one backend may hold a collection at a time; switching `emacs-anki-backend` automatically releases the previous handle.

## Configuration

### Default: Pure Emacs Lisp (`'emacs-anki`)

Works out of the box with zero external packages. If `emacs-anki-collection-path` is unset during interactive use, `emacs-anki` initializes a ready-to-use schema-11 collection at `~/.emacs.d/emacs-anki/collection.anki2` (with `Default` deck, `Basic`/`Cloze` note types, SQLite indexes, and `collection.media/`).

```elisp
(setq emacs-anki-backend 'emacs-anki)
;; Optional custom path:
;; (setq emacs-anki-collection-path "/path/to/collection.anki2")
```

### Optional: Python Bridge (`'anki-native`)

Use when opening a desktop Anki schema-18 collection directly or when you need `.apkg`/`.colpkg` import/export:

```bash
python3 -m pip install anki
```

```elisp
(setq emacs-anki-backend 'anki-native)
(setq emacs-anki-python-command "python3")
(setq emacs-anki-bridge-script "/path/to/emacs-anki/scripts/emacs_anki_bridge.py")
(setq emacs-anki-collection-path "/path/to/collection.anki2")
```

## Sync Protocol (v11 & v10)

### Pure-Elisp Sync (`lisp/emacs-anki-elisp-sync.el`)

- **Protocol selection**: `emacs-anki-elisp-sync-protocol` defaults to `'v11`:
  - **`'v11`** (default): Sends Direct POST (`Content-Type: application/octet-stream`) with the `anki-sync` JSON header (`{"v":11,"k":"<hkey>","c":0|1,"s":"<session_key>"}`). Automatically compresses payloads with `zstd` when `zstd` is installed (`emacs-anki-elisp-sync-use-zstd`), and automatically decompresses Zstandard-framed responses.
  - **`'v10`**: Legacy uncompressed multipart (`c=0`) transport for older self-hosted servers.
- **Bidirectional incremental & media sync**: Exchanges chunks, graves, sanity checks, and media additions/deletions, falling back to verified atomic full-collection download/upload when needed.
- **Schema safety**: Before installing any downloaded collection, `emacs-anki-elisp-sync--check-collection` verifies `ver == 11` and refuses higher schemas without overwriting local data.
- **Self-hosted sync server**: Point `emacs-anki-sync-endpoint` at your own Anki sync server (`python -c "from anki.syncserver import run_sync_server; run_sync_server()"`).
- **TLS & Redirect safety**: Enforces `gnutls-verify-error t` on HTTPS connections and refuses redirects to untrusted hosts unless listed in `emacs-anki-elisp-sync-redirect-hosts`.

### Sync Behavior & Auto-Sync

- Manual login & sync: `M-x emacs-anki-login`, `M-x emacs-anki-sync`, `M-x emacs-anki-sync-status`.
- Full-sync conflicts prompt for explicit upload/download choice unless configured via `emacs-anki-sync-full-sync-policy`.
- Optional auto-sync hooks: startup (`emacs-anki-auto-sync-on-startup`), periodic idle (`emacs-anki-auto-sync-periodic`), and on Emacs exit (`emacs-anki-auto-sync-on-exit`).

## Credential & Secret Protection

- **`auth-source` first**: Enabled by default (`emacs-anki-use-auth-source`). Store credentials in encrypted `~/.authinfo.gpg` rather than plain-text config variables.
- **Session reuse**: Once authenticated (`emacs-anki--sync-auth-ready`), subsequent interactive syncs reuse the active session without re-reading `auth-source` or re-transmitting passwords.
- **No `hkey` leakage**: `Bridge.sync_login` keeps the AnkiWeb `hkey` session token inside the Python process and returns only `authenticated` and `endpoint`.
- **Error & traceback redaction**: Passwords and `hkey` tokens are scrubbed (`[REDACTED]`) from sync error messages and tracebacks before reaching `*emacs-anki-sync*`.
- **Memory wiping & backtrace suppression**: Credentialed RPCs (`sync_login`, `sync_start`, `sync_run`, and pure-Elisp `hostKey`) wipe serialized JSON payloads/frames immediately with `clear-string` and suppress `debug-on-error` / `backtrace-on-error-noninteractive`.
