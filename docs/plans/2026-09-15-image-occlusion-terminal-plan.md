# Image Occlusion in a terminal — implementation plan

> **For agentic workers:** use the `planning` skill's EXECUTE mode. Steps use
> `- [ ]` for tracking. Commit with a pathspec (`git commit -- <paths>`):
> other agents may share this worktree.

**Goal:** a terminal user can study Image Occlusion cards and is told the truth
about authoring them, instead of an undisplayable image and an internal error.
**Architecture:** one frame-capability predicate used by the study renderer,
the mask editor and the create command; the org masks block becomes the named
terminal route.
**Tech Stack:** Emacs Lisp, ERT.
**Spec:** `docs/specs/2026-09-15-image-occlusion-terminal-design.md`
**Allium:** `docs/requirements/2026-09-15-image-occlusion-terminal.allium`

---

## File Map

| File | Change |
|---|---|
| `lisp/emacs-anki-image-occlusion.el` | predicate; study fallback guard; create command's terminal route |
| `lisp/emacs-anki-io-editor.el` | named refusal; header key hint |
| `test/emacs-anki-io-terminal-test.el` | **new** — all seven rules |
| `README.md` | Image Occlusion section |

---

## Task 1: Study in a terminal

- [ ] RED: in batch (a non-graphical frame on an SVG build), rendering a
      built-in IO card returns the text fallback naming the image and
      `card 1/1`. Fails today: it returns an image `display` property.
- [ ] RED: with `display-graphic-p` bound to t, the same card renders with an
      image `display` property — so always-fall-back cannot pass.
- [ ] GREEN: add `emacs-anki-io--can-show-images-p` and use it at the guard.
- [ ] Commit `fix(io): study an occlusion card as text where images cannot show`

## Task 2: The editor refuses by name

- [ ] RED: opening the editor in batch signals a `user-error` whose message
      names the frame and the org masks block. Fails today with
      `Window system frame should be used`.
- [ ] RED: every key the header line advertises is bound to a command.
- [ ] GREEN: guard before `create-image`; header hint `[/]` becomes `[#]`.
- [ ] Commit `fix(io-editor): refuse a frame that cannot draw, by name`

## Task 3: Create offers the text route

- [ ] RED: in an org buffer, create in a non-graphical frame inserts a heading
      with `:ANKI_IO_IMAGE:` set to the chosen file and an empty
      `#+begin_io_masks` block, and does not open the editor.
- [ ] RED: outside org, it refuses and the message names the masks block.
- [ ] RED: the inserted heading is read back by
      `emacs-anki-io--read-org-masks-block` — the route is real, not a message.
- [ ] GREEN.
- [ ] Commit `feat(io): author occlusions in a terminal through the org masks block`

## Task 4: README

- [ ] State that terminal study works, and the masks block with an example.
- [ ] Commit `docs(io): say how Image Occlusion works in a terminal`

## Review gate

Full suite with both `EMACS_ANKI_REQUIRE_INTEROP=1` and
`EMACS_ANKI_REQUIRE_LIVE_SYNC=1`; byte-compile the two IO files (they carry
three pre-existing warnings — the count must not rise); three-lens review.

## Known gaps

- Task 12 proper — LLM-proposed masks — remains gated on its Step 0
  measurement, which sends real images to an external model with the user's
  key. That is for the user to run.
- No keyboard drawing in the graphical editor; the masks block is the
  keyboard route.
