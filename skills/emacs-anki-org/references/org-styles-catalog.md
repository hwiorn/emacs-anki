# emacs-anki Org Styles Catalog

Canonical Org templates grounded in `lisp/emacs-anki.el`, `lisp/emacs-anki-ovcloze.el`, `lisp/emacs-anki-cloze-overlapper.el`, `lisp/emacs-anki-lpcg.el`, `lisp/emacs-anki-mchoice.el`, `lisp/emacs-anki-image-occlusion.el`, `lisp/emacs-anki-palace.el`, and `lisp/emacs-anki-ir.el`.

## File Header (Optional Inheritance)

```org
#+TITLE: Example Study Deck
#+PROPERTY: ANKI_DECK Study::Topic
```

---

## 1. `heading-body` (Default Basic Q&A)

Heading title → `Front`, body → `Back`.

```org
* What does ACID stand for in databases?
:PROPERTIES:
:ANKI_DECK: CS::Databases
:ANKI_NOTE_TYPE: Basic
:ANKI_STYLE: heading-body
:ANKI_TAGS: cs::db fundamentals
:END:
Atomicity, Consistency, Isolation, Durability.
```

---

## 2. `field-headings` (Explicit Multi-Field / `anki-editor` Style)

Direct child headings map 1:1 to Anki note fields.

```org
* TCP 3-Way Handshake
:PROPERTIES:
:ANKI_DECK: CS::Networking
:ANKI_NOTE_TYPE: Basic
:ANKI_STYLE: field-headings
:ANKI_TAGS: cs::network tcp
:END:

** Front
What are the three segments exchanged in a TCP 3-way handshake?

** Back
1. Client → Server: =SYN=
2. Server → Client: =SYN-ACK=
3. Client → Server: =ACK=
```

---

## 3. Standard `Cloze`

Requires `:ANKI_NOTE_TYPE: Cloze` (or a Cloze-based note type) and `{{cN::answer}}` or `{{cN::answer::hint}}`.

```org
* SQLite WAL Mode
:PROPERTIES:
:ANKI_DECK: CS::Databases
:ANKI_NOTE_TYPE: Cloze
:ANKI_STYLE: field-headings
:ANKI_TAGS: cs::db sqlite
:END:

** Text
In SQLite, {{c1::WAL (Write-Ahead Logging)::journaling mode}} allows
{{c2::concurrent readers::concurrency benefit}} while a single writer appends changes.

** Back Extra
Enabled via =PRAGMA journal_mode=WAL;=.
```

---

## 4. Overlapping Cloze (`ovcloze` and `overlap`)

Generates sliding-window cloze cards over ordered lists or lines.

Optional properties:
- `:ANKI_OVERLAP_MODE:` — `auto` | `list` | `line` | `unordered` | `paragraph`
- `:ANKI_OVERLAP_LINE_END:` — `line` | `punctuation` | `paragraph`
- `:ANKI_OVERLAP_CONTEXT:` — integer context lines before/after (e.g. `1`, `2`)
- `:ANKI_OVERLAP_TEMPLATE_STYLE:` — template style override

```org
* OSI 7 Layers (Top to Bottom)
:PROPERTIES:
:ANKI_DECK: CS::Networking
:ANKI_STYLE: ovcloze
:ANKI_OVERLAP_MODE: list
:ANKI_OVERLAP_CONTEXT: 1
:ANKI_TAGS: cs::network osi
:END:
1. Application
2. Presentation
3. Session
4. Transport
5. Network
6. Data Link
7. Physical
```

For Cloze Overlapper compatibility, set `:ANKI_STYLE: overlap` (aliases: `overlapper`, `cloze-overlapper`).

---

## 5. LPCG — Lyrics / Poetry Cloze Generator (`lpcg`)

Generates one sequential context-prompted note per line (`LPCG 1.0` note type: `Line`, `Context`, `Title`, `Author`, `Sequence`, `Prompt`).
- Heading → `Title`
- `:ANKI_AUTHOR:` (inherited) → `Author`
- Push writes `:ANKI_LPCG_NOTE_IDS:` and `:ANKI_NOTE_ID:`.

```org
* The Road Not Taken (Stanza 1)
:PROPERTIES:
:ANKI_DECK: Literature::Poetry
:ANKI_STYLE: lpcg
:ANKI_AUTHOR: Robert Frost
:ANKI_OVERLAP_MODE: line
:ANKI_OVERLAP_CONTEXT: 2
:ANKI_TAGS: poetry frost
:END:
Two roads diverged in a yellow wood,
And sorry I could not travel both
And be one traveler, long I stood
And looked down one as far as I could
To where it bent in the undergrowth;
```

---

## 6. Multiple Choice (`mchoice`)

Renders interactive single- or multi-select choices in terminal and GUI study sessions (`emacs-anki-mchoice`).
- `- [x]` marks correct option(s); `- [ ]` marks distractors.
- Optional `:ANKI_MCHOICE_SHUFFLE: nil` disables option shuffling.

