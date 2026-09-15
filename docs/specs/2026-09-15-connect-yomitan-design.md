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

## Round 2 remediation (review 2026-09-15, second pass)

Everything above describes the shape this endpoint answers in; this
section records what changed to make the size limit above actually
reachable, and everything else the second review round found.

**MAJOR-1, the receive loop and the idle timer.** The claim just above
-- that 32 MiB is reachable -- was false as written: the receive loop
rebuilt the whole request with `(concat input chunk)` on every chunk (a
fresh copy of everything received so far, on every one of the many
chunks a large body is split into), and the header-terminator search
and Content-Length/Origin/method derivation all re-ran from scratch on
every chunk too. Measured against the pre-fix code with the reviewer's
own `probe.py`: a 4 MiB `storeMediaFile` body took 7.3 seconds, and
8/16/24 MiB reset the connection with no reply at all. Separately, the
"idle" timer was set once at connection accept and never moved, so
*any* transfer -- not just a slow one -- taking longer in total than
`emacs-anki-connect-idle-seconds` (10s default) was killed partway
through.

Rewritten around a unibyte accumulator buffer (`insert` does not copy
what is already there, unlike `concat`) instead of a growing string:
`emacs-anki-connect--find-header-end` resumes searching from where it
left off instead of rescanning from the start, and
`emacs-anki-connect--parse-head` parses and caches Content-Length,
Origin (and whether it is allowed), and the method exactly once, the
first time the full header block is available. The idle timer is now
reset on every chunk that arrives (true progress), via
`emacs-anki-connect--reset-idle-timer`; a new option,
`emacs-anki-connect-max-request-seconds` (180s default), bounds one
connection's total lifetime regardless of how often it keeps
progressing, so a connection trickling in one byte just before each
idle timeout still cannot hold the endpoint open forever.

Measured against the fix, through the real bridge and a real
collection (`probe.py big`, not a faked backend): 1 MiB 0.41s, 4 MiB
1.49s, 8 MiB 2.93s, 16 MiB 5.78s, 24 MiB 8.54s -- roughly linear, and
every size answers. The 32 MiB default limit itself is unchanged; a
request past it is still refused with 413 immediately, confirmed at the
exact boundary.

**MAJOR-2, `addNotes` checks and creates one note at a time.**
`addNotes` used to check every note in a batch against `notes_can_add`
before creating any of them, so two duplicates of each other in the
same batch both passed the check (neither was in the collection yet)
and both got written -- AnkiConnect's own `addNotes` does not have this
gap, because it calls `addNote` once per note, in order, so a note
written earlier in the same batch is a real duplicate by the time an
identical later one is checked. `emacs-anki-connect--add-notes` now
does the same: check, then create, one note at a time, using
`note_create` directly (not `notes_create_batch`, which keeps its
existing behaviour and its other callers -- `emacs-anki-image-
occlusion.el`, `emacs-anki.el` -- unchanged). Confirmed end to end
through Yomitan's own `addNotes` client call
(`ext/js/comm/anki-connect.js`) submitting two identical notes in one
batch: the first is created, the second answers `null`.

**MAJOR-3, the bridge's language is pinned to English.**
`_ensure_lang_initialized` (added for round 1's C2) called
`anki.lang.set_lang(anki.lang.get_def_lang()[1])`, and `get_def_lang()`
with no argument reads the process locale (`LC_ALL`/`LANG`). Under a
Japanese locale this translated the bridge's own default deck name
("Default" -> "デフォルト"), its stock note type names
(`col.models.by_name("Basic")` then answered `None`), and every error
message -- while every RPC and every caller of this endpoint is written
against the English names and text, so the endpoint could not add a
card to a fresh collection running under that locale at all. Fixed by
calling `set_lang("en")` explicitly instead of the system default; a
subprocess-based regression test compares a fresh collection's default
deck/model names and a not-found error's text between `en_US` and
`ja_JP` runs (module-level `anki.lang` state cannot be reset between
tests in one process, hence the subprocess). The end-to-end test suite
also gained a deck-scoped-duplicate scenario through a real bridge
subprocess -- the exact code path (`anki.utils.field_checksum` ->
`strip_html_media` -> `anki.lang.current_i18n`) both this and round
one's C2 crashed on.

**MINOR-1, a non-integer `version` is refused before the action runs.**
`emacs-anki-connect--envelope-p`'s `(> (alist-get 'version request 4)
4)` signalled `wrong-type-argument` for a non-integer `version`, but
only *after* `emacs-anki-connect--serve` had already run the action --
matching AnkiConnect's own request schema, which validates the whole
request (`version` typed as `integer` when present) before its handler,
which performs the write, ever runs. `emacs-anki-connect--invalid-
version-p` now runs first. A residual case -- `version` present as JSON
`null`, which `alist-get`'s default does not cover (a key present with
a `nil' value still reads back `nil', not the default) -- surfaced only
when re-running `probe.py` after the first fix, and was closed the same
way, using `assq` for presence instead.

