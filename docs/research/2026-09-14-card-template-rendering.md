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

## What this leaves out

`{{text:}}`, `{{hint:}}`, `{{furigana:}}`, `{{kana:}}`, `{{tts:}}`, and any
add-on filter. Real collections use them. The contract rule
`states-what-it-cannot-render` is what keeps that honest: a template using a
construct this backend does not implement is named, and the card is not shown
with a hole where the filter was.
