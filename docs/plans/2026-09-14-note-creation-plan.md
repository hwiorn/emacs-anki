# Making a note and removing one — implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: use `subagent-driven-dev`, or
> the `planning` skill's EXECUTE mode. Steps use `- [ ]` for tracking.

**Goal:** `note_create` and `notes_delete` in the pure Emacs backend, writing
the rows Anki writes and leaving the graves Anki leaves.
**Architecture:** Adding reuses the editing path's derivations rather than
growing a second copy; only the guid encoder is new, and it knows nothing
about Anki.
**Tech Stack:** Emacs Lisp, Emacs 29.1's built-in SQLite, schema 11.
**Spec:** `docs/specs/2026-09-14-note-creation-design.md`
**Allium:** `docs/requirements/2026-09-14-note-creation.allium`
**Measurement:** `docs/research/2026-09-14-creating-and-deleting-notes.md`

---

## File Map

| File | Responsibility | New? |
|---|---|---|
| `lisp/emacs-anki-elisp-guid.el` | base91 of an integer, and a random guid | **new** |
| `lisp/emacs-anki-elisp-note.el` | `note-create`, `notes-delete` | changed |
| `lisp/emacs-anki-elisp.el` | Serve `note_create`, `notes_delete` | changed |
| `test/emacs-anki-elisp-guid-test.el` | The encoder against Anki's own output | **new** |
| `test/emacs-anki-elisp-note-test.el` | Creation and deletion | changed |
| `test/emacs-anki-elisp-study-api-test.el` | The two handlers | changed |
| `test/emacs-anki-elisp-interop-test.el` | Anki judges a collection we added to | changed |

`note.el` already holds the sort text, the checksum, the tag rule, the card
generator and the position allocator. Creation needs all five and deletion
needs none of them, but splitting deletion into its own file would put two
halves of one contract in two places for no gain.

---

## Task 1: base91, checked against Anki's own encoder

**Files:**
- Create: `lisp/emacs-anki-elisp-guid.el`
- Test: `test/emacs-anki-elisp-guid-test.el`

- [x] **Step 1: Write the failing test**

```elisp
(ert-deftest emacs-anki-elisp-guid-test-encodes-as-anki-does ()
  "The encoder agrees with Anki's, on the values that pin the rule.

Read out of the running library by encoding 0..90: the table is the
printable ASCII set minus `\"', `''  and `\\', digits most significant
first, and zero is the empty string -- which is why a guid is sometimes
nine characters and why checking its length would reject a valid one."
  (should (equal (emacs-anki-elisp-guid-base91 0) ""))
  (should (equal (emacs-anki-elisp-guid-base91 1) "b"))
  (should (equal (emacs-anki-elisp-guid-base91 90) "~"))
  (should (equal (emacs-anki-elisp-guid-base91 91) "ba"))
  (should (equal (emacs-anki-elisp-guid-base91 92) "bb"))
  (should (equal (emacs-anki-elisp-guid-base91 8281) "baa")))

