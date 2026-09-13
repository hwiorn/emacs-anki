# Addon Absorption Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: use `subagent-driven-dev`, or the
> planning skill's EXECUTE mode. Steps use `- [ ]` syntax for tracking.

**Goal:** Take on the Anki addon capabilities that are worth having in a terminal-first Emacs client, and decline the ones that are not.
**Architecture:** Most of these are Emacs-side features over the existing RPC contract, so they work under either backend. The exceptions are named. Nothing here adds a second implementation of something emacs-anki already does.
**Tech Stack:** Emacs Lisp, `tabulated-list-mode`, `transient`, `run-at-time`.
**Spec:** `docs/research/2026-09-13-addon-absorption-candidates.md`, `docs/research/2026-09-13-memory-palace-and-text-features.md`, `docs/research/2026-09-13-incremental-reading-gap.md`
**Allium:** `docs/requirements/2026-09-13-addon-absorption.allium`

---

## Order, and why

Statistics comes first because four ranked candidates collapse into it and because the
native backend needs its own aggregation anyway — it is the one item that is both an
addon capability and backend groundwork. Browser columns come second: the research
measured the columns as hardcoded at `lisp/emacs-anki.el:5911`, so the change is small
and the value is immediate. Everything after that is independent and can be reordered.

Three candidates are **declined** and the reasons are recorded so they are not
revisited: anything that only beautifies the Qt reviewer, gamification, and shortcut or
toolbar addons whose whole content is a `define-key` this project already has.

## File Map

| File | Responsibility |
|---|---|
| `lisp/emacs-anki-stats-native.el` | Aggregate `revlog` into retention, counts and a day histogram. No rendering. |
| `lisp/emacs-anki-heatmap.el` | Render a day histogram as terminal blocks with a legend. |
| `lisp/emacs-anki-query-builder.el` | Transient query builder that reads and writes Anki query strings. |
| `lisp/emacs-anki-connect.el` | AnkiConnect-shaped HTTP shim over the existing RPC contract. |
| `lisp/emacs-anki-tag-tree.el` | Tag hierarchy sidebar. |
| `lisp/emacs-anki-palace.el` | Memory palace note type, loci ordering, binding. |
| `lisp/emacs-anki.el` | Browser columns become configurable; study gains the focus timer. |
| `lisp/emacs-anki-ovcloze.el` | Extended for incremental reveal; no new cloze module. |

---

## Task 1: Retention from the review log

The current `stats_report` returns Anki's legacy rendered HTML (`scripts/emacs_anki_bridge.py:492`,
`col.stats().report(period)`), which cannot answer "what is my mature retention".

**Files:** Create `lisp/emacs-anki-stats-native.el`, `test/emacs-anki-stats-native-test.el`

**Done** (`44e6159`), wired to the native `stats_report`.

- [x] **Step 1: Write the failing test**

```elisp
(ert-deftest emacs-anki-stats-native-test-splits-young-and-mature ()
  "Retention is reported separately for young and mature cards."
  (let* ((revlog '(((ease . 3) (lastIvl . 5))    ; young pass
                   ((ease . 1) (lastIvl . 9))    ; young fail
                   ((ease . 2) (lastIvl . 40))   ; mature pass
                   ((ease . 1) (lastIvl . 60)))) ; mature fail
         (r (emacs-anki-stats--retention revlog)))
    (should (= (plist-get r :young-total) 2))
    (should (= (plist-get r :young-passed) 1))
    (should (= (plist-get r :mature-total) 2))
    (should (= (plist-get r :mature-passed) 1))))

(ert-deftest emacs-anki-stats-native-test-empty-is-not-zero ()
  "No reviews is reported as no reviews, not as a retention of zero."
  (let ((r (emacs-anki-stats--retention nil)))
    (should (null (plist-get r :young-rate)))
    (should (= (plist-get r :young-total) 0))))
```

- [x] **Step 2: Run — must fail**
Run: `emacs -Q --batch -L lisp -L test -l ert -l test/emacs-anki-stats-native-test.el -f ert-run-tests-batch-and-exit`
Expected: FAIL, `emacs-anki-stats--retention` undefined.

- [x] **Step 3: Minimal implementation**

