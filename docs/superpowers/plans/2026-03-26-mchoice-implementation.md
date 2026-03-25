# mchoice Module Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a `mchoice` note type module supporting single-choice and multiple-choice questions via Anki card templates (no plugin), org-mode checkbox authoring, and interactive Emacs study mode rendering.

**Architecture:** Self-contained module `emacs-anki-mchoice.el` following the ovcloze pattern: note-type-spec + org field extraction + Anki JS templates + Emacs native rendering. Integration via pcase dispatch additions in `emacs-anki.el`.

**Tech Stack:** Emacs Lisp, org-element API, JavaScript (Anki card templates), anki-persistence (inlined JS library), CSS

**Spec:** `docs/superpowers/specs/2026-03-25-mchoice-design.md`

---

## File Structure

| File | Action | Responsibility |
|------|--------|----------------|
| `lisp/emacs-anki-mchoice.el` | Create | Module: note-type-spec, templates, CSS, org parsing, Emacs rendering |
| `lisp/emacs-anki.el` | Modify | Integration: style dispatch, field extraction, rendering registration |
| `test/emacs-anki-test.el` | Modify | Add mchoice-specific tests |

---

## Task 1: Create mchoice module skeleton with note-type-spec

**Files:**
- Create: `lisp/emacs-anki-mchoice.el`

- [ ] **Step 1: Create module file with header, requires, and declarations**

```elisp
;;; emacs-anki-mchoice.el --- Multiple Choice model and style helpers -*- lexical-binding: t; -*-

;; Author: emacs-anki contributors

(require 'cl-lib)
(require 'subr-x)

(defvar emacs-anki-org-mchoice-note-type "emacs-anki-mchoice")

(declare-function org-entry-get "org" (pom property &optional inherit literal-nil))
(declare-function org-get-heading "org" (&optional no-tags no-todo no-priority no-comment))

(declare-function org-element-parse-buffer "org-element" (&optional granularity visible-only keep-deferred))
(declare-function org-element-map "org-element" (data types fun &optional info first-match no-recursion with-affiliated))
(declare-function org-element-property "org-element" (property element &optional dflt force-undefer))

(declare-function org-end-of-meta-data "org" (&optional full))
(declare-function org-end-of-subtree "org" (&optional invisible-ok to-heading))
(declare-function org-back-to-heading "org" (&optional invisible-ok))
(declare-function org-export-string-as "ox" (string backend &optional body-only ext-plist))

(provide 'emacs-anki-mchoice)
;;; emacs-anki-mchoice.el ends here
```

- [ ] **Step 2: Verify file loads without errors**

Run from project root:
```bash
emacs -Q -batch -L lisp/ -l emacs-anki-mchoice.el -f kill-emacs
```
Expected: exit code 0, no errors

- [ ] **Step 3: Commit skeleton**

```bash
git add lisp/emacs-anki-mchoice.el
git commit -m "feat(mchoice): add module skeleton with declarations"
```

---

## Task 2: Add Anki card templates (CSS, front JS, back JS)

**Files:**
- Modify: `lisp/emacs-anki-mchoice.el`

- [ ] **Step 1: Add CSS constant**

Add after the declarations, before `(provide ...)`:

```elisp
(defconst emacs-anki-mchoice-css
  (mapconcat
   #'identity
   '(".mchoice-container { margin: 10px 0; }"
     ".mchoice-option { padding: 8px 12px; margin: 4px 0; border-radius: 6px; cursor: pointer; display: flex; align-items: center; gap: 8px; }"
     ".mchoice-option:hover { background-color: #f0f0f0; }"
     ".mchoice-option input { margin: 0; }"
     ".mchoice-correct { background-color: #90EE90; }"
     ".nightMode .mchoice-correct { background-color: #006600; }"
     ".mchoice-wrong { background-color: #FFB6C1; }"
     ".nightMode .mchoice-wrong { background-color: #8B0000; }"
     ".mchoice-missed { background-color: #90EE90; border: 2px dashed #006600; }"
     ".nightMode .mchoice-missed { background-color: #004400; border: 2px dashed #00cc00; }"
     ".mchoice-result { margin-top: 12px; font-weight: bold; font-size: 1.1em; }"
     ".mchoice-meta { margin-top: 16px; font-size: 0.9em; color: #666; }"
     ".nightMode .mchoice-meta { color: #aaa; }"
     ".mchoice-marker { font-size: 0.85em; margin-left: 8px; }")
   "\n")
  "CSS for mchoice card templates.")
```

- [ ] **Step 2: Add front template constant**

The front template includes inlined anki-persistence (~2KB minified) and the mchoice rendering logic. Add after CSS:

