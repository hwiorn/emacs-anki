# Yomisama-style Japanese vocabulary lookup + card creation in pure Elisp

Research: `docs/research/2026-10-11-jp-vocab-lookup-source.md` (EDICT/JMDict
format notes from `github.com/ankitects/anki/blob/main/rslib/src/japanese/`).
Contract: `docs/requirements/2026-10-11-jp-vocab-lookup.allium`. Plan:
`docs/plans/2026-10-11-jp-vocab-lookup-plan.md`.

## Problem

`CONNECT-YOMITAN-1` already bridges to **Yomitan** (the modern
browser-extension successor to Yomichan): when the user is reading in
the browser, Yomitan mines sentences and sends them through the
AnkiConnect endpoint in `lisp/emacs-anki-connect.el`. There is no
in-Emacs equivalent. A user who does not run a browser extension -- or
who is reading a local buffer in Emacs -- has no way to look up a
Japanese word from this codebase.

Add-on `907186589` ("Yomisama", the Anki 2.1.x companion to the
original browser extension Yomichan) closed exactly that gap inside
Anki: look up a word in a bundled EDICT dictionary, see readings +
definitions + examples, and create an Anki card with the result. The
user named this work in the original request and clarified the link
on 2026-10-11. Absorbing the same feature into `emacs-anki` lets the
emacs-anki backend serve Japanese learners who are inside Emacs
instead of in a browser tab.

## Scope

In scope for this task:

- A pure-Elisp EDICT reader (`lisp/emacs-anki-jp-dict.el`) that loads
  a user-supplied EDICT file once, builds a hash from surface form
  (kana) to entry list, and answers lookups in O(1) after load.
- A `*JP-Lookup*` ephemeral buffer (`lisp/emacs-anki-jp-lookup.el`)
  that renders a result: surface form, reading, gloss list, optional
  example sentences, and a single keypress to "create a card from
  this entry".
- Three entry points: word at point, region, and a minibuffer prompt
  for ad-hoc words. The first two work in any buffer; the third is
  always available.
- A new note type `JP-Vocab` (configurable) with fields Expression,
  Reading, Meaning, Sentence, created via the existing
  `emacs-anki-elisp-notetype-ensure` so the pure-Elisp backend
  registers it the same way it registers every other note type.
- Card creation reuses the existing `note_create` path; no new backend
  RPC.

Out of scope (explicit, not silently dropped):

- Bundling the EDICT file. The dictionary is ~12 MB and grows; the
  user points `emacs-anki-jp-dict-file` at a file they already have
  (the same file the Anki Yomisama / Yomichan workflows use).
- Chinese. Yomisama handled both Japanese (EDICT) and Chinese
  (CC-CEDICT); only Japanese is in v1. A future `*-zh-lookup` task
  can mirror the same shape.
- Audio. Yomisama fetched pronunciation audio from a remote service
  over HTTP. Pure Elisp avoids silent network calls (this repo's
  stated rule); audio is a future extension that must pick a
  non-network source or get explicit opt-in.
- Mining. The Yomitan flow is "select a sentence in the browser, send
  the whole sentence plus the one word to Anki". The pure-Elisp
  equivalent would be "select a sentence in a buffer, look up the
  word, fill the Sentence field with the selection". That is one
  small extra keypress, not a separate feature; included.
- IR integration. Looking up a word from inside an
  `emacs-anki-ir-*` reading buffer is natural but is a separate
  coupling; deferred to a follow-up task that owns the IR side.
- Persistent dictionary cache. The hash is rebuilt from the file on
  every Emacs session. A `~/.emacs-anki-jp-dict-cache.el` saved
  representation is faster on cold start but adds a cache-staleness
  surface; deferred.

## Safe defaults (override in user config if needed)

The brainstorming phase surfaced five decisions where an opinion was
needed and the evidence was not strong enough to pick one
definitively. Each is recorded here as the least-surprising safe
option; a user with a stronger preference overrides via the listed
defcustom.

