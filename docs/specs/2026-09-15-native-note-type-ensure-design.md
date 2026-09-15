# Making a note type in the pure Emacs backend

> Allium: `docs/requirements/2026-09-15-native-note-type-ensure.allium` ·
> Plan: `docs/plans/2026-09-15-native-note-type-ensure-plan.md` ·
> Source read: Anki rslib `template.rs` (parser, `requirements`)

## Why

Memory Palace, multiple choice, overlapping cloze and Image Occlusion all
provision their own note type through `note_type_ensure` before their first
note.  The pure Emacs backend now creates notes singly and in batches, but
refuses `note_type_ensure`, so none of those can run without Anki.

## What Anki does (measured, Anki 26.08.1, schema 11 after downgrade)

| change | `col.scm` changes (full sync forced) |
|---|---|
| add a new note type | no |
| change a template's `qfmt`/`afmt` or the CSS | no |
| add a field to a note type with notes | **yes**, and every note is rewritten |

A new note type is stored in `col.models` under its id with the keys `css`,
`did` (null), `flds`, `id`, `latexPost`, `latexPre`, `latexsvg` (false),
`mod` (seconds), `name`, `originalStockKind` (1), `req`, `sortf` (0),
`tmpls`, `type`, `usn` (-1).  A field carries `collapsed` false,
`description` "", `excludeFromSearch` false, `font` "Arial", a random 64-bit
`id`, `name`, `ord`, `plainText` false, `preventDeletion` false, `rtl` false,
`size` 20, `sticky` false, `tag` null.  A template carries `afmt`, `bafmt`
"", `bfont` "", `bqfmt` "", `bsize` 0, `did` null, a random 64-bit `id`,
`name`, `ord`, `qfmt`.  `req` is computed from the question templates, e.g.
`{{#Concept}}{{LocusName}}{{/Concept}}` over LocusName, PalaceName, Concept
gives `[[0, "all", [0, 2]]]`.

## Decisions

**Create, and update text; never change the schema.**  A missing note type
is created.  An existing one has its template text and CSS updated when the
call asks (`updateTemplates`, `updateCss`, both default true as in the
bridge), with `req` recomputed and the row marked unsent.  A spec naming a
field or template the existing note type lacks is **refused by name**:
adding it would change the schema and force a one-way full sync, which this
backend must not trigger as a side effect of creating a note.  The bridge
does add them; that difference is stated in the refusal and the README.

**`req` by a port of Anki's own algorithm.**  `template.rs` parses a template
into text, comments, replacements and (negated) conditionals, and
`requirements` asks, field by field, whether the question renders.  It is
ported rather than approximated, and checked against `req` values Anki
computed for a corpus of templates (`test/data/anki-template-requirements.json`).
A cloze note type's `req` is what Anki writes for one; cards for cloze note
types are chosen from deletions, not `req`.

**Answer as the bridge answers:** `{name, created, updated, fieldCount,
templateCount}`.  Spec validation matches the bridge: non-empty `name`,
non-empty `fields`, `type` `cloze` or standard, templates defaulting to a
single `{{Front}}` card.

`note_create` with a `noteTypeSpec` for a missing note type then creates it
through the same function instead of refusing.

**A case-only name match renames the stored note type.** The lookup matches
ignoring case (`models.by_name`), and the bridge then sets
`model["name"] = note_type_name` whenever it differs from the note type
found -- unconditionally, not gated by `updateTemplates`/`updateCss` -- and
marks it updated.  Measured by calling the bridge's own `note_type_ensure`
(not `models.update_dict`, which `_models_commit_note_type` never reaches --
it tries `save` first and only falls back when that method is missing):
renaming this way, or changing only the CSS, moves neither `col.scm` nor
`curModel` when nothing about the note type actually changed, but *does*
move `curModel` to the note type whenever something is written -- a rename,
template text, CSS, or all three -- because `models.save` moves it on any
write, not only on create.  So `note_type_ensure` renames the stored row to
the spec's own spelling on a case-only match, the answer's `name` already
matched that spelling, and `curModel` moves to it if it was not already
current.

