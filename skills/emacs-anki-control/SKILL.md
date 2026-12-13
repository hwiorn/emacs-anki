---
name: emacs-anki-control
description: "Directly inspect, manage, search, create, update, push/pull, and sync Anki decks and notes through emacs-anki via emacsclient, AnkiConnect local HTTP API, Python Bridge JSON-lines, or Emacs MCP. Use when an agent needs to operate a live emacs-anki collection programmatically—checking due counts, searching/editing cards, pushing Org decks, triggering AnkiWeb sync, or automating study/IR workflows."
---

# emacs-anki Direct Control Skill

Operate `emacs-anki` collections directly through the right programmatic channel while preserving collection integrity and credential safety.

## 1. Select the Integration Channel

Probe availability in this order and use the narrowest channel that fits the task:

| Priority | Channel | When to Use | Prerequisite |
|---|---|---|---|
| 1 | **Emacs MCP** | An Emacs MCP server tool (e.g., `eval_elisp`) is already exposed in the agent's MCP tool list | Live Emacs + MCP server |
| 2 | **`emacsclient --eval`** | Running Emacs session with `server-start` / `emacs --daemon`; full access to Org sync, IR, UI buffers, and all `emacs-anki--rpc` calls | `emacsclient` + running Emacs |
| 3 | **AnkiConnect HTTP v6** (`127.0.0.1:8765`) | Language-agnostic HTTP/JSON automation (curl, scripts, browser/dictionary tools) for notes, decks, media, and queries | `M-x emacs-anki-connect-start` |
| 4 | **Python Bridge JSON-lines** (`scripts/emacs_anki_bridge.py`) | Headless/batch automation without Emacs, desktop Anki schema-18 collections, or `.apkg`/`.colpkg` import/export | Python 3 + `anki` package |

Read [references/channels-and-apis.md](references/channels-and-apis.md) for copy-pasteable commands, all 15 AnkiConnect actions, and the full 52-API backend contract.

## 2. Mandatory Safety Guardrails

Enforce every guardrail before executing state-changing calls:

1. **Single-writer lock**: Never open the same `collection.anki2` simultaneously from two writers (e.g., Python Bridge + Pure-Elisp SQLite, or Emacs + Anki Desktop). When switching `emacs-anki-backend` from `'anki-native` to `'emacs-anki`, call `(emacs-anki-stop)` first.
2. **Backend capability check**: Pure-Elisp (`'emacs-anki`) serves 38/52 APIs; Python Bridge (`'anki-native`) serves all 52/52. Check `(emacs-anki-backend-supports-p "<api>")` before calling optional APIs (e.g., `.apkg` import/export, filtered decks).
3. **Credential hygiene (`auth-source` only)**: Retrieve AnkiWeb credentials via `auth-source` (`~/.authinfo.gpg`), never via plaintext shell arguments, environment dumps, or prompt text.
4. **Loopback & API-key boundary**: Keep AnkiConnect bound to `127.0.0.1` (default port `8765`). Include `"key": "<token>"` in JSON payloads whenever `emacs-anki-connect-api-key` is configured.
5. **Preflight before writes**:
   - Before batch note creation: call `notes_can_add` (or AnkiConnect `canAddNotesWithErrorDetail`).
   - Before Org push/pull: call `emacs-anki-org-sync-check-buffer` to inspect `SYNCED` / `UNPUSHED` / `MISSING-REMOTE` status.
6. **Confirm destructive actions**: Require explicit user confirmation listing exact deck names or note/card IDs before calling `notes_delete`, `cards_forget`, or full-sync upload/download overrides.

## 3. Core Operational Playbooks

### Playbook A — Health Check & Deck Overview
1. Probe the active channel:
   - `emacsclient`: `emacsclient --eval '(emacs-anki--rpc "bridge_ping" nil 10)'`
   - AnkiConnect: `POST http://127.0.0.1:8765` with `{"action":"version","version":6}`
   - Python Bridge: send `{"id":1,"api":"bridge_ping","args":{}}` on stdin
2. Fetch decks and due counts via `deck_tree_flat` (or AnkiConnect `deckNames`).

### Playbook B — Search, Inspect, and Update Notes
1. Query cards/notes with `browser_search` (Anki query syntax, e.g., `deck:"CS::Networking" is:due`) or AnkiConnect `findNotes` / `findCards`.
2. Fetch full fields and tags with `notes_info` / `browser_card` (AnkiConnect `notesInfo` / `cardsInfo`).
3. Apply minimal targeted edits via `note_update`, `note_tags_add`, `note_tags_remove`, or `cards_suspend` / `cards_unsuspend` / `cards_set_due_date` / `cards_set_flag`.

### Playbook C — Push or Pull an Org File
1. Open or target the Org file in Emacs (`emacsclient` or Emacs MCP).
2. Run `(emacs-anki-org-sync-check-buffer)` to report `SYNCED` / `UNPUSHED` / `MISSING-REMOTE` counts.
3. Push with `(emacs-anki-org-push-buffer)` (or `(emacs-anki-org-push-subtree)` at heading point), or pull with `(emacs-anki-org-pull-buffer)`.
4. Save the modified `.org` buffer so newly assigned `:ANKI_NOTE_ID:` and hash properties persist on disk.

### Playbook D — Sync with AnkiWeb or Self-Hosted Server
1. Verify auth session via `auth-source` (mirroring `scripts/mcp_flow_check.el`).
2. Start sync via `(emacs-anki-sync-start nil)` and poll until `emacs-anki--sync-running` is `nil` (or run `sync_run` on Python Bridge).
3. Inspect `*emacs-anki-sync*` for completion status; never auto-force full-sync upload/download without user confirmation.

## 4. Verification Before Reporting Done

After any mutating operation, read back the affected state (`notes_info`, `deck_tree_flat`, or `emacs-anki-org-sync-check-buffer`) and report:
- Channel used (`Emacs MCP`, `emacsclient`, `AnkiConnect`, or `Python Bridge`)
- Active backend (`'emacs-anki` or `'anki-native`)
- Exact count and IDs of created/updated/synced items
