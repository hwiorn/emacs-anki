# LLM-proposed Image Occlusion masks

**ADR:** `docs/research/2026-09-13-image-occlusion-llm-design.md`
**Plan it absorbs:** `docs/plans/2026-09-13-addon-absorption-plan.md`, Task 12
**Contract:** `docs/requirements/2026-10-25-io-llm-masking.allium`
**Sibling:** `docs/specs/2026-09-15-io-ocr-masking-design.md` -- this mirrors it.

## Why now

The mission asked for Image Occlusion masks *proposed by an LLM*. Only local
tesseract OCR shipped (`emacs-anki-io-ocr.el`); the LLM half was gated behind a
self-imposed IoU measurement that needs the user's own key and was never run.
OCR sees text and nothing else, so it cannot propose a mask over a structure, an
arrow target or an unlabeled region -- the part a vision model is for.

This task does not wait on the IoU measurement and does not claim any accuracy
number.  It ships the mechanism with the same safety rail OCR has: the proposal
is written into the org `#+begin_io_masks` block, which is the review surface,
and is never exported without the user having read plain text.

## Scope

**In**

1. `lisp/emacs-anki-io-llm.el`: a prompt, a defensive reply parser, a box ->
   mask converter, a provider seam, one built-in HTTPS implementation, and the
   interactive `emacs-anki-io-llm-fill-masks`.
2. **Off by default.** `emacs-anki-io-llm-function` is nil.  With it nil the
   command refuses by name and nothing touches the network or the key store.
3. **Provider seam.** `emacs-anki-io-llm-function` is called `(IMAGE-PATH
   PROMPT)` and returns the model's reply text.  Any backend (a local CLI, a
   different provider) plugs in there with no change to this module.
4. **One built-in** (`emacs-anki-io-llm-request`) over `url.el`, speaking either
   the Anthropic Messages shape or the OpenAI chat-completions shape
   (`emacs-anki-io-llm-api-style`), at `emacs-anki-io-llm-endpoint` with
   `emacs-anki-io-llm-model`.  Neither has a default: there is no built-in
   third party.
5. **Masks are the OCR masks.** `:type rect`, absolute image pixels, ids from 1.
   The model's text goes in `:ocr-text`, never `:label` (the IOE renderer draws
   `:label` on top of the mask, which would print the answer onto it).
6. Mirrors the OCR command's write rules: the reply is obtained and parsed
   *before* asking about an overwrite; nothing found or any error leaves the
   existing block exactly as it was; replacing a non-empty block asks first.

**Out**: accuracy claims, the IoU measurement, an async request, streaming,
retries, a second built-in provider beyond the two request shapes, a GUI review
buffer, merging LLM boxes with OCR boxes, and any menu or key binding (OCR has
none either: `M-x` and the autoload are its entry points).

## Coordinates

Models are poor at absolute pixels and the providers downscale a large image
before the model sees it, so pixel answers can be in a size the file never had.
The default is therefore `normalized` (fractions 0..1 of width and height,
origin top-left); `pixel` is available and tells the model the file's size in
the prompt.  Either way the image's real size must be known (read from the
file header by `emacs-anki-io--image-dimensions`); without it the command
refuses, because a normalised box cannot become pixels and OCR's "do not clamp
when unknown" fallback would place every mask wrongly without a sign.

Wire format asked of the model, one object per region:
`{"text": "...", "x": .., "y": .., "width": .., "height": ..}`; `label` is
accepted for `text`.  The reply is parsed from an array or from an object
holding one under `masks`, `regions` or `boxes`.

## Parsing is defensive and never evaluates

- Code fences are stripped; prose before and after the JSON is tolerated by
  trying each `[` / `{` as the start of a bracket-balanced (string-aware)
  candidate and taking the first that parses as an array of objects (an empty
  array is a valid "found nothing").  `[1]` in a sentence is skipped.
- Parsing is `json-parse-string` only.  There is no `read` and no `eval` on
  anything the model sent.
- A box that is malformed (a missing or non-numeric field), has no area after
  clamping, or lies wholly outside the image is **dropped**; one that is partly
  outside is **clamped**; both counts are reported.  More than
  `emacs-anki-io-llm-max-masks` boxes keep the first ones and count the rest as
  dropped.
- The model's text is collapsed to single-spaced printable text and truncated
  before it is written, because the org block is line-oriented: a reply
  containing a newline and `#+end_io_masks` would otherwise end the block early
  and inject org text into the user's file.

## Privacy and safety

Sending the user's image to a third party must be an act, not a side effect.

- **Per-call confirmation.** `y-or-n-p` names the endpoint host and that the
  image leaves the machine.  `emacs-anki-io-llm-confirm-send` set to nil skips
  it (documented as the opt-out).  For a custom function the prompt names the
  function, since the destination is its own business.
- **Order.** Everything that can be refused locally is refused *before* the
  prompt: not-HTTPS endpoint, endpoint with credentials in it, no model, image
  over `emacs-anki-io-llm-max-image-bytes`, unsupported image type (providers
  take PNG, JPEG, GIF and WebP only), unknown image size, no key.  A user is
  never asked to approve a send that was going to be refused.
- **HTTPS only**, except a loopback host (`localhost`, `127.0.0.1`, `::1`) for
  a local model.  `gnutls-verify-error` is t for HTTPS.  Redirects are not
  followed (`url-max-redirections` 0): a redirect would carry the key to a host
  the user never confirmed.
- **The key** is read from `auth-source` at send time, by host, held in a local
  variable and put in a request header only.  It is not in a defcustom, not in
  the URL, not in any message or error.  HTTP errors report the status and a
  fixed hint, never the response body (some providers echo a masked key there).
  Transport errors report the error *symbol* only.
- **Timeout** `emacs-anki-io-llm-timeout` seconds; no response is reported as
  "no network or timed out", distinct from a server saying no.
- Errors are named: no function, no endpoint, no model, no key, size, type,
  declined, no network, HTTP status, redirect, not JSON, no usable boxes.

## Not verifiable offline

No real provider was called (the rules of this task forbid it).  What is proven
is the request *shape* against the documented formats, by tests on a stub
transport, and the parser against replies of the kinds models produce.  Whether
a given model's boxes are any good, whether a provider accepts this exact
request today, and what the real `auth-source` back ends return are not
established here; the IoU measurement the ADR asked for still has to be run by
whoever holds a key.

## Security review before release

This module sends a user's file to the network with a credential.  A security
review must look at `emacs-anki-io-llm.el` before it is released: the endpoint
validation, the redirect and certificate settings, the key's path from
`auth-source` to the header, what every error and message can contain, and the
reply-to-org-text path.  Known and accepted for now: the reply body is not
size-capped beyond what `url.el` and the timeout bound, the request is
synchronous (it blocks Emacs up to the timeout, like OCR's `call-process`), and
the model reads text inside the image, so an image can try to steer its own
boxes -- the output is only boxes, and the block is the review surface.

## Testing

Everything runs against a stub `emacs-anki-io-llm-function` or a stub of
`emacs-anki-io-llm--post`, the single function that touches `url.el`.  A test
asserts the default configuration reaches neither, nor `url-retrieve*`, nor a
network process, nor `auth-source`.  The key is a recognisable string; a test
collects every `message` and every error string on success and every failure
path and asserts it appears in none of them (and that it *was* sent, so the
assertion is not vacuous).  The resulting masks are exported through
`emacs-anki-io--generate-builtin-cloze` to prove they are valid cloze text.
