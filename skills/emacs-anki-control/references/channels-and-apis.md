# emacs-anki Direct Control: Channels & API Reference

Exact command patterns and API surfaces grounded in `lisp/emacs-anki-backend.el`, `lisp/emacs-anki-connect.el`, `scripts/emacs_anki_bridge.py`, and `scripts/mcp_flow_check.el`.

---

## Channel 1: `emacsclient --eval`

Requires a running Emacs server (`M-x server-start` or `emacs --daemon`) with `emacs-anki` loaded.

### Health & Deck Listing
```bash
emacsclient --eval '(progn (require '\''emacs-anki) (emacs-anki--rpc "deck_tree_flat" nil 20))'
```

### Search Notes & Inspect Details
```bash
emacsclient --eval '(emacs-anki--rpc "browser_search" '\''((query . "is:due") (limit . 20)) 20)'
emacsclient --eval '(emacs-anki--rpc "notes_info" '\''((noteIds . [1774572797387])) 20)'
```

### Check Org Sync Status & Push Buffer
```bash
emacsclient --eval '(with-current-buffer (find-file-noselect "/abs/path/to/deck.org")
  (emacs-anki-org-sync-check-buffer)
  (emacs-anki-org-push-buffer)
  (save-buffer))'
```

### Start AnkiConnect Endpoint from Emacs
```bash
emacsclient --eval '(progn (require '\''emacs-anki-connect) (emacs-anki-connect-start))'
```

---

## Channel 2: AnkiConnect Local HTTP API v6 (`lisp/emacs-anki-connect.el`)

- **Default URL**: `http://127.0.0.1:8765`
- **API Version**: `6`
- **Security**: Local requests without an `Origin` header are served; browser requests require an allowed `Origin` (`emacs-anki-connect-cors-origins`). If `emacs-anki-connect-api-key` is non-nil, include `"key": "<api-key>"` in every request body.

### Supported Actions (15 Actions)

| Action | Underlying `emacs-anki` RPC | Purpose |
|---|---|---|
| `version` | built-in | Returns API version (`6`) |
| `deckNames` | `deck_tree_flat` | List all deck names |
| `findNotes` | `browser_search` | Search note IDs by Anki query |
| `findCards` | `browser_search` | Search card IDs by Anki query |
| `notesInfo` | `notes_info` | Fetch fields, tags, and model for note IDs |
| `cardsInfo` | `browser_card` | Fetch scheduling and card details |
| `modelNames` | `note_types_list` | List available note types |
| `modelFieldNames` | `note_type_fields` | List field names for a note type |
| `canAddNotes` | `notes_can_add` | Boolean preflight check for notes |
| `canAddNotesWithErrorDetail` | `notes_can_add` | Detailed preflight check with error reasons |
| `addNote` | `notes_can_add` + `note_type_fields` + `note_create` | Create a single note |
| `addNotes` | batch create | Create multiple notes |
| `updateNoteFields` | `notes_info` + `note_update` | Update fields of an existing note |
| `storeMediaFile` | `media_write_file` | Store base64 media in `collection.media/` |
| `multi` | sequential dispatch | Batch multiple AnkiConnect actions in one HTTP POST |

### `curl` Examples
```bash
# Check version
curl -s http://127.0.0.1:8765 -X POST \
  -H 'Content-Type: application/json' \
  -d '{"action":"version","version":6}'

# Preflight before adding a note
curl -s http://127.0.0.1:8765 -X POST \
  -H 'Content-Type: application/json' \
  -d '{"action":"canAddNotesWithErrorDetail","version":6,"params":{"notes":[{"deckName":"Default","modelName":"Basic","fields":{"Front":"Q","Back":"A"}}]}}'

# Add a note
curl -s http://127.0.0.1:8765 -X POST \
  -H 'Content-Type: application/json' \
  -d '{"action":"addNote","version":6,"params":{"note":{"deckName":"Default","modelName":"Basic","fields":{"Front":"Q","Back":"A"},"tags":["auto"]}}}'
```

---

## Channel 3: Python Bridge JSON-lines (`scripts/emacs_anki_bridge.py`)

Use when Emacs is not running, when targeting a desktop Anki schema-18 collection, or when calling APIs that require `'anki-native` (`.apkg`/`.colpkg` import/export, filtered decks).

- **Protocol**: Newline-delimited JSON on stdin/stdout
  - Request: `{"id": <n>, "api": "<api_name>", "args": {...}}`
  - Success: `{"id": <n>, "ok": true, "result": ...}`
  - Error: `{"id": <n>, "ok": false, "error": "..."}`
- **Collection Path**: Pass `EMACS_ANKI_COLLECTION_PATH=/path/to/collection.anki2` in environment.

```bash
printf '%s\n' \
  '{"id":1,"api":"bridge_ping","args":{}}' \
  '{"id":2,"api":"deck_tree_flat","args":{}}' \
| EMACS_ANKI_COLLECTION_PATH="/path/to/collection.anki2" \
  python3 /path/to/emacs-anki/scripts/emacs_anki_bridge.py
```

### Complete 52-API Contract (`emacs-anki-backend--api-names`)

- **Health / Config / Decks**: `bridge_ping`, `config_get`, `deck_create`, `deck_set_current`, `deck_tree_flat`
- **Study**: `study_next`, `study_answer`, `study_undo`
- **Browser / Cards**: `browser_search`, `browser_card`, `cards_bury`, `cards_unbury`, `cards_suspend`, `cards_unsuspend`, `cards_forget`, `cards_reschedule`, `cards_set_due_date`, `cards_set_flag`
- **Notes / Note Types**: `note_create`, `note_update`, `notes_info`, `notes_can_add`, `notes_create_batch`, `notes_update_batch`, `notes_delete`, `note_tags_add`, `note_tags_remove`, `note_types_list`, `note_type_fields`, `note_type_ensure`, `note_type_set_kind`
- **Media**: `media_import`, `media_export`, `media_write_file`, `media_write_batch`
- **Incremental Reading**: `ir_all_cards`, `ir_due_cards`
- **Stats / Plugins**: `stats_report`, `plugins_list`
- **Sync**: `sync_login`, `sync_start`, `sync_poll`, `sync_run`
- **Python-Bridge-Only (`'anki-native`)**: `import_file`, `import_csv_metadata`, `export_file`, `export_start`, `export_poll`, `filtered_deck_create`, `filtered_deck_empty`, `filtered_deck_order_labels`, `filtered_deck_rebuild`

---

## Channel 4: Emacs MCP

When an Emacs MCP server is connected to the agent, evaluate Elisp expressions directly without shelling out to `emacsclient`:

1. Load `(require 'emacs-anki)` and inspect `(emacs-anki-backend-supports-p "<api>")`.
2. Call `(emacs-anki--rpc "<api>" args 20)` for structured data (decks, notes, stats, IR cards).
3. For end-to-end verification flows (auth-source sync + decks + study + browser + stats), follow the pattern in `scripts/mcp_flow_check.el`.
4. Always wrap file-touching Org operations in `with-current-buffer` + `save-buffer` so `ANKI_NOTE_ID` updates are not lost.