```elisp
(defconst emacs-anki-mchoice-front-template
  (mapconcat
   #'identity
   '("{{Question}}"
     ""
     "<div id=\"mchoice-choices\" hidden>{{Choices}}</div>"
     "<div id=\"mchoice-answers\" hidden>{{Answers}}</div>"
     "<div id=\"mchoice-settings\" hidden>{{Settings}}</div>"
     "<div id=\"mchoice-container\" class=\"mchoice-container\"></div>"
     ""
     "<script>"
     ;; -- anki-persistence inline (minified) --
     "var defined=typeof Persistence!==\"undefined\";"
     "if(!defined){var _persistenceKey=\"github.com/nickersk/anki-persistence/\";"
     "var _isAvailable=false;if(typeof window.py!==\"undefined\"){"
     "_isAvailable=true;var Persistence={isAvailable:function(){return true},"
     "getItem:function(key){return window.py.evaluate(\"mw.reviewer.card.note().['\"+"
     "_persistenceKey+key+\"']\")},setItem:function(key,value){"
     "window.py.evaluate(\"mw.reviewer.card.note()['\"+"
     "_persistenceKey+key+\"']='\"+(typeof value===\"string\"?value:JSON.stringify(value))+\"'\");"
     "},removeItem:function(key){"
     "window.py.evaluate(\"mw.reviewer.card.note()['\"+"
     "_persistenceKey+key+\"']=''\")}};"
     "}else if(typeof window.sessionStorage!==\"undefined\"){"
     "try{window.sessionStorage.setItem(\"_test\",\"1\");"
     "window.sessionStorage.removeItem(\"_test\");_isAvailable=true;"
     "var Persistence={isAvailable:function(){return true},"
     "getItem:function(key){return window.sessionStorage.getItem(_persistenceKey+key)},"
     "setItem:function(key,value){"
     "window.sessionStorage.setItem(_persistenceKey+key,"
     "typeof value===\"string\"?value:JSON.stringify(value))},"
     "removeItem:function(key){"
     "window.sessionStorage.removeItem(_persistenceKey+key)}};"
     "}catch(e){}}if(!_isAvailable){var Persistence={isAvailable:function(){return false},"
     "getItem:function(){return null},setItem:function(){},removeItem:function(){}};}}"
     ;; -- mchoice front logic --
     "(function() {"
     "  var choicesRaw = document.getElementById('mchoice-choices').innerHTML;"
     "  var answersRaw = document.getElementById('mchoice-answers').textContent;"
     "  var settingsRaw = document.getElementById('mchoice-settings').textContent.trim();"
     ""
     "  var choices = choicesRaw.split('<br>').map(function(s){return s.trim()}).filter(function(s){return s});"
     "  var answers = answersRaw.trim().split(/\\s+/).map(Number);"
     "  var doShuffle = (settingsRaw !== 'noshuffle');"
     ""
     "  var items = choices.map(function(text, i) {"
     "    return { text: text, correct: answers[i] === 1, origIdx: i };"
     "  });"
     ""
     "  if (doShuffle) {"
     "    for (var i = items.length - 1; i > 0; i--) {"
     "      var j = Math.floor(Math.random() * (i + 1));"
     "      var tmp = items[i]; items[i] = items[j]; items[j] = tmp;"
     "    }"
     "  }"
     ""
     "  var correctCount = answers.filter(function(a){return a===1}).length;"
     "  var isSC = (correctCount === 1);"
     "  var container = document.getElementById('mchoice-container');"
     ""
     "  function saveState(selectedIdx) {"
     "    if (Persistence.isAvailable()) {"
     "      var data = { items: items, selected: selectedIdx, isSC: isSC };"
     "      Persistence.setItem('mchoice', JSON.stringify(data));"
     "    }"
     "  }"
     ""
     "  items.forEach(function(item, idx) {"
     "    var div = document.createElement('div');"
     "    div.className = 'mchoice-option';"
     "    var input = document.createElement('input');"
     "    input.type = isSC ? 'radio' : 'checkbox';"
     "    if (isSC) input.name = 'mc';"
     "    input.dataset.idx = idx;"
     "    var label = document.createElement('span');"
     "    label.innerHTML = item.text;"
     "    div.appendChild(input);"
     "    div.appendChild(label);"
     ""
     "    div.addEventListener('click', function(e) {"
     "      if (e.target !== input) input.click();"
     "    });"
     ""
     "    if (isSC) {"
     "      input.addEventListener('change', function() {"
     "        saveState([idx]);"
     "        setTimeout(function() {"
     "          if (typeof pycmd !== 'undefined') { pycmd('ans'); }"
     "          else if (typeof AnkiDroidJS !== 'undefined') { showAnswer(); }"
     "        }, 100);"
     "      });"
     "    } else {"
     "      input.addEventListener('change', function() {"
     "        var sel = [];"
     "        container.querySelectorAll('input:checked').forEach(function(inp) {"
     "          sel.push(Number(inp.dataset.idx));"
     "        });"
     "        saveState(sel);"
     "      });"
     "    }"
     "    container.appendChild(div);"
     "  });"
     "})();"
     "</script>")
   "\n")
  "Front template for mchoice cards.")
```

- [ ] **Step 3: Add back template constant**