```elisp
(defconst emacs-anki-stats-mature-interval 21
  "Interval in days at or above which Anki considers a card mature.")

(defun emacs-anki-stats--retention (entries)
  "Split ENTRIES from the review log into young and mature pass rates.
A rate is nil when nothing was reviewed in that class: no reviews is not the
same answer as no successes."
  (let ((yt 0) (yp 0) (mt 0) (mp 0))
    (dolist (e entries)
      (let* ((ivl (or (alist-get 'lastIvl e) 0))
             (passed (> (or (alist-get 'ease e) 0) 1))
             (mature (>= (abs ivl) emacs-anki-stats-mature-interval)))
        (if mature
            (progn (cl-incf mt) (when passed (cl-incf mp)))
          (cl-incf yt) (when passed (cl-incf yp)))))
    (list :young-total yt :young-passed yp
          :young-rate (and (> yt 0) (/ (float yp) yt))
          :mature-total mt :mature-passed mp
          :mature-rate (and (> mt 0) (/ (float mp) mt)))))
```

- [x] **Step 4: Run — must pass**
- [x] **Step 5: Commit**
```bash
git add lisp/emacs-anki-stats-native.el test/emacs-anki-stats-native-test.el
git commit -m "feat(stats): report young and mature retention from the review log"
```

## Task 2: A day histogram, and a terminal heatmap over it

**Done** (`aea8f02`).

**Files:** Modify `lisp/emacs-anki-stats-native.el`; create `lisp/emacs-anki-heatmap.el` and its test.

- [x] **Step 1: Write the failing tests** — `emacs-anki-stats--daily` buckets review
      timestamps into local days and returns a dense range with zero-filled gaps
      (a missing day is a real zero, unlike an empty period); `emacs-anki-heatmap--row`
      maps counts to block characters and returns the legend that explains the mapping,
      per `renders-in-terminal`.
- [x] **Step 2: Run — must fail**
- [x] **Step 3: Implement** the bucketing and the block renderer.
- [x] **Step 4: Run — must pass**
- [x] **Step 5: Commit** `feat(stats): render review history as a terminal heatmap`

## Task 3: Configurable browser columns

**Done** (`a690309`). `emacs-anki-browser-columns` holds the column ids; the
default is the table that existed before. Both backends' `browser_search` was
widened with lapses, interval, ease and reps.

- [x] **Step 1: Write the failing tests** — a defcustom listing column ids produces the
      matching `tabulated-list-format`; sorting a numeric column orders numerically, not
      lexically; a configured column the backend cannot supply is named to the user.
- [x] **Step 2: Run — must fail**
- [x] **Step 3: Implement** the column registry and widen `browser_search` results with
      lapses, interval, ease and reps.
- [x] **Step 4: Run — must pass**
- [x] **Step 5: Commit** `feat(browser): make the columns configurable`

## Task 4: Speed focus timer

- [ ] Tests: with no limit configured, study behaves exactly as before (the
      `stays-out-of-the-way` rule); with a limit, the warning fires before the action.
      Use a stubbed clock, not real sleeps.
- [ ] Implement with `run-at-time`, cancelling on card change and on session end.
- [ ] Commit `feat(study): optional per-card time limit`

## Task 5: FSRS surface, honest about ownership

- [ ] Tests: under `anki-native`, parameters come from the collection; under a backend
      that does not own them, the user is told which one does rather than shown defaults
      that are not in effect.
- [ ] Implement over `deck_config`.
- [ ] Commit `feat(sched): expose FSRS parameters where the backend owns them`

## Task 6: Query builder

- [ ] Tests: a query built through the builder is accepted by the browser unchanged; an
      existing query opened and left unedited comes back identical.
- [ ] Implement as a transient over the existing `?` infrastructure.
- [ ] Commit `feat(search): transient query builder`

## Task 7: AnkiConnect-shaped shim

This one inverts the direction: rather than copying an addon, emacs-anki offers the
endpoint that Yomichan and its relatives already speak, so they no longer need the Anki
GUI running.

- [ ] Tests: a known action is served from the active backend in the expected shape; an
      unknown action is refused **by name** rather than answered with an empty result
      that reads as success; with no address configured the listener binds loopback only.
- [ ] Implement over the existing RPC contract so it is backend-neutral.
- [ ] Commit `feat(connect): serve the AnkiConnect action set locally`

## Task 8: Tag tree sidebar

- [ ] Tests: tags sharing a prefix nest under it; a tag no note uses is distinguishable
      from one in use.
- [ ] Implement reusing the deck table's hierarchy-preserving sort.
- [ ] Commit `feat(tags): hierarchical tag sidebar`

## Task 9: Lookup while reading