```org
* Which HTTP status code indicates a resource was created?
:PROPERTIES:
:ANKI_DECK: CS::Web
:ANKI_STYLE: mchoice
:ANKI_TAGS: cs::web http
:END:
- [ ] 200 OK
- [x] 201 Created
- [ ] 204 No Content
- [ ] 301 Moved Permanently

* Select all immutable Python built-in types
:PROPERTIES:
:ANKI_DECK: Lang::Python
:ANKI_STYLE: mchoice
:ANKI_MCHOICE_SHUFFLE: nil
:ANKI_TAGS: python types
:END:
- [x] tuple
- [ ] list
- [x] str
- [ ] dict
- [x] frozenset
```

---

## 7. Image Occlusion (`image-occlusion`)

Supports both Anki built-in (`:ANKI_IO_FORMAT: builtin`, note type `Image Occlusion`) and Image Occlusion Enhanced (`:ANKI_IO_FORMAT: ioe`, note type `Image Occlusion Enhanced`).
- `:ANKI_IO_MODE:` — `ao` (Hide All, Guess One) or `oa` (Hide One, Guess One)
- `:ANKI_IO_IMAGE:` — absolute path or collection media path to image
- `#+begin_io_masks ... #+end_io_masks` — sexp mask entries (`rect` or `ellipse`)

### Built-in Format (`builtin`)

```org
* Heart Chambers Diagram
:PROPERTIES:
:ANKI_NOTE_TYPE: Image Occlusion
:ANKI_DECK: Medicine::Anatomy
:ANKI_STYLE: image-occlusion
:ANKI_IO_MODE: ao
:ANKI_IO_FORMAT: builtin
:ANKI_IO_IMAGE: /path/to/heart-diagram.png
:END:

#+begin_io_masks
(:id 1 :type rect :x 120 :y 45 :width 180 :height 90)
(:id 2 :type ellipse :cx 410 :cy 160 :rx 70 :ry 55)
#+end_io_masks

** Header
Identify the four chambers of the human heart

** Back Extra
Right atrium → Right ventricle → Lungs → Left atrium → Left ventricle.
```

### IOE Format (`ioe`)

Uses `:ANKI_NOTE_TYPE: Image Occlusion Enhanced`, `:ANKI_IO_FORMAT: ioe`, and optional subheadings `** Header`, `** Footer`, `** Remarks`, `** Sources`. Push records per-mask IDs in `:ANKI_IO_NOTE_IDS:`.

---

## 8. Memory Palace (`palace`)

Parent heading defines the palace with `:ANKI_STYLE: palace` in its **own** drawer. Direct child headings are loci in walk order and must **not** declare `:ANKI_STYLE:`.
- Child heading → Locus name
- Optional `:ANKI_SYMBOL:` → Visual anchor / mnemonic symbol
- Child body → Concept to recall

```org
* Home Morning Walk: Git Workflow
:PROPERTIES:
:ANKI_DECK: Dev::Git
:ANKI_STYLE: palace
:ANKI_TAGS: git palace
:END:

** Front Door
:PROPERTIES:
:ANKI_SYMBOL: Doormat labeled "status"
:END:
Run =git status= and =git diff= to inspect the working tree before staging.

** Kitchen Table
:PROPERTIES:
:ANKI_SYMBOL: Chopping board
:END:
Stage selective hunks with =git add -p= to keep commits atomic.

** Desk
:PROPERTIES:
:ANKI_SYMBOL: Wax seal
:END:
Commit with a clear imperative subject line describing why the change exists.
```

---

## 9. Incremental Reading (IR) Extracts

IR v2 uses standard `emacs-anki` properties without custom `ANKI_IR_*` drawers on extracts:

```org
* Extract: Why Spaced Repetition Works
:PROPERTIES:
:ID: 550e8400-e29b-41d4-a716-446655440000
:ANKI_DECK: Reading::CognitiveScience
:ANKI_NOTE_TYPE: Basic
:ANKI_TAGS: ir extract
:END:
Spacing reviews near the forgetting threshold strengthens retrieval routes more effectively than massed practice.
```

---

## Sync & Formatting Properties Reference

| Property | Owned By | Purpose |
|---|---|---|
| `ANKI_DECK` | Author | Target deck (`Parent::Child`), inherited |
| `ANKI_NOTE_TYPE` | Author | Note type name (`Basic`, `Cloze`, `Image Occlusion`, etc.) |
| `ANKI_STYLE` | Author | One of 8 canonical styles above |
| `ANKI_TAGS` | Author | Space-separated tags |
| `ANKI_FORMAT` | Author | Set `nil`/`false` to disable Org→HTML export on push |
| `ANKI_NOTE_ID` | `emacs-anki` | Primary Anki note ID (auto-populated on push) |
| `ANKI_IO_NOTE_IDS` | `emacs-anki` | Comma-separated IOE note IDs |
| `ANKI_LPCG_NOTE_IDS` | `emacs-anki` | Comma-separated LPCG note IDs |
| `ANKI_CONTENT_HASH` / `ANKI_IMPORT_HASH` / `ANKI_ORG_FINGERPRINT` | `emacs-anki` | Conflict detection and skip-unchanged hashes |