```elisp
(defconst emacs-anki-mchoice-back-template
  (mapconcat
   #'identity
   '("{{Question}}"
     ""
     "<div id=\"mchoice-choices\" hidden>{{Choices}}</div>"
     "<div id=\"mchoice-answers\" hidden>{{Answers}}</div>"
     "<div id=\"mchoice-settings\" hidden>{{Settings}}</div>"
     "<div id=\"mchoice-container\" class=\"mchoice-container\"></div>"
     "<div id=\"mchoice-result\" class=\"mchoice-result\"></div>"
     ""
     "{{#Sources}}<div class=\"mchoice-meta\"><b>Sources:</b> {{Sources}}</div>{{/Sources}}"
     "{{#Remarks}}<div class=\"mchoice-meta\"><b>Remarks:</b> {{Remarks}}</div>{{/Remarks}}"
     "{{#Extra}}<div class=\"mchoice-meta\">{{Extra}}</div>{{/Extra}}"
     ""
     "<script>"
     ;; -- same anki-persistence inline --
     "var defined=typeof Persistence!==\"undefined\";"
     "if(!defined){var _persistenceKey=\"github.com/nickersk/anki-persistence/\";"
     "var _isAvailable=false;if(typeof window.py!==\"undefined\"){"
     "_isAvailable=true;var Persistence={isAvailable:function(){return true},"
     "getItem:function(key){return window.py.evaluate(\"mw.reviewer.card.note().['\"+"
     "_persistenceKey+key+\"']\")},setItem:function(key,value){"
     "window.py.evaluate(\"mw.reviewer.card.note()['\"+"
     "_persistenceKey+key+\"']='\"+(typeof value===\"string\"?value:JSON.stringify(value))+\"'\");"
     "},removeItem:function(key){"
     "window.py.evaluate(\"mw.reviewer.card.note()['\"+"
     "_persistenceKey+key+\"']=''\")}};"
     "}else if(typeof window.sessionStorage!==\"undefined\"){"
     "try{window.sessionStorage.setItem(\"_test\",\"1\");"
     "window.sessionStorage.removeItem(\"_test\");_isAvailable=true;"
     "var Persistence={isAvailable:function(){return true},"
     "getItem:function(key){return window.sessionStorage.getItem(_persistenceKey+key)},"
     "setItem:function(key,value){"
     "window.sessionStorage.setItem(_persistenceKey+key,"
     "typeof value===\"string\"?value:JSON.stringify(value))},"
     "removeItem:function(key){"
     "window.sessionStorage.removeItem(_persistenceKey+key)}};"
     "}catch(e){}}if(!_isAvailable){var Persistence={isAvailable:function(){return false},"
     "getItem:function(){return null},setItem:function(){},removeItem:function(){}};}}"
     ;; -- mchoice back logic --
     "(function() {"
     "  var choicesRaw = document.getElementById('mchoice-choices').innerHTML;"
     "  var answersRaw = document.getElementById('mchoice-answers').textContent;"
     "  var choices = choicesRaw.split('<br>').map(function(s){return s.trim()}).filter(function(s){return s});"
     "  var answers = answersRaw.trim().split(/\\s+/).map(Number);"
     "  var correctCount = answers.filter(function(a){return a===1}).length;"
     "  var isSC = (correctCount === 1);"
     ""
     "  var savedRaw = Persistence.isAvailable() ? Persistence.getItem('mchoice') : null;"
     "  var saved = null;"
     "  try { saved = savedRaw ? JSON.parse(savedRaw) : null; } catch(e) {}"
     ""
     "  var container = document.getElementById('mchoice-container');"
     "  var resultDiv = document.getElementById('mchoice-result');"
     ""
     "  if (saved && saved.items) {"
     "    var items = saved.items;"
     "    var selected = saved.selected || [];"
     "    var correctSelected = 0, wrongSelected = 0, wrongNotSelected = 0;"
     ""
     "    items.forEach(function(item, idx) {"
     "      var div = document.createElement('div');"
     "      div.className = 'mchoice-option';"
     "      var isSelected = selected.indexOf(idx) !== -1;"
     "      var marker = '';"
     ""
     "      if (item.correct && isSelected) {"
     "        div.classList.add('mchoice-correct');"
     "        marker = ' <span class=\"mchoice-marker\">&#10003;</span>';"
     "        correctSelected++;"
     "      } else if (!item.correct && isSelected) {"
     "        div.classList.add('mchoice-wrong');"
     "        marker = ' <span class=\"mchoice-marker\">&#10007;</span>';"
     "        wrongSelected++;"
     "      } else if (item.correct && !isSelected) {"
     "        div.classList.add('mchoice-missed');"
     "        marker = ' <span class=\"mchoice-marker\">&#10003; (missed)</span>';"
     "      } else {"
     "        wrongNotSelected++;"
     "      }"
     "      div.innerHTML = '<span>' + item.text + '</span>' + marker;"
     "      container.appendChild(div);"
     "    });"
     ""
     "    if (isSC) {"
     "      resultDiv.textContent = (correctSelected === 1) ? 'Correct!' : 'Wrong.';"
     "      resultDiv.style.color = (correctSelected === 1) ? 'green' : 'red';"
     "    } else {"
     "      var score = Math.round((correctSelected + wrongNotSelected) / items.length * 100);"
     "      resultDiv.textContent = 'Correct: ' + score + '%';"
     "      resultDiv.style.color = (score === 100) ? 'green' : (score >= 50) ? 'orange' : 'red';"
     "    }"
     "    Persistence.removeItem('mchoice');"
     "  } else {"
     "    // Fallback: no persistence, show correct answers only"
     "    var items = choices.map(function(text, i) {"
     "      return { text: text, correct: answers[i] === 1 };"
     "    });"
     "    items.forEach(function(item) {"
     "      var div = document.createElement('div');"
     "      div.className = 'mchoice-option';"
     "      if (item.correct) {"
     "        div.classList.add('mchoice-correct');"
     "        div.innerHTML = '<span>' + item.text + '</span> <span class=\"mchoice-marker\">&#10003;</span>';"
     "      } else {"
     "        div.innerHTML = '<span>' + item.text + '</span>';"
     "      }"
     "      container.appendChild(div);"
     "    });"
     "    resultDiv.textContent = '(Selection state unavailable)';"
     "    resultDiv.style.color = '#999';"
     "  }"
     "})();"
     "</script>")
   "\n")
  "Back template for mchoice cards.")
```

- [ ] **Step 4: Add note-type-spec function**

```elisp
(defun emacs-anki-mchoice-note-type-spec (&optional note-type-name)
  "Return mchoice note-type provisioning spec for the bridge."
  (let* ((name (string-trim (or note-type-name emacs-anki-org-mchoice-note-type "")))
         (resolved-name (if (string-empty-p name)
                            "emacs-anki-mchoice"
                          name)))
    `((name . ,resolved-name)
      (type . "basic")
      (fields . ("Question" "Choices" "Answers" "Settings" "Sources" "Remarks" "Extra"))
      (templates . (((name . "Card 1")
                     (qfmt . ,emacs-anki-mchoice-front-template)
                     (afmt . ,emacs-anki-mchoice-back-template))))
      (css . ,emacs-anki-mchoice-css))))
```

- [ ] **Step 5: Verify file loads without errors**

```bash
emacs -Q -batch -L lisp/ -l emacs-anki-mchoice.el \
  --eval '(message "spec: %S" (emacs-anki-mchoice-note-type-spec "test"))' \
  -f kill-emacs
