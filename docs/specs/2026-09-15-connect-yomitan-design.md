# AnkiConnect endpoint: serving Yomitan's basic flow

Research: `docs/research/2026-09-15-yomitan-ankiconnect-actions.md` (Yomitan
`ext/js/comm/anki-connect.js` @ `48d1016`). Contract:
`docs/requirements/2026-09-15-connect-yomitan.allium`. Plan:
`docs/plans/2026-09-15-connect-yomitan-plan.md`.

## Problem

`lisp/emacs-anki-connect.el` answers four of AnkiConnect's actions today:
`version`, `deckNames`, `findNotes`, `addNote`. That is enough for `M-x` use,
but Yomitan's popup needs to configure a note type before it can add
anything (`modelNames`, `modelFieldNames`), show the duplicate badge before
the user commits (`canAddNotes`/`canAddNotesWithErrorDetail`), read back
what it already added (`notesInfo`), and attach audio/images
(`storeMediaFile`). The research doc names these five as what blocks the
"add a card with its duplicate badge and its media" flow. The task also
grows the endpoint's batch/search surface so Yomitan's other calls
(`addNotes`, `updateNoteFields`, `findCards`) do not fall through to the
"unimplemented" refusal either.

## Scope

Nine actions total, all routed the way the existing four are: through
`emacs-anki-connect--serve`, gated first by
`emacs-anki-backend-supports-p` on the RPC the action needs.

| action | RPC | shape |
|---|---|---|
| `modelNames` | `note_types_list` (new) | `[String]` |
| `modelFieldNames` | `note_type_fields` (new) | `{modelName}` → `[String]` in field order |
| `canAddNotes` | `notes_can_add` (new) | `{notes}` → `[Bool]` |
| `canAddNotesWithErrorDetail` | `notes_can_add` (new, shared) | `{notes}` → `[{canAdd, error}]` |
| `notesInfo` | `notes_info` (new) | `{notes: [noteId]}` → `[{noteId, modelName, tags, fields, cards}]` |
| `storeMediaFile` | `media_write_file` (new) | `{filename, data}` (base64) → filename string |
| `addNotes` | `notes_create_batch` (existing) | `{notes}` → `[noteId \| null]` |
| `updateNoteFields` | `note_update` (existing) | `{note: {id, fields}}` → `null` |
| `findCards` | `browser_search` (existing) | `{query}` → `[cardId]`, not folded onto notes |

Out of scope, refused by name as today: `guiBrowse`, `guiEditNote`, `sync`,
`apiReflect`, `multi`, `cardsInfo`, `suspend`. `addNote`, `deckNames`,
`findNotes`, `version` are unchanged.

## Backend RPCs (`scripts/emacs_anki_bridge.py`)

Four are new; nothing already served by the bridge changes shape or name.

- **`note_types_list`** — `col.models.all_names()`, returned as a list.
- **`note_type_fields`** — resolves the model by name
  (`col.models.by_name`), signals when it is missing, and answers
  `col.models.field_names(model)` (already used internally as
  `_model_field_names`, which reads the same `flds` rows by hand for the
  dict shape the rest of this file already works with — kept for
  consistency rather than switching to the pylib helper mid-file).
- **`notes_info`** — for each requested note id, `col.get_note(id)`; a
  missing note answers `{}` at that position rather than being skipped.
  Yomitan's own normalizer (`_normalizeNoteInfoArray`) walks the reply by
  index with no separate check against how many ids it asked for, so an
  entry this RPC omitted would shift every id after it out of position
  instead of reading as a `null`; `{}` is what upstream's own `notesInfo`
  answers for a missing id too (a `NotFoundError` caught per id), and
  `_normalizeNoteInfoArray` reads it as `null` at the right position by
  finding no numeric `noteId` on it.
  Answers `{noteId, modelName, tags, fields: {name: {value, order}}, cards}`
  per note, `fields` ordered by each field's position in the note type.