**MINOR-2, `cardsInfo` distinguishes not-found from a real error, and
validates its `cards` param.** `cardsInfo` caught every error per card
and answered `{}`, matching AnkiConnect's own `cardsInfo` only for a
`NotFoundError` (`except NotFoundError:` in `FooSoft/anki-connect
@1f7fc80`) -- catching everything hid a genuine backend problem behind
what looked like a successful, empty answer. `emacs-anki-connect--card-
not-found-error-p` now matches only the bundled `anki` package's own
`NotFoundError` wording for a missing card; anything else re-signals.
Separately, `(append (alist-get 'cards params) nil)` on a string
`cards` value (`"cards":"12"`, malformed input) iterates its character
codes as if each were a card id, in Emacs Lisp; `cards` is now validated
to be an array (or absent) first. No lighter existing RPC answers only
`cardId`/`note`/`queue`/`flags` than `browser_card`'s full per-card
render, so `cardsInfo` on many ids remains as expensive as opening each
one in the browser individually -- a purpose-built lighter RPC would be
a new backend surface, out of scope here, documented rather than built.

**MINOR-3, `multi`'s `actions` is validated and capped.** Same string-
iterates-as-character-codes class of bug as `cardsInfo`'s `cards`, plus
no bound on how many actions one request could name -- Emacs is
single-threaded, so running an unbounded number of them blocks whatever
else it is doing for as long as that takes. A new option,
`emacs-anki-connect-multi-max-actions` (1000 default), bounds it;
`actions` must be an array or absent.