```
Expected: prints the spec alist, exit 0

- [ ] **Step 6: Commit templates and note-type-spec**

```bash
git add lisp/emacs-anki-mchoice.el
git commit -m "feat(mchoice): add card templates (CSS/JS) and note-type-spec"
```

---

## Task 3: Add org-mode parsing and field extraction

**Files:**
- Modify: `lisp/emacs-anki-mchoice.el`

- [ ] **Step 1: Add settings normalization function**

```elisp
(defun emacs-anki--org-mchoice-shuffle-normalize ()
  "Read ANKI_MCHOICE_SHUFFLE from org entry, return \"shuffle\" or \"noshuffle\"."
  (let ((raw (org-entry-get (point) "ANKI_MCHOICE_SHUFFLE" t)))
    (if (and raw (member (downcase (string-trim raw)) '("nil" "false" "0" "no")))
        "noshuffle"
      "shuffle")))
```

- [ ] **Step 2: Add checkbox parsing function**

```elisp
(defun emacs-anki--org-mchoice-parse-choices ()
  "Parse checkbox list from current subtree body.
Return plist (:choices CHOICES :answers ANSWERS) where CHOICES is a list
of plain-text strings and ANSWERS is a list of 0/1 integers."
  (save-excursion
    (org-back-to-heading t)
    (org-end-of-meta-data t)
    (let* ((start (point))
           (end (save-excursion (org-end-of-subtree t t) (point)))
           (choices nil)
           (answers nil))
      (save-restriction
        (narrow-to-region start end)
        (let ((tree (org-element-parse-buffer)))
          (org-element-map tree 'item
            (lambda (item)
              (let ((checkbox (org-element-property :checkbox item)))
                (when checkbox
                  (let* ((contents-begin (org-element-property :contents-begin item))
                         (contents-end (org-element-property :contents-end item))
                         (text (when (and contents-begin contents-end)
                                 (string-trim
                                  (buffer-substring-no-properties
                                   contents-begin contents-end)))))
                    (when (and text (not (string-empty-p text)))
                      (push text choices)
                      (push (if (eq checkbox 'on) 1 0) answers)))))))))
      (list :choices (nreverse choices)
            :answers (nreverse answers)))))
```

- [ ] **Step 3: Add field extraction function with validation**

```elisp
(defun emacs-anki--org-subtree-fields-mchoice ()
  "Extract mchoice fields from current org subtree.
Return plist (:fields FIELDS) where FIELDS is an alist of (FIELD-NAME . VALUE)."
  (let* ((heading (org-get-heading t t t t))
         (question (org-export-string-as heading 'html t '(:with-toc nil)))
         (parsed (emacs-anki--org-mchoice-parse-choices))
         (choices (plist-get parsed :choices))
         (answers (plist-get parsed :answers))
         (settings (emacs-anki--org-mchoice-shuffle-normalize))
         (correct-count (cl-count 1 answers)))
    ;; Validation
    (when (< (length choices) 2)
      (user-error "mchoice: at least 2 choices required, found %d" (length choices)))
    (when (zerop correct-count)
      (user-error "mchoice: at least 1 correct answer ([x]) required"))
    (when (= correct-count (length choices))
      (display-warning 'emacs-anki
                       "mchoice: all choices marked correct -- question has no wrong answers"
                       :warning))
    (list :fields
          `(("Question" . ,question)
            ("Choices" . ,(mapconcat #'identity choices "<br>"))
            ("Answers" . ,(mapconcat #'number-to-string answers " "))
            ("Settings" . ,settings)
            ("Sources" . ,(or (org-entry-get (point) "ANKI_SOURCES" t) ""))
            ("Remarks" . ,(or (org-entry-get (point) "ANKI_REMARKS" t) ""))
            ("Extra" . "")))))
```

- [ ] **Step 4: Verify parsing in batch mode**

```bash
emacs -Q -batch -L lisp/ -l org -l ox -l ox-html -l emacs-anki-mchoice.el \
  --eval '(with-temp-buffer
    (org-mode)
    (insert "* Test Question\n:PROPERTIES:\n:ANKI_STYLE: mchoice\n:END:\n- [x] Right\n- [ ] Wrong1\n- [ ] Wrong2\n")
    (goto-char (point-min))
    (org-back-to-heading)
    (let ((result (emacs-anki--org-subtree-fields-mchoice)))
      (message "fields: %S" (plist-get result :fields))))' \
  -f kill-emacs
```
Expected: prints fields alist with Question, Choices="Right<br>Wrong1<br>Wrong2", Answers="1 0 0"

- [ ] **Step 5: Commit org parsing**

```bash
git add lisp/emacs-anki-mchoice.el
git commit -m "feat(mchoice): add org checkbox parsing and field extraction"
```

---

## Task 4: Register mchoice in emacs-anki.el (style dispatch)

**Files:**
- Modify: `lisp/emacs-anki.el:28` (declare-function)
- Modify: `lisp/emacs-anki.el:267-279` (defcustom emacs-anki-org-note-style choices)
- Modify: `lisp/emacs-anki.el:5936-5945` (style-from-entry)
- Modify: `lisp/emacs-anki.el:6338-6343` (default-note-type-for-style)
- Modify: `lisp/emacs-anki.el:6345-6353` (note-type-spec-for-style)
- Modify: `lisp/emacs-anki.el:6355-6421` (subtree-note-spec)
- Modify: `lisp/emacs-anki.el:6646` (completing-read style list)
- Modify: `lisp/emacs-anki.el:~7296` (require at end of file)
- Modify: `lisp/emacs-anki-ovcloze.el:274` (emacs-anki--org-style-name)

- [ ] **Step 1: Add declare-function and defcustom near existing ovcloze ones**

Near line 28 (after the ovcloze declare-function), add:
```elisp
(declare-function emacs-anki-mchoice-note-type-spec "emacs-anki-mchoice" (&optional note-type-name))
(declare-function emacs-anki--org-subtree-fields-mchoice "emacs-anki-mchoice" ())
```

Near line 333 (after `emacs-anki-org-ovcloze-note-type` defcustom), add:
```elisp
(defcustom emacs-anki-org-mchoice-note-type "emacs-anki-mchoice"
  "Default note type for `mchoice' style export."
  :type 'string
  :group 'emacs-anki)
```

- [ ] **Step 2: Add mchoice to style-from-entry (line ~5942)**

In `emacs-anki--org-style-from-entry`, add a new pcase clause before the `_` fallback:
```elisp
("mchoice" 'mchoice)
```

- [ ] **Step 3: Add mchoice to org-style-name (in emacs-anki-ovcloze.el:274)**

In `emacs-anki--org-style-name` (defined in `lisp/emacs-anki-ovcloze.el`, NOT emacs-anki.el), add before the `(_ "heading-body")` fallback:
```elisp
('mchoice "mchoice")
```

- [ ] **Step 3b: Add mchoice to defcustom choices and completing-read**

In `emacs-anki-org-note-style` defcustom (emacs-anki.el:267-279), add to the `:type` choices:
```elisp
(const :tag "Multiple Choice" mchoice)
```

In the `completing-read` at emacs-anki.el:6646, add `"mchoice"` to the style list:
```elisp
'("field-headings" "heading-body" "ovcloze" "overlapper" "lpcg" "mchoice")
```

In the `memq` guard at emacs-anki.el:6654, add `mchoice`:
```elisp
(memq style '(field-headings heading-body ovcloze overlapper lpcg mchoice))
```

Update the docstring at emacs-anki.el:6638-6640 to include mchoice in the list of supported styles.

- [ ] **Step 3c: Add require at end of emacs-anki.el**

Near line ~7296, after the existing `(require 'emacs-anki-lpcg)`, add:
```elisp
(require 'emacs-anki-mchoice)
```

- [ ] **Step 4: Add mchoice to default-note-type-for-style (line ~6338)**

In `emacs-anki--org-default-note-type-for-style`, add:
```elisp
('mchoice emacs-anki-org-mchoice-note-type)
```

- [ ] **Step 5: Add mchoice to note-type-spec-for-style (line ~6345)**

In `emacs-anki--org-note-type-spec-for-style`, add:
```elisp
('mchoice
 (emacs-anki-mchoice-note-type-spec note-type))
```

- [ ] **Step 6: Add mchoice to subtree-note-spec field extraction and provisioning**

In `emacs-anki--org-subtree-note-spec` (line ~6355):

1. **export-html exclusion** (line ~6368): change
   `(not (eq style 'ovcloze))` to `(not (memq style '(ovcloze mchoice)))`

2. **style-result** (line ~6374): add mchoice case to the pcase:
   ```elisp
   ('mchoice (emacs-anki--org-subtree-fields-mchoice))
   ```

3. **fields extraction** (line ~6382): add mchoice case:
   ```elisp
   ('mchoice (plist-get style-result :fields))
   ```

4. **noteTypeSpec memq** (line ~6389): change
   `(memq style '(ovcloze overlapper lpcg))` to `(memq style '(ovcloze overlapper lpcg mchoice))`

5. **cloze-p guard** (line ~6392): mchoice uses basic type, so the guard `(memq style '(ovcloze overlapper))` does NOT include mchoice — no change needed here.

- [ ] **Step 7: Verify byte-compilation**

```bash
emacs -Q -batch -L lisp/ -l emacs-anki.el -f kill-emacs
```
Expected: exit 0, no errors

- [ ] **Step 8: Commit integration**

```bash
git add lisp/emacs-anki.el lisp/emacs-anki-ovcloze.el
git commit -m "feat(mchoice): register mchoice style in main dispatch"
```

---

## Task 5: Add Emacs study mode rendering

**Files:**
- Modify: `lisp/emacs-anki-mchoice.el`
- Modify: `lisp/emacs-anki.el:2996` (near family-p functions)
- Modify: `lisp/emacs-anki.el:3192` (render-known-template-html)

- [ ] **Step 1: Add mchoice family detection in emacs-anki-mchoice.el**

```elisp
(defun emacs-anki--study-mchoice-family-p (&optional card)
  "Return non-nil if CARD is a mchoice note type."
  (let* ((target (or card (bound-and-true-p emacs-anki--study-card)))
         (note-type (downcase (format "%s" (or (alist-get 'noteType target nil nil #'equal) ""))))
         (keys (when (fboundp 'emacs-anki--study-field-keys-lowercase)
                 (emacs-anki--study-field-keys-lowercase target))))
    (and (or (string-match-p "mchoice" note-type)
             (string= note-type "emacs-anki-mchoice"))
         (or (null keys)
             (and (member "choices" keys)
                  (member "answers" keys))))))
```

- [ ] **Step 2: Add Emacs faces and mchoice rendering functions in emacs-anki-mchoice.el**

**Important:** SHR (Emacs HTML renderer) does NOT support CSS classes for styling. The Emacs rendering must use Emacs faces applied via text-properties after SHR renders the HTML. The CSS in Task 2 is for Anki's webview only.

```elisp
(declare-function emacs-anki--study-field-value "emacs-anki" (field &optional card))
(declare-function emacs-anki--study-field-keys-lowercase "emacs-anki" (&optional card))

(defvar emacs-anki--study-card)
(defvar emacs-anki--study-show-back)

;; Emacs faces for study mode rendering (SHR ignores CSS classes)
(defface emacs-anki-mchoice-correct-face
  '((t :foreground "#006600" :weight bold))
  "Face for correct + selected mchoice answers."
  :group 'emacs-anki)

(defface emacs-anki-mchoice-wrong-face
  '((t :foreground "#8B0000" :weight bold))
  "Face for wrong + selected mchoice answers."
  :group 'emacs-anki)

(defface emacs-anki-mchoice-missed-face
  '((t :foreground "#006600" :slant italic))
  "Face for correct + not selected (missed) mchoice answers."
  :group 'emacs-anki)

(defvar-local emacs-anki--mchoice-state nil
  "Buffer-local mchoice selection state.
Plist: (:shuffled-items ITEMS :selections SELECTIONS :mode MODE)
where ITEMS is a list of (text . correct-p) pairs,
SELECTIONS is a vector of booleans, MODE is `sc' or `mc'.")

(defun emacs-anki--study-render-mchoice-from-fields (&optional card is-back)
  "Render mchoice card from field values for Emacs study mode.
Return rendered plain-text string or nil.
Uses Emacs faces (not CSS) for coloring -- applied via post-render text-properties."
  (let* ((target (or card (bound-and-true-p emacs-anki--study-card)))
         (question (or (emacs-anki--study-field-value "question" target) ""))
         (choices-raw (or (emacs-anki--study-field-value "choices" target) ""))
         (answers-raw (or (emacs-anki--study-field-value "answers" target) ""))
         (settings-raw (or (emacs-anki--study-field-value "settings" target) "shuffle"))
         (choices (cl-remove-if #'string-empty-p
                                (mapcar #'string-trim (split-string choices-raw "<br>" t))))
         (answers (mapcar #'string-to-number (split-string (string-trim answers-raw))))
         (do-shuffle (not (string= (string-trim settings-raw) "noshuffle")))
         (correct-count (cl-count 1 answers))
         (is-sc (= correct-count 1)))
    (when (and choices answers (= (length choices) (length answers)))
      (let* ((items (cl-mapcar (lambda (c a) (cons c (= a 1))) choices answers))
             (shuffled (if do-shuffle
                           (emacs-anki--mchoice-shuffle (copy-sequence items))
                         items))
             (marker-empty (if is-sc "○" "☐"))
             (marker-selected (if is-sc "●" "☑"))
             (lines (list (format "<div>%s</div><br>" question))))
        (if is-back
            ;; Back: show results with face markers
            (let ((state emacs-anki--mchoice-state)
                  (display-items (or (and state (plist-get state :shuffled-items)) shuffled))
                  (selections (and state (plist-get state :selections))))
              (dotimes (i (length display-items))
                (let* ((item (nth i display-items))
                       (text (car item))
                       (correct-p (cdr item))
                       (selected-p (and selections (aref selections i)))
                       (mark (cond
                              ((and correct-p selected-p) " ✓")
                              ((and (not correct-p) selected-p) " ✗")
                              ((and correct-p (not selected-p)) " ✓ (missed)")
                              (t ""))))
                  ;; Use simple divs; faces applied post-render by emacs-anki--mchoice-apply-faces
                  (push (format "<div>  [%s] %s%s</div>"
                                (if selected-p marker-selected marker-empty)
                                text mark)
                        lines)))
              ;; Result line
              (if is-sc
                  (let ((correct-p (and selections
                                        (cl-some (lambda (i)
                                                   (and (aref selections i) (cdr (nth i display-items))))
                                                 (number-sequence 0 (1- (length display-items)))))))
                    (push (format "<div><br><b>%s</b></div>"
                                  (if correct-p "Correct!" "Wrong."))
                          lines))
                (let* ((correct-sel (if selections
                                        (cl-count-if (lambda (i) (and (aref selections i)
                                                                       (cdr (nth i display-items))))
                                                     (number-sequence 0 (1- (length display-items))))
                                      0))
                       (wrong-not-sel (if selections
                                          (cl-count-if (lambda (i) (and (not (aref selections i))
                                                                         (not (cdr (nth i display-items)))))
                                                       (number-sequence 0 (1- (length display-items))))
                                        0))
                       (score (if (> (length display-items) 0)
                                  (round (* 100.0 (/ (float (+ correct-sel wrong-not-sel))
                                                     (length display-items))))
                                0)))
                  (push (format "<div><br><b>Correct: %d%%</b></div>" score) lines))))
          ;; Front: show choices for selection
          (progn
            (setq emacs-anki--mchoice-state
                  (list :shuffled-items shuffled
                        :selections (make-vector (length shuffled) nil)
                        :mode (if is-sc 'sc 'mc)))
            (dotimes (i (length shuffled))
              (push (format "<div>  [%s] %d. %s</div>"
                            marker-empty (1+ i) (car (nth i shuffled)))
                    lines))))
        (mapconcat #'identity (nreverse lines) "\n")))))

(defun emacs-anki--mchoice-apply-faces ()
  "Apply Emacs faces to mchoice rendered text after SHR processing.
Finds choice lines by marker characters and applies appropriate faces."
  (when emacs-anki--mchoice-state
    (let ((inhibit-read-only t))
      (save-excursion
        (goto-char (point-min))
        ;; Apply faces to lines with result markers
        (while (re-search-forward "^\\s-*\\[.\\].*" nil t)
          (let ((line-start (match-beginning 0))
                (line-end (match-end 0))
                (line-text (match-string 0)))
            (cond
             ((string-match-p "✓ (missed)" line-text)
              (put-text-property line-start line-end 'face 'emacs-anki-mchoice-missed-face))
             ((string-match-p "✓" line-text)
              (put-text-property line-start line-end 'face 'emacs-anki-mchoice-correct-face))
             ((string-match-p "✗" line-text)
              (put-text-property line-start line-end 'face 'emacs-anki-mchoice-wrong-face)))))
        ;; Apply face to result line
        (goto-char (point-min))
        (when (re-search-forward "\\(Correct!\\|Wrong\\.\\|Correct: [0-9]+%\\)" nil t)
          (let* ((text (match-string 0))
                 (face (cond
                        ((string= text "Correct!") 'emacs-anki-mchoice-correct-face)
                        ((string= text "Wrong.") 'emacs-anki-mchoice-wrong-face)
                        ((string-match "100%" text) 'emacs-anki-mchoice-correct-face)
                        (t 'emacs-anki-mchoice-wrong-face))))
            (put-text-property (match-beginning 0) (match-end 0) 'face face)))))))

(defun emacs-anki--mchoice-shuffle (items)
  "Fisher-Yates shuffle a list of ITEMS. Returns the shuffled list."
  (let ((vec (vconcat items))
        (n (length items)))
    (cl-loop for i from (1- n) downto 1
             do (let* ((j (random (1+ i)))
                       (tmp (aref vec i)))
                  (aset vec i (aref vec j))
                  (aset vec j tmp)))
    (append vec nil)))
```

- [ ] **Step 3: Register mchoice rendering in emacs-anki.el**

In `emacs-anki--study-render-known-template-html` (line ~3192), add a mchoice check.
Add declare-functions near the top of emacs-anki.el (after the ovcloze one at line 28):
```elisp
(declare-function emacs-anki--study-mchoice-family-p "emacs-anki-mchoice" (&optional card))
(declare-function emacs-anki--study-render-mchoice-from-fields "emacs-anki-mchoice" (&optional card is-back))
```

In the `let*` bindings of `emacs-anki--study-render-known-template-html`, after the `from-fields` binding for overlapper, add:
```elisp
(mchoice-from-fields (and (emacs-anki--study-mchoice-family-p target)
                          (emacs-anki--study-render-mchoice-from-fields
                           target
                           (eq side 'a))))
```

In the `cond` body, add before the final fallback:
```elisp
(mchoice-from-fields
 mchoice-from-fields)
```

- [ ] **Step 4: Verify byte-compilation with rendering**

```bash
emacs -Q -batch -L lisp/ -l emacs-anki.el -f kill-emacs
```
Expected: exit 0, no errors

- [ ] **Step 5: Commit rendering**

```bash
git add lisp/emacs-anki-mchoice.el lisp/emacs-anki.el
git commit -m "feat(mchoice): add Emacs study mode rendering with SC/MC detection"
```

---

## Task 6: Add interactive selection and overlay keymap

**Files:**
- Modify: `lisp/emacs-anki-mchoice.el`

- [ ] **Step 1: Add overlay keymap and toggle functions**

```elisp
(defvar emacs-anki--mchoice-front-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'emacs-anki--mchoice-toggle-at-point)
    (define-key map (kbd "C-c C-c") #'emacs-anki--mchoice-confirm)
    (dotimes (i 9)
      (define-key map (kbd (number-to-string (1+ i)))
                  (let ((n i))
                    (lambda () (interactive) (emacs-anki--mchoice-toggle-index n)))))
    (define-key map [mouse-1] #'emacs-anki--mchoice-toggle-at-click)
    map)
  "Overlay keymap active during mchoice front-side display.")

(defun emacs-anki--mchoice-toggle-index (idx)
  "Toggle selection for choice at index IDX."
  (when-let* ((state emacs-anki--mchoice-state)
              (selections (plist-get state :selections))
              (mode (plist-get state :mode)))
    (when (< idx (length selections))
      (if (eq mode 'sc)
          ;; SC: deselect all, select this one
          (progn
            (cl-loop for i below (length selections) do (aset selections i nil))
            (aset selections idx t))
        ;; MC: toggle
        (aset selections idx (not (aref selections idx))))
      (emacs-anki--mchoice-refresh-display)
      ;; SC auto-reveal
      (when (eq mode 'sc)
        (emacs-anki--mchoice-reveal-answer)))))

(defun emacs-anki--mchoice-toggle-at-point ()
  "Toggle the mchoice option at point."
  (interactive)
  (when-let ((idx (get-text-property (point) 'mchoice-index)))
    (emacs-anki--mchoice-toggle-index idx)))

(defun emacs-anki--mchoice-toggle-at-click (event)
  "Toggle the mchoice option at mouse click EVENT."
  (interactive "e")
  (let ((pos (posn-point (event-end event))))
    (when pos
      (when-let ((idx (get-text-property pos 'mchoice-index)))
        (emacs-anki--mchoice-toggle-index idx)))))

(defun emacs-anki--mchoice-confirm ()
  "Confirm MC selections and reveal answer."
  (interactive)
  (when (and emacs-anki--mchoice-state
             (eq (plist-get emacs-anki--mchoice-state :mode) 'mc))
    (emacs-anki--mchoice-reveal-answer)))

(defun emacs-anki--mchoice-reveal-answer ()
  "Trigger answer reveal (equivalent to showing back side)."
  (when (fboundp 'emacs-anki-study-show-answer)
    (emacs-anki-study-show-answer)))

(declare-function emacs-anki-study-show-answer "emacs-anki" ())
```

- [ ] **Step 2: Add display refresh function**

```elisp
(defun emacs-anki--mchoice-refresh-display ()
  "Refresh the mchoice choice markers in the study buffer."
  (when-let* ((state emacs-anki--mchoice-state)
              (items (plist-get state :shuffled-items))
              (selections (plist-get state :selections))
              (mode (plist-get state :mode))
              (is-sc (eq mode 'sc))
              (marker-empty (if is-sc "○" "☐"))
              (marker-selected (if is-sc "●" "☑")))
    (save-excursion
      (goto-char (point-min))
      (dotimes (i (length items))
        (when-let ((pos (text-property-any (point-min) (point-max) 'mchoice-index i)))
          (goto-char pos)
          (when (search-forward "[" (line-end-position) t)
            (let ((inhibit-read-only t)
                  (start (point))
                  (end (and (search-forward "]" (line-end-position) t)
                            (1- (point)))))
              (when (and start end)
                (delete-region start end)
                (goto-char start)
                (insert (if (aref selections i) marker-selected marker-empty))))))))))
```

- [ ] **Step 3: Update render function to attach text-properties and keymap**

Update the front rendering in `emacs-anki--study-render-mchoice-from-fields` to include text-properties. The actual text-property attachment happens after SHR renders the HTML. Add a post-render hook function:

```elisp
(defun emacs-anki--mchoice-attach-properties ()
  "Attach text-properties for interactive mchoice selection after SHR render.
Should be called after HTML has been inserted into the study buffer."
  (when emacs-anki--mchoice-state
    (save-excursion
      (goto-char (point-min))
      (let ((inhibit-read-only t)
            (items (plist-get emacs-anki--mchoice-state :shuffled-items))
            (idx 0))
        ;; Find lines with choice markers and attach properties
        (while (and (< idx (length items))
                    (re-search-forward "\\[\\([○●☐☑]\\)\\] \\([0-9]+\\)\\." nil t))
          (let ((line-start (line-beginning-position))
                (line-end (line-end-position)))
            (put-text-property line-start line-end 'mchoice-index idx)
            (put-text-property line-start line-end 'keymap emacs-anki--mchoice-front-map))
          (setq idx (1+ idx)))))))
```

- [ ] **Step 4: Add cleanup function for study-next integration**

```elisp
(defun emacs-anki--mchoice-cleanup ()
  "Clear mchoice state. Called on card advance."
  (setq emacs-anki--mchoice-state nil))
```

- [ ] **Step 5: Commit interactive selection**

```bash
git add lisp/emacs-anki-mchoice.el
git commit -m "feat(mchoice): add interactive selection with overlay keymap"
```

---

## Task 7: Add ERT tests

**Files:**
- Modify: `test/emacs-anki-test.el`

- [ ] **Step 1: Add mchoice parsing tests**

```elisp
(ert-deftest emacs-anki-mchoice-parse-single-choice ()
  (with-temp-buffer
    (org-mode)
    (insert "* Capital of France?\n:PROPERTIES:\n:ANKI_STYLE: mchoice\n:END:\n- [x] Paris\n- [ ] London\n- [ ] Berlin\n")
    (goto-char (point-min))
    (let ((result (emacs-anki--org-mchoice-parse-choices)))
      (should (equal (plist-get result :choices) '("Paris" "London" "Berlin")))
      (should (equal (plist-get result :answers) '(1 0 0))))))

(ert-deftest emacs-anki-mchoice-parse-multi-choice ()
  (with-temp-buffer
    (org-mode)
    (insert "* Select primes:\n:PROPERTIES:\n:ANKI_STYLE: mchoice\n:END:\n- [x] 2\n- [x] 3\n- [ ] 4\n- [x] 5\n- [ ] 6\n")
    (goto-char (point-min))
    (let ((result (emacs-anki--org-mchoice-parse-choices)))
      (should (equal (plist-get result :choices) '("2" "3" "4" "5" "6")))
      (should (equal (plist-get result :answers) '(1 1 0 1 0))))))

(ert-deftest emacs-anki-mchoice-fields-extraction ()
  (with-temp-buffer
    (org-mode)
    (insert "* Test Q\n:PROPERTIES:\n:ANKI_STYLE: mchoice\n:END:\n- [x] A\n- [ ] B\n- [ ] C\n")
    (goto-char (point-min))
    (let* ((result (emacs-anki--org-subtree-fields-mchoice))
           (fields (plist-get result :fields)))
      (should (assoc "Question" fields))
      (should (equal (cdr (assoc "Choices" fields)) "A<br>B<br>C"))
      (should (equal (cdr (assoc "Answers" fields)) "1 0 0"))
      (should (equal (cdr (assoc "Settings" fields)) "shuffle")))))

(ert-deftest emacs-anki-mchoice-validation-too-few-choices ()
  (with-temp-buffer
    (org-mode)
    (insert "* Q\n:PROPERTIES:\n:ANKI_STYLE: mchoice\n:END:\n- [x] Only one\n")
    (goto-char (point-min))
    (should-error (emacs-anki--org-subtree-fields-mchoice) :type 'user-error)))

(ert-deftest emacs-anki-mchoice-validation-no-correct ()
  (with-temp-buffer
    (org-mode)
    (insert "* Q\n:PROPERTIES:\n:ANKI_STYLE: mchoice\n:END:\n- [ ] A\n- [ ] B\n")
    (goto-char (point-min))
    (should-error (emacs-anki--org-subtree-fields-mchoice) :type 'user-error)))

(ert-deftest emacs-anki-mchoice-shuffle-normalize-default ()
  (with-temp-buffer
    (org-mode)
    (insert "* Q\n:PROPERTIES:\n:ANKI_STYLE: mchoice\n:END:\n")
    (goto-char (point-min))
    (should (equal (emacs-anki--org-mchoice-shuffle-normalize) "shuffle"))))

(ert-deftest emacs-anki-mchoice-shuffle-normalize-nil ()
  (with-temp-buffer
    (org-mode)
    (insert "* Q\n:PROPERTIES:\n:ANKI_STYLE: mchoice\n:ANKI_MCHOICE_SHUFFLE: nil\n:END:\n")
    (goto-char (point-min))
    (should (equal (emacs-anki--org-mchoice-shuffle-normalize) "noshuffle"))))

(ert-deftest emacs-anki-mchoice-note-type-spec-structure ()
  (let ((emacs-anki-org-mchoice-note-type "emacs-anki-mchoice"))
    (let ((spec (emacs-anki-mchoice-note-type-spec)))
      (should (equal (alist-get 'name spec) "emacs-anki-mchoice"))
      (should (equal (alist-get 'type spec) "basic"))
      (should (= (length (alist-get 'fields spec)) 7))
      (should (= (length (alist-get 'templates spec)) 1)))))
```

- [ ] **Step 2: Run the tests**

```bash
emacs -Q -batch -L lisp/ -L test/ -l ert -l emacs-anki-test.el \
  --eval '(ert-run-tests-batch-and-exit "emacs-anki-mchoice")'
```
Expected: All mchoice tests pass

- [ ] **Step 3: Commit tests**

```bash
git add test/emacs-anki-test.el
git commit -m "test(mchoice): add ERT tests for parsing, validation, and spec"
```

---

## Task 8: Wire up study-next cleanup and final integration

**Files:**
- Modify: `lisp/emacs-anki.el` (study-next cleanup)

- [ ] **Step 1: Find study-next and add mchoice cleanup**

In `emacs-anki-study-next` (or the function that resets state on card advance, near line ~4174), add:
```elisp
(when (fboundp 'emacs-anki--mchoice-cleanup)
  (emacs-anki--mchoice-cleanup))
```

Also add the declare-functions:
```elisp
(declare-function emacs-anki--mchoice-cleanup "emacs-anki-mchoice" ())
(declare-function emacs-anki--mchoice-attach-properties "emacs-anki-mchoice" ())
(declare-function emacs-anki--mchoice-apply-faces "emacs-anki-mchoice" ())
```

- [ ] **Step 2: Add property attachment and face application after render**

In `emacs-anki--study-render` (line ~4077), after the HTML is inserted and SHR has rendered, add hooks for mchoice:
```elisp
(when (emacs-anki--study-mchoice-family-p)
  (if emacs-anki--study-show-back
      ;; Back: apply faces for correct/wrong coloring
      (emacs-anki--mchoice-apply-faces)
    ;; Front: attach interactive text-properties
    (emacs-anki--mchoice-attach-properties)))
```

- [ ] **Step 3: Run full test suite**

```bash
emacs -Q -batch -L lisp/ -L test/ -l ert -l emacs-anki-test.el \
  --eval '(ert-run-tests-batch-and-exit)'
```
Expected: All tests pass (existing + new mchoice tests)

- [ ] **Step 4: Commit final wiring**

```bash
git add lisp/emacs-anki.el
git commit -m "feat(mchoice): wire study-next cleanup and post-render property attachment"
```

---

## Task 9: Manual integration test

- [ ] **Step 1: Create a test org file**

Create a temporary org file for manual testing:

```org
* Geography Quiz                                                     :anki:
:PROPERTIES:
:ANKI_DECK: Test::MCQ
:END:

** What is the capital of France?
:PROPERTIES:
:ANKI_STYLE: mchoice
:END:
- [x] Paris
- [ ] London
- [ ] Berlin
- [ ] Madrid

** Select all prime numbers:
:PROPERTIES:
:ANKI_STYLE: mchoice
:END:
- [x] 2
- [x] 3
- [ ] 4
- [x] 5
- [ ] 6

** Which is the largest ocean? (no shuffle)
:PROPERTIES:
:ANKI_STYLE: mchoice
:ANKI_MCHOICE_SHUFFLE: nil
:END:
- [x] Pacific
- [ ] Atlantic
- [ ] Indian
- [ ] Arctic
```

- [ ] **Step 2: Test org push**

Open the org file in Emacs, run `M-x emacs-anki-org-push-buffer`. Verify:
- All 3 cards are created successfully
- Note type "emacs-anki-mchoice" is auto-provisioned
- No errors in `*Messages*`

- [ ] **Step 3: Test Anki card review**

Open Anki and review the created cards. Verify:
- SC card (France): choices shuffled, radio buttons, clicking auto-flips, correct/wrong feedback
- MC card (primes): choices shuffled, checkboxes, manual flip, percentage score
- No-shuffle card (ocean): choices in original order

- [ ] **Step 4: Test Emacs study mode**

Run `M-x emacs-anki-study` on the test deck. Verify:
- SC card: circle markers, number keys work, selection auto-reveals answer
- MC card: checkbox markers, toggle works, C-c C-c reveals answer
- Answer display shows correct/wrong coloring

- [ ] **Step 5: Final commit (if any fixes needed)**

```bash
git add -u
git commit -m "fix(mchoice): address issues found during integration testing"
```
