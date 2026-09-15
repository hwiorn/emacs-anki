# What Yomitan asks of AnkiConnect

**Source read:** Yomitan `ext/js/comm/anki-connect.js` (github.com/yomidevs/yomitan,
commit `48d1016`), every `this._invoke(action, …)` call located by grep. Call
sites in `ext/js/background/backend.js` and
`ext/js/pages/settings/anki-controller.js` were identified by function name;
their line numbers were not independently re-checked. AnkiConnect's own
response shapes are from the last full README on GitHub
(`FooSoft/anki-connect@1f7fc80`, 2023-12-31); the current canonical host was
unreachable during the research. Captured to the wiki.

## How it calls

* Body `{action, params, version: 2}` — Yomitan always sends version 2.
* The API key goes in the JSON body as `key`, not a header.
* `fetch` with `mode: 'cors'`, `credentials: 'omit'`; the browser supplies the
  extension origin (`chrome-extension://…`, `moz-extension://…`,
  `safari-web-extension://…`), which `emacs-anki-connect-cors-origins`'
  default already admits as upstream does.

## The nineteen actions

| action | used for | without it |
|---|---|---|
| `version` | gate before every other call | Anki integration disabled |
| `addNote` | add from the popup | **served** |
| `addNotes` | batch export | batch export fails |
| `updateNoteFields` | update an added note | "update card" lost |
| `canAddNotesWithErrorDetail` | duplicate badge (main path) | badge never shows |
| `canAddNotes` | duplicate badge (fallback) | badge never shows |
| `notesInfo` | read added notes, duplicate details | view of existing notes lost |
| `cardsInfo` | card flags / queue | minor |
| `deckNames` | settings deck list | **served** |
| `modelNames` | settings notetype list | notetype cannot be chosen |
| `modelFieldNames` | settings field mapping | fields cannot be mapped |
| `guiBrowse`, `guiEditNote` | "view in Anki" | no Anki window exists here |
| `storeMediaFile` (`{filename, data}` base64) | audio, screenshots, images | media never attached |
| `findNotes` | note search | **served** |
| `suspend` (method `suspendCards`) | suspend from context menu | minor |
| `findCards` | cards of a note before suspending | minor |
| `apiReflect` | feature detection | fallback by error still works |
| `sync` | force sync button | minor |
| `multi` | run a list of `{action, params}` sub-requests as one call, answered as an array of full per-action replies (each shaped by its own `version`/`key`, exactly as a top-level request would be) — used to batch several differently-queried `findNotes` calls when checking duplicates across notes that do not share a search query | that duplicate-check path fails outright, not merely slower |

## What blocks the basic flow here

Adding a card with its duplicate badge and its media needs, beyond the four
already served: `modelNames` and `modelFieldNames` (without them the settings
page cannot configure a card format at all), `canAddNotesWithErrorDetail` or
`canAddNotes`, `notesInfo`, and `storeMediaFile`.

Mapping onto existing RPCs: `addNotes` → `notes_create_batch`,
`updateNoteFields` → `note_update`, `findCards` → `browser_search` without
folding onto notes, `suspend` → `cards_suspend`. There is no RPC today for
notetype names, notetype field names, or note info by id; and
`media_write_batch` writes its `data` as UTF-8 text, so a base64 payload would
be stored undecoded. `guiBrowse`/`guiEditNote` have no equivalent by design.
