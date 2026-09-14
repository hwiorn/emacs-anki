# Image Occlusion in a terminal

**ADR:** `docs/research/2026-09-13-image-occlusion-llm-design.md`, sections
"사용자가 마스크를 만드는 방법" and "터미널 / GUI 가용성"
**Plan it unblocks:** Task 12 in `docs/plans/2026-09-13-addon-absorption-plan.md`
**Contract:** `docs/requirements/2026-09-15-image-occlusion-terminal.allium`

## Why now

Image Occlusion is built -- a 1,175-line module and a 1,302-line mask editor
with grouping, cloze ordering, zoom and a minimap. It is not usable in the
environment this project exists for. `AGENTS.md` says terminal-first; the
original request is for machines where Anki cannot be installed, which is
mostly machines without a graphical display.

Task 12, the LLM-proposed masks, names these as its prerequisites. They need
no model, no network and nothing sent anywhere, so they are done first.

## What was measured

Against Emacs 29.4 in batch, which is a non-graphical frame on a build with
SVG support -- the same situation as `emacs -nw` on a normal desktop build:

| check | value |
|---|---|
| `(image-type-available-p 'svg)` | `t` |
| `(display-graphic-p)` | `nil` |

Both IO guards test the first. The first answers "was this Emacs built to
draw SVG", not "can this frame show an image", so both guards pass where
nothing can be displayed.

**Studying a card.** `emacs-anki-io--render-card` on a built-in IO card
returned a string carrying an image `display` property and the text
`HEAD\n\n[Image Occlusion]`. The terminal fallback -- which names the image,
says which card of how many, the mode, and on the back shows Remarks,
Sources and Back Extra -- did not run. A terminal reader is asked about a
region and not told which.

**Authoring.** `emacs-anki-io-editor-open` signalled
`(error "Window system frame should be used")` from `image-size`. That is an
internal error surfacing as the user's answer; the named refusal two lines
above it never fired.

**The text path that exists.** An org heading carrying a
`#+begin_io_masks` block of s-expression masks is exported to cards already
(`emacs-anki-io--read-org-masks-block`). It is the only way to author IO
without a mouse, and nothing tells a terminal user it is there.

## Scope

**In:**

1. Study rendering falls back to text when the frame cannot display images.
2. The editor refuses by name in such a frame, before touching image APIs.
3. `emacs-anki-image-occlusion-create` in such a frame does not open the
   editor. Inside org it inserts the heading with an empty
   `#+begin_io_masks` block for the chosen image and says what to write in
   it; outside org it refuses and names the org route.
4. The editor's header line advertises `[#]` for cloze order, which is the
   key that is bound; it advertised `[/]`, which does nothing.
5. README states that terminal study works and how terminal authoring works.

**Out:** the LLM proposal itself (Task 12 proper), and a keyboard-driven
drawing mode for the graphical editor. The first is gated on a measurement
that sends real images to a third party, which is the user's to run; the
second would be new UI, and the org block already covers the need.

## The guard

One predicate, used by all three places:

```elisp
(defun emacs-anki-io--can-show-images-p ()
  (and (display-graphic-p) (image-type-available-p 'svg)))
```

Both conditions are needed: a graphical frame on a build without librsvg
cannot draw the masks either. `emacs-anki.el` already guards its own image
rendering on `display-graphic-p` (`:1482`, `:1524`, `:3607`, `:4393`); IO was
the exception.

## Error handling

Every refusal names what is missing and what to do instead. The raw
`image-size` error is not caught and reworded -- it is prevented, by asking
before calling. Catching it would also catch a genuinely corrupt image and
report it as "no graphical frame", which is a lie in the other direction.

## Testing

Batch Emacs is a non-graphical frame, so the terminal paths are tested as
they are. The graphical path is tested by binding `display-graphic-p` to
return t, and the test asserts the image is produced -- so the guard cannot
be satisfied by simply always falling back.
