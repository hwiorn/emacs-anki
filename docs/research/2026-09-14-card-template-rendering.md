# What a card looks like after Anki renders it

**Measured against Anki 26.8.1** (`refs/anki-linux`), not inferred from the
template grammar. Every string below was printed by `card.question()` and
`card.answer()` on a collection Anki itself created.

The feasibility study sized this as "Anki Rust 구현의 상당 부분" and it was
right about the general case: the filter chain is open-ended. But the set the
**default notetypes** actually use is small and closed, and that set is what a
backend has to render before it can present a single card.

## The whole construct list in the default notetypes

Every `{{...}}` in Basic, Basic (and reversed), Basic (optional reversed),
Basic (type in the answer), Cloze and Image Occlusion:

```
{{Front}} {{Back}} {{Header}} {{Image}} {{Back Extra}}     field
{{FrontSide}}                                              the question, again
{{#Add Reverse}} {{/Add Reverse}}                          conditional
{{#Header}} {{/Header}} {{#Back Extra}} {{/Back Extra}}
{{cloze:Text}} {{cloze:Occlusion}}                         cloze
{{type:Back}}                                              typed answer
```

Six shapes. Not a filter chain.

## What each one produces

### The notetype CSS is prepended

Both sides begin with the notetype's `css` wrapped in `<style>`:

```
<style>.card {\n    font-family: arial;\n ... }\n</style>Q<b>bold</b>
```

It appears **once** per side. It is part of the rendered string, not something
the frontend adds.

### `{{FrontSide}}` is the question body without the style

`Basic`'s answer template is `{{FrontSide}}\n\n<hr id=answer>\n\n{{Back}}`, and
what came out was:

```
<style>…</style>Q<b>bold</b>\n\n<hr id=answer>\n\nA
```

So the style leads the answer, and `{{FrontSide}}` expanded to the question's
body alone. Prepending the style twice would be the obvious mistake.

### `{{type:Back}}` is not rendered at all

```
<style>…</style>capital of France\n\n[[type:Back]]
```

The backend leaves a marker. Whoever is showing the card collects the typed
answer and compares it. This is the one construct that costs a renderer
nothing, and it is worth knowing before writing a comparison routine that
nobody asked for.

### What counts as an empty field (measured 2026-09-14)

One rule serves both conditionals and card generation. Strip the tags; what
is left counts unless it is only whitespace:

| field | `{{#Field}}` | card generated |
|---|---|---|
| `""` | shut | no |
| `" "` | shut | no |
| `"<br>"` | shut | no |
| `"<div></div>"` | shut | no |
| `"&nbsp;"` | **open** | **yes** |
| `"y"` | open | yes |

`&nbsp;` is the one worth writing down. It looks like whitespace a user left
behind and it is text, and this project assumed the first until the table
above was measured -- with a test asserting the assumption, which is what
kept the disagreement invisible.

### Conditionals decide which cards exist

`Basic (optional reversed card)`'s second template is
`{{#Add Reverse}}{{Back}}{{/Add Reverse}}`. With `Add Reverse` empty the note
generated **one** card; filled, **two**. A conditional is not only a rendering
rule -- an empty one means the card is not there to be scheduled.

### Cloze

`The {{c1::mitochondrion}} is the {{c2::powerhouse}} of the cell`, card ord 0:

```
question: The <span class="cloze" data-cloze="mitochondrion" data-ordinal="1">[...]</span>
          is the <span class="cloze-inactive" data-ordinal="2">powerhouse</span> of the cell
answer:   The <span class="cloze" data-ordinal="1">mitochondrion</span>
          is the <span class="cloze-inactive" data-ordinal="2">powerhouse</span> of the cell
```

Four rules, all observed:

* the card's own ordinal is `class="cloze"`, every other ordinal is
  `class="cloze-inactive"` and shows its text on both sides;
* on the question the active one carries `data-cloze` holding the answer, and
  its body is `[...]`;
* on the answer `data-cloze` is gone and the body is the text;
* `{{c1::Paris::city}}` shows `[city]` in place of `[...]`.

Several clozes sharing an ordinal all activate together on that one card:
`{{c1::Paris::city}} … {{c1::France::country}}` produced a single card with
both spans active.

A cloze note containing no `{{c1::}}` marker at all still generated **one**
card. Anki does not let a note become unreachable.

### The cloze attribute is escaped far harder than HTML requires

`data-cloze` holds the answer, and Anki escapes it with a rule stricter than
any ordinary HTML escaper. Probing one cloze with every ASCII punctuation
character plus `é` and `한`:

```
a'b`c=d!e-f_g:h;i?j+k*l%m$n#o@p[q]r{s}t|u~v^w,x.y(z)0\1"2/3 4&5<6>7\n8\t9é한
->
a&#x27;b&#x60;c&#x3D;d&#x21;e&#x2D;f&#x5F;g&#x3A;h&#x3B;i&#x3F;j&#x2B;k&#x2A;
l&#x25;m&#x24;n&#x23;o&#x40;p&#x5B;q&#x5D;r&#x7B;s&#x7D;t&#x7C;u&#x7E;v&#x5E;
w&#x2C;x&#x2E;y&#x28;z&#x29;0&#x5C;1&quot;2&#x2F;3&#x20;4&amp;5&lt;6&gt;7
&#x0A;8&#x09;9&#xE9;한
```

The rule: an ASCII letter or digit is left alone; `&`, `<`, `>` and `"` become
their named entities; anything else below U+0100 becomes `&#xHH;`; anything
above is left alone. So a space is `&#x20;`, a slash `&#x2F;`, `é` is
`&#xE9;`, and `한` passes through.

An escaper that only handled `& < > "` would agree with Anki on most text and
differ on any cloze containing a space -- which is to say, on almost all of
them.

### A cloze note with no deletion still has a card

`Cloze` with `Text` holding no `{{c1::}}` marker generated one card, and Anki
rendered it as an error in place of the card:

```
<div>No cloze ⁨1⁩ found on card.
Please either add a cloze deletion, or use the Empty Cards tool.<br>…</div>
```

(The characters around the `1` are U+2068 and U+2069.) So the card exists, is
schedulable, and will be reached by a study loop. This backend refuses it by
name instead of reproducing a translated string: rendering the field would
put the whole text on the question side, which is the answer shown as the
question.

## What this leaves out

`{{text:}}`, `{{hint:}}`, `{{furigana:}}`, `{{kana:}}`, `{{tts:}}`, and any
add-on filter. Real collections use them. The contract rule
`states-what-it-cannot-render` is what keeps that honest: a template using a
construct this backend does not implement is named, and the card is not shown
with a hole where the filter was.
