# LWT (Learn-with-Texts) source notes

Companion to `docs/specs/2026-10-11-lwt-learning-with-texts-design.md`.
Supersedes `docs/research/2026-10-11-jp-vocab-lookup-source.md` (Yomisama
direction, kept in git history at `bc66fdf` for the record; the
SPEC-TASKS.md entry for `LEARN-TEXTS-1` is rewritten to point here).

## What "Learn Texts" actually means

The original mission's label "Learn Texts with Anki" and the addon
URL `907186589` (Yomisama) **disagreed** and pointed in different
directions. The user clarified on 2026-10-11 that the **label** is
ground truth: "Learn Texts" is the **Learn-with-Texts (LWT) concept**,
a methodology for learning a foreign language by reading a text,
clicking unknown words to look them up, and tracking each term's
status (learning / known / ignored) until it is promoted to a flashcard.
The URL was a red herring.

The three artifacts in this triple (research / design / allium) were
drafted against the wrong concept (Yomisama) in `bc66fdf` and have
been **replaced** with this triple's LWT-based content.

## LWT (by `edoreld` on GitHub)

- Repository: <https://github.com/edoreld/learning-with-texts> --
  archived but still the canonical reference for the workflow.
- The reading flow:
  1. Open a foreign-language text in a built-in editor.
  2. Double-click a word. The app shows the term, the translation,
     and any other sentences in the corpus where the term appears.
  3. Save the term, mark it **Status 1=learning**, **2=known**,
     **3=ignored**, or **Status 99=well-known** (LWT uses 1, 2, 3,
     99 -- this design's 1-5 scale is a simplification that maps
     cleanly to Anki's usual review buckets).
  4. Later, export the term list to Anki (or Quizlet, CSV, TSV) to
     actually drill it.
- Data model: per-term row with `Status`, `Translation`, `Sentence`,
  `Romanization` (optional). Multi-word expressions (2-9 words) are
  first-class.
- License: public domain -- any data format the workflow touches is
  fair game to use.

## Lute (modern LWT fork)

- Documentation: <https://luteorg.github.io/lute-manual/usage/ankiexport>
- Lute retains the LWT workflow verbatim, modernizes the storage to
  SQLite, and replaces LWT's Anki-export with an **AnkiConnect push**
  driven by a user-configured **export specification** (which deck,
  which fields). The push is "hover on a term, hotkey to push"; Lute
  does not have built-in flashcards.

The Lute documentation is the best read on what an LWT-to-Anki
handoff looks like in practice: the spec maps `LWT.Term` fields to
Anki note fields by name, and a single AnkiConnect call posts the
new note. The same shape fits this design: a user-configurable
`LWT-Term` note type with a `Word` / `Reading` / `Translation` /
`Context` / `Status` field set, populated by a single
`emacs-anki-note-create` call when the user presses the "push to
Anki" key.

## PAW (`chenyanming/paw`)

`PAW` (point-and-write) is the closest existing Emacs prior art for
the LWT UX: a minor-mode overlay that lets the user click a word at
point, look it up in a dictionary backend, mark a learning level
(1-5 in PAW's case), and push to Anki via AnkiConnect.

The user explicitly **excluded PAW as anything more than a concept
reference** on 2026-10-11: "PAW의 경우는 제한 사항도 많고, 확장
가능성이 낮으니, Emacs-anki 측면에서 확장할 부분으로만 진행함녀
좋을것 같아(PWA는 데이터와 관리는 Sqlite로 수행하고, 동기화가
불가능)." Two reasons make the exclusion clear:

1. PAW stores every term in a **SQLite** database that lives next
   to the user's Emacs config. There is no cross-device sync. Anki
   already gives us sync via AnkiWeb; PAW would mean building
   something that the Anki collection already provides.
2. PAW's API surface is shaped around the SQLite store (`paw-db`,
   `paw-buffer-archive`, `paw-text-id`, etc.). Reusing that surface
   would drag the SQLite assumption into emacs-anki even where it
   is not wanted.

We therefore treat PAW as a **concept neighbor** (the per-word
annotation overlay, the 1-5 level scheme, the AnkiConnect push) and
**not** as an implementation template. The implementation lives in
`lisp/emacs-anki-lwt.el` and is built ground-up against the
emacs-anki collection.

## SuperMemo and the IR/LWT pairing

The user connected LEARN-TEXTS-1 to Incremental Reading on
2026-10-11: "Emacs-anki에 흡수할 Incremental reading은 SUpermemo에서
가져온건데, supermemo에서도 문서들을 처리하는 시스템이 추가로
필요한것과 같아." In SuperMemo's full model:

- **Incremental Reading (IR)** is the algorithm that processes
  documents: import a queue, **prioritize** items, **extract**
  fragments, **cloze** what to remember, and **delete** the
  residue. The IR family already in this repo
  (`lisp/emacs-anki-ir.el`, `-ir-backend.el`, `-ir-lookup.el` and
  friends) covers the IR half.
- **Learning with Texts (LWT)** is the **document-processing**
  half that IR sits on top of: while you read the fragment IR
  surfaced, you click words you do not know, mark them, and create
  the flashcards. Without LWT, IR gives you a prioritized queue
  but no way to *learn* from what you read.

The two halves should round-trip:

- `lisp/emacs-anki-ir.el` exposes
  `emacs-anki-ir-register-term` (a hook LWT calls after a term is
  marked). In v1 the function is a no-op; an IR follow-up task
  fills it in with a priority-queue insert.
- `lisp/emacs-anki-lwt.el` exposes `emacs-anki-lwt-next-text`
  (a hint LWT asks IR for: "what should I read next?"). In v1 it
  returns nil and the user picks the next text manually.

## Dictionary formats

The dictionary backend is pluggable. The v1 ships with two
backends; users can add more by `cl-defmethod`-extending
`emacs-anki-lwt-dict-lookup`.

### EDICT (Japanese)

EDICT is the JMDict-derived line-based text format maintained by
the Electronic Dictionary Research and Development Group at Monash
University. A line looks like:

```
食べる [たべる] /(v1,vt) to eat/(v1,vt) to live on (e.g. a salary)/
```

Three pieces per line, in this order:

1. The headword (kanji, or kana if no kanji form).
2. The reading(s), in square brackets, separated by `;` if more
   than one.
3. The gloss list, in `/.../` with each gloss separated by `/`.

Variations the parser handles:

- Lines with no kanji form: `あめ [あめ] /(n) candy/(n) rain/`.
- Lines with multiple kanji forms: `食べる 喰べる [たべる] /(v1,vt) .../`.
- A line whose first piece is empty (kana-only entry, kanji column
  blank) still has three pieces.
- Lines with extra paren fields `(io)`, `(P)`, etc. are surface
  information, not structural -- we do not parse them in v1.

The file is plain UTF-8, one entry per line, no header. ~12 MB
compressed / ~30 MB uncompressed / ~180,000 entries in the most
recent JMdict export. **Not** bundled -- `emacs-anki-lwt-dict-source`
points at a file the user already has.

### TSV (English, Chinese, and anything else)

A user-friendly fallback. One line per entry, four tab-separated
columns, in this order:

```
word<TAB>reading<TAB>translation<TAB>context
```

The `reading` and `context` columns are optional -- blank columns
are allowed. A minimal TSV file is just `word<TAB>translation`.
The parser does not split compound words; lookup is whole-line
match on the `word` column.

This is the same shape LWT's CSV export uses, so a user can
hand-edit an existing LWT or Anki export to populate a TSV
dictionary without learning EDICT's grammar.

## Why storage lives in the Anki collection (not SQLite, not a sidecar file)

The LWT-Term note type lives in the Anki collection with fields
`Word`, `Reading`, `Translation`, `Context`, `Status` (1-5), and
`Session` (a text value identifying the source text + start time).
The reasoning is in three parts:

1. **Sync.** AnkiWeb gives us cross-device sync for free. Storing
   the same data in a sidecar file or in SQLite means rebuilding
   sync on top, which is what PAW explicitly does not have.
2. **Reuse.** Every Anki tool already knows how to render
   flashcards, schedule reviews, and grade them. Putting the term
   in the Anki collection means a single AnkiConnect push gives
   the user a working flashcard; no separate "what does the LWT
   database do for review" question.
3. **No schema split.** The LWT-Term note type is one more entry
   in the Anki `models` table, exactly like the existing
   `Basic`, `Cloze`, `JP-Vocab` (if any), and the
   `emacs-anki-elisp-notetype-ensure` machinery already handles
   registration.

## What this design does not do (explicit out-of-scope)

- **No bundled dictionary.** The user supplies the dictionary
  path; we do not ship a 30 MB text file in the repository.
- **No network calls in the lookup path.** Audio, remote
  definitions, "fetch a word we did not find", and any online
  service are out of scope until an explicit opt-in path is
  added. v1 stays offline.
- **No persistent LWT-side cache.** The dictionary hash is
  rebuilt from the file on every Emacs session. A cached
  representation on disk would speed up cold start but adds a
  staleness surface; deferred.
- **No Lute-style export-spec UI.** The export mapping is
  fixed by the note type (one `LWT-Term` model with fixed
  field names). A user who wants a different mapping overrides
  `emacs-anki-lwt-push-term` to call their own
  `emacs-anki-note-create` shape.
- **No PAW compatibility layer.** We do not import PAW's
  SQLite database. A migration tool (PAW SQLite -> LWT-Term
  notes) is plausible but is a separate task.

## Cross-references

- Design: `docs/specs/2026-10-11-lwt-learning-with-texts-design.md`.
- Contract: `docs/requirements/2026-10-11-lwt-learning-with-texts.allium`.
- Plan: `docs/plans/2026-10-11-lwt-learning-with-texts-plan.md`
  (follow-up artifact; not in this commit).
- Existing IR family: `lisp/emacs-anki-ir.el` and friends
  (consumed; one stub `emacs-anki-ir-register-term` is added).
- Note type infrastructure: `lisp/emacs-anki-elisp-notetype.el`
  (consumed; not modified).
- Note create path: `lisp/emacs-anki.el`
  (`emacs-anki-note-create` consumed; not modified).
- Sister work: `docs/specs/2026-09-15-connect-yomitan-design.md`
  (Yomitan mining from a browser, the modern "LWT" sister that
  is already shipped).