**`note_create`'s implicit note type keeps the spec's css.** The bridge's
`note_create` calls its own `note_type_ensure` with `updateTemplates` and
`updateCss` both off, whatever the note type's state -- read in
`scripts/emacs_anki_bridge.py`.  For an *existing* note type that only means
its stored text and css are left alone, which is right: a note being added
should not silently rewrite a note type other notes already use.  But the
bridge's `updateCss` gate also covers the *creation* path, so a note type
made brand new through `note_create` keeps Anki's default css even when the
spec gave its own -- nothing else has touched this note type yet, so there
is no established css for `updateCss: false` to be protecting.  That reads
as an oversight in the bridge, not a rule worth porting: this backend
applies the spec's css whenever it creates a note type, through
`note_create` or `note_type_ensure` directly, regardless of `updateCss`.
`updateCss`/`updateTemplates` only gate bringing an *existing* note type's
text and css up to date, exactly as `notetype-ensure--update` already does.

**The note type's own name is trimmed before it is looked up, not after.**
The bridge builds `note_type_name = str(spec.get("name") or ...).strip()`
before it ever calls `models.by_name` or creates anything, so a name that
is only whitespace refuses right there (the same message an absent name
gets), and a name padded with leading or trailing whitespace finds and
updates the unpadded note type instead of creating a second, padded one.
`--fix-notetype-name` does that trim first now, and only then applies
Anki's own quote-stripping and NFC.

**A field name that only collides after Anki's own fixup still reaches
Anki, twice.** The bridge's exact-duplicate check is a Python `set` of raw
names already added, tested with `field_name not in known_fields` --
`field_name` there is only `.strip()`'d, with none of `NoteField::fix_name`'s
colon/brace/quote removal or NFC.  So `Front` and `Front:` are different
raw strings and both survive to Anki, which fixes both to `Front` and then
`+`-suffixes the second; the same is true of an NFD and an NFC spelling of
one name.  A regression in c93855b ran the exact-duplicate dedup on the
*fixed* field name instead of the raw one, so `Front`/`Front:` and NFD/NFC
pairs were wrongly collapsed to a single field.  `--parse-spec` now dedupes
`raw-fields` -- each name trimmed the bridge's way, nothing else -- before
`--fix-field-name` ever runs, and only `--unique` (case-insensitive,
`+`-suffixing) runs on the fixed names afterward.

**A repeated raw template name is one card, not two.** The bridge's
`template_by_name` dict is keyed by the raw, only-`.strip()`'d template
name; the *first* row with a given raw name creates it, and every later row
with that same raw name is found in the dict and, only when
`updateTemplates` is true, overwrites its `qfmt`/`afmt` in place -- the
identical `elif update_templates:` branch an update to an *existing* note
type's template takes.  This is one unified loop in the bridge for both
brand-new and existing note types, so a spec with two templates both named
`"Card 1"` produces exactly one card even when creating the note type for
the first time, with the last occurrence's text (or the first, with
`updateTemplates: false`).  The native backend used to run each row
through `--fix-template-name` independently and `+`-suffix the second into
a distinct `"Card 1+"` card (MINOR-1, review round 2).
`--raw-templates` now collapses rows by raw name -- gated by
`update-templates`, threaded into `--parse-spec` -- before
`--fix-template-name`/`--unique-templates` ever run.

**Two documented divergences, not fixed.** Both were re-measured against
the bridge in review round 2 and are being kept as-is rather than chased,
because closing them costs more than the mismatch they leave:

- *Full Unicode case folding* (MINOR-2). `models.by_name` and Anki's own
  `ensure_names_unique` compare names through Anki's UniCase table, which
  folds e.g. `ß` and `ss` together -- so the bridge finds an existing
  `Straße` note type from a spec named `STRASSE`.
  `emacs-anki-elisp-db-find-named` (shared with deck lookups) folds with
  plain `downcase`, a per-character fold, so it does not.  Porting a full
  Unicode case-fold table into Emacs Lisp, for one rarely-hit corner of one
  shared lookup, is not worth the surface it would add.
- *Quoted, NFD-normalized names* (MINOR-3). The bridge's own name handling
  is only `.strip()` -- unlike this backend's `--fix-notetype-name`, it
  neither NFCs the name nor strips quotes.  A spec named `` Café "X" ``,
  called twice, still does not duplicate on either side: each backend's
  *own* by-name lookup uses its *own* transform of the name consistently,
  so the second call always finds what the first call stored.  What
  differs is the stored spelling and the answer's `name` -- the bridge
  keeps the quotes and the padding's inner NFD, this backend does not.
  Matching the bridge here would mean *removing* this backend's NFC and
  quote-stripping, which is a deliberate improvement over the bridge (see
  `--fix-notetype-name`'s own docstring), not a bug.

## Out of scope

Adding, removing, renaming or reordering fields and templates of an
existing note type (schema changes); deleting note types; LaTeX settings
beyond Anki's defaults.
