# What happens when a note is edited

**Measured against Anki 26.8.1.** Every table below was printed by editing a
note through Anki's own API and reading the collection afterwards.

## Cards are added and never removed

The thing that made this look risky, and does not:

| edit | ordinals before | after |
|---|---|---|
| cloze `c1,c2` → `c1,c2,c3` | 0, 1 | 0, 1, **2** |
| cloze `c1,c2,c3` → `c1` | 0, 1, 2 | 0, 1, 2 |
| conditional field filled | 0 | 0, **1** |
| conditional field emptied | 0, 1 | 0, 1 |

`graves` stayed empty throughout. A card whose reason to exist is gone
becomes an **empty card**, which Anki reports through a separate tool the
user runs deliberately. Editing never deletes one.

So a note edit generates what is missing and touches nothing else.

## Which cards a note should have

**Standard notetypes** carry the rule in their own `req` field:

```
Basic                         req=[[0,"any",[0]]]
Basic (and reversed card)     req=[[0,"any",[0]], [1,"any",[1]]]
Basic (optional reversed)     req=[[0,"any",[0]], [1,"all",[1,2]]]
Basic (type in the answer)    req=[[0,"any",[0,1]]]
```

Each entry is `[ordinal, "any" | "all", [field indices]]`: generate that card
when **any** of those fields is non-empty, or when **all** are. Reading `req`
is the whole rule; the templates do not have to be evaluated.

**Cloze notetypes** take their ordinals from the `{{cN::}}` markers, and the
markers count **wherever they are in the note** -- a `{{c5::}}` placed in
`Back Extra`, which no `{{cloze:}}` filter references, still produced a card
at ordinal 4.

## What counts as an empty field

One rule, used by `req` and by `{{#Field}}` alike. Strip the tags; what is
left counts unless it is only whitespace.

| field | empty? |
|---|---|
| `""`, `" "`, `"<br>"`, `"<div></div>"` | yes |
| `"&nbsp;"`, `"y"` | no |

`&nbsp;` is the one that catches people. It is text.

## The sort field and the checksum

Both are derived, and both were being derived wrongly here.

* `sfld` is **the field the notetype sorts on** -- its `sortf` index, not
  always the first. A notetype with `sortf=1` stored the second field.
* `sfld` is that field with its **HTML stripped and its media references
  kept**:

```
'plain text'                       -> 'plain text'
'<b>bold</b>'                      -> 'bold'
'a &amp; b &lt;c&gt; &nbsp; &#65;' -> 'a & b <c>   A'
'<img src="x.png">'                -> ' x.png '
"<img src='y.jpg' alt='hi'>"       -> ' y.jpg '
'<img src="sub dir/z.png">'        -> ' sub dir/z.png '
'<object data="w.swf"></object>'   -> ' w.swf '
'[sound:a.mp3]'                    -> '[sound:a.mp3]'
'<div>one</div><div>two</div>'     -> 'onetwo'
'<style>.x{}</style>visible'       -> 'visible'
'  leading and trailing  '         -> '  leading and trailing  '
```

Tags go, entities are decoded, `<img>` and `<object>` leave their file
surrounded by spaces, a `<style>` block takes its contents with it,
`[sound:]` is untouched, and whitespace is not trimmed.

* `csum` is the first eight hex digits of a SHA-1, read as an integer -- but
  **of a different field**. `sfld` comes from the field the notetype sorts
  on; `csum` comes from the note's **first** field, stripped the same way,
  whatever the notetype sorts on.

  This paragraph used to say the checksum was taken from the same stripped
  value as the sort field, and everything measured here agreed with that,
  because every notetype measured sorts on its first field. Re-measured
  against Anki 26.8.1 with `sortf` of 1, Front `<b>AAA</b>` and Back
  `<i>BBB</i>`: Anki stored `sfld` of `BBB` beside the checksum of `AAA`.

### Getting them wrong is not corruption

Written with the raw field and its hash -- which is what this backend has
been doing -- Anki's own database check **silently repairs both** and reports
no problem:

```
Anki's own:  sfld='bold  x.png ' csum=402960857
backend's:   sfld='<b>bold</b> <img src="x.png">' csum=682784414
check says:  ('Database rebuilt and optimized.', True)
after check: sfld='bold  x.png ' csum=402960857
```

So the cost is a browser that sorts on the wrong text and duplicate detection
that does not match, until something runs a check. Worth fixing; not urgent,
and worth knowing which of the two it is.

## What an edit writes

* `notes.usn` becomes **-1**, and `notes.mod` is a second-granularity stamp.
* A newly generated card: `usn=-1, type=0, queue=0, ivl=0, factor=0, reps=0,
  lapses=0, data='{}'`, and `due` is **the position its siblings already
  have** rather than a fresh one -- both cards of the probed note carried 3
  while the collection's `nextPos` stood at 4.