| decision | safe default | override |
|---|---|---|
| dictionary source | EDICT (the line-based, free file the original Yomisama also used) | `emacs-anki-jp-dict-file` |
| note type name | `JP-Vocab` (matches the `JP::Core` / `JP::Vocab` convention this repo's tests already use for JP tags) | `emacs-anki-jp-vocab-notetype` |
| note type fields | `Expression`, `Reading`, `Meaning`, `Sentence` (4 fields; mirrors what the Yomitan/AnkiConnect note types use) | n/a in v1; add fields in a follow-up if a real workflow needs them |
| lookup trigger | word at point / region / minibuffer (all three on by default) | three separate defcustoms |
| audio | none in v1 (no network) | future task |

## Architecture

Two new files, no changes to the bridge, no changes to the AnkiConnect
endpoint, no changes to the existing note-type / note-create paths.

### `lisp/emacs-anki-jp-dict.el` (new)

Public surface:

- `(defcustom emacs-anki-jp-dict-file nil ...)` -- path to an EDICT
  file. nil means the dictionary is not loaded; lookups signal a
  user-facing error with the missing-config message and a hint to set
  the variable.
- `(defun emacs-anki-jp-dict-load () ...)` -- reads the file once
  per session, parses every line, stores the result in a buffer-local
  hash. Idempotent: a second call is a no-op. Cheap to call early in
  `emacs-anki-init` if the user wants warm caches.
- `(defun emacs-anki-jp-dict-lookup (surface) ...)` -- hash lookup;
  returns a list of entries (an entry is an alist with keys
  `:kanji`, `:reading`, `:gloss`). nil = not found.
- `(defun emacs-anki-jp-dict-loaded-p () ...)` -- true after a
  successful load.

EDICT format reminder (so the parser is not mysterious):

```
食べる [たべる] /(v1,vt) to eat/(v1,vt) to live on (e.g. a salary)/.../
```

The parser is line-based, splits each line on the first `[` for
kanji, the first `]` for reading, and the trailing `/.../` block
for the gloss list. It is straightforward enough to keep in pure
Elisp with no external dependency. The parser refuses (does not
silently skip) lines that don't match the shape, with a count at
load time so the user can see "loaded 180000 entries, refused 3
malformed lines" instead of a silent partial load.

### `lisp/emacs-anki-jp-lookup.el` (new)

Public surface:

- `(defun emacs-anki-jp-lookup-word-at-point () ...)` -- `M-x`
  binding. Reads the word at point (using the existing
  `thing-at-point`-style helper or its own boundary function, no
  language-specific assumption about "word"), opens `*JP-Lookup*`,
  shows the entries, focuses the window.
- `(defun emacs-anki-jp-lookup-region (beg end) ...)` -- looks up
  the region as a surface form, same UX. When the region is
  non-empty, the resulting `*JP-Lookup*` is also pre-populated with
  the region in the "Sentence" hint, so a single follow-up keypress
  creates a card.
- `(defun emacs-anki-jp-lookup-minibuffer () ...)` -- reads a
  surface form from the minibuffer, same UX.
- `(defun emacs-anki-jp-lookup-create-card (entry) ...)` -- builds
  a note from `entry` + the current `*JP-Lookup*` "Sentence" hint
  (if set), calls `emacs-anki-note-create` with the JP-Vocab note
  type, returns the new note id or signals the same error the
  underlying call signals.
- `*JP-Lookup*` mode: read-only, `q` to quit, `c` to create a card
  from the entry under point, `n`/`p` to move between entries, `l`
  back to the source buffer. Modeled on `*Help*` so the muscle
  memory is familiar.

`emacs-anki-jp-lookup` does not parse the EDICT file itself; it
depends on `emacs-anki-jp-dict`. The split keeps the test surface
narrow: the dict module is tested with a fixture EDICT file (a few
dozen hand-written lines), and the lookup module is tested with
preloaded hash fixtures so no test ever parses a real EDICT file.

## Failure modes the design calls out

- `emacs-anki-jp-dict-file` is nil or the path is missing: signal
  `emacs-anki-unsupported` with a message that names the variable
  to set. Never silently 0-result.
- A line in the EDICT file does not match the expected shape:
  refused (counted, not skipped silently) and the load result still
  succeeds with the well-formed lines. The user sees the count and
  can fix the file if the count is suspicious.
- Lookup of a surface that is not in the dictionary: the
  `*JP-Lookup*` shows "no entry for X" and the `c` keypress is
  inert (no note created, no error). Same default as the
  Anki-side browser: missing word is a normal outcome, not an
  error.
- `c` pressed when no deck is bound to JP-Vocab or note creation
  fails for any reason: the underlying `emacs-anki-note-create`
  signal propagates; the user sees the same error they would from
  any other card-creation path. We do not wrap or hide it.
- Note type `JP-Vocab` is not yet in the collection: the first
  `c` keypress registers it via `emacs-anki-elisp-notetype-ensure`
  and then creates the note. The user sees one `*JP-Lookup*`
  message, not a dialog.

## Testing

Three layers, mirroring the structure of the existing test suite:

1. **Dict parser** (`test/emacs-anki-jp-dict-test.el`): fixture EDICT
   file in `test/fixtures/jp-vocab/edict-sample.txt`, exercises
   well-formed lines, the malformed-line refused-but-not-fatal
   path, and a nil-path refusal.
2. **Lookup UI** (`test/emacs-anki-jp-lookup-test.el`): preloads a
   hash fixture (does not call the dict parser), exercises
   `*JP-Lookup*` buffer rendering, entry navigation, and the
   "press `c` calls `emacs-anki-note-create` with the right shape"
   path with a stubbed create function.
3. **End-to-end smoke** (folded into the existing
   `emacs-anki-jp-lookup-test`): the same flow against a real note
   type in a temp collection, but only behind
   `EMACS_ANKI_REQUIRE_INTEROP=1` so the regular batch run stays
   fast.

Mutation checks (per the project's TDD rule): each of the two
modules has at least one mutation that, when applied, breaks a
test. The dict parser has the obvious one -- swapping the kanji /
reading / gloss order in the parser -- and the lookup module has
"press `c` calls create with empty fields" (covered by the
stubbed-create test).

## Cross-references

- Sister work: `docs/specs/2026-09-15-connect-yomitan-design.md`
  (Yomitan/AnkiConnect, completed).
- Note type infrastructure: `lisp/emacs-anki-elisp-notetype.el`
  (consumed; not modified).
- Note create path: `lisp/emacs-anki.el`
  (`emacs-anki-note-create` consumed; not modified).
- AnkiWeb sync: not in scope; the JP-Vocab note type and the
  cards it produces sync the same way every other card does.
- Backend split: works under both `anki-native` and pure-Elisp
  `emacs-anki`. The dict + lookup modules are pure Elisp; the
  only interaction with the backend is the final `note_create`
  call, which already goes through the bridge when
  `emacs-anki-backend` is `anki-native`.
