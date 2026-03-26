# Image Occlusion Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add Image Occlusion support to emacs-anki with dual-format (Built-in IO + IOE) card creation, SVG-based mask editing, and composited study rendering.

**Architecture:** Two new Elisp modules (`emacs-anki-image-occlusion.el` for core logic, `emacs-anki-io-editor.el` for interactive mask editing) plus a new bridge RPC (`media_write_batch`). Both plug into the existing style-module pattern used by ovcloze/overlapper/lpcg.

**Tech Stack:** Emacs Lisp (SVG DOM via `dom.el`, `create-image` with SVG type, overlay-based editor), Python (bridge RPC extension), ERT (unit tests)

**Spec:** `docs/superpowers/specs/2026-03-26-image-occlusion-design.md`

---

## File Structure

| File | Responsibility |
|------|---------------|
| `lisp/emacs-anki-image-occlusion.el` (create) | Configuration, data model, format conversion (IOE/built-in), note type specs, SVG compositing for study rendering, org integration, card creation orchestration |
| `lisp/emacs-anki-io-editor.el` (create) | Interactive mask editor: SVG canvas, mouse tools (rect/ellipse/path/select), undo/redo, coordinate transforms |
| `scripts/emacs_anki_bridge.py` (modify ~1660) | Add `media_write_batch` RPC |
| `lisp/emacs-anki.el` (modify: lines 5938-5945, 6338-6343, 6345-6353, 6373-6388, 6381-6390, 3192-3225, 7293-7296) | Integration: style dispatch, note type spec routing, study rendering, require |
| `test/emacs-anki-test.el` (modify) | Unit tests for all new functionality |
| `test/test_bridge.py` (modify) | Bridge RPC tests for `media_write_batch` |

---

### Task 1: Bridge RPC — `media_write_batch`

**Files:**
- Modify: `scripts/emacs_anki_bridge.py:1660` (after `media_export`)
- Test: `test/test_bridge.py`

- [ ] **Step 1: Write test for `media_write_batch`**

Add to `test/test_bridge.py`:

```python
def test_media_write_batch_saves_files(bridge, tmp_path):
    """media_write_batch writes files to collection.media/."""
    result = bridge.media_write_batch({
        "files": [
            {"name": "test-mask.svg", "data": "<svg></svg>"},
            {"name": "test-mask2.svg", "data": "<svg>content</svg>"},
        ]
    })
    assert result["written"] == 2
    media_dir = Path(str(bridge._col_obj().media.dir()))
    assert (media_dir / "test-mask.svg").read_text() == "<svg></svg>"
    assert (media_dir / "test-mask2.svg").read_text() == "<svg>content</svg>"


def test_media_write_batch_rejects_path_traversal(bridge):
    """media_write_batch rejects filenames with path separators."""
    with pytest.raises(ValueError, match="path separator"):
        bridge.media_write_batch({
            "files": [{"name": "../evil.svg", "data": "bad"}]
        })
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd /home/timlee/.config/doom/lisp/emacs-anki/.claude/worktrees/modular-pondering-babbage && python -m pytest test/test_bridge.py -k media_write_batch -v`
Expected: FAIL (method not defined)

- [ ] **Step 3: Implement `media_write_batch`**

Add to `scripts/emacs_anki_bridge.py` after the `media_export` method (~line 1660):

```python
def media_write_batch(self, args: dict[str, Any]) -> dict[str, Any]:
    files = args.get("files", [])
    if not files:
        raise ValueError("files list is required and must not be empty")

    col = self._col_obj()
    media_dir = Path(str(col.media.dir()))
    written = 0

    for entry in files:
        name = str(entry.get("name", "")).strip()
        data = str(entry.get("data", ""))
        if not name:
            raise ValueError("each file entry requires a 'name'")
        if os.path.basename(name) != name:
            raise ValueError(f"filename must not include path separators: {name}")
        dest = media_dir / name
        col.media.write_data(name, data.encode("utf-8"))
        written += 1

    return {"written": written}
```

Also register it in the dispatch if-chain in the `dispatch()` method (~line 1996, after `media_export`):