- [ ] Tests: a term present in the collection shows its notes without leaving the
      reading buffer; a term absent from the collection says so, which is the answer.
- [ ] Implement with `thing-at-point` over `browser_search`, working on every IR backend.
- [ ] Commit `feat(ir): look up the term at point in the collection`

## Task 10: Incremental cloze reveal

Extends `emacs-anki-ovcloze.el`. The research found the original addon stores the whole
text once per deletion, so a 1,000-word note with 20 deletions becomes 21,000 words.
**Take the interaction model, not the field layout.**

- [ ] Tests: previously revealed deletions stay revealed while the rest stay hidden; the
      note stores its text once whatever the number of deletions.
- [ ] Implement in the existing renderer; no new note type.
- [ ] Commit `feat(cloze): reveal deletions incrementally without duplicating the text`

## Task 11: Memory palace

Reduced deliberately: ordered loci and one-item-per-locus binding are the parts that
make a palace work. Generated imagery and spatial overview are graphical and are
declined here rather than half-rendered.

- [ ] Tests: loci appear in their defined order; binding onto an occupied locus tells the
      user rather than replacing silently.
- [ ] Implement note type and ordering.
- [ ] Commit `feat(palace): ordered loci with explicit binding`

## Task 12: Image Occlusion masks proposed by an LLM

The user asked for this by name, and it is the one requested item that had a
design document but no place in any plan. Recorded here rather than left to be
remembered.

**Spec:** `docs/research/2026-09-13-image-occlusion-llm-design.md` (a full ADR:
backend contract, provider comparison, cost and privacy, fallback, integration
points, config variables, file list).

The design's own conclusion is that the LLM must not be trusted with
coordinates -- OCR finds the boxes, the model decides what is worth hiding --
but it records that judgment as unmeasured. So the first step is the
measurement, not the code.

- [ ] **Step 0 (gate): measure before committing to the design.** 10-20 real
      images from this project's own material, `ocr+llm` against `llm` alone,
      compared by IoU. If the model grounds coordinates better than assumed,
      the ADR's central recommendation is wrong and the design changes before
      anything is built. Record the numbers in the research document.
- [ ] **Prerequisites** named by the ADR, each already a known defect or gap:
      the `display-graphic-p` guard on `image-type-available-p`, and a README
      Image Occlusion section. (The two parsing defects it also lists were
      repaired in `51738a9`.)
- [ ] **Allium first:** `docs/requirements/2026-09-13-image-occlusion-llm.allium`.
      Behaviour that sends a user's images to a third party is exactly the kind
      this project writes a contract for. `emacs-anki-io-llm-enabled` defaults
      to nil and nothing leaves the machine until it is set.
- [ ] Tests with a stub backend, so the whole pipeline -- parsing, clamping,
      normalise round-trip, IoU, area filter, reading-order sort, OCR TSV --
      is verified without a network.
- [ ] Implement `lisp/emacs-anki-io-llm.el` (backend contract + 4 backends) and
      `lisp/emacs-anki-io-review.el` (the proposal review buffer, which the
      OCR-only strategy needs too).
- [ ] Commit `feat(io): propose occlusion masks, with the user approving each`

**Not started.** The gate above is deliberate: building on an unmeasured
assumption is how the read-parity error happened.

## Declined, with reasons

| Candidate | Why not |
|---|---|
| Reviewer beautification | Styles a Qt webview this program does not render. |
| Gamification | Adds a scoring layer over scheduling without improving scheduling. |
| Shortcut and toolbar addons | Their content is a key binding; this project already has the binding. |
| Cranky (memory palace) | Its README states cards are sent to a remote service. Wrong trade for a local-first program. |
| Contanki (controller) | Polls `navigator.getGamepads()` inside Anki's webview. Emacs has no webview. The same result comes from a `uinput` remapper preset, which is configuration, not code. |

## Review gates

After Tasks 2, 6 and 9: full suite, byte-compile, and a check that no task added a
second implementation of an existing capability (`absorbed-not-copied`).

## Known gaps

- MindMap is not planned. The research sized it at 1,230–1,720 lines and found it
  overlaps the IR dashboard heavily, which was stabilised only recently. It needs its
  own contract before anyone touches the dashboard.
- Learn Texts resolved to Yomisama, an Anki Qt5-only addon, and the research flagged
  that the request may have meant verbatim memorisation instead — which would be an
  extension of the existing LPCG module, not a new one. Confirm intent before planning.
