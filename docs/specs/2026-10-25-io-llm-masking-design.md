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

- **Per-call confirmation.** `y-or-n-p` names the endpoint host first, then the
  image's full path and size, and says the image leaves the machine.  The host
  comes first so a long path cannot push it out of sight, and a control
  character in the path (an org property may hold one) is shown as `?`.
  `emacs-anki-io-llm-confirm-send` set to nil skips it (documented as the
  opt-out).  For a custom function the prompt names the function, since the
  destination is its own business.
- **Order.** Everything that can be refused locally is refused *before* the
  prompt: not-HTTPS endpoint, endpoint with credentials in it, no model, image
  over `emacs-anki-io-llm-max-image-bytes`, unsupported image type (providers
  take PNG, JPEG, GIF and WebP only), unknown image size, no key.  A user is
  never asked to approve a send that was going to be refused.
- **HTTPS only**, except a loopback host (`localhost`, `127.0.0.1`, `::1`) for
  a local model.  `gnutls-verify-error` is t for HTTPS.  Redirects are not
  followed (`url-max-redirections` 0): a redirect would carry the key to a host
  the user never confirmed.
- **The request ends on every exit.** The request is made with `url-retrieve`
  and waited for in a bounded loop, never with `url-retrieve-synchronously`:
  that gives up at its timeout without ending the request, and a 3xx arriving
  afterwards was handled under url.el's global defaults (30 redirects, no
  verification) and resent the headers, key included.  Here the request's
  process (including the connection url.el keeps alive for reuse, whose
  sentinel is silenced first because it answers a closed connection by sending
  the request again) and its buffer are deleted on a reply, a timeout, an error
  and a quit alike.  A reply cut short by the timeout is no reply.
- **Nothing of the request is bound while it waits.** `url-request-method`,
  `url-request-extra-headers` (the key) and `url-request-data` (the image) are
  bound around the `url-retrieve` call alone, which is where url.el copies them
  into the request buffer.  The wait runs timers and process filters, so a
  binding held across it would be inherited by any other url.el request that
  starts meanwhile, which would send the key and the image to its own host.
  The bindings that must hold while the reply is handled (below) are the ones
  that stay around the wait.  Those restrict rather than expose: an unrelated
  request started during the wait is also not authenticated, a cost of at most
  `emacs-anki-io-llm-timeout` seconds that is not a disclosure.  Redirects are
  not among them: `url-max-redirections` is 0 in the request's own buffer (and
  bound around the `url-retrieve` call), so another request's redirects are
  followed as usual.  A refused TLS handshake ends the wait at once.  The
  deadline is a timer, armed before `url-retrieve` is called and finding the
  request buffer by the body it holds, as well as the loop's clock, since
  url.el writes the body from its sentinel, where the loop does not run, and
  the sentinel is wrapped to drop the error that ending the request mid-write
  makes it signal.
- **No proxy for a loopback endpoint.** A `url-proxy-services` entry would send
  the whole request, key and image in cleartext, to the proxy even for
  `http://localhost`.  `url-proxy-services` is bound to nil around the
  `url-retrieve` call when the endpoint host is loopback, and so are the two
  other ways a request leaves for somewhere else: `url-proxy-locator`, which
  can name a proxy with no `url-proxy-services` at all, becomes a function
  answering "DIRECT", and `url-gateway-method`, which a SOCKS setting would
  carry even a loopback connection through, is pinned to `native`.  For an https
  endpoint the user's proxy is kept on purpose: it is handed only the CONNECT
  line (the request travels inside the TLS session, which
  `gnutls-verify-error` verifies against the endpoint, not the proxy), and
  users behind a mandatory proxy could not otherwise use the feature at all.
  No authentication scheme is registered, so a proxy that demands credentials
  answers 407 and the call reports that status.
- **The POST opens its own connection.** url.el keeps a finished connection
  for reuse, keyed by the target's host and port only, whatever proxy or
  certificate settings it was opened under.  `url-http-open-connections` is
  bound to an empty table around the `url-retrieve` call, so the POST never
  takes one: an earlier request to `localhost:11434` made under a proxy would
  otherwise have carried the key to that proxy despite the binding above.