```python
        if api == "media_write_batch":
            return self.media_write_batch(args)
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd /home/timlee/.config/doom/lisp/emacs-anki/.claude/worktrees/modular-pondering-babbage && python -m pytest test/test_bridge.py -k media_write_batch -v`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add scripts/emacs_anki_bridge.py test/test_bridge.py
git commit -m "feat: add media_write_batch bridge RPC for bulk SVG writes"
```

---

### Task 2: Data Model & Configuration (`emacs-anki-image-occlusion.el` scaffold)

**Files:**
- Create: `lisp/emacs-anki-image-occlusion.el`
- Test: `test/emacs-anki-test.el`

- [ ] **Step 1: Write tests for mask data model helpers**

Add to `test/emacs-anki-test.el`:

```elisp
(ert-deftest emacs-anki-io-make-mask-set-creates-structure ()
  (let ((masks '((:id 1 :type rect :x 10 :y 20 :width 100 :height 50))))
    (let ((result (emacs-anki-io--make-mask-set
                   :image-file "/tmp/test.png"
                   :image-width 800
                   :image-height 600
                   :mode "ao"
                   :masks masks)))
      (should (plist-get result :uuid))
      (should (equal (plist-get result :image-file) "/tmp/test.png"))
      (should (equal (plist-get result :image-width) 800))
      (should (equal (plist-get result :mode) "ao"))
      (should (equal (length (plist-get result :masks)) 1)))))

(ert-deftest emacs-anki-io-mask-area-filters-tiny-shapes ()
  (let ((big '(:id 1 :type rect :x 0 :y 0 :width 100 :height 100))
        (tiny '(:id 2 :type rect :x 0 :y 0 :width 0.01 :height 0.01)))
    (should (emacs-anki-io--mask-significant-p big 1000 1000))
    (should-not (emacs-anki-io--mask-significant-p tiny 1000 1000))))
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd /home/timlee/.config/doom/lisp/emacs-anki/.claude/worktrees/modular-pondering-babbage && emacs --batch -l test/emacs-anki-test.el -f ert-run-tests-batch-and-exit 2>&1 | grep -E 'io-make-mask|io-mask-area'`
Expected: FAIL

- [ ] **Step 3: Create module scaffold with data model and config**

Create `lisp/emacs-anki-image-occlusion.el`:

```elisp
;;; emacs-anki-image-occlusion.el --- Image Occlusion support -*- lexical-binding: t; -*-

;; Author: emacs-anki contributors

(require 'cl-lib)
(require 'subr-x)
(require 'dom)

(declare-function emacs-anki--media-dir "emacs-anki" ())
(declare-function emacs-anki--media-file-path "emacs-anki" (filename))
(declare-function emacs-anki--media-base-url "emacs-anki" ())
(declare-function emacs-anki--rpc "emacs-anki" (method &optional args timeout))
(declare-function emacs-anki-io-editor-open "emacs-anki-io-editor"
  (image-path &optional masks mode callback))

;; Configuration

(defcustom emacs-anki-io-default-format 'builtin
  "IO card creation format."
  :type '(choice (const builtin) (const ioe))
  :group 'emacs-anki)

(defcustom emacs-anki-io-default-mode "ao"
  "IO card generation mode."
  :type '(choice (const "ao") (const "oa"))
  :group 'emacs-anki)

(defcustom emacs-anki-io-mask-fill "#FFEBA2"
  "Default mask fill color."
  :type 'string
  :group 'emacs-anki)

(defcustom emacs-anki-io-question-fill "#FF7E7E"
  "Question target mask fill color."
  :type 'string
  :group 'emacs-anki)

(defcustom emacs-anki-io-stroke-color "#2D2D2D"
  "Mask stroke color."
  :type 'string
  :group 'emacs-anki)

(defcustom emacs-anki-io-stroke-width 3
  "Mask stroke width in pixels."
  :type 'integer
  :group 'emacs-anki)

;; Data model

(cl-defun emacs-anki-io--make-mask-set (&key image-file image-width image-height mode masks)
  "Create an internal mask set structure."
  (let ((uuid (secure-hash 'md5 (format "%s%s%s" (emacs-pid) (current-time) (random)))))
    (list :uuid uuid
          :image-file image-file
          :image-width image-width
          :image-height image-height
          :mode (or mode emacs-anki-io-default-mode)
          :masks masks)))

(defun emacs-anki-io--mask-significant-p (mask canvas-width canvas-height)
  "Return non-nil if MASK area exceeds 0.01% of canvas."
  (let* ((canvas-area (* canvas-width canvas-height))
         (threshold (* canvas-area 0.0001))
         (mask-area
          (pcase (plist-get mask :type)
            ('rect (* (or (plist-get mask :width) 0)
                      (or (plist-get mask :height) 0)))
            ('ellipse (* float-pi
                        (or (plist-get mask :rx) 0)
                        (or (plist-get mask :ry) 0)))
            (_ threshold))))  ; paths and groups pass by default
    (> mask-area threshold)))

(provide 'emacs-anki-image-occlusion)
;;; emacs-anki-image-occlusion.el ends here
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd /home/timlee/.config/doom/lisp/emacs-anki/.claude/worktrees/modular-pondering-babbage && emacs --batch -l test/emacs-anki-test.el -f ert-run-tests-batch-and-exit 2>&1 | grep -E 'io-make-mask|io-mask-area'`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-image-occlusion.el test/emacs-anki-test.el
git commit -m "feat: scaffold emacs-anki-image-occlusion with data model and config"
```

---

### Task 3: IOE Format Parser (`parse-ioe-svg`)

**Files:**
- Modify: `lisp/emacs-anki-image-occlusion.el`
- Test: `test/emacs-anki-test.el`

- [ ] **Step 1: Write tests for IOE SVG parsing**

```elisp
(ert-deftest emacs-anki-io-parse-ioe-svg-extracts-rects ()
  (let* ((svg "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1449\" height=\"674\">
 <g><title>Labels</title></g>
 <g><title>Masks</title>
  <rect id=\"abc123-ao-1\" height=\"123\" width=\"217\" y=\"14\" x=\"240\" stroke=\"#2D2D2D\" fill=\"#FFEBA2\"/>
  <rect id=\"abc123-ao-2\" height=\"114\" width=\"135\" y=\"20\" x=\"490\" stroke=\"#2D2D2D\" fill=\"#FFEBA2\"/>
 </g></svg>")
         (result (emacs-anki-io--parse-ioe-svg svg)))
    (should (equal (plist-get result :mode) "ao"))
    (should (equal (plist-get result :uuid) "abc123"))
    (should (equal (length (plist-get result :masks)) 2))
    (let ((m1 (car (plist-get result :masks))))
      (should (equal (plist-get m1 :type) 'rect))
      (should (equal (plist-get m1 :x) 240.0))
      (should (equal (plist-get m1 :id) 1)))))

(ert-deftest emacs-anki-io-parse-ioe-svg-extracts-ellipses ()
  (let* ((svg "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"800\" height=\"600\">
 <g><title>Labels</title></g>
 <g><title>Masks</title>
  <ellipse id=\"def456-oa-1\" cx=\"400\" cy=\"300\" rx=\"80\" ry=\"40\" fill=\"#FFEBA2\"/>
 </g></svg>")
         (result (emacs-anki-io--parse-ioe-svg svg)))
    (should (equal (plist-get result :mode) "oa"))
    (let ((m1 (car (plist-get result :masks))))
      (should (equal (plist-get m1 :type) 'ellipse))
      (should (equal (plist-get m1 :cx) 400.0)))))
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd /home/timlee/.config/doom/lisp/emacs-anki/.claude/worktrees/modular-pondering-babbage && emacs --batch -l test/emacs-anki-test.el -f ert-run-tests-batch-and-exit 2>&1 | grep 'parse-ioe'`
Expected: FAIL

- [ ] **Step 3: Implement IOE SVG parser**

Add to `lisp/emacs-anki-image-occlusion.el` before `(provide ...)`:

```elisp
(defun emacs-anki-io--parse-ioe-svg (svg-string)
  "Parse IOE Original SVG string into internal mask representation.
Returns plist (:uuid :mode :image-width :image-height :masks)."
  (let* ((dom (with-temp-buffer
                (insert svg-string)
                (libxml-parse-xml-region (point-min) (point-max))))
         (width (string-to-number (or (dom-attr dom 'width) "0")))
         (height (string-to-number (or (dom-attr dom 'height) "0")))
         (groups (dom-by-tag dom 'g))
         (masks-group (car (last groups)))
         (children (dom-children masks-group))
         uuid mode masks)
    (dolist (child children)
      (when (and (listp child) (not (eq (dom-tag child) 'title)))
        (let* ((id-str (or (dom-attr child 'id) ""))
               (parts (and (not (string-empty-p id-str))
                           (split-string id-str "-"))))
          (when (and parts (>= (length parts) 3))
            (unless uuid
              (setq uuid (nth 0 parts))
              (setq mode (nth 1 parts)))
            (let* ((ordinal (string-to-number (nth 2 parts)))
                   (tag (dom-tag child))
                   (mask (emacs-anki-io--parse-svg-element child tag ordinal)))
              (when mask (push mask masks)))))))
    (list :uuid (or uuid "")
          :mode (or mode "ao")
          :image-width width
          :image-height height
          :masks (nreverse masks))))

(defun emacs-anki-io--parse-svg-element (node tag ordinal)
  "Parse a single SVG element NODE into a mask plist."
  (pcase tag
    ('rect
     (list :id ordinal :type 'rect
           :x (string-to-number (or (dom-attr node 'x) "0"))
           :y (string-to-number (or (dom-attr node 'y) "0"))
           :width (string-to-number (or (dom-attr node 'width) "0"))
           :height (string-to-number (or (dom-attr node 'height) "0"))))
    ('ellipse
     (list :id ordinal :type 'ellipse
           :cx (string-to-number (or (dom-attr node 'cx) "0"))
           :cy (string-to-number (or (dom-attr node 'cy) "0"))
           :rx (string-to-number (or (dom-attr node 'rx) "0"))
           :ry (string-to-number (or (dom-attr node 'ry) "0"))))
    ('path
     (list :id ordinal :type 'path
           :d (or (dom-attr node 'd) "")))
    ('g
     (let (children)
       (dolist (c (dom-children node))
         (when (listp c)
           (let ((parsed (emacs-anki-io--parse-svg-element c (dom-tag c) 0)))
             (when parsed (push parsed children)))))
       (list :id ordinal :type 'group
             :children (nreverse children))))))
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd /home/timlee/.config/doom/lisp/emacs-anki/.claude/worktrees/modular-pondering-babbage && emacs --batch -l test/emacs-anki-test.el -f ert-run-tests-batch-and-exit 2>&1 | grep 'parse-ioe'`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-image-occlusion.el test/emacs-anki-test.el
git commit -m "feat: add IOE SVG parser for Image Occlusion masks"
```

---

### Task 4: Built-in IO Format Parser (`parse-builtin-cloze`)

**Files:**
- Modify: `lisp/emacs-anki-image-occlusion.el`
- Test: `test/emacs-anki-test.el`

- [ ] **Step 1: Write tests for built-in IO cloze parsing**

```elisp
(ert-deftest emacs-anki-io-parse-builtin-cloze-extracts-rects ()
  (let* ((cloze "{{c1::image-occlusion:rect:left=240.8:top=14.2:width=217.6:height=123.5:fill=#ffeba2}}{{c2::image-occlusion:rect:left=490:top=20:width=135:height=114:fill=#ffeba2}}")
         (result (emacs-anki-io--parse-builtin-cloze cloze)))
    (should (equal (length result) 2))
    (let ((m1 (car result)))
      (should (equal (plist-get m1 :type) 'rect))
      (should (equal (plist-get m1 :x) 240.8))
      (should (equal (plist-get m1 :id) 1)))))

(ert-deftest emacs-anki-io-parse-builtin-cloze-detects-oa-mode ()
  (let* ((cloze "{{c1::image-occlusion:rect:left=10:top=20:width=100:height=50:fill=#ffeba2:hideinactive=0}}")
         (result (emacs-anki-io--parse-builtin-cloze cloze)))
    (should (equal (length result) 1))
    (should (equal (plist-get (car result) :hideinactive) 0))))

(ert-deftest emacs-anki-io-parse-builtin-cloze-handles-ellipse ()
  (let* ((cloze "{{c1::image-occlusion:ellipse:left=100:top=200:width=160:height=80:fill=#ffeba2}}")
         (result (emacs-anki-io--parse-builtin-cloze cloze)))
    (let ((m1 (car result)))
      (should (equal (plist-get m1 :type) 'ellipse))
      (should (equal (plist-get m1 :cx) 180.0))
      (should (equal (plist-get m1 :rx) 80.0)))))
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd /home/timlee/.config/doom/lisp/emacs-anki/.claude/worktrees/modular-pondering-babbage && emacs --batch -l test/emacs-anki-test.el -f ert-run-tests-batch-and-exit 2>&1 | grep 'parse-builtin'`
Expected: FAIL

- [ ] **Step 3: Implement built-in IO cloze parser**

Add to `lisp/emacs-anki-image-occlusion.el`:

```elisp
(defun emacs-anki-io--parse-builtin-cloze (cloze-string)
  "Parse Anki built-in IO cloze text into a list of mask plists.
Each cloze like {{cN::image-occlusion:TYPE:KEY=VAL:...}} becomes a mask."
  (let (masks)
    (with-temp-buffer
      (insert (or cloze-string ""))
      (goto-char (point-min))
      (while (re-search-forward
              "{{c\\([0-9]+\\)::image-occlusion:\\([^}]+\\)}}" nil t)
        (let* ((ordinal (string-to-number (match-string 1)))
               (body (match-string 2))
               (parts (split-string body ":"))
               (shape-type (intern (car parts)))
               (props (cdr parts))
               (kv (make-hash-table :test 'equal)))
          (dolist (p props)
            (when (string-match "\\`\\([^=]+\\)=\\(.+\\)\\'" p)
              (puthash (match-string 1 p) (match-string 2 p) kv)))
          (let ((left (string-to-number (or (gethash "left" kv) "0")))
                (top (string-to-number (or (gethash "top" kv) "0")))
                (w (string-to-number (or (gethash "width" kv) "0")))
                (h (string-to-number (or (gethash "height" kv) "0")))
                (hi (gethash "hideinactive" kv)))
            (push
             (pcase shape-type
               ('rect (append (list :id ordinal :type 'rect
                                    :x left :y top :width w :height h)
                              (when hi (list :hideinactive (string-to-number hi)))))
               ('ellipse (append (list :id ordinal :type 'ellipse
                                       :cx (+ left (/ w 2.0))
                                       :cy (+ top (/ h 2.0))
                                       :rx (/ w 2.0)
                                       :ry (/ h 2.0))
                                 (when hi (list :hideinactive (string-to-number hi)))))
               (_ (list :id ordinal :type shape-type
                        :x left :y top :width w :height h)))
             masks)))))
    (nreverse masks)))
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd /home/timlee/.config/doom/lisp/emacs-anki/.claude/worktrees/modular-pondering-babbage && emacs --batch -l test/emacs-anki-test.el -f ert-run-tests-batch-and-exit 2>&1 | grep 'parse-builtin'`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-image-occlusion.el test/emacs-anki-test.el
git commit -m "feat: add built-in IO cloze parser for Image Occlusion"
```

---

### Task 5: IOE SVG Generator (`generate-mask-svgs`)

**Files:**
- Modify: `lisp/emacs-anki-image-occlusion.el`
- Test: `test/emacs-anki-test.el`

- [ ] **Step 1: Write tests for IOE SVG generation (ao mode)**

```elisp
(ert-deftest emacs-anki-io-generate-mask-svgs-ao-mode ()
  (let* ((masks '((:id 1 :type rect :x 10 :y 20 :width 100 :height 50)
                  (:id 2 :type rect :x 200 :y 30 :width 80 :height 40)))
         (result (emacs-anki-io--generate-mask-svgs masks "ao" "test123" 800 600)))
    ;; Should generate data for 2 masks + 1 original
    (should (equal (length result) 2))
    ;; Original SVG should have both masks
    (let ((orig (plist-get (cdr (car result)) :original)))
      (should (string-match-p "test123-ao-1" orig))
      (should (string-match-p "test123-ao-2" orig)))
    ;; Question SVG for mask 1: mask 1 = red, mask 2 = yellow
    (let ((q1 (plist-get (cdr (car result)) :question)))
      (should (string-match-p "#FF7E7E" q1))
      (should (string-match-p "#FFEBA2" q1)))
    ;; Answer SVG for mask 1: mask 1 removed, mask 2 present
    (let ((a1 (plist-get (cdr (car result)) :answer)))
      (should-not (string-match-p "test123-ao-1" a1))
      (should (string-match-p "test123-ao-2" a1)))))

(ert-deftest emacs-anki-io-generate-mask-svgs-oa-mode ()
  (let* ((masks '((:id 1 :type rect :x 10 :y 20 :width 100 :height 50)
                  (:id 2 :type rect :x 200 :y 30 :width 80 :height 40)))
         (result (emacs-anki-io--generate-mask-svgs masks "oa" "test456" 800 600)))
    ;; Question SVG for mask 1: only mask 1 (red), mask 2 removed
    (let ((q1 (plist-get (cdr (car result)) :question)))
      (should (string-match-p "#FF7E7E" q1))
      (should-not (string-match-p "test456-oa-2" q1)))
    ;; Answer SVG for mask 1: all masks removed (empty masks group)
    (let ((a1 (plist-get (cdr (car result)) :answer)))
      (should-not (string-match-p "test456-oa-1" a1))
      (should-not (string-match-p "test456-oa-2" a1)))))
```

- [ ] **Step 2: Run tests to verify they fail**

- [ ] **Step 3: Implement SVG mask generator**

Add to `lisp/emacs-anki-image-occlusion.el`:

```elisp
(defun emacs-anki-io--mask-to-svg-element (mask uuid mode idx &optional fill)
  "Convert internal mask plist to SVG element string.
IDX is 1-based. FILL overrides the default mask fill color."
  (let ((id (format "%s-%s-%d" uuid mode idx))
        (f (or fill emacs-anki-io-mask-fill))
        (stroke emacs-anki-io-stroke-color)
        (sw emacs-anki-io-stroke-width))
    (pcase (plist-get mask :type)
      ('rect
       (format "  <rect id=\"%s\" x=\"%s\" y=\"%s\" width=\"%s\" height=\"%s\" fill=\"%s\" stroke=\"%s\" stroke-width=\"%d\"/>"
               id (plist-get mask :x) (plist-get mask :y)
               (plist-get mask :width) (plist-get mask :height) f stroke sw))
      ('ellipse
       (format "  <ellipse id=\"%s\" cx=\"%s\" cy=\"%s\" rx=\"%s\" ry=\"%s\" fill=\"%s\" stroke=\"%s\" stroke-width=\"%d\"/>"
               id (plist-get mask :cx) (plist-get mask :cy)
               (plist-get mask :rx) (plist-get mask :ry) f stroke sw))
      ('path
       (format "  <path id=\"%s\" d=\"%s\" fill=\"%s\" stroke=\"%s\" stroke-width=\"%d\"/>"
               id (plist-get mask :d) f stroke sw))
      ('group
       (let ((children-svg
              (mapconcat (lambda (c)
                           (emacs-anki-io--mask-to-svg-element c uuid mode idx fill))
                         (plist-get mask :children) "\n")))
         (format "  <g id=\"%s\">\n%s\n  </g>" id children-svg))))))

(defun emacs-anki-io--wrap-svg (width height body)
  "Wrap BODY elements in an SVG root with IOE comment."
  (format "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"%d\">\n <!-- Created with emacs-anki Image Occlusion -->\n <g>\n  <title>Labels</title>\n </g>\n <g>\n  <title>Masks</title>\n%s\n </g>\n</svg>"
          width height body))

(defun emacs-anki-io--generate-mask-svgs (masks mode uuid width height)
  "Generate IOE O/Q/A SVG data for each mask.
Returns alist ((idx . (:original str :question str :answer str)) ...)."
  (let* ((n (length masks))
         (original-body
          (mapconcat
           (lambda (pair)
             (emacs-anki-io--mask-to-svg-element
              (cdr pair) uuid mode (car pair)))
           (cl-mapcar #'cons (number-sequence 1 n) masks)
           "\n"))
         (original-svg (emacs-anki-io--wrap-svg width height original-body))
         result)
    (dotimes (k n)
      (let* ((target-idx (1+ k))
             (q-body
              (mapconcat #'identity
               (delq nil
                (cl-mapcar
                 (lambda (pair)
                   (let ((idx (car pair)) (m (cdr pair)))
                     (if (string= mode "oa")
                         (when (= idx target-idx)
                           (emacs-anki-io--mask-to-svg-element
                            m uuid mode idx emacs-anki-io-question-fill))
                       (emacs-anki-io--mask-to-svg-element
                        m uuid mode idx
                        (if (= idx target-idx)
                            emacs-anki-io-question-fill
                          emacs-anki-io-mask-fill)))))
                 (cl-mapcar #'cons (number-sequence 1 n) masks)))
               "\n"))
             (a-body
              (mapconcat #'identity
               (delq nil
                (cl-mapcar
                 (lambda (pair)
                   (let ((idx (car pair)) (m (cdr pair)))
                     (if (string= mode "oa")
                         nil
                       (unless (= idx target-idx)
                         (emacs-anki-io--mask-to-svg-element
                          m uuid mode idx)))))
                 (cl-mapcar #'cons (number-sequence 1 n) masks)))
               "\n")))
        (push (cons target-idx
                    (list :original original-svg
                          :question (emacs-anki-io--wrap-svg width height q-body)
                          :answer (emacs-anki-io--wrap-svg width height a-body)))
              result)))
    (nreverse result)))
```

- [ ] **Step 4: Run tests to verify they pass**

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-image-occlusion.el test/emacs-anki-test.el
git commit -m "feat: add IOE SVG mask generator with ao/oa modes"
```

---

### Task 6: Built-in IO Cloze Generator (`generate-builtin-cloze`)

**Files:**
- Modify: `lisp/emacs-anki-image-occlusion.el`
- Test: `test/emacs-anki-test.el`

- [ ] **Step 1: Write tests for built-in IO cloze generation**

```elisp
(ert-deftest emacs-anki-io-generate-builtin-cloze-ao-mode ()
  (let* ((masks '((:id 1 :type rect :x 240.8 :y 14.2 :width 217.6 :height 123.5)
                  (:id 2 :type ellipse :cx 500 :cy 400 :rx 80 :ry 40)))
         (result (emacs-anki-io--generate-builtin-cloze masks "ao")))
    (should (string-match-p "{{c1::image-occlusion:rect:" result))
    (should (string-match-p "{{c2::image-occlusion:ellipse:" result))
    (should-not (string-match-p "hideinactive" result))))

(ert-deftest emacs-anki-io-generate-builtin-cloze-oa-mode ()
  (let* ((masks '((:id 1 :type rect :x 10 :y 20 :width 100 :height 50)))
         (result (emacs-anki-io--generate-builtin-cloze masks "oa")))
    (should (string-match-p "hideinactive=0" result))))
```

- [ ] **Step 2: Run tests to verify they fail**

- [ ] **Step 3: Implement built-in IO cloze generator**

```elisp
(defun emacs-anki-io--generate-builtin-cloze (masks mode)
  "Generate Anki built-in IO cloze text from mask list.
MODE is \"ao\" or \"oa\"."
  (let ((parts nil)
        (idx 0))
    (dolist (mask masks)
      (cl-incf idx)
      (let* ((type (plist-get mask :type))
             (type-str (symbol-name type))
             (props
              (pcase type
                ('rect (format "left=%s:top=%s:width=%s:height=%s"
                               (plist-get mask :x) (plist-get mask :y)
                               (plist-get mask :width) (plist-get mask :height)))
                ('ellipse
                 (let ((cx (plist-get mask :cx)) (cy (plist-get mask :cy))
                       (rx (plist-get mask :rx)) (ry (plist-get mask :ry)))
                   (format "left=%s:top=%s:width=%s:height=%s"
                           (- cx rx) (- cy ry) (* 2 rx) (* 2 ry))))
                ('path (format "d=%s" (plist-get mask :d)))
                (_ "")))
             (fill (format "fill=%s" emacs-anki-io-mask-fill))
             (hi (if (string= mode "oa") ":hideinactive=0" "")))
        (push (format "{{c%d::image-occlusion:%s:%s:%s%s}}"
                      idx type-str props fill hi)
              parts)))
    (mapconcat #'identity (nreverse parts) "")))
```

- [ ] **Step 4: Run tests to verify they pass**

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-image-occlusion.el test/emacs-anki-test.el
git commit -m "feat: add built-in IO cloze text generator"
```

---

### Task 7: Note Type Specs

**Files:**
- Modify: `lisp/emacs-anki-image-occlusion.el`
- Test: `test/emacs-anki-test.el`

- [ ] **Step 1: Write tests for note type spec generation**

```elisp
(ert-deftest emacs-anki-io-note-type-spec-builtin ()
  (let ((spec (emacs-anki-io-note-type-spec 'builtin)))
    (should (equal (alist-get 'name spec) "Image Occlusion"))
    (should (member "Occlusion" (alist-get 'fields spec)))
    (should (member "Image" (alist-get 'fields spec)))))

(ert-deftest emacs-anki-io-note-type-spec-ioe ()
  (let ((spec (emacs-anki-io-note-type-spec 'ioe)))
    (should (equal (alist-get 'name spec) "Image Occlusion Enhanced"))
    (should (member "Question Mask" (alist-get 'fields spec)))
    (should (member "Answer Mask" (alist-get 'fields spec)))
    (should (equal (length (alist-get 'fields spec)) 11))))
```

- [ ] **Step 2: Run tests to verify they fail**

- [ ] **Step 3: Implement note type spec functions**

Add IOE front/back template constants and CSS, then the spec function. Use the actual IOE templates from the user's Anki DB (decoded in research). The built-in IO spec uses Anki's native note type fields.

```elisp
(defconst emacs-anki-io-ioe-front-template
  (concat "{{#Image}}\n"
          "<div id=\"io-header\">{{Header}}</div>\n"
          "<div id=\"io-wrapper\">\n"
          "  <div id=\"io-overlay\">{{Question Mask}}</div>\n"
          "  <div id=\"io-original\">{{Image}}</div>\n"
          "</div>\n"
          "<div id=\"io-footer\">{{Footer}}</div>\n"
          "{{/Image}}"))

;; ... (back template, CSS constants, spec function)

(defun emacs-anki-io-note-type-spec (&optional format name)
  "Return note type spec for Image Occlusion.
FORMAT is \\='builtin (default) or \\='ioe."
  (let ((fmt (or format emacs-anki-io-default-format)))
    (pcase fmt
      ('ioe ...)
      (_ ...))))
```

- [ ] **Step 4: Run tests to verify they pass**

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-image-occlusion.el test/emacs-anki-test.el
git commit -m "feat: add Image Occlusion note type specs for both formats"
```

---

### Task 8: SVG Compositing for Study Rendering

**Files:**
- Modify: `lisp/emacs-anki-image-occlusion.el`
- Test: `test/emacs-anki-test.el`

- [ ] **Step 1: Write tests for SVG compositing**

```elisp
(ert-deftest emacs-anki-io-composite-svg-question-ao ()
  (let* ((masks '((:id 1 :type rect :x 10 :y 20 :width 100 :height 50)
                  (:id 2 :type rect :x 200 :y 30 :width 80 :height 40)))
         (svg (emacs-anki-io--composite-svg
               "/tmp/test.png" 800 600 masks "ao" 1 nil)))
    ;; Should contain image reference
    (should (string-match-p "file:///tmp/test.png" svg))
    ;; Target mask in red
    (should (string-match-p "#FF7E7E" svg))
    ;; Other mask in yellow
    (should (string-match-p "#FFEBA2" svg))))

(ert-deftest emacs-anki-io-composite-svg-answer-ao ()
  (let* ((masks '((:id 1 :type rect :x 10 :y 20 :width 100 :height 50)
                  (:id 2 :type rect :x 200 :y 30 :width 80 :height 40)))
         (svg (emacs-anki-io--composite-svg
               "/tmp/test.png" 800 600 masks "ao" 1 t)))
    ;; Target mask removed on answer side
    (should-not (string-match-p "x=\"10\"" svg))
    ;; Other mask retained
    (should (string-match-p "x=\"200\"" svg))))
```

- [ ] **Step 2: Run tests to verify they fail**

- [ ] **Step 3: Implement SVG compositing function**

```elisp
(defun emacs-anki-io--composite-svg (image-path width height masks mode target-idx is-back)
  "Composite original image + masks into a single SVG string.
IMAGE-PATH is the absolute path to the original image.
TARGET-IDX is the 1-based index of the questioned mask.
IS-BACK non-nil means answer side."
  (let ((mask-elements
         (cl-loop for mask in masks
                  for idx from 1
                  for include = (emacs-anki-io--include-mask-p mode idx target-idx is-back)
                  for fill = (emacs-anki-io--mask-fill-for mode idx target-idx is-back)
                  when include
                  collect (emacs-anki-io--mask-to-svg-inline mask fill))))
    (format "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"%d\">\n  <image href=\"file://%s\" width=\"%d\" height=\"%d\"/>\n  <g>\n%s\n  </g>\n</svg>"
            width height image-path width height
            (mapconcat #'identity mask-elements "\n"))))

(defun emacs-anki-io--include-mask-p (mode idx target-idx is-back)
  "Return non-nil if mask IDX should be included."
  (pcase mode
    ("ao" (if is-back (not (= idx target-idx)) t))
    ("oa" (if is-back nil (= idx target-idx)))))

(defun emacs-anki-io--mask-fill-for (mode idx target-idx is-back)
  "Return fill color for mask IDX."
  (if (and (= idx target-idx) (not is-back))
      emacs-anki-io-question-fill
    emacs-anki-io-mask-fill))

(defun emacs-anki-io--mask-to-svg-inline (mask fill)
  "Convert mask plist to SVG element string with given FILL."
  (let ((stroke emacs-anki-io-stroke-color)
        (sw emacs-anki-io-stroke-width))
    (pcase (plist-get mask :type)
      ('rect (format "    <rect x=\"%s\" y=\"%s\" width=\"%s\" height=\"%s\" fill=\"%s\" stroke=\"%s\" stroke-width=\"%d\"/>"
                     (plist-get mask :x) (plist-get mask :y)
                     (plist-get mask :width) (plist-get mask :height)
                     fill stroke sw))
      ('ellipse (format "    <ellipse cx=\"%s\" cy=\"%s\" rx=\"%s\" ry=\"%s\" fill=\"%s\" stroke=\"%s\" stroke-width=\"%d\"/>"
                        (plist-get mask :cx) (plist-get mask :cy)
                        (plist-get mask :rx) (plist-get mask :ry)
                        fill stroke sw))
      ('path (format "    <path d=\"%s\" fill=\"%s\" stroke=\"%s\" stroke-width=\"%d\"/>"
                     (plist-get mask :d) fill stroke sw))
      ('group
       (let ((children-svg (mapconcat (lambda (c) (emacs-anki-io--mask-to-svg-inline c fill))
                                      (plist-get mask :children) "\n")))
         (format "    <g>\n%s\n    </g>" children-svg))))))
```

- [ ] **Step 4: Run tests to verify they pass**

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-image-occlusion.el test/emacs-anki-test.el
git commit -m "feat: add SVG compositing for IO study rendering"
```

---

### Task 9: Study Rendering Integration (`render-card` + `detect-format`)

**Files:**
- Modify: `lisp/emacs-anki-image-occlusion.el`
- Modify: `lisp/emacs-anki.el:2996-3015,3192-3225,7293-7296`
- Test: `test/emacs-anki-test.el`

- [ ] **Step 1: Write tests for format detection and card rendering dispatch**

```elisp
(ert-deftest emacs-anki-io-detect-format-ioe ()
  (let ((card '((noteType . "Image Occlusion Enhanced")
                (fields . ((ID\ \(hidden\) . "abc-ao-1")
                           (Image . "<img src=\"test.png\"/>"))))))
    (should (equal (emacs-anki-io--detect-format card) 'ioe))))

(ert-deftest emacs-anki-io-detect-format-builtin ()
  (let ((card '((noteType . "Image Occlusion")
                (fields . ((Occlusion . "{{c1::image-occlusion:rect:...}}")
                           (Image . "<img src=\"test.png\"/>"))))))
    (should (equal (emacs-anki-io--detect-format card) 'builtin))))

(ert-deftest emacs-anki-io-family-p-detects-io-cards ()
  (should (emacs-anki-io--family-p '((noteType . "Image Occlusion Enhanced"))))
  (should (emacs-anki-io--family-p '((noteType . "Image Occlusion"))))
  (should-not (emacs-anki-io--family-p '((noteType . "Basic")))))
```

- [ ] **Step 2: Run tests to verify they fail**

- [ ] **Step 3: Implement format detection and family-p**

Add to `lisp/emacs-anki-image-occlusion.el`:

```elisp
(defun emacs-anki-io--family-p (&optional card)
  "Return non-nil if CARD is an Image Occlusion card."
  (let* ((target (or card emacs-anki--study-card))
         (note-type (downcase (format "%s" (or (alist-get 'noteType target nil nil #'equal) "")))))
    (or (string-match-p "image occlusion" note-type)
        (string-match-p "image.occlusion" note-type))))

(defun emacs-anki-io--detect-format (card)
  "Detect whether CARD uses IOE or built-in IO format.
Returns \\='ioe or \\='builtin."
  (let ((note-type (downcase (format "%s" (or (alist-get 'noteType card nil nil #'equal) "")))))
    (if (string-match-p "enhanced" note-type) 'ioe 'builtin)))

(defun emacs-anki-io--render-card (card is-back)
  "Render an Image Occlusion card as composited SVG.
Returns rendered HTML string with SVG image, or nil."
  (let* ((format (emacs-anki-io--detect-format card))
         (fields (alist-get 'fields card nil nil #'equal))
         (image-src (emacs-anki-io--extract-img-src
                     (alist-get "Image" fields nil nil #'equal)))
         (image-path (and image-src (emacs-anki--media-file-path image-src)))
         masks mode target-idx)
    (when (and image-path (file-exists-p image-path))
      (pcase format
        ('ioe
         (let* ((qmask-html (alist-get "Question Mask" fields nil nil #'equal))
                (qmask-src (emacs-anki-io--extract-img-src qmask-html))
                (qmask-path (and qmask-src (emacs-anki--media-file-path qmask-src)))
                (qmask-svg (and qmask-path (file-exists-p qmask-path)
                                (with-temp-buffer
                                  (insert-file-contents qmask-path)
                                  (buffer-string))))
                (parsed (and qmask-svg (emacs-anki-io--parse-ioe-svg qmask-svg))))
           (setq masks (plist-get parsed :masks)
                 mode (plist-get parsed :mode)
                 ;; Target is the mask with qshape fill color
                 target-idx 1)))  ; IOE Q SVGs already have correct visibility
        ('builtin
         (let* ((occlusion (alist-get "Occlusion" fields nil nil #'equal))
                (parsed (emacs-anki-io--parse-builtin-cloze occlusion))
                (card-ord (1+ (or (alist-get 'ord card nil nil #'equal) 0))))
           (setq masks parsed
                 mode (if (plist-get (car parsed) :hideinactive) "oa" "ao")
                 target-idx card-ord))))
      (when masks
        (let* ((dims (image-size (create-image image-path nil nil :max-width 1 :max-height 1) t))
               (width (or (plist-get (emacs-anki-io--parse-ioe-svg
                                      (or "" "")) :image-width)
                          (car dims)))
               (height (or (cdr dims) 600))
               (svg (emacs-anki-io--composite-svg
                     image-path width height masks mode target-idx is-back))
               (max-w (emacs-anki--image-max-width-pixels))
               (img (create-image svg 'svg t :max-width max-w)))
          (with-temp-buffer
            (insert-image img "[Image Occlusion]")
            (buffer-string)))))))

(defun emacs-anki-io--extract-img-src (html)
  "Extract src attribute value from an <img> HTML string."
  (when (and html (string-match "src=[\"']\\([^\"']+\\)[\"']" html))
    (match-string 1 html)))
```

- [ ] **Step 4: Add IO detection to `emacs-anki.el`**

In `lisp/emacs-anki.el`:

At line 3192 in `emacs-anki--study-render-known-template-html`, add IO check before existing cond branches:

```elisp
;; Add near top of function, after existing let* bindings:
(io-from-fields (and (emacs-anki-io--family-p target)
                     (emacs-anki-io--render-card target (eq side 'a))))
```

And add to the cond:

```elisp
(io-from-fields io-from-fields)
```

Also check `emacs-anki--study-answer-only-p` (~line 3547). Built-in IO cards are cloze type so they're handled by existing `emacs-anki--study-cloze-card-p`. For IOE cards (non-cloze), add an `emacs-anki-io--family-p` check so they get correct study answer behavior.

At line 7296, add require:

```elisp
(require 'emacs-anki-image-occlusion)
```

- [ ] **Step 5: Run tests to verify they pass**

- [ ] **Step 6: Commit**

```bash
git add lisp/emacs-anki-image-occlusion.el lisp/emacs-anki.el test/emacs-anki-test.el
git commit -m "feat: integrate IO study rendering with format detection"
```

---

### Task 10: Org Integration (Style Dispatch + Fields)

**Files:**
- Modify: `lisp/emacs-anki-image-occlusion.el`
- Modify: `lisp/emacs-anki.el:5936-5945,6338-6353,6373-6390`
- Test: `test/emacs-anki-test.el`

- [ ] **Step 1: Write tests for org mask block parsing and field generation**

```elisp
(ert-deftest emacs-anki-io-parse-org-masks-block ()
  (let* ((block "((:id 1 :type rect :x 240.8 :y 14.2 :width 217.6 :height 123.5)\n (:id 2 :type ellipse :cx 500 :cy 400 :rx 80 :ry 40 :label \"hint\"))")
         (result (emacs-anki-io--parse-org-masks-block block)))
    (should (equal (length result) 2))
    (should (equal (plist-get (car result) :type) 'rect))
    (should (equal (plist-get (cadr result) :label) "hint"))))
```

- [ ] **Step 2: Run tests to verify they fail**

- [ ] **Step 3: Implement org mask block parser and field generation**

```elisp
(defun emacs-anki-io--parse-org-masks-block (block-text)
  "Parse s-expression masks from org #+begin_io_masks block."
  (car (read-from-string (concat "(" (string-trim block-text) ")"))))

(defun emacs-anki-io--org-subtree-fields (&optional _settings)
  "Generate fields from an IO org heading.
Reads ANKI_IO_IMAGE, ANKI_IO_MODE, ANKI_IO_FORMAT, and #+begin_io_masks block."
  ;; ... reads org properties and mask block, returns field alist
  )
```

- [ ] **Step 4: Add dispatch branches to `emacs-anki.el`**

In `emacs-anki--org-style-from-entry` (line 5938), add before `(_ ...)`:

```elisp
((or "image-occlusion" "io") 'image-occlusion)
```

In `emacs-anki--org-default-note-type-for-style` (line 6338), add:

```elisp
('image-occlusion (if (eq emacs-anki-io-default-format 'ioe)
                      "Image Occlusion Enhanced"
                    "Image Occlusion"))
```

In `emacs-anki--org-note-type-spec-for-style` (line 6345), add:

```elisp
('image-occlusion (emacs-anki-io-note-type-spec emacs-anki-io-default-format note-type))
```

In `emacs-anki--org-subtree-note-spec` (line 6355):

1. In the `style-result` pcase (~line 6373), add:
```elisp
('image-occlusion (emacs-anki-io--org-subtree-fields))
```

2. In the `fields` pcase (~line 6382), add:
```elisp
('image-occlusion (plist-get style-result :fields))
```

3. In the `note-type-spec` conditional (~line 6389), change:
```elisp
;; From:
(and (memq style '(ovcloze overlapper lpcg))
;; To:
(and (memq style '(ovcloze overlapper lpcg image-occlusion))
```

4. Do NOT add `'image-occlusion` to the `overlap-settings` memq (~line 6371) or the cloze-type check (~line 6393).

- [ ] **Step 5: Run tests to verify they pass**

- [ ] **Step 6: Commit**

```bash
git add lisp/emacs-anki-image-occlusion.el lisp/emacs-anki.el test/emacs-anki-test.el
git commit -m "feat: integrate IO org style dispatch and field generation"
```

---

### Task 11: Mask Editor — SVG Canvas & Rendering Core

**Files:**
- Create: `lisp/emacs-anki-io-editor.el`
- Test: `test/emacs-anki-test.el`

- [ ] **Step 1: Write tests for editor SVG DOM construction**

```elisp
(ert-deftest emacs-anki-io-editor-build-svg-creates-canvas ()
  (let* ((masks '((:id 1 :type rect :x 10 :y 20 :width 100 :height 50)))
         (svg-str (emacs-anki-io-editor--build-svg "/tmp/test.png" 800 600 masks nil)))
    (should (string-match-p "<image" svg-str))
    (should (string-match-p "<rect" svg-str))
    (should (string-match-p "id=\"masks\"" svg-str))))
```

- [ ] **Step 2: Run tests to verify they fail**

- [ ] **Step 3: Create editor module with SVG canvas core**

Create `lisp/emacs-anki-io-editor.el` with:
- Major mode `emacs-anki-io-editor-mode`
- SVG DOM construction (background image + masks group + UI group)
- Overlay creation and image display via `create-image 'svg`
- Coordinate transform functions (pixel → SVG, accounting for image scaling)
- `emacs-anki-io-editor--render` function that rebuilds SVG and refreshes overlay
- `emacs-anki-io-editor-open` entry point

```elisp
;;; emacs-anki-io-editor.el --- Image Occlusion mask editor -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'subr-x)

(defvar-local emacs-anki-io-editor--overlay nil)
(defvar-local emacs-anki-io-editor--image-path nil)
(defvar-local emacs-anki-io-editor--image-width nil)
(defvar-local emacs-anki-io-editor--image-height nil)
(defvar-local emacs-anki-io-editor--masks nil)
(defvar-local emacs-anki-io-editor--mode "ao")
(defvar-local emacs-anki-io-editor--current-tool 'rect)
(defvar-local emacs-anki-io-editor--selected nil)
(defvar-local emacs-anki-io-editor--callback nil)
(defvar-local emacs-anki-io-editor--undo-stack nil)
(defvar-local emacs-anki-io-editor--redo-stack nil)
(defvar-local emacs-anki-io-editor--next-id 1)
(defvar-local emacs-anki-io-editor--drag-start nil)
(defvar-local emacs-anki-io-editor--scale 1.0)

;; ... SVG build, render, coordinate transform functions

(provide 'emacs-anki-io-editor)
;;; emacs-anki-io-editor.el ends here
```

- [ ] **Step 4: Run tests to verify they pass**

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-io-editor.el test/emacs-anki-test.el
git commit -m "feat: scaffold IO mask editor with SVG canvas core"
```

---

### Task 12: Mask Editor — Rectangle Tool

**Files:**
- Modify: `lisp/emacs-anki-io-editor.el`
- Test: `test/emacs-anki-test.el`

- [ ] **Step 1: Write test for rectangle creation**

```elisp
(ert-deftest emacs-anki-io-editor-create-rect ()
  (let ((mask (emacs-anki-io-editor--create-shape 'rect 10 20 110 70)))
    (should (equal (plist-get mask :type) 'rect))
    (should (equal (plist-get mask :x) 10))
    (should (equal (plist-get mask :y) 20))
    (should (equal (plist-get mask :width) 100))
    (should (equal (plist-get mask :height) 50))))
```

- [ ] **Step 2: Run tests to verify they fail**

- [ ] **Step 3: Implement rect tool**

Add to `emacs-anki-io-editor.el`:
- `emacs-anki-io-editor--create-shape` — creates mask plist from start/end points
- Mouse event handlers: `down-mouse-1` captures start, `mouse-movement` draws preview rect in UI layer, `mouse-1` up confirms shape and adds to masks list
- Keymap binding: `r` activates rect tool

- [ ] **Step 4: Run tests to verify they pass**

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-io-editor.el test/emacs-anki-test.el
git commit -m "feat: add rectangle drawing tool to IO mask editor"
```

---

### Task 13: Mask Editor — Ellipse Tool

**Files:**
- Modify: `lisp/emacs-anki-io-editor.el`
- Test: `test/emacs-anki-test.el`

- [ ] **Step 1: Write test for ellipse creation**

```elisp
(ert-deftest emacs-anki-io-editor-create-ellipse ()
  (let ((mask (emacs-anki-io-editor--create-shape 'ellipse 100 200 260 280)))
    (should (equal (plist-get mask :type) 'ellipse))
    (should (equal (plist-get mask :cx) 180))
    (should (equal (plist-get mask :cy) 240))
    (should (equal (plist-get mask :rx) 80))
    (should (equal (plist-get mask :ry) 40))))
```

- [ ] **Step 2: Run test to verify it fails**

- [ ] **Step 3: Implement ellipse creation in `create-shape`**

Extend `emacs-anki-io-editor--create-shape` to handle `'ellipse` type — calculate center and radii from bounding box.

- [ ] **Step 4: Run tests to verify they pass**

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-io-editor.el test/emacs-anki-test.el
git commit -m "feat: add ellipse drawing tool to IO mask editor"
```

---

### Task 14: Mask Editor — Path Tool

**Files:**
- Modify: `lisp/emacs-anki-io-editor.el`
- Test: `test/emacs-anki-test.el`

- [ ] **Step 1: Write test for path creation**

```elisp
(ert-deftest emacs-anki-io-editor-path-points-to-d ()
  (let ((d (emacs-anki-io-editor--points-to-svg-d
            '((10 . 20) (30 . 40) (50 . 20)))))
    (should (equal d "M10,20 L30,40 L50,20 Z"))))
```

- [ ] **Step 2: Run test to verify it fails**

- [ ] **Step 3: Implement path tool**

- Click-based vertex input: each `mouse-1` adds a point, `RET` or double-click closes the path.
- `emacs-anki-io-editor--points-to-svg-d` converts point list to SVG path `d` attribute.
- Path tool state tracked in `emacs-anki-io-editor--path-points`.

- [ ] **Step 4: Run tests to verify they pass**

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-io-editor.el test/emacs-anki-test.el
git commit -m "feat: add path drawing tool to IO mask editor"
```

---

### Task 15: Mask Editor — Select, Move, Resize, Delete

**Files:**
- Modify: `lisp/emacs-anki-io-editor.el`
- Test: `test/emacs-anki-test.el`

- [ ] **Step 1: Write tests for hit test and move**

```elisp
(ert-deftest emacs-anki-io-editor-hit-test-finds-rect ()
  (let ((masks '((:id 1 :type rect :x 10 :y 20 :width 100 :height 50)
                 (:id 2 :type rect :x 200 :y 30 :width 80 :height 40))))
    ;; Point inside mask 1
    (should (equal (plist-get (emacs-anki-io-editor--hit-test masks 50 40) :id) 1))
    ;; Point inside mask 2
    (should (equal (plist-get (emacs-anki-io-editor--hit-test masks 220 50) :id) 2))
    ;; Point outside both
    (should-not (emacs-anki-io-editor--hit-test masks 500 500))))

(ert-deftest emacs-anki-io-editor-move-mask ()
  (let ((mask '(:id 1 :type rect :x 10 :y 20 :width 100 :height 50)))
    (let ((moved (emacs-anki-io-editor--move-mask mask 5 -3)))
      (should (equal (plist-get moved :x) 15))
      (should (equal (plist-get moved :y) 17)))))
```

- [ ] **Step 2: Run tests to verify they fail**

- [ ] **Step 3: Implement select, move, resize, delete**

- `emacs-anki-io-editor--hit-test`: reverse-iterate masks, check point-in-rect/ellipse/path
- `emacs-anki-io-editor--move-mask`: apply dx/dy delta to position properties
- Selection handles: 8 corner/edge points rendered in UI layer for selected shape
- Handle drag: detect which handle → resize shape accordingly
- Delete: remove selected mask from list, re-render

- [ ] **Step 4: Run tests to verify they pass**

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-io-editor.el test/emacs-anki-test.el
git commit -m "feat: add select, move, resize, delete to IO mask editor"
```

---

### Task 16: Mask Editor — Undo/Redo, Group, Label, Mode Toggle

**Files:**
- Modify: `lisp/emacs-anki-io-editor.el`
- Test: `test/emacs-anki-test.el`

- [ ] **Step 1: Write tests for undo/redo**

```elisp
(ert-deftest emacs-anki-io-editor-undo-redo ()
  (let ((emacs-anki-io-editor--masks nil)
        (emacs-anki-io-editor--undo-stack nil)
        (emacs-anki-io-editor--redo-stack nil))
    ;; Add a mask (simulating push-undo + add)
    (emacs-anki-io-editor--push-undo)
    (push '(:id 1 :type rect :x 0 :y 0 :width 10 :height 10)
          emacs-anki-io-editor--masks)
    (should (equal (length emacs-anki-io-editor--masks) 1))
    ;; Undo
    (emacs-anki-io-editor--undo)
    (should (equal (length emacs-anki-io-editor--masks) 0))
    ;; Redo
    (emacs-anki-io-editor--redo)
    (should (equal (length emacs-anki-io-editor--masks) 1))))
```

- [ ] **Step 2: Run tests to verify they fail**

- [ ] **Step 3: Implement undo/redo, group, label, mode toggle**

- `emacs-anki-io-editor--push-undo`: snapshot masks to undo stack, clear redo
- `emacs-anki-io-editor--undo`: pop undo, push current to redo, restore
- `emacs-anki-io-editor--redo`: pop redo, push current to undo, restore
- `g` key: group selected masks into a single group mask
- `l` key: prompt for label text, add `:label` to selected mask
- `m` key: toggle `emacs-anki-io-editor--mode` between "ao"/"oa", update mode-line

- [ ] **Step 4: Run tests to verify they pass**

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-io-editor.el test/emacs-anki-test.el
git commit -m "feat: add undo/redo, group, label, mode toggle to IO mask editor"
```

---

### Task 17: Mask Editor — Finish/Cancel & Callback

**Files:**
- Modify: `lisp/emacs-anki-io-editor.el`

- [ ] **Step 1: Write test for finish validation**

```elisp
(ert-deftest emacs-anki-io-editor-finish-rejects-empty ()
  (let ((emacs-anki-io-editor--masks nil))
    (should-error (emacs-anki-io-editor--validate-finish))))
```

- [ ] **Step 2: Run test to verify it fails**

- [ ] **Step 3: Implement finish and cancel**

- `C-c C-c` (`emacs-anki-io-editor-finish`): validate masks non-empty, strip UI layer, call callback with `(masks mode)`
- `C-c C-k` (`emacs-anki-io-editor-cancel`): kill editor buffer without callback
- Header-line format showing current tool and mode

- [ ] **Step 4: Run test to verify it passes**

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-io-editor.el test/emacs-anki-test.el
git commit -m "feat: add finish/cancel flow to IO mask editor"
```

---

### Task 18: Card Creation Command (`emacs-anki-image-occlusion-create`)

**Files:**
- Modify: `lisp/emacs-anki-image-occlusion.el`

- [ ] **Step 1: Implement the create command**

```elisp
;;;###autoload
(defun emacs-anki-image-occlusion-create ()
  "Create Image Occlusion cards from an image file.
Opens the mask editor; on finish, creates cards in the selected format."
  (interactive)
  (let* ((image-path (read-file-name "Image file: " nil nil t))
         ;; ... validate image, get dimensions, determine context (org vs standalone)
         )
    (emacs-anki-io-editor-open
     image-path nil emacs-anki-io-default-mode
     (lambda (masks mode)
       ;; Context branch: org-mode → heading, otherwise → direct create
       ))))
```

- [ ] **Step 2: Implement org heading generation callback**

When called from org-mode buffer: generate the org heading with properties and `#+begin_io_masks` block containing the s-expression mask data.

- [ ] **Step 3: Implement direct card creation callback**

When called outside org-mode: prompt for deck, call bridge RPC to create cards directly.

- [ ] **Step 4: Test manually**

Open Emacs, `M-x emacs-anki-image-occlusion-create`, select an image, draw masks, verify org heading or card creation.

- [ ] **Step 5: Commit**

```bash
git add lisp/emacs-anki-image-occlusion.el
git commit -m "feat: add emacs-anki-image-occlusion-create command"
```

---

### Task 19: Mask Re-editing (`emacs-anki-image-occlusion-edit`)

**Files:**
- Modify: `lisp/emacs-anki-image-occlusion.el`

- [ ] **Step 1: Implement re-edit command**

```elisp
;;;###autoload
(defun emacs-anki-image-occlusion-edit ()
  "Re-edit masks for the IO heading at point.
Reads ANKI_IO_IMAGE and #+begin_io_masks, opens editor, updates on finish."
  (interactive)
  ;; ... read org properties, parse mask block, open editor with existing masks
  ;; On finish: update #+begin_io_masks block in-place
  )
```

- [ ] **Step 2: Test manually**

Place cursor on an IO org heading, `M-x emacs-anki-image-occlusion-edit`, verify masks load, modify, verify block updates.

- [ ] **Step 3: Commit**

```bash
git add lisp/emacs-anki-image-occlusion.el
git commit -m "feat: add emacs-anki-image-occlusion-edit command for mask re-editing"
```

---

### Task 20: Full Integration Test

**Files:**
- Modify: `test/emacs-anki-test.el`

- [ ] **Step 1: Write integration test for IOE round-trip**

```elisp
(ert-deftest emacs-anki-io-ioe-round-trip ()
  "Verify IOE SVG parse → generate → parse round-trips correctly."
  (let* ((masks '((:id 1 :type rect :x 240.8 :y 14.2 :width 217.6 :height 123.5)
                  (:id 2 :type ellipse :cx 500 :cy 400 :rx 80 :ry 40)))
         (generated (emacs-anki-io--generate-mask-svgs masks "ao" "roundtrip" 1449 674))
         (original-svg (plist-get (cdr (car generated)) :original))
         (parsed (emacs-anki-io--parse-ioe-svg original-svg))
         (parsed-masks (plist-get parsed :masks)))
    (should (equal (length parsed-masks) 2))
    (should (equal (plist-get (car parsed-masks) :type) 'rect))
    (should (equal (plist-get parsed :mode) "ao"))))
```

- [ ] **Step 2: Write integration test for built-in IO round-trip**

```elisp
(ert-deftest emacs-anki-io-builtin-round-trip ()
  "Verify built-in IO cloze generate → parse round-trips correctly."
  (let* ((masks '((:id 1 :type rect :x 10 :y 20 :width 100 :height 50)))
         (cloze (emacs-anki-io--generate-builtin-cloze masks "ao"))
         (parsed (emacs-anki-io--parse-builtin-cloze cloze)))
    (should (equal (length parsed) 1))
    (should (equal (plist-get (car parsed) :x) 10.0))))
```

- [ ] **Step 3: Run all tests**

Run: `cd /home/timlee/.config/doom/lisp/emacs-anki/.claude/worktrees/modular-pondering-babbage && emacs --batch -l test/emacs-anki-test.el -f ert-run-tests-batch-and-exit 2>&1`
Expected: All tests PASS

- [ ] **Step 4: Commit**

```bash
git add test/emacs-anki-test.el
git commit -m "test: add IO round-trip integration tests"
```

---

## Execution Order & Dependencies

```
Task 1 (bridge RPC) ─────────────────────────────────────────────┐
Task 2 (data model) ──┬── Task 3 (IOE parser) ──┐               │
                      │                          ├── Task 5 (IOE gen) ──┐
                      ├── Task 4 (builtin parse) ┤                     │
                      │                          └── Task 6 (cloze gen)┤
                      │                                               │
                      ├── Task 7 (note type specs) ───────────────────┤
                      │                                               │
                      └── Task 8 (SVG compositing) ── Task 9 (study) ─┤
                                                                      │
Task 11 (editor canvas) ── Task 12 (rect) ── Task 13 (ellipse) ──────┤
        │                                                             │
        ├── Task 14 (path) ───────────────────────────────────────────┤
        │                                                             │
        ├── Task 15 (select/move/resize) ─────────────────────────────┤
        │                                                             │
        └── Task 16 (undo/group/label) ── Task 17 (finish/cancel) ───┤
                                                                      │
Task 10 (org integration) ── Task 18 (create cmd) ── Task 19 (edit) ─┤
                                                                      │
Task 1 ───────────────────────────────────── Task 18 (create cmd) ────┤
                                                                      │
                                               Task 20 (integration) ─┘
```

Tasks 1-8 are parallelizable in groups. Tasks 11-17 (editor) can proceed in parallel with Tasks 3-9 (core logic). Task 18-20 require both streams to complete.