**MINOR-4, three related gaps.** (1) `notes_can_add`'s field-name
matching is case-insensitive (ported from AnkiConnect's own
`createNote`), but `note_create`'s own field-name check is exact-case,
so a note the precheck allowed for a field name that only matched
case-insensitively still failed creation; `emacs-anki-connect--
normalize-note-fields` now resolves the model's real field names via
`note_type_fields` and remaps onto them before `note_create` ever sees
the note, falling back to the fields unchanged if that lookup itself
fails. (2) The bridge's stdin/stdout dispatch loop answered every
exception's `error` as `traceback.format_exc()` -- every stack frame's
absolute file path on this machine, shown to whoever called the
endpoint -- now logs the full traceback to stderr and answers only the
exception's own message. (3) `addNotes` let a non-object element in its
`notes` array escape `emacs-anki-connect--add-notes` entirely (`alist-
get` signalling `wrong-type-argument`) and refuse the whole batch;
each note's check-and-create is now wrapped in its own `condition-
case`, answering `null` for only that element.

**MINOR-5, `storeMediaFile` rejects `.` and `..`.** Neither carries a
path separator, so the existing guard let both through; `.` would name
the media directory itself and `..` its parent, and
`media_write_file`'s default `deleteExisting=True` calls
`col.media.trash_files([name])` on whatever name is given. Rejected
explicitly on both `lisp/emacs-anki-connect.el` and
`scripts/emacs_anki_bridge.py`'s `media_write_file` (defense in depth).

**MINOR-6, mutation-testing survivors and the end-to-end test's path.**
Four mutations (adapted from the reviewer's own script) survived the
test suite as it stood after the fixes above: `browser_card`'s bridge
`queue` field had no assertion anywhere; `multi`'s per-sub-action key
check had no test naming a sub-action with the wrong key while the
outer request's was correct; the constant-time compare's length term
(`(logxor alen blen)`) had no test isolating its own contribution
(every existing different-length case also differed within the
compared bytes); and the idle-timer reset itself (MAJOR-1, this same
round) had a test whose pacing relied on `accept-process-output`'s
`SECONDS` argument as a guaranteed minimum wait, which it is not. All
four now have tests that kill the corresponding mutation. A
"replace the constant-time compare with plain `equal`" mutation still
survives and is not fixed: no *behavioral* test can catch it, since
`equal` and the constant-time compare answer the identical boolean for
every input, differing only in a timing side channel. The end-to-end
test's bundled-Anki path was hardcoded to one machine's home directory;
`emacs-anki-connect-test--anki-root` now computes it from the project
root this file loads from, falling back to the main checkout's root
(found through the repository's own worktree-aware common-dir lookup)
since a worktree does not carry its own copy of `refs/anki-linux`.
Three more end-to-end scenarios were added through the same real
bridge subprocess: `version:2` (bare reply, what Yomitan actually
sends), `multi`, and the deck-scoped duplicate check described under
MAJOR-3 above.

## Round 3 remediation (review 2026-09-15, third pass)

**MAJOR-A, cross-connection duplicate creation.** `emacs-anki--rpc`
waits on the bridge by pumping Emacs's own process I/O
(`accept-process-output`), and that pump runs every accepted
connection's filter, not only the one it was called for. A second
connection's request completing while the first was still being
answered used to be answered right then too, interleaved with the
first: two identical `addNote` calls (or `addNotes` batches of one
identical note) each ran their own `notes_can_add` check before either
connection's `note_create` had landed, so both saw no duplicate yet and
both wrote one. Reviewer's `probe_r6.py` reproduced it directly: 6
concurrent `addNote`s created 6 notes, 4 concurrent `addNotes` batches
created 4. Fixed by serializing every connection's action behind a
single `emacs-anki-connect--serving` flag: a request that finishes
arriving while another is being answered is queued
(`emacs-anki-connect--queue`) instead of dispatched, and
`emacs-anki-connect--drain-queue` serves the queue in arrival order,
clearing the flag again even on a non-local exit. A new
`emacs-anki-connect-max-queued-requests` (64) bounds the queue,
refusing with 503 past it. Confirmed against the reviewer's own
`probe_r6.py`: the 6-way and 4-way races each now create exactly one
note.

**MAJOR-B, nested `multi` bypasses the action-count cap.**
`emacs-anki-connect-multi-max-actions` bounds only one `multi`
request's own `actions` length, and each nested `multi` inside it
checks its own `actions` against the identical cap independently, so
`multi` naming 1000 actions, each itself a `multi` naming 1000
actions, ran a million actions total while neither single check ever
saw more than 1000. Reviewer's `probe_r6.py` measured a 300x300 nested
`deckNames` at 46.7 seconds. AnkiConnect's own `multi` does not bound
action count at all, so nesting is not something upstream defends
against either; the fix taken here is to refuse a `multi` outright
when any of its own actions is itself `multi`, rather than threading a
shared total-action budget through the recursive
`emacs-anki-connect--answer` call. Yomitan's own `_invokeMulti`
(`ext/js/comm/anki-connect.js`, the only real caller of `multi` this
endpoint answers to) never nests one `multi` inside another, so no real
caller is affected. Confirmed against the reviewer's probe: the
300x300 case now answers a refusal in 0.12 seconds.

**MINOR-1, a stale-cap close inside the filter leaks a buffer.**
`emacs-anki-connect--reset-idle-timer` can close a connection
synchronously -- forgetting its buffer -- when a chunk arrives after
the absolute request-time cap has already elapsed but the previously
scheduled timer had not yet fired.
`emacs-anki-connect--filter` called `emacs-anki-connect--maybe-answer`
unconditionally afterward, which asked `emacs-anki-connect--buffer` for
one, found none, and created a fresh buffer for a process that is
already dead; nothing ever kills that buffer again. Fixed with a
`process-live-p` check between the two calls. Reproduces the
reviewer's own `leak.el`.

**MINOR-2, the header phase shares the body phase's absolute time
cap.** `emacs-anki-connect-max-request-seconds` (180s) is sized for a
large body already underway; a connection that never gets that far --
one trickling only header bytes, never reaching the blank line that
ends them -- was bound by it too, holding one of
`emacs-anki-connect-max-connections` slots for up to that long.
Reviewer's `slowloris.py` held 32 such connections open for the entire
180-second window, refusing every legitimate request with 503 the
whole time. New `emacs-anki-connect-max-header-seconds` (10s) now
bounds the header-receiving phase specifically.

**MINOR-3, the header phase shares the body phase's byte limit.**
`emacs-anki-connect-max-request-bytes` (32 MiB, sized for
`storeMediaFile`'s base64 payloads) also bounded the header-incomplete
phase, letting a connection sending nothing but header-shaped bytes
hold tens of MiB before being refused. Reviewer's `slowloris.py` and
`memrecv.py` measured the editor's memory climbing with several such
connections open at once. New `emacs-anki-connect-max-header-bytes`
(64 KiB) now bounds the header-incomplete phase, refused with 431
"Request Header Fields Too Large" (RFC 6585) rather than 413, which is
for a body too large, not headers that never became one. Confirmed
against the reviewer's `memrecv.py`-style reproduction: 8 connections
each attempting 31 MiB of pending header bytes are now refused within
a few KiB, RSS staying flat throughout.

**MINOR-4, an answered error drops its exception class.** `main()`'s
dispatch loop answered `str(exc) or exc.__class__.__name__` -- the
class name only when the message itself was empty, so a `ValueError`
and a `RuntimeError` carrying the same text answered identically. New
`_error_text(exc)` in `scripts/emacs_anki_bridge.py` prefixes the class
name whenever there is a message to prefix it to
(`"ValueError: Unknown fields for note type: ..."`), and answers the
class name alone only when there is not. Checked against every
existing substring-matching caller before changing this
(`emacs-anki-connect--card-not-found-error-p`'s `(string-search "No
such card" ...)`, and this suite's own assertions): all still match,
since the class name is a prefix, not a replacement.

Separately, the same review round noted that the bridge's stderr
(where `traceback.print_exc` still writes the full traceback, by
design -- see round 2's MINOR-4) is not given its own pipe:
`emacs-anki-start`'s `make-process` call in `lisp/emacs-anki.el` has no
`:stderr` argument, so Emacs merges the subprocess's stderr into the
same stream as its stdout, landing traceback lines in
`emacs-anki--proc-buffer` alongside the JSON-lines protocol. This is
real, but `lisp/emacs-anki.el` was out of scope for this remediation
(owned by concurrent work) and, on inspection, does not need to
change for correctness: `emacs-anki--process-filter` already splits
the buffer strictly by line and wraps each line's `json-parse-string`
in its own `condition-case`
(`emacs-anki--consume-line`), so every non-JSON traceback line is
individually caught and logged as `"[emacs-anki ignored non-JSON
line]"` rather than corrupting the stream or any subsequent reply.
Confirmed directly: triggering a real backend error (an unknown note
type) through a live bridge subprocess produces exactly that -- seven
`"[emacs-anki ignored non-JSON line]"` entries for the traceback's
seven lines, interleaved with nothing else -- and a second, unrelated
RPC sent immediately afterward on the same connection still answers
correctly. The gap is cosmetic (noisier debug-buffer contents while an
error is in flight), not functional; fixing it properly would mean
adding a `:stderr` buffer to that `make-process` call, deferred to
whichever change next touches `emacs-anki-start`.

**MINOR-5, round 3 mutation-testing survivors.** Four mutations from
the reviewer's own script survived the whole suite even after the
above fixes, because the underlying behaviour was already correct --
only test coverage was missing: the idle timer closing synchronously
once the absolute cap has already elapsed (rather than merely
scheduling a same-moment timer), the `(min
emacs-anki-connect-idle-seconds remaining)` clamp on that timer's own
delay, `emacs-anki-connect--find-header-end` resuming from its cached
search position rather than rescanning from the buffer's start, and
`emacs-anki-connect--normalize-note-fields` dropping an unmatched field
name rather than keeping it under its own spelling. All four now have
tests that kill the corresponding mutation (verified directly: each
mutation applied by hand, the new test failing, then reverted). Two
further round-3 survivors -- the bridge losing its stderr traceback
entirely, and an empty-message exception losing its class name --
are covered by MINOR-4's own new tests above.

**MINOR-6, three related gaps.** (1) `multi`'s `actions` being a JSON
object (an alist once decoded) was also `listp` and not `stringp`, so
it passed the old array check meant to catch only a string; mapping
`emacs-anki-connect--answer` over its cons cells then raised Lisp's own
`wrong-type-argument` text instead of this function's own wording.
Only a vector (what a real JSON array always decodes to) or an absent
key is accepted now, and every element of `actions` must itself be an
object, refused by name otherwise. (2) `addNotes`'s `notes` param had
no type check at all, unlike `cardsInfo`'s `cards` and `multi`'s
`actions` -- a string value (`"notes":"ab"`) was iterated by `append`
as its own character codes, the identical bug class those two were
already guarded against; `emacs-anki-connect--add-notes` now refuses a
non-array, non-absent `notes` outright. (3)
`emacs-anki-connect--note-payload`'s docstring still described
`notes_create_batch`'s `continueOnError` as the guard against a
backend error on write -- stale since round two's MAJOR-2 moved
`addNotes` off `notes_create_batch` entirely; corrected to describe
`emacs-anki-connect--add-notes`'s own per-note `condition-case`, which
is the actual guard today.
