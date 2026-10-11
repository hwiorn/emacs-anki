# LWT (Learn-with-Texts) in pure Elisp

Research: `docs/research/2026-10-11-lwt-learning-with-texts-source.md`.
Contract: `docs/requirements/2026-10-11-lwt-learning-with-texts.allium`.
Plan: `docs/plans/2026-10-11-lwt-learning-with-texts-plan.md` (follow-up).

Supersedes `docs/specs/2026-10-11-jp-vocab-lookup-design.md`
(Yomisama direction; the SPEC-TASKS.md entry for `LEARN-TEXTS-1`
is rewritten to point here).

## Problem

`emacs-anki` already ships the Anki-side half of a foreign-language
learning workflow: `CONNECT-YOMITAN-1` bridges the modern
browser-extension **Yomitan** so a user reading in the browser
can mine sentences and push them through AnkiConnect. There is no
**in-Emacs** equivalent: a user who does not run a browser
extension, or who is reading a local buffer (org, nov, eww, pdf
text), has no first-class way to look up an unknown word and
turn it into a flashcard.

The closest existing Emacs prior art is `chenyanming/paw`. PAW
provides a minor-mode overlay and a per-word annotation
workflow, but stores every term in a sidecar SQLite database
that does not sync across devices. `emacs-anki` already has
cross-device sync via AnkiWeb, and the work this design
absorbs is the LWT **methodology** (read a text, click unknown
words, mark a status, push to a flashcard) implemented on top
of the Anki collection, not on top of a sidecar store.

## Scope

In scope for this task:

- A pure-Elisp **dictionary reader**
  (`lisp/emacs-anki-lwt-dict.el`) that loads a user-supplied
  dictionary file once, builds a hash from surface form to
  entry list, and answers lookups in O(1) after load. Pluggable
  backends; v1 ships `edict` (Japanese) and `tsv`
  (anything else).
- A pure-Elisp **LWT reader**
  (`lisp/emacs-anki-lwt.el`): a minor mode on any buffer that
  binds `C-c . l` (configurable) to look up the word at point,
  shows the result in `*LWT-Lookup*`, and lets the user mark a
  status (1=learning ... 5=well-known) and push the term to the
  Anki collection as a `LWT-Term` note.
- A new note type `LWT-Term` (configurable) with fields
  `Word`, `Reading`, `Translation`, `Context`, `Status`,
  `Session`. Created via the existing
  `emacs-anki-elisp-notetype-ensure`; terms pushed through
  the existing `emacs-anki-note-create` path so the
  `anki-native` / pure-Elisp backend split is respected.
- A new **stub** function `emacs-anki-ir-register-term` in
  `lisp/emacs-anki-ir.el`, called by LWT after a term is
  marked. In v1 the body is a no-op; an IR-side follow-up
  task fills it in with a priority-queue insert. The
  signature is fixed here so LWT does not have to change
  later.

Out of scope (explicit, not silently dropped):

- **Bundling any dictionary file.** ~12-30 MB upstream; the
  user points `emacs-anki-lwt-dict-source` at a file they
  already have (or downloads with the documented JMdict URL
  the first time).
- **Network calls in the lookup path.** v1 stays offline.
  Audio, online definitions, and "fetch a word we did not
  find" are deferred until an explicit opt-in path is added.
- **PAW import.** We do not parse PAW's SQLite database.
  A migration tool is plausible but is a separate task.
- **Persistent dictionary cache.** The hash is rebuilt on
  every Emacs session. A cached representation on disk
  would speed up cold start but adds a staleness surface.
