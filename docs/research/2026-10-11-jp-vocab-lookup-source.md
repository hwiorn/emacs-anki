# JP-Vocab lookup source notes

## What addon 907186589 actually is

Addon `907186589` on AnkiWeb is **Yomisama**, the Anki 2.1.x
companion plugin to the browser extension **Yomichan** by Alex
Yatskov. The original Yomisama description (which the user pasted
on 2026-10-11) is essentially the Yomichan README with a different
target audience: it is for users who do **not** run a browser
extension, and who want dictionary lookup + card creation to happen
inside Anki instead. The plugin bundles a Japanese dictionary file
and (per the user-confirmed AnkiWeb description) a Chinese
dictionary file. Tested with Anki 2.1.15, so it predates the
Yomitan rename and the modern AnkiConnect bridge that the
`CONNECT-YOMITAN-1` work in this repo already covers.

The label in the original mission request ("Learn Texts with Anki")
is unrelated to the addon's real name; the link and the label
disagreed, and the link is the ground truth.

## EDICT format

The format Yomisama used for the Japanese dictionary is **EDICT**,
the JMDict-derived line-based text format maintained by Jim Breen
and the Electronic Dictionary Research and Development Group
(EDRDG) at Monash University.

A line looks like:

```
食べる [たべる] /(v1,vt) to eat/(v1,vt) to live on (e.g. a salary)/
```

Three pieces per line, in this order:

1. The headword (kanji, or kana if no kanji form): `食べる`
2. The reading(s), in square brackets, separated by `;` if more
   than one: `[たべる]`
3. The gloss list, in `/.../` with each gloss separated by `/`:
   `/(v1,vt) to eat/(v1,vt) to live on (e.g. a salary)/`

Variations a parser has to handle:

- Lines with no kanji form: `あめ [あめ] /(n) candy/(n) rain/`
  (headword equals the reading; still 3 pieces).
- Lines with multiple kanji forms: `食べる 喰べる [たべる] /(v1,vt) .../`
  (split the first piece on whitespace; the last token is the
  headword for matching, the earlier ones are variants).
- Lines that start with a kanji form but the reading applies to all
  forms: the format uses whitespace to separate the kanji-list
  from the `[...]` block, so a single split on ` [` is the right
  disambiguation rule.
- Lines with extra fields: `(io)` for "irregular okurigana",
  `(P)` for "popular", etc. We do not parse those in v1 -- they
  are surface information in the gloss, not structural.

The file is plain UTF-8 text, one entry per line, no header. The
official EDICT file is roughly 12 MB compressed / 30 MB
uncompressed, ~180,000 entries for the most recent JMdict export.

## Why we do not bundle EDICT in this repo

- Size: 12-30 MB. The whole `lisp/` directory is currently under
  one MB; bundling the dictionary would dwarf the codebase.
- Updates: the dictionary is updated periodically (JMdict releases
  ~weekly). Bundling would make the repo's `git log` carry every
  upstream change.
- License: EDICT / JMDict are released under a Creative Commons
  Attribution-ShareAlike licence. Bundling means the repo carries
  the same licence obligation, which is fine but is the kind of
  decision that should be explicit, not silent. The user's
  decision (or the user's) is best made on a `defcustom` they own
  rather than a file in `lisp/`.
- Reuse: a user with Yomichan or Yomitan already has EDICT on
  disk; the same file feeds all three workflows.

## Why pure Elisp and not the existing Python bridge

The repo's `scripts/emacs_anki_bridge.py` is for the
`anki-native` backend: it gives the in-Emacs UI a way to talk to a
real Anki collection. The EDICT file, by contrast, is data this
codebase owns directly -- it is not Anki data, and reading it
through the bridge would mean a Python process starts up just to
read a 30 MB text file, then returns its parsed form over JSON
lines, then the Elisp side parses the same data into a hash. The
honest implementation is a pure-Elisp reader that builds the hash
once and keeps it in memory. The `note_create` step at the end of
the lookup uses the existing path, which is when the bridge (if
`anki-native` is the active backend) does its real work.

## Reference: Anki's own Japanese handling

For anyone who later extends this module, Anki's own Japanese
support is in `rslib/src/japanese/` in the upstream Anki
repository: `reading.rs` (kura -> hiragana), `mod.rs` (the public
surface), and the existing `toanki21` mapping that the Yomitan
AnkiConnect endpoint already targets. That code is **not** the
target of this task -- the dictionary lookup is the only piece
we are absorbing from the Yomisama feature set -- but it is the
right place to look if a future task adds furigana rendering or
kana-conversion of expressions in the JP-Vocab card template.