- **`notes_can_add`** — the one genuinely new piece of logic, because it
  is where AnkiConnect's own duplicate rule lives. Ported from
  `FooSoft/anki-connect@1f7fc80` `plugin/__init__.py`
  (`createNote`/`isNoteDuplicateOrEmptyInScope`), read directly for this
  design:
  - `modelName`/`deckName` must resolve to an existing note type and deck;
    a missing one is a per-note `{canAdd: false, error: "..."}`, never an
    exception that aborts the whole batch — matching upstream's `except:
    results.append(None)` robustness in `canAddNotes`.
  - Fields are matched onto the note type case-insensitively, silently
    skipping a name with no match, exactly as `createNote`'s field loop
    does; this RPC does not reject an unknown field name the way
    `note_create` does, because it is answering "could an add happen",
    not performing one.
  - The default scope (`duplicateScope` unset or not `"deck"`, and
    `checkAllModels` unset) asks the note itself:
    `note.dupeOrEmpty()` (aliased `fields_check()` in current pylib,
    confirmed against `ankitects/anki` `pylib/anki/notes.py`), which
    already restricts the match to the same note type.
  - `duplicateScope == "deck"` or `checkAllModels` builds the checksum
    query upstream builds by hand: `anki.utils.field_checksum` on the
    first field, `select id from notes where csum=?` (`and mid=?` unless
    `checkAllModels`), then confirms a matching note has a card in the
    target deck set (`duplicateScopeOptions.deckName` or the note's own
    deck, plus `children()` when `checkChildren` is set) via `select did
    from cards where nid=?`. Verified against the same source file.
  - `allowDuplicate` lets a duplicate through; an empty first field never
    passes regardless.
  - One RPC serves both `canAddNotes` (booleans) and
    `canAddNotesWithErrorDetail` (`{canAdd, error}`) so the duplicate rule
    is not implemented twice; `canAddNotes` in `emacs-anki-connect.el`
    just drops the `error` member.
- **`media_write_file`** — a new, singular RPC rather than a new argument
  on `media_write_batch`, because `storeMediaFile` (one file, and the
  actual stored filename comes back — Anki's media writer can rename on a
  content collision) does not fit `media_write_batch`'s existing contract
  (many files, `{"written": count}`, `data` always UTF-8 text for the SVG
  masks `emacs-anki-image-occlusion.el` writes). `media_write_file` takes
  `{name, data, encoding}`, `encoding` `"utf8"` (default, matching
  `media_write_batch`'s existing behaviour) or `"base64"`; decodes
  accordingly and calls `col.media.write_data`, returning
  `{"filename": <name actually written>}`. `media_write_batch` itself is
  untouched — same signature, same UTF-8-only write, same return shape —
  so `emacs-anki-image-occlusion.el` sees no change.

`emacs-anki-backend--api-names` in `lisp/emacs-anki-backend.el` gains the
four new names, so `emacs-anki-backend-supports-p` can gate them the same
way it gates every other RPC; the pure-Emacs backend
(`lisp/emacs-anki-elisp.el`) is not given handlers for them; they are
refused there through the same "not implemented by this backend" path
`plugins_list` already goes through — `emacs-anki-elisp-serves-p` answers
nil for a name absent from `emacs-anki-elisp--implemented`.

## `emacs-anki-connect.el` changes

- Nine new entries in `emacs-anki-connect--actions`, each `(action api
  handler)` exactly like the existing four.
- `addNote`'s note-argument construction (`deckName`→`deck`,
  `modelName`→`noteType`, alist fields → string-keyed alist, tags) is
  factored into `emacs-anki-connect--note-args`, reused by `addNotes` so
  the two do not drift; `addNote` itself is otherwise unchanged and its
  existing tests are not touched.
- `findCards` reuses the same `browser_search` paging loop as `findNotes`
  but collects `cardId` directly instead of folding onto `noteId` — cards
  are already unique per page, so no dedup set is needed.
- `updateNoteFields` maps `note.id` → `noteId` and passes `fields` through;
  it does not send `tags` (upstream's own `updateNoteFields` never touches
  tags either — that is a separate action, `updateNoteTags`, which Yomitan
  does not call) and does not read `audio`/`video`/`picture`, for the same
  reason `addNote` already does not: a note referring to a file this
  endpoint never stored would render as a broken link.

## Divergence closed: addNote/addNotes now check notes_can_add first

An earlier version of this file recorded a known limitation here: `addNotes`
did not itself reject a duplicate, an empty first field, or an unknown note
type or deck the way real AnkiConnect's `addNote`/`createNote` does, because
changing `note_create`'s own behaviour was out of scope. Review finding M4
pointed out that this let `addNotes` silently write notes real AnkiConnect
would refuse, and that `addNote` had the same gap.

The fix keeps `note_create`/`notes_create_batch` themselves unchanged (the
original constraint still holds) and instead asks `notes_can_add` --
already implemented for `canAddNotes`/`canAddNotesWithErrorDetail` -- before
either action reaches them. `addNote` signals a refusal's own `error` text
verbatim, matching `createNote` raising before `collection.addNote` runs.
`addNotes` answers null for a refused note without sending it to
`notes_create_batch` at all, and only sends the notes that survived the
check, matching AnkiConnect's own `addNotes` catching each note's `addNote`
exception and answering null for it without aborting the batch.

## Security

No change to `emacs-anki-connect--origin-allowed-p`,
`emacs-anki-connect--key-configured-p`, the idle/connection limits, or
where any of the limits are checked (`emacs-anki-connect--maybe-answer`,
before any action's params are even parsed). Every new action reaches
`emacs-anki-connect--serve` through the same `emacs-anki-connect--answer`
→ `--answer-body` → `--maybe-answer` path the four existing ones do, so it
is gated by all of the above the same way, and by
`emacs-anki-connect-max-request-bytes` in particular for `storeMediaFile`,
whose base64 payload is the largest body any action here sends -- large
enough, at an ordinary screenshot's size, that the option's original 1 MiB
default refused one with 413; it was raised to 32 MiB for that reason (see
review finding M3).
`storeMediaFile`'s filename is rejected on path separators (`os.path
.basename(name) != name`, already how `media_write_batch` and
`media_export` guard filenames) and on an embedded NUL, before it reaches
`col.media.write_data`.