(ert-deftest emacs-anki-elisp-guid-test-is-not-fixed-width ()
  "A guid is nine or ten characters and never repeats in a batch."
  (let ((seen (mapcar (lambda (_) (emacs-anki-elisp-guid-new))
                      (number-sequence 1 200))))
    (should (cl-every (lambda (g) (memql (length g) '(9 10))) seen))
    (should (= (length (delete-dups (copy-sequence seen))) 200))))
```

- [x] **Step 2: Run — must fail** with "void-function
      emacs-anki-elisp-guid-base91".

- [x] **Step 3: Implement**

```elisp
(defconst emacs-anki-elisp-guid--table
  (concat "abcdefghijklmnopqrstuvwxyz" "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
          "0123456789" "!#$%&()*+,-./:;<=>?@[]^_`{|}~")
  "The ninety-one characters Anki's base91 uses.")

(defun emacs-anki-elisp-guid-base91 (number)
  "Return NUMBER in Anki's base91, most significant digit first."
  (let ((digits nil) (n number))
    (while (> n 0)
      (push (aref emacs-anki-elisp-guid--table (mod n 91)) digits)
      (setq n (/ n 91)))
    (apply #'string digits)))

(defun emacs-anki-elisp-guid-new ()
  "Return a globally unique identifier in the form Anki writes."
  (emacs-anki-elisp-guid-base91 (random (expt 2 64))))
```

- [x] **Step 4: Run — must pass.**

- [x] **Step 5: Differential check.** Encode the same hundred integers with
      the bundled Anki and with this, and compare. Commit the corpus as
      `test/data/anki-base91.json` so the agreement is reproducible without
      Anki, the way the sort-field corpus is.

- [x] **Step 6: Commit** `feat(guid): the identifier Anki gives a new note`.

---

## Task 2: `note-create`

**Files:**
- Modify: `lisp/emacs-anki-elisp-note.el`
- Test: `test/emacs-anki-elisp-note-test.el`

- [x] **Step 1: Write the failing tests** — one per measured fact, so a
      failure names which fact broke:

```elisp
(ert-deftest emacs-anki-elisp-note-test-a-new-note-has-the-shape-anki-writes ()
  "id is the millisecond, mod the second, usn unsent, flags 0, data empty."
  ...)

(ert-deftest emacs-anki-elisp-note-test-a-new-note-gets-its-cards ()
  "Every ordinal its content earns, in the deck it was added to."
  ...)

(ert-deftest emacs-anki-elisp-note-test-a-notes-cards-share-one-position ()
  "Two cards, one `due', and `nextPos' advanced by one -- not by two."
  ...)

(ert-deftest emacs-anki-elisp-note-test-a-note-earning-no-card-still-gets-one ()
  "Measured: an empty note, and a note satisfying no template, each got
card 0.  A note with no cards can be reached from nowhere."
  ...)

(ert-deftest emacs-anki-elisp-note-test-unknown-field-names-are-all-refused-at-once ()
  "Every unknown name in one message, sorted -- what the bridge does.
Failing on the first would make a caller fix them one round trip at a time."
  ...)

(ert-deftest emacs-anki-elisp-note-test-fields-left-unnamed-are-empty ()
  "The note is built from the notetype, so naming one field is enough."
  ...)

(ert-deftest emacs-anki-elisp-note-test-a-duplicate-first-field-is-written ()
  "Anki admits it and reports it.  Refusing would reject notes Anki takes."
  ...)

(ert-deftest emacs-anki-elisp-note-test-a-new-notes-tags-are-normalised ()
  "The same rule editing uses, and the new tag reaches the collection list."
  ...)
```

- [x] **Step 2: Run — must fail** with "void-function
      emacs-anki-elisp-note-create".

- [x] **Step 3: Implement** `emacs-anki-elisp-note-create`, reusing
      `--field-names`, `--apply-fields`, `note-sort-text`,
      `note-checksum-text`, `--tags-string`, `--register-tags`,
      `--next-position` and `db-free-id`. The one thing it may not reuse is
      `--generate`: adding forces ordinal 0 when the wanted set is empty, and
      that difference is stated rather than left to emerge.

- [x] **Step 4: Run — must pass.**

- [x] **Step 5: Commit** `feat(note): make a note the way Anki makes one`.

---

## Task 3: `notes-delete`

**Files:**
- Modify: `lisp/emacs-anki-elisp-note.el`
- Test: `test/emacs-anki-elisp-note-test.el`

- [x] **Step 1: Write the failing tests**

```elisp
(ert-deftest emacs-anki-elisp-note-test-removing-a-note-takes-its-cards ()
  ...)

(ert-deftest emacs-anki-elisp-note-test-a-removal-leaves-a-grave-for-each-row ()
  "type 1 for the note, type 0 for every card, all at usn -1 whatever the
collection's own usn is -- measured by forcing col.usn to 7 first."
  ...)

(ert-deftest emacs-anki-elisp-note-test-removing-what-is-not-there-is-success ()
  "A missing id and a repeat are both no-ops, not errors."
  ...)

(ert-deftest emacs-anki-elisp-note-test-a-removal-leaves-the-deck-alone ()
  "Deck counts are derived from the cards, so no deck row moves."
  ...)
```

- [x] **Step 2: Run — must fail.**
- [x] **Step 3: Implement** `emacs-anki-elisp-notes-delete`, one transaction.
- [x] **Step 4: Run — must pass.**
- [x] **Step 5: Commit** `feat(note): remove a note, and tell the server`.

---

## Task 4: Serve both, and match the bridge

**Files:**
- Modify: `lisp/emacs-anki-elisp.el`
- Test: `test/emacs-anki-elisp-study-api-test.el`

- [x] **Step 1: Read `scripts/emacs_anki_bridge.py`.** Done while writing this
      plan, and it changed the design: fields are named rather than positional
      so a wrong field *count* cannot arise; `deck` by name **creates** the
      deck; the notetype is named, defaulting to the collection's current one;
      `note_create` answers `{noteId, deckId, noteType, cardIds, cardsCreated}`
      and `notes_delete` answers `{deleted: N}` with N the count **asked for**.
      The spec's "The shape the API already has" records it. The last slice
      shipped a handler five in-tree callers could not use because this
      question was asked afterwards.

- [x] **Step 2: Write the failing tests**, including the payload shapes the
      in-tree callers build — symbol keys and numeric values, the way
      `emacs-anki-ir-*.el` builds them — and the two answers above, field by
      field.

- [x] **Step 3: Run — must fail** (`note_create` refused by name).
- [x] **Step 4: Implement** the two handlers and add them to
      `emacs-anki-elisp--implemented`.
- [x] **Step 5: Run — must pass.**
- [x] **Step 6: Commit** `feat(backend): serve note_create and notes_delete`.

---

## Task 5: Let Anki judge

**Files:**
- Modify: `test/emacs-anki-elisp-interop-test.el`

- [x] **Step 1: Write the failing test.** This backend creates notes --
      cloze, conditional, and one earning no card -- and deletes one. Anki
      opens the collection, reads its state, runs `fix_integrity`, reads it
      again, and the two must match. Use a notetype with `sortf` of 1, because
      that is the only shape that separates the sort field from the checksum.

- [x] **Step 2: Run — must fail** until Tasks 2-4 are in.
- [x] **Step 3: Mutation-check the test.** Break the forced-card-0 rule and
      confirm the test fails; break the grave type and confirm it fails.
      A test that cannot fail is not evidence.
- [x] **Step 4: Commit** `test(note): let Anki judge a collection we built`.

---

## Task 6: Say what changed

**Files:**
- Modify: `README.md`, `docs/architecture.md`, the allium's validation block,
  `handoff/SPEC-TASKS.md`

- [ ] **Step 1:** Update the served-API count in **both** places. They drifted
      apart for two slices last time because only one was edited.
- [ ] **Step 2:** Fill in the allium validation block, rule by rule, naming
      the test that witnesses each.
- [ ] **Step 3: Commit** `docs: say that the backend can make notes now`.

---

## Review gate

After Tasks 3 and 6: the full suite with **both** variables forced --
`EMACS_ANKI_REQUIRE_INTEROP=1` and `EMACS_ANKI_REQUIRE_LIVE_SYNC=1`, the
latter with Anki's own sync server running on `127.0.0.1` -- so the result is
`0 unexpected, 0 skipped` rather than green-with-skips. Byte-compile every
changed file with `byte-compile-error-on-warn`. Then a three-lens review, and
a verdict persisted through `omnia_task_review` against
`handoff/SPEC-TASKS.md`.

## Known gaps

- Changing a note's notetype, the "empty cards" tool, bulk import and undo are
  each their own slice. Undo especially: Anki keeps an operation log this
  backend has no equivalent of.
- A duplicate first field is reported, not prevented. That matches Anki.
- Pre-existing byte-compile warnings in six untouched files
  (`emacs-anki-io-editor.el`, `emacs-anki-ir-backend-pdf.el`,
  `emacs-anki-ir-dashboard.el`, `emacs-anki-ir.el`, `emacs-anki-mchoice.el`,
  `emacs-anki-image-occlusion.el:501`) are out of scope and stay logged here.