- **Multi-word expressions (LWT's 2-9 word terms).** v1
  matches single tokens at point; multi-word selection
  is a follow-up that builds on the same `emacs-anki-lwt-lookup`
  surface.
- **Visual mind-map / Spaced-repetition reordering of LWT
  sessions.** Deferred; covered by `MINDMAP-1` and the IR
  family's existing priority machinery respectively.

## Safe defaults (override in user config if needed)

The brainstorming phase surfaced seven decisions where an
opinion was needed and the evidence was not strong enough to
pick one definitively. Each is recorded here as the
least-surprising safe option; a user with a stronger
preference overrides via the listed defcustom.

| decision | safe default | override |
|---|---|---|
| storage substrate | Anki collection, `LWT-Term` note type | n/a -- the whole point |
| status representation | `Status` field (1-5) source of truth, `LWT::status::N` tag auto-derived | `emacs-anki-lwt-status-update` |
| session model | `Session` field on `LWT-Term` (text: source path + start timestamp); one note per appearance | n/a -- multi-appearance is the point |
| dictionary source | `edict` backend for Japanese, `tsv` for anything else; user supplies the file | `emacs-anki-lwt-dict-source` (path), `emacs-anki-lwt-dict-backend` (symbol) |
| note type fields | `Word`, `Reading`, `Translation`, `Context`, `Status`, `Session` | `emacs-anki-lwt-notetype` (name) and `emacs-anki-lwt-notetype-fields` (vector) |
| lookup trigger | `C-c . l` in any buffer (`emacs-anki-lwt-mode` minor mode) | `emacs-anki-lwt-mode-map` |
| v1 ordering | LWT ships first; `emacs-anki-ir-register-term` is a no-op stub | n/a -- signature fixed in v1 |

## Architecture

Three new files plus one stub in an existing file. No changes
to the bridge, no changes to the AnkiConnect endpoint, no
changes to the existing note-type / note-create paths, no
changes to the IR core logic.

### `lisp/emacs-anki-lwt-dict.el` (new)

Pure-Elisp dictionary reader. Public surface:

- `(defcustom emacs-anki-lwt-dict-source nil ...)` -- path
  to a user-supplied dictionary file. Format is determined
  by `emacs-anki-lwt-dict-backend`. nil means the
  dictionary is not loaded; lookups signal a user-facing
  error with the missing-config message.
- `(defcustom emacs-anki-lwt-dict-backend 'edict ...)` --
  one of `edict`, `tsv`. Selects the parser. Custom
  backends add a `cl-defmethod` for
  `emacs-anki-lwt-dict-lookup` and
  `emacs-anki-lwt-dict-load`.
- `(defun emacs-anki-lwt-dict-load () ...)` -- reads the
  file once per session, parses every line, stores the
  result in a buffer-local hash. Idempotent: a second call
  is a no-op. Cheap to call early in `emacs-anki-init` if
  the user wants warm caches.
- `(defun emacs-anki-lwt-dict-lookup (surface) ...)` --
  hash lookup; returns a list of entries (an entry is an
  alist with keys `:word`, `:reading`, `:translation`).
  nil = not found.
- `(defun emacs-anki-lwt-dict-loaded-p () ...)` -- true
  after a successful load.

The EDICT parser is line-based, splits each line on the
first `[` for the kanji-list, the first `]` for the
reading, and the trailing `/.../` block for the gloss
list. The TSV parser is column-based with tab separation
and tolerates blank `reading` and `context` columns.
Both refuse (do not silently skip) lines that don't
match the expected shape, with a count at load time so
the user can see "loaded 180000 entries, refused 3
malformed lines" instead of a silent partial load.

### `lisp/emacs-anki-lwt.el` (new)

The reader, the lookup UI, and the term-push path.
Public surface:

- `(defgroup emacs-anki-lwt nil ...)` -- the customization
  group; the defcustoms in `emacs-anki-lwt-dict.el` belong
  here too.
- `(defun emacs-anki-lwt-mode (&optional arg) ...)` --
  minor mode for any buffer. Buffer-local; turns on a
  `C-c . l` binding to `emacs-anki-lwt-lookup-at-point`.
- `(defun emacs-anki-lwt-lookup-at-point () ...)` --
  takes the word at point (using a non-language-specific
  boundary helper, so Japanese and English both work),
  opens `*LWT-Lookup*`, shows the entries, focuses the
  window.
- `(defun emacs-anki-lwt-lookup-region (beg end) ...)` --
  looks up the region as a surface form. When the region
  is non-empty, the resulting `*LWT-Lookup*` is also
  pre-populated with the region in the "Context" hint, so
  a single follow-up `p` keypress creates a card with a
  context the user explicitly selected.
- `(defun emacs-anki-lwt-lookup-minibuffer () ...)` --
  reads a surface form from the minibuffer, same UX.
- `(defun emacs-anki-lwt-mark-status (entry status) ...)` --
  given an entry (an alist from the dict reader) and a
  status (1-5), calls
  `emacs-anki-lwt-status-update` to keep the field and
  the `LWT::status::N` tag consistent.
- `(defun emacs-anki-lwt-status-update (note-id status) ...)` --
  given an existing `LWT-Term` note id and a new status
  (1-5), updates the `Status` field and adds / removes
  the `LWT::status::N` tag so the field and tag agree.
  Idempotent.
- `(defun emacs-anki-lwt-push-term (entry &optional context) ...)` --
  builds a note from `entry` + the current `*LWT-Lookup*`
  "Context" hint (if set), calls `emacs-anki-note-create`
  with the `LWT-Term` note type, returns the new note id
  or signals the same error the underlying call signals.
  After a successful create, calls
  `emacs-anki-ir-register-term` (no-op in v1) and updates
  the `*LWT-Lookup*` status line.
- `(defun emacs-anki-lwt-session-id () ...)` -- returns a
  string identifying the current LWT session (the
  current buffer's file name + a start timestamp). The
  string is written into the `Session` field of every
  note `push-term` creates in this session.
- `*LWT-Lookup*` mode: read-only, `q` to quit, `p` to
  push the entry under point as a `LWT-Term` note, `1`
  ... `5` to mark the entry's status and push at the
  same time, `n` / `p` (and `TAB` / `S-TAB`) to move
  between entries, `l` back to the source buffer.
  Modeled on `*Help*` so the muscle memory is familiar.

`emacs-anki-lwt` does not parse the dictionary file
itself; it depends on `emacs-anki-lwt-dict`. The split
keeps the test surface narrow: the dict module is tested
with a fixture file (a few dozen hand-written lines per
backend), and the reader module is tested with
preloaded hash fixtures so no test ever parses a real
dictionary file.

### `lisp/emacs-anki-ir.el` (one new function)

- `(defun emacs-anki-ir-register-term (note-id) ...)` --
  given the id of a freshly-pushed `LWT-Term` note,
  register it with the IR priority queue. In v1 the body
  is `(ignore note-id)` -- the function is a no-op stub
  that returns nil and does not signal. An IR-side
  follow-up task fills in a real body without changing
  the signature.

The stub is added so that LWT always calls through this
function. The alternative -- LWT calling a function only
when it exists -- would mean re-opening LWT the day IR's
follow-up task lands.

## Failure modes the design calls out

- `emacs-anki-lwt-dict-source` is nil or the path is
  missing: signal `emacs-anki-unsupported` with a message
  that names the variable to set. Never silently 0-result.
- A line in the dictionary file does not match the
  expected shape: refused (counted, not skipped silently)
  and the load result still succeeds with the well-formed
  lines. The user sees the count and can fix the file if
  the count is suspicious.
- Lookup of a surface that is not in the dictionary: the
  `*LWT-Lookup*` shows "no entry for X" and the `p` /
  `1` ... `5` keypresses are inert (no note created, no
  error). Same default as the Anki-side browser: missing
  word is a normal outcome, not an error.
- `p` pressed when no deck is bound to `LWT-Term` or
  note creation fails for any reason: the underlying
  `emacs-anki-note-create` signal propagates; the user
  sees the same error they would from any other
  card-creation path. We do not wrap or hide it.
- Note type `LWT-Term` is not yet in the collection: the
  first `p` keypress registers it via
  `emacs-anki-elisp-notetype-ensure` and then creates
  the note. The user sees one `*LWT-Lookup*` message, not
  a dialog.
- A `Status` change that disagrees with the existing
  `LWT::status::N` tag (legacy data, or another tool
  touched the note): `emacs-anki-lwt-status-update`
  re-derives the tag from the new field, so a single
  call converges field+tag. There is no "field and tag
  disagree" persistent state.

## Testing

Three layers, mirroring the structure of the existing test
suite:

1. **Dict parser** (`test/emacs-anki-lwt-dict-test.el`):
   two fixture files in
   `test/fixtures/lwt/edict-sample.txt` and
   `test/fixtures/lwt/tsv-sample.txt`, exercises
   well-formed lines, the malformed-line refused-but-not-fatal
   path, a nil-path refusal, and the
   `cl-defmethod` extension point (the test
   registers a custom backend, calls `lookup`, and
   unregisters it).
2. **LWT reader** (`test/emacs-anki-lwt-test.el`):
   preloads a hash fixture (does not call the dict
   parser), exercises the `*LWT-Lookup*` buffer
   rendering, entry navigation, the
   "press `p` calls `emacs-anki-note-create` with the
   right shape" path with a stubbed create function,
   and the status-update field+tag sync path.
3. **End-to-end smoke** (folded into the existing
   `emacs-anki-lwt-test`): the same flow against a real
   note type in a temp collection, but only behind
   `EMACS_ANKI_REQUIRE_INTEROP=1` so the regular batch
   run stays fast.

Mutation checks (per the project's TDD rule): each of
the two modules has at least one mutation that, when
applied, breaks a test. The dict parser has the obvious
one -- swapping the column order in the TSV parser --
and the reader module has "press `p` calls create with
empty fields" (covered by the stubbed-create test) and
"status update changes the field but forgets the tag"
(covered by the field+tag sync test).

## Cross-references

- Sister work: `docs/specs/2026-09-15-connect-yomitan-design.md`
  (Yomitan/AnkiConnect, completed).
- Note type infrastructure: `lisp/emacs-anki-elisp-notetype.el`
  (consumed; not modified).
- Note create path: `lisp/emacs-anki.el`
  (`emacs-anki-note-create` consumed; not modified).
- IR family: `lisp/emacs-anki-ir.el`
  (`emacs-anki-ir-register-term` consumed; the
  existing IR core is not modified in v1).
- AnkiWeb sync: not in scope; the `LWT-Term` note type
  and the cards it produces sync the same way every
  other card does.
- Backend split: works under both `anki-native` and
  pure-Elisp `emacs-anki`. The dict + reader modules
  are pure Elisp; the only interaction with the backend
  is the final `note_create` call, which already goes
  through the bridge when `emacs-anki-backend` is
  `anki-native`.

## Reference implementation: `refs/emacs-lwot/`

`refs/emacs-lwot/` (same author, 32 modules, 38 ERT
tests, all phases implemented and verified in Doom
Emacs) is a complete, working LWT implementation that
solves the same problem this design solves, with a
different storage architecture (org-mode files as the
source of truth, SQLite as a regenerable read-only
cache, Anki as a sync target via emacs-anki-helper).
It is **reference material** for this design — a study
target that informed v1's scope decisions — not a
competing implementation this module replaces or
integrates with.

Features `refs/emacs-lwot/` ships that this v1
deliberately defers (each is a follow-up task; none
requires re-architecting v1):

- multi-word terms (2-9 tokens), parent/child term
  relationships, term tags
- per-language dict / note-type / deck config (LWOT
  uses `lwot-anki-language-config`; v1 has a single
  backend symbol but the same shape is reachable via
  `emacs-anki-lwt-dict-source` overrides)
- book tracking with reading position
  (`lwot-book.el` / `lwot-connection.el` for
  non-LWOT-mode buffers)
- 5 dict backends (ecdict, goldendict, sdcv, web, +
  user `cl-defmethod`) — v1 ships edict + tsv
- 3 TTS backends, 2 translation backends — v1 stays
  offline
- vtable dashboard, transient menus, posframe popups,
  LUTE color palette (`lwot-faces.el`) — v1 has the
  `*LWT-Lookup*` buffer only
- 30+ reading-mode keybindings (1-5 status, h/l word
  navigation, {/} sentence navigation, m multi-word,
  P parent, . transient, mouse-1/3, RET edit, a push,
  d dict, t TTS, T translate, M mark rest well-known)
  — v1 ships `C-c . l` in source buffers and `p` /
  `1`-`5` / `n` / `TAB` in `*LWT-Lookup*`

The deliberate narrowness is the point: v1 ships the
LWT-Term-in-Anki-collection path end-to-end so the
storage, status, and IR-hook contracts are
exercised in production before any of the above
expansions land. Each deferred item above is a
candidate for a future plan in
`docs/plans/`.