- **The reply is bounded.** url.el reads whatever arrives into memory and
  gunzips a `Content-Encoding: gzip` reply without limit (400 KB of gzip grew
  Emacs to 1.27 GB; 400 MB of plain body to 1.79 GB).  `url-mime-encoding-string`
  is nil, so no coding is asked for.  A server may send one anyway, so the POST
  turns url.el's decoding off for its own buffer (`url-handle-content-transfer-encoding`
  is shadowed for that buffer alone during the wait, so another request's gzip
  reply is still decoded) and refuses a reply that names any coding but
  `identity`.  The wait refuses a reply whose buffer passes
  `emacs-anki-io-llm-max-reply-bytes` (2 MiB; a reply is a short list of boxes),
  ending the request and its process and buffer like any other exit.  The check
  runs at each 50 ms poll, so the buffer can overshoot the limit by what
  arrives between two polls.
- **url.el is set up first.** `url-do-setup` runs before any of these
  bindings.  It is otherwise run lazily inside the first `url-retrieve`, where
  its `setq`s of `url-registered-auth-schemes` and the no_proxy entry of
  `url-proxy-services` land on the POST's own bindings and are undone on return
  while `url-setup-done` stays t, leaving the rest of the session with no
  authentication scheme registered.
- **url.el is made inert while it waits.** `url-request-noninteractive` is t (no
  question can be asked, including the network security manager's), no
  authentication scheme is registered (a 401 or 407 can neither prompt nor have
  url.el search `auth-source` and resend; it is reported as a status), cookies
  are neither sent nor kept, and `url-debug` is off so the request, headers
  included, is not logged to `*URL-DEBUG*`.
- **The key** is read from `auth-source` at send time, by host, *inside* the
  POST as the headers are built (`emacs-anki-io-llm--request-headers`); it is
  no function's argument and no variable outlives that call, so no backtrace
  taken beneath the caller shows it.  The POST checks its URL as the endpoint
  is checked and looks the key up for that URL's host.  It is not in a
  defcustom, not in the URL, not in any message or error.  HTTP errors report
  the status and a fixed hint, never the response body (some providers echo a
  masked key there).  Transport errors report the error *symbol* only.
- **Timeout** `emacs-anki-io-llm-timeout` seconds; no response is reported as
  "no network or timed out", distinct from a server saying no.  The loop
  bounds the wait for a reply; a connect or TLS handshake that Emacs performs
  blocking is bounded by the operating system, not by this loop (untested: the
  socket tests speak plain http on loopback).
- Errors are named: no function, no endpoint, no model, no key, size, type,
  declined, no network, HTTP status, redirect, reply too large, compressed reply,
  not JSON, no usable boxes.
- **Dependencies.** The command (and `emacs-anki-io-ocr-fill-masks`) requires
  `emacs-anki` when it runs, because it calls into it; it cannot rely on the
  caller having loaded it.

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
validation, the redirect and certificate settings, what happens to a request
that outlives its timeout, the key's path from `auth-source` to the header, what every error and message can contain, and the
reply-to-org-text path.  Known and accepted for now: the request is
synchronous (it blocks Emacs up to the timeout, like OCR's `call-process`), and
the model reads text inside the image, so an image can try to steer its own
boxes -- the output is only boxes, and the block is the review surface.

The sync transport (`emacs-anki-elisp-sync--url-transport`) had the same
defect as the first of the rules above -- its method, headers and body (an
AnkiWeb credential) were bound across a 60 s `url-retrieve-synchronously`
that runs timers -- and, because that function gives up at its timeout
without ending the request, the same late-redirect hole.  It was fixed the
same way, with differences that measurements forced:

- The bindings stay around the `url-retrieve` call only, and every request has
  a connection of its own: opened without waiting for it (`url-asynchronous`
  stays t), never one url.el kept in its pool (`url-http-open-connections` is
  an empty table around the call), and deleted with the reply buffer.  On a
  kept connection url.el writes the body inside `url-retrieve`, where a body
  the socket cannot hold keeps Emacs in the write, running timers, with the
  bindings in force: a timer's request to another host then went out as a POST
  with the credential, and its redirect was not followed.  When the server
  closes a kept connection url.el also sends the request again from a sentinel
  nothing guards.  On a new connection url.el writes the body from its own
  sentinel after the bindings are gone and does not send it again.  Measured on
  loopback against a stub that answers at once, a request on a new connection
  took a median of 5.5 to 6.2 ms, against 11.5 ms on a kept one (with a 0.05 s
  poll it took 51.5 ms; the poll is 0.005 s).  A 22 MiB media sync (22 files
  of 1 MiB) against Anki's own server took 5.0 to 6.0 s in each direction with
  and without kept connections, which is within its run-to-run noise.  The
  per-request TLS handshake to AnkiWeb is not measured.  url.el lists a
  finished connection as free in the pool current at the reply, the global one,
  so the connection is removed from it (`url-http-idle-sentinel`) before it is
  deleted; no other entry is touched.
- `url-max-redirections` is 0 in the request's own buffer, set as
  `url-retrieve` returns, and also bound around the call as a precaution for a
  connection that opens while the call waits (no test makes one); bound for the
  whole wait it stopped every other request from following redirects.
- A timer, armed before `url-retrieve` is called, ends the request at the
  deadline even while the body is being written.  It finds the request buffer,
  which the caller may not hold yet, by the body string it holds in
  `url-http-data` (`eq`, so another request with the same text is left alone).
  A quit or an error inside `url-retrieve` ends the request too, by the same
  lookup.  url.el's sentinel is wrapped so the error a write signals when the
  deadline ends the request under it (`Output file descriptor ... is closed`,
  which in a batch Emacs printed the request, credential included, and exited
  255) is dropped once the request has ended.  The wait also reads the clock,
  so it ends at the deadline without the timer.
- The certificate is checked for any spelling of the scheme (`HTTPS://` is
  https to url.el, and a redirect to it ran unverified when the check was
  decided from the URL's spelling), and a TLS handshake that gnutls refuses --
  which leaves the process `failed` and never calls url.el's sentinel -- ends
  the wait at once.
- url.el does not follow redirects for sync: a 307 or 308 resends the body,
  credential included, to the host it names, so the transport follows one
  itself, at most five times and within the one deadline, only to https (http
  for a loopback endpoint) on the endpoint's host, a sibling shard
  (`sync1.ankiweb.net` to `sync2.ankiweb.net`: the endpoint's host without its
  first label, unless that is a public suffix), a host under `ankiweb.net`, or a
  host in `emacs-anki-elisp-sync-redirect-hosts`.  The host judged is the one
  url.el connects to: `url-retrieve` encodes the URL and the parser decodes
  percent-escapes in the host, so `https://evil.test%23.ankiweb.net/` is
  `evil.test` and `https://evil.test%40.ankiweb.net/` is `.ankiweb.net`, not
  hosts under `ankiweb.net`.  The policy therefore parses the URL as encoded,
  and refuses a host that is not dot-separated, non-empty labels of letters,
  digits and hyphens, or a bracketed IPv6 literal, with no trailing dot: the
  resolver takes `127.0.0.1.` for a name, so `sync2.ankiweb.net.` is refused as
  well.  Any other target is
  refused with an error naming it and is never connected to.

It is tested in `test/emacs-anki-elisp-sync-wire-test.el`; its contract is
NativeSync in `docs/requirements/2026-09-13-native-backend.allium`.  No test
reaches a host beyond loopback: `test/emacs-anki-loopback-guard.el` makes Emacs
refuse any client connection or name lookup to one while the suite runs, and
the wire fixtures and the live sync test fail on a refusal.

## Testing

Most tests run against a stub `emacs-anki-io-llm-function` or a stub of
`emacs-anki-io-llm--post`, the single function that touches `url.el`.  A test
asserts the default configuration reaches neither, nor `url-retrieve*`, nor a
network process, nor `auth-source`.

What a stubbed `url-retrieve-synchronously` cannot show is tested against real
sockets: stub servers on 127.0.0.1 inside the test process answer while the POST
waits.  They cover an immediate redirect, a redirect that arrives after the
timeout (it must never reach the second server), a timeout and a quit (no live
process, connection or buffer is left, and nothing is sent again), a reply cut
short, a reused connection, a 401 under each scheme (no prompt, no lookup, no
second request), a stored Basic credential for the host (url.el sends it
unasked unless no scheme is registered), another request started by a timer in
the middle of the wait (it must carry no key, no body and not be a POST),
a proxy configured for a loopback endpoint (a control proves it would have been
used, and a connection left by that control is not reused), a https endpoint
through a proxy (which sees only the CONNECT),
a reply streamed past the size cap, a gzip reply nobody asked for (never
decompressed, while another request's own gzip reply is), no Accept-Encoding
sent, cookies, a first use of url.el in the session (its setup must outlive the
POST), `url-debug` on (a control proves the log would hold the key), what url.el sees while waiting, and the key on the wire in the
style's one header.  Each was proved by mutation.  The key is a recognisable string; a test
collects every `message` and every error string on success and every failure
path and asserts it appears in none of them (and that it *was* sent, so the
assertion is not vacuous).  The resulting masks are exported through
`emacs-anki-io--generate-builtin-cloze` to prove they are valid cloze text.
