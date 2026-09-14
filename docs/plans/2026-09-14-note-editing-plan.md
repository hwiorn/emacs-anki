# Note Editing Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: use `subagent-driven-dev`, or the
> planning skill's EXECUTE mode. Steps use `- [x]` syntax for tracking.

**Status:** All six tasks done.  Anki 26.8.1 opens a collection edited here
and its database check finds nothing to repair -- verified by mutation: break
the sort text and the check repairs it, and the test fails.

**Goal:** Let a user fix a typo on the card in front of them without opening Anki.
**Architecture:** A stripper that knows only HTML, a note module that owns the
write and the card generation, and one correction to the sync path so both
compute the sort field the same way. One transaction per edit.
**Tech Stack:** Emacs Lisp, built-in SQLite.
**Spec:** `docs/specs/2026-09-14-note-editing-design.md`
**Research:** `docs/research/2026-09-14-editing-a-note.md`
**Allium:** `docs/requirements/2026-09-14-note-editing.allium`

---

## File Map

| File | Responsibility |
|---|---|
| `lisp/emacs-anki-elisp-html.el` | **New.** Strip HTML as Anki strips it. No Anki knowledge. |
| `lisp/emacs-anki-elisp-note.el` | **New.** The note write path and card generation. |
| `lisp/emacs-anki-elisp-sync-apply.el` | Use the same sort field and checksum. |
| `lisp/emacs-anki-elisp.el` | Serve `note_update`. |
| `test/emacs-anki-elisp-html-test.el` | **New.** The measured table, entry by entry. |
| `test/emacs-anki-elisp-note-test.el` | **New.** Writes, generation and refusals. |

---

## Task 1: Strip HTML the way Anki does

**Files:** Create `lisp/emacs-anki-elisp-html.el`, `test/emacs-anki-elisp-html-test.el`

- [x] **Step 1: Write the failing test** — the measured table, one `should` each

```elisp
(ert-deftest emacs-anki-elisp-html-test-strips-what-anki-strips ()
  "Each line was printed by Anki 26.8.1 storing that field."
  (dolist (case '(("plain text" . "plain text")
                  ("<b>bold</b>" . "bold")
                  ("a &amp; b &lt;c&gt; &nbsp; &#65;" . "a & b <c>   A")
                  ("<img src=\"x.png\">" . " x.png ")
                  ("[sound:a.mp3]" . "[sound:a.mp3]")
                  ("<style>.x{}</style>visible" . "visible")))
    (should (equal (emacs-anki-elisp-html-to-sort-text (car case)) (cdr case)))))
```

- [x] **Step 2: Run — must fail** (no such module)
- [x] **Step 3: Implement** `emacs-anki-elisp-html-to-sort-text`: replace
      `<img>`/`<object>` with their file surrounded by spaces, drop
      `<style>`/`<script>` blocks whole, drop remaining tags, decode entities.
- [x] **Step 4: Run — must pass**
- [x] **Step 5: Commit** `feat(html): strip a field the way Anki stores it`

## Task 2: The sort field and the checksum, in one place

- [x] Tests: the sort field is the one the notetype's `sortf` names, not
      always the first; the checksum is the first eight hex digits of the
      SHA-1 of the stripped text, as an integer, and matches the value Anki
      stored for the same note; a notetype with no `sortf` sorts on its first
      field.
- [x] Implement `emacs-anki-elisp-note-sort-text` and
      `emacs-anki-elisp-note-checksum`, and make
      `emacs-anki-elisp-sync-apply-notes` use them.
- [x] Commit `fix(sync): sort and de-duplicate notes on the field Anki does`

## Task 3: Which cards a note should have

- [x] Tests: `req` of the form `[ord "any" (0)]` generates that card when the
      field has content and not when it is empty; `[ord "all" (1 2)]` needs
      both; a cloze note's ordinals come from its `{{cN::}}` markers; a marker
      in a field no cloze filter names still counts; `&nbsp;` counts as
      content and `<br>` does not.
- [x] Implement `emacs-anki-elisp-note-wanted-ordinals`.
- [x] Commit `feat(note): work out which cards a note should have`

## Task 4: Edit the note

- [x] Tests: named fields change and unnamed ones do not; tags left out are
      left alone; `usn` becomes -1 and `mod` advances; a missing card is
      generated into its siblings' deck and position with the columns a new
      card has; an edit that removes a cloze ordinal leaves its card; an
      unknown note, an unknown field and a tag containing a space are each
      refused by name with nothing written; a failure during generation
      leaves the fields as they were.
- [x] Implement `emacs-anki-elisp-note-update`.
- [x] Commit `feat(note): change what a note says, and give it the cards it needs`

## Task 5: Serve it

- [x] Tests: `note_update` is served; it takes `noteId`, `fields` and
      optional `tags` as the bridge does and answers the same way; a refusal
      reaches the caller as an error rather than as a false success.
- [x] Add the handler and register the API.
- [x] Commit `feat(backend): serve note_update from the Emacs backend`

## Task 6: Anki agrees

- [x] An interop check, run as a test: a collection edited here is opened by
      Anki 26.8.1 and its database check reports nothing to repair. That check
      is what notices a wrong sort field, a wrong checksum, or a card that
      should exist and does not -- so passing it is the claim worth making,
      and it is one this backend could not have made before.
- [x] Commit `test(note): let Anki's own check judge an edited collection`

---

## Review gate

After Tasks 3 and 6: full suite, byte-compile with warnings as errors, and
both sets of gated tests forced to run rather than skip --
`EMACS_ANKI_REQUIRE_LIVE_SYNC=1` for the live sync tests and
`EMACS_ANKI_REQUIRE_INTEROP=1` for the interop test. Naming only the first
left the claim this slice rests on -- that Anki finds nothing to repair --
passing by being skipped.

## Known gaps

- Creating and deleting notes are not here, nor is changing a note's notetype.
- A card whose reason to exist an edit removed is left in place, which is what
  Anki does; nothing here offers the "empty cards" tool that removes them.
- The stripper handles the constructs the measured table covers. A field using
  something else -- a nested `<style>` inside a comment, say -- may strip
  differently from Anki, which costs sort order rather than data.
