;;; emacs-anki-mchoice.el --- Multiple Choice model and style helpers -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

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

(defconst emacs-anki-mchoice-css
  (mapconcat
   #'identity
   '(".mchoice-container {"
     "  margin: 0.8em 0;"
     "}"
     ""
     ".mchoice-option {"
     "  display: flex;"
     "  align-items: baseline;"
     "  margin: 0.4em 0;"
     "  padding: 0.4em 0.6em;"
     "  border-radius: 4px;"
     "  border: 1px solid #d1d5db;"
     "  cursor: pointer;"
     "  user-select: none;"
     "  transition: background-color 0.15s;"
     "}"
     ""
     ".mchoice-option:hover {"
     "  background-color: #f3f4f6;"
     "}"
     ""
     ".mchoice-correct {"
     "  background-color: #d1fae5;"
     "  border-color: #34d399;"
     "  color: #065f46;"
     "}"
     ""
     ".mchoice-wrong {"
     "  background-color: #fee2e2;"
     "  border-color: #f87171;"
     "  color: #7f1d1d;"
     "}"
     ""
     ".mchoice-missed {"
     "  background-color: transparent;"
     "  border: 2px dashed #34d399;"
     "  color: #065f46;"
     "}"
     ""
     ".mchoice-result {"
     "  margin-top: 0.8em;"
     "  font-weight: bold;"
     "  font-size: 1.05em;"
     "}"
     ""
     ".mchoice-meta {"
     "  margin-top: 0.6em;"
     "  color: #4b5563;"
     "  font-size: 0.95em;"
     "}"
     ""
     ".mchoice-marker {"
     "  min-width: 1.2em;"
     "  margin-right: 0.5em;"
     "  font-weight: bold;"
     "}"
     ""
     ".nightMode .mchoice-option {"
     "  border-color: #4b5563;"
     "  color: #f9fafb;"
     "}"
     ""
     ".nightMode .mchoice-option:hover {"
     "  background-color: #374151;"
     "}"
     ""
     ".nightMode .mchoice-correct {"
     "  background-color: #064e3b;"
     "  border-color: #34d399;"
     "  color: #a7f3d0;"
     "}"
     ""
     ".nightMode .mchoice-wrong {"
     "  background-color: #7f1d1d;"
     "  border-color: #f87171;"
     "  color: #fecaca;"
     "}"
     ""
     ".nightMode .mchoice-missed {"
     "  background-color: transparent;"
     "  border-color: #34d399;"
     "  color: #a7f3d0;"
     "}"
     ""
     ".nightMode .mchoice-meta {"
     "  color: #9ca3af;"
     "}")
   "\n")
  "CSS for the generated mchoice note type.")

(defconst emacs-anki-mchoice-front-template
  (mapconcat
   #'identity
   '("<div class=\"mchoice-question\">{{Question}}</div>"
     "<div id=\"mchoice-choices\" hidden>{{Choices}}</div>"
     "<div id=\"mchoice-answers\" hidden>{{Answers}}</div>"
     "<div id=\"mchoice-settings\" hidden>{{Settings}}</div>"
     "<div id=\"mchoice-container\" class=\"mchoice-container\"></div>"
     ""
     "<script>"
     "/* anki-persistence v0.5.2 (inlined) */"
     "(function(){"
     "  var Persistence;"
     "  var isAvailable = false;"
     "  var storageKey = 'anki-persistence';"
     "  try {"
     "    if (typeof window.py !== 'undefined' || typeof window.qt !== 'undefined' || typeof sessionStorage !== 'undefined') {"
     "      isAvailable = true;"
     "    }"
     "  } catch(e) { isAvailable = false; }"
     "  Persistence = {"
     "    isAvailable: function() { return isAvailable; },"
     "    getItem: function(key) {"
     "      try {"
     "        if (typeof sessionStorage !== 'undefined') {"
     "          var raw = sessionStorage.getItem(storageKey);"
     "          var obj = raw ? JSON.parse(raw) : {};"
     "          return key in obj ? obj[key] : null;"
     "        }"
     "      } catch(e) {}"
     "      return null;"
     "    },"
     "    setItem: function(key, value) {"
     "      try {"
     "        if (typeof sessionStorage !== 'undefined') {"
     "          var raw = sessionStorage.getItem(storageKey);"
     "          var obj = raw ? JSON.parse(raw) : {};"
     "          obj[key] = value;"
     "          sessionStorage.setItem(storageKey, JSON.stringify(obj));"
     "          return true;"
     "        }"
     "      } catch(e) {}"
     "      return false;"
     "    },"
     "    removeItem: function(key) {"
     "      try {"
     "        if (typeof sessionStorage !== 'undefined') {"
     "          var raw = sessionStorage.getItem(storageKey);"
     "          var obj = raw ? JSON.parse(raw) : {};"
     "          delete obj[key];"
     "          sessionStorage.setItem(storageKey, JSON.stringify(obj));"
     "          return true;"
     "        }"
     "      } catch(e) {}"
     "      return false;"
     "    }"
     "  };"
     "  window.Persistence = Persistence;"
     "})();"
     ""
     "(function() {"
     "  var choicesRaw = (document.getElementById('mchoice-choices') || {}).innerHTML || '';"
     "  var answersRaw = (document.getElementById('mchoice-answers') || {}).textContent || '';"
     "  var settingsRaw = (document.getElementById('mchoice-settings') || {}).textContent || '';"
     "  var container = document.getElementById('mchoice-container');"
     "  if (!container) return;"
     ""
     "  var choices = choicesRaw.split(/<br\\s*\\/?>|\\n/).map(function(s) { return s.trim(); }).filter(Boolean);"
     "  if (!choices.length) { container.textContent = '(no choices)'; return; }"
     ""
     "  var answers = answersRaw.trim().split(/\\s+/).map(Number);"
     "  var numChoices = choices.length;"
     "  var answerFlags = answers.map(function(v) { return v === 1; });"
     "  // pad/truncate to match numChoices"
     "  while (answerFlags.length < numChoices) answerFlags.push(false);"
     "  answerFlags = answerFlags.slice(0, numChoices);"
     ""
     "  var settings = settingsRaw.trim().toLowerCase();"
     "  var doShuffle = (settings !== 'noshuffle');"
     ""
     "  var indices = [];"
     "  for (var j = 0; j < numChoices; j++) indices.push(j);"
     "  if (doShuffle) {"
     "    for (var k = numChoices - 1; k > 0; k--) {"
     "      var r = Math.floor(Math.random() * (k + 1));"
     "      var tmp = indices[k]; indices[k] = indices[r]; indices[r] = tmp;"
     "    }"
     "  }"
     ""
     "  var numCorrect = answerFlags.filter(Boolean).length;"
     "  var isSC = (numCorrect === 1);"
     ""
     "  var selected = {};"
     ""
     "  function saveState() {"
     "    var payload = { indices: indices, selected: selected };"
     "    if (window.Persistence && window.Persistence.isAvailable()) {"
     "      window.Persistence.setItem('mchoice-state', JSON.stringify(payload));"
     "    }"
     "  }"
     ""
     "  function flipCard() {"
     "    if (typeof pycmd !== 'undefined') { pycmd('ans'); }"
     "    else if (window.bridgeCommand) { window.bridgeCommand('ans'); }"
     "    else {"
     "      var showLink = document.getElementById('anki-show-answer-button');"
     "      if (showLink) showLink.click();"
     "      else {"
     "        var allLinks = document.querySelectorAll('a, button');"
     "        for (var li = 0; li < allLinks.length; li++) {"
     "          if (/show.answer/i.test(allLinks[li].textContent)) { allLinks[li].click(); break; }"
     "        }"
     "      }"
     "    }"
     "  }"
     ""
     "  indices.forEach(function(origIdx, displayPos) {"
     "    var div = document.createElement('div');"
     "    div.className = 'mchoice-option';"
     "    var marker = document.createElement('span');"
     "    marker.className = 'mchoice-marker';"
     "    var inputEl = document.createElement('input');"
     "    if (isSC) {"
     "      inputEl.type = 'radio';"
     "      inputEl.name = 'mchoice-sc';"
     "    } else {"
     "      inputEl.type = 'checkbox';"
     "    }"
     "    inputEl.style.marginRight = '0.5em';"
     "    var label = document.createElement('span');"
     "    label.innerHTML = choices[origIdx];"
     "    div.style.cursor = 'pointer';"
     "    div.appendChild(marker);"
     "    div.appendChild(inputEl);"
     "    div.appendChild(label);"
     "    container.appendChild(div);"
     "    function handleToggle() {"
     "      if (isSC) {"
     "        selected = {};"
     "        selected[origIdx] = true;"
     "        var allInputs = container.querySelectorAll('input');"
     "        for (var ai = 0; ai < allInputs.length; ai++) allInputs[ai].checked = false;"
     "        inputEl.checked = true;"
     "        saveState();"
     "        flipCard();"
     "      } else {"
     "        inputEl.checked = !inputEl.checked;"
     "        if (inputEl.checked) { selected[origIdx] = true; }"
     "        else { delete selected[origIdx]; }"
     "        saveState();"
     "      }"
     "    }"
     "    div.addEventListener('click', function(e) {"
     "      if (e.target === inputEl) return;"
     "      e.preventDefault();"
     "      handleToggle();"
     "    });"
     "    inputEl.addEventListener('change', function() {"
     "      if (isSC) {"
     "        selected = {};"
     "        selected[origIdx] = true;"
     "        saveState();"
     "        flipCard();"
     "      } else {"
     "        if (inputEl.checked) { selected[origIdx] = true; }"
     "        else { delete selected[origIdx]; }"
     "        saveState();"
     "      }"
     "    });"
     "  });"
     "}());"
     "</script>")
   "\n")
  "Front template for the mchoice note type.")

(defconst emacs-anki-mchoice-back-template
  (mapconcat
   #'identity
   '("<div class=\"mchoice-question\">{{Question}}</div>"
     "<div id=\"mchoice-choices\" hidden>{{Choices}}</div>"
     "<div id=\"mchoice-answers\" hidden>{{Answers}}</div>"
     "<div id=\"mchoice-settings\" hidden>{{Settings}}</div>"
     "<div id=\"mchoice-container\" class=\"mchoice-container\"></div>"
     "<div id=\"mchoice-result\" class=\"mchoice-result\"></div>"
     "{{#Sources}}<div class=\"mchoice-meta\"><em>Sources:</em> {{Sources}}</div>{{/Sources}}"
     "{{#Remarks}}<div class=\"mchoice-meta\"><em>Remarks:</em> {{Remarks}}</div>{{/Remarks}}"
     "{{#Extra}}<div class=\"mchoice-meta\">{{Extra}}</div>{{/Extra}}"
     ""
     "<script>"
     "/* anki-persistence v0.5.2 (inlined) */"
     "(function(){"
     "  var Persistence;"
     "  var isAvailable = false;"
     "  var storageKey = 'anki-persistence';"
     "  try {"
     "    if (typeof window.py !== 'undefined' || typeof window.qt !== 'undefined' || typeof sessionStorage !== 'undefined') {"
     "      isAvailable = true;"
     "    }"
     "  } catch(e) { isAvailable = false; }"
     "  Persistence = {"
     "    isAvailable: function() { return isAvailable; },"
     "    getItem: function(key) {"
     "      try {"
     "        if (typeof sessionStorage !== 'undefined') {"
     "          var raw = sessionStorage.getItem(storageKey);"
     "          var obj = raw ? JSON.parse(raw) : {};"
     "          return key in obj ? obj[key] : null;"
     "        }"
     "      } catch(e) {}"
     "      return null;"
     "    },"
     "    setItem: function(key, value) {"
     "      try {"
     "        if (typeof sessionStorage !== 'undefined') {"
     "          var raw = sessionStorage.getItem(storageKey);"
     "          var obj = raw ? JSON.parse(raw) : {};"
     "          obj[key] = value;"
     "          sessionStorage.setItem(storageKey, JSON.stringify(obj));"
     "          return true;"
     "        }"
     "      } catch(e) {}"
     "      return false;"
     "    },"
     "    removeItem: function(key) {"
     "      try {"
     "        if (typeof sessionStorage !== 'undefined') {"
     "          var raw = sessionStorage.getItem(storageKey);"
     "          var obj = raw ? JSON.parse(raw) : {};"
     "          delete obj[key];"
     "          sessionStorage.setItem(storageKey, JSON.stringify(obj));"
     "          return true;"
     "        }"
     "      } catch(e) {}"
     "      return false;"
     "    }"
     "  };"
     "  window.Persistence = Persistence;"
     "})();"
     ""
     "(function() {"
     "  var choicesRaw = (document.getElementById('mchoice-choices') || {}).innerHTML || '';"
     "  var answersRaw = (document.getElementById('mchoice-answers') || {}).textContent || '';"
     "  var container = document.getElementById('mchoice-container');"
     "  var resultDiv = document.getElementById('mchoice-result');"
     "  if (!container) return;"
     ""
     "  var choices = choicesRaw.split(/<br\\s*\\/?>|\\n/).map(function(s) { return s.trim(); }).filter(Boolean);"
     "  if (!choices.length) { container.textContent = '(no choices)'; return; }"
     ""
     "  var answers = answersRaw.trim().split(/\\s+/).map(Number);"
     "  var numChoices = choices.length;"
     "  var answerFlags = answers.map(function(v) { return v === 1; });"
     "  while (answerFlags.length < numChoices) answerFlags.push(false);"
     "  answerFlags = answerFlags.slice(0, numChoices);"
     ""
     "  var numCorrect = answerFlags.filter(Boolean).length;"
     "  var isSC = (numCorrect === 1);"
     ""
     "  var stateRaw = null;"
     "  if (window.Persistence && window.Persistence.isAvailable()) {"
     "    stateRaw = window.Persistence.getItem('mchoice-state');"
     "    window.Persistence.removeItem('mchoice-state');"
     "  }"
     ""
     "  if (stateRaw) {"
     "    var state = null;"
     "    try { state = JSON.parse(stateRaw); } catch(e) {}"
     "    if (state && state.indices && state.selected !== undefined) {"
     "      var indices = state.indices;"
     "      var selected = state.selected;"
     ""
     "      var correctSelected = 0;"
     "      var wrongSelected = 0;"
     "      var missedCount = 0;"
     ""
     "      indices.forEach(function(origIdx) {"
     "        var wasSelected = !!selected[origIdx];"
     "        var isAnswer = answerFlags[origIdx];"
     "        var div = document.createElement('div');"
     "        div.className = 'mchoice-option';"
     "        var marker = document.createElement('span');"
     "        marker.className = 'mchoice-marker';"
     "        if (wasSelected && isAnswer) {"
     "          div.classList.add('mchoice-correct');"
     "          marker.textContent = '\\u2713';"
     "          correctSelected++;"
     "        } else if (wasSelected && !isAnswer) {"
     "          div.classList.add('mchoice-wrong');"
     "          marker.textContent = '\\u2717';"
     "          wrongSelected++;"
     "        } else if (!wasSelected && isAnswer) {"
     "          div.classList.add('mchoice-missed');"
     "          marker.textContent = '\\u25cb';"
     "          missedCount++;"
     "        } else {"
     "          marker.textContent = '\\u25cb';"
     "        }"
     "        var label = document.createElement('span');"
     "        label.innerHTML = choices[origIdx];"
     "        div.appendChild(marker);"
     "        div.appendChild(label);"
     "        container.appendChild(div);"
     "      });"
     ""
     "      if (resultDiv) {"
     "        if (isSC) {"
     "          resultDiv.textContent = (correctSelected === 1) ? 'Correct!' : 'Wrong.';"
     "          resultDiv.style.color = (correctSelected === 1) ? '#065f46' : '#7f1d1d';"
     "        } else {"
     "          var wrongNotSelected = numChoices - numCorrect - wrongSelected;"
     "          if (wrongNotSelected < 0) wrongNotSelected = 0;"
     "          var score = Math.round((correctSelected + wrongNotSelected) / numChoices * 100);"
     "          resultDiv.textContent = 'Score: ' + score + '%';"
     "          resultDiv.style.color = (score >= 100) ? '#065f46' : (score >= 50 ? '#92400e' : '#7f1d1d');"
     "        }"
     "      }"
     "    } else { stateRaw = null; }"
     "  }"
     ""
     "  if (!stateRaw) {"
     "    for (var i = 0; i < numChoices; i++) {"
     "      var div = document.createElement('div');"
     "      div.className = 'mchoice-option';"
     "      if (answerFlags[i]) div.classList.add('mchoice-correct');"
     "      var marker = document.createElement('span');"
     "      marker.className = 'mchoice-marker';"
     "      marker.textContent = answerFlags[i] ? '\\u2713' : '\\u25cb';"
     "      var label = document.createElement('span');"
     "      label.innerHTML = choices[i];"
     "      div.appendChild(marker);"
     "      div.appendChild(label);"
     "      container.appendChild(div);"
     "    }"
     "    if (resultDiv) {"
     "      resultDiv.textContent = '(Selection state unavailable)';"
     "      resultDiv.style.color = '#6b7280';"
     "      resultDiv.style.fontWeight = 'normal';"
     "    }"
     "  }"
     "}());"
     "</script>")
   "\n")
  "Back template for the mchoice note type.")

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

(defun emacs-anki--org-mchoice-shuffle-normalize ()
  "Read ANKI_MCHOICE_SHUFFLE from current org entry.
Returns \"shuffle\" (default) or \"noshuffle\"."
  (let* ((raw (org-entry-get nil "ANKI_MCHOICE_SHUFFLE" nil t))
         (val (and raw (downcase (string-trim raw)))))
    (if (member val '("nil" "false" "0" "no"))
        "noshuffle"
      "shuffle")))

(defun emacs-anki--org-mchoice-parse-choices ()
  "Parse checkbox list from current subtree body.
Returns plist (:choices LIST :answers LIST) where each answer is 1 (on) or 0 (off).
Handles both [X] and [x] as checked (org-element only recognizes uppercase [X] as `on')."
  (save-excursion
    (org-back-to-heading t)
    (org-end-of-meta-data t)
    (let ((start (point)))
      (org-end-of-subtree t)
      (let ((end (point)))
        (save-restriction
          (narrow-to-region start end)
          (let* ((tree (org-element-parse-buffer))
                 (choices '())
                 (answers '()))
            (org-element-map tree 'item
              (lambda (item)
                (let* ((checkbox (org-element-property :checkbox item))
                       (item-begin (org-element-property :begin item))
                       (cb-begin (org-element-property :contents-begin item))
                       (cb-end (org-element-property :contents-end item))
                       ;; org-element in org 9.7 only sets :checkbox to `on' for [X]
                       ;; (uppercase). Detect lowercase [x] via raw text.
                       ;; Support all bullet types: -, +, *, 1., 1), a., a), A., A)
                       (checked (or (eq checkbox 'on)
                                    (and item-begin
                                         (save-excursion
                                           (goto-char item-begin)
                                           (looking-at "[ \t]*\\(?:[-+*]\\|[0-9]+[.)]\\|[a-zA-Z][.)]\\)[ \t]+\\[x\\]")))))
                       (text (when (and cb-begin cb-end)
                               (string-trim
                                (buffer-substring-no-properties cb-begin cb-end)))))
                  ;; Only include items that have a checkbox (on or off)
                  (when (and text (or checkbox checked))
                    (push text choices)
                    (push (if checked 1 0) answers)))))
            (list :choices (nreverse choices) :answers (nreverse answers))))))))

(defun emacs-anki--org-subtree-fields-mchoice ()
  "Extract fields from current org subtree for an mchoice note.
Returns plist (:fields ALIST)."
  (let* ((heading (org-get-heading t t t t))
         (html (org-export-string-as heading 'html t '(:with-toc nil)))
         (parsed (emacs-anki--org-mchoice-parse-choices))
         (choices (plist-get parsed :choices))
         (answers (plist-get parsed :answers))
         (settings (emacs-anki--org-mchoice-shuffle-normalize))
         (num-correct (cl-count 1 answers))
         (num-choices (length choices))
         (sources (or (org-entry-get nil "ANKI_SOURCES") ""))
         (remarks (or (org-entry-get nil "ANKI_REMARKS") "")))
    (when (< num-choices 2)
      (user-error "mchoice: at least 2 choices required, found %d" num-choices))
    (when (= num-correct 0)
      (user-error "mchoice: at least 1 correct answer ([x]) required"))
    (when (= num-correct num-choices)
      (display-warning 'emacs-anki
                       "mchoice: all choices are marked correct"
                       :warning))
    (let* ((choices-str (mapconcat #'identity choices "<br>"))
           (answers-str (mapconcat #'number-to-string answers " ")))
      (list :fields
            `(("Question" . ,html)
              ("Choices"  . ,choices-str)
              ("Answers"  . ,answers-str)
              ("Settings" . ,settings)
              ("Sources"  . ,sources)
              ("Remarks"  . ,remarks)
              ("Extra"    . ""))))))

;;; Study mode rendering

(declare-function emacs-anki--study-field-value "emacs-anki" (field &optional card))
(declare-function emacs-anki--study-field-keys-lowercase "emacs-anki" (&optional card))

(defvar emacs-anki--study-card)
(defvar emacs-anki--study-show-back)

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

(defvar emacs-anki--mchoice-state nil
  "Global mchoice selection state for the current study session.
Plist: (:shuffled-items ITEMS :selections SELECTIONS :mode MODE)
where ITEMS is a list of (text . correct-p) pairs,
SELECTIONS is a vector of booleans, MODE is `sc' or `mc'.")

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

(defun emacs-anki--study-render-mchoice-from-fields (&optional card is-back)
  "Render mchoice card from CARD fields for Emacs study mode.
IS-BACK when non-nil renders the answer side.
Returns an HTML string."
  (let* ((target (or card (bound-and-true-p emacs-anki--study-card)))
         (question (or (emacs-anki--study-field-value "question" target) ""))
         (choices-raw (or (emacs-anki--study-field-value "choices" target) ""))
         (answers-raw (or (emacs-anki--study-field-value "answers" target) ""))
         (settings-raw (downcase (string-trim
                                  (or (emacs-anki--study-field-value "settings" target) ""))))
         ;; Split choices on <br> (case-insensitive)
         (choices (cl-remove-if #'string-empty-p
                                (mapcar #'string-trim
                                        (split-string choices-raw
                                                      "<br[ \t]*/?>\\|<br>" t))))
         ;; answers-raw is space-separated 0/1 flags
         (answer-flags (mapcar (lambda (s) (not (string= s "0")))
                               (split-string (string-trim answers-raw) "[ \t]+" t)))
         ;; Build (text . correct-p) pairs
         (items (cl-mapcar (lambda (text correct-p) (cons text correct-p))
                           choices answer-flags))
         (do-shuffle (not (string= settings-raw "noshuffle")))
         (shuffled-items (if do-shuffle (emacs-anki--mchoice-shuffle items) items))
         (num-correct (cl-count-if #'identity answer-flags))
         (mode (if (= num-correct 1) 'sc 'mc)))
    (if (not is-back)
        ;; Front side
        (progn
          (setq emacs-anki--mchoice-state
                (list :shuffled-items shuffled-items
                      :selections (make-vector (length shuffled-items) nil)
                      :mode mode))
          (let* ((marker-sym (if (eq mode 'sc) "○" "☐"))
                 (choices-html
                  (mapconcat
                   (lambda (pair)
                     (let ((idx (cl-position pair shuffled-items :test #'eq)))
                       (format "<div><span>[%s] %d.</span> %s</div>"
                               marker-sym
                               (1+ (or idx 0))
                               (car pair))))
                   shuffled-items
                   "\n")))
            (format "<div>%s</div>\n<div>\n%s\n</div>"
                    question
                    choices-html)))
      ;; Back side
      (let* ((state emacs-anki--mchoice-state)
             (items-to-use (if state
                               (plist-get state :shuffled-items)
                             shuffled-items))
             (selections (and state (plist-get state :selections)))
             (correct-count 0)
             (wrong-count 0)
             (choices-html
              (mapconcat
               (lambda (pair)
                 (let* ((idx (if items-to-use
                                 (cl-position pair items-to-use :test #'eq)
                               0))
                        (selected (and selections idx (aref selections idx)))
                        (correct-p (cdr pair))
                        (text (car pair))
                        (marker (cond
                                 ((and selected correct-p)
                                  (cl-incf correct-count)
                                  "✓")
                                 ((and selected (not correct-p))
                                  (cl-incf wrong-count)
                                  "✗")
                                 ((and (not selected) correct-p)
                                  "✓ (missed)")
                                 (t "○"))))
                   (format "<div><span>[%s]</span> %s</div>"
                           marker text)))
               items-to-use
               "\n"))
             (result-line
              (cond
               ((eq mode 'sc)
                (if (= correct-count 1) "Correct!" "Wrong."))
               (t
                (let* ((n (length items-to-use))
                       (wrong-not-selected (- n num-correct wrong-count))
                       (wrong-not-selected (max 0 wrong-not-selected))
                       (score (if (> n 0)
                                  (round (* (/ (float (+ correct-count wrong-not-selected)) n) 100))
                                0)))
                  (format "Correct: %d%%" score))))))
        (format "<div>%s</div>\n<div>\n%s\n</div>\n<div>%s</div>"
                question
                choices-html
                result-line)))))

(defun emacs-anki--mchoice-apply-faces ()
  "Apply faces to mchoice markers in the current buffer after SHR rendering."
  (save-excursion
    (goto-char (point-min))
    (while (not (eobp))
      (let* ((line-start (line-beginning-position))
             (line-end (line-end-position))
             (line-text (buffer-substring-no-properties line-start line-end)))
        (cond
         ((string-match-p "✓ (missed)" line-text)
          (put-text-property line-start line-end 'face 'emacs-anki-mchoice-missed-face))
         ((string-match-p "\\`[[:space:]]*✓" line-text)
          (put-text-property line-start line-end 'face 'emacs-anki-mchoice-correct-face))
         ((string-match-p "\\`[[:space:]]*✗" line-text)
          (put-text-property line-start line-end 'face 'emacs-anki-mchoice-wrong-face))
         ((string-match-p "\\`[[:space:]]*\\(Correct!\\|Wrong\\.\\|Correct: [0-9]+%\\)" line-text)
          (let ((face (cond
                       ((string-match-p "Correct!" line-text)
                        'emacs-anki-mchoice-correct-face)
                       ((string-match-p "Wrong\\." line-text)
                        'emacs-anki-mchoice-wrong-face)
                       (t 'emacs-anki-mchoice-correct-face))))
            (put-text-property line-start line-end 'face face)))))
      (forward-line 1))))

;;; Interactive selection support

(declare-function emacs-anki-study-show-answer "emacs-anki" ())

(defvar emacs-anki--mchoice-front-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'emacs-anki--mchoice-toggle-at-point)
    (define-key map (kbd "C-c C-c") #'emacs-anki--mchoice-confirm)
    (cl-loop for i from 1 to 9
             do (let ((n i))
                  (define-key map (kbd (number-to-string n))
                    (lambda () (interactive) (emacs-anki--mchoice-toggle-index n)))))
    (define-key map [down-mouse-1] #'emacs-anki--mchoice-toggle-at-click)
    (define-key map [mouse-1] #'ignore)
    map)
  "Overlay keymap for mchoice choice lines on the front of the card.")

(defun emacs-anki--mchoice-toggle-index (idx)
  "Toggle selection of choice at 1-based IDX."
  (let* ((state emacs-anki--mchoice-state)
         (selections (and state (plist-get state :selections)))
         (mode (and state (plist-get state :mode)))
         (zero-idx (1- idx)))
    (when (and selections (>= zero-idx 0) (< zero-idx (length selections)))
      (cond
       ((eq mode 'sc)
        ;; Clear all, select only this one
        (cl-loop for i from 0 below (length selections)
                 do (aset selections i nil))
        (aset selections zero-idx t))
       ((eq mode 'mc)
        ;; Toggle this selection
        (aset selections zero-idx (not (aref selections zero-idx)))))
      (emacs-anki--mchoice-refresh-display)
      (when (eq mode 'sc)
        (emacs-anki--mchoice-reveal-answer)))))

(defun emacs-anki--mchoice-toggle-at-point ()
  "Toggle the mchoice selection at point."
  (interactive)
  (let ((idx (get-text-property (point) 'mchoice-index)))
    (when idx
      (emacs-anki--mchoice-toggle-index idx))))

(defun emacs-anki--mchoice-toggle-at-click (event)
  "Toggle the mchoice selection at click EVENT."
  (interactive "e")
  (let* ((pos (posn-point (event-end event)))
         (idx (get-text-property pos 'mchoice-index)))
    (when idx
      (emacs-anki--mchoice-toggle-index idx))))

(defun emacs-anki--mchoice-confirm ()
  "Confirm MC selection and reveal answer."
  (interactive)
  (let* ((state emacs-anki--mchoice-state)
         (mode (and state (plist-get state :mode))))
    (when (eq mode 'mc)
      (emacs-anki--mchoice-reveal-answer))))

(defun emacs-anki--mchoice-reveal-answer ()
  "Reveal the answer by calling `emacs-anki-study-show-answer'."
  (emacs-anki-study-show-answer))

(defun emacs-anki--mchoice-refresh-display ()
  "Update marker characters in the buffer to reflect current selection state."
  (let* ((state emacs-anki--mchoice-state)
         (selections (and state (plist-get state :selections)))
         (mode (and state (plist-get state :mode))))
    (when selections
      (let ((inhibit-read-only t))
        (save-excursion
          (goto-char (point-min))
          (while (not (eobp))
            (let ((idx (get-text-property (point) 'mchoice-index)))
              (when (and idx (>= (1- idx) 0) (< (1- idx) (length selections)))
                (let* ((zero-idx (1- idx))
                       (selected (aref selections zero-idx))
                       (empty-marker (if (eq mode 'sc) "○" "☐"))
                       (filled-marker (if (eq mode 'sc) "●" "☑"))
                       (new-marker (if selected filled-marker empty-marker))
                       (line-start (line-beginning-position))
                       (line-end (line-end-position))
                       (line-text (buffer-substring-no-properties line-start line-end)))
                  ;; Replace marker between [ and ] preserving text properties
                  (save-excursion
                    (goto-char line-start)
                    (when (re-search-forward "\\[\\([○●☐☑]\\)\\]" line-end t)
                      (let ((marker-start (match-beginning 1))
                            (marker-end (match-end 1))
                            (props (text-properties-at line-start)))
                        (delete-region marker-start marker-end)
                        (goto-char marker-start)
                        (insert (apply #'propertize new-marker props))))))))
            (forward-line 1)))))))

(defun emacs-anki--mchoice-attach-properties ()
  "Attach mchoice-index and keymap text properties to choice lines after SHR render."
  (save-excursion
    (goto-char (point-min))
    (let ((idx 0))
      (while (not (eobp))
        (let ((line-start (line-beginning-position))
              (line-end (line-end-position)))
          (let ((line-text (buffer-substring-no-properties line-start line-end)))
            (when (string-match "\\[\\([○●☐☑]\\)\\]" line-text)
              (cl-incf idx)
              (put-text-property line-start line-end 'mchoice-index idx)
              (put-text-property line-start line-end 'keymap emacs-anki--mchoice-front-map)
              (put-text-property line-start line-end 'mouse-face 'highlight)
              (put-text-property line-start line-end 'cursor-sensor-functions nil))))
        (forward-line 1)))))

(defun emacs-anki--mchoice-cleanup ()
  "Clear mchoice selection state."
  (setq emacs-anki--mchoice-state nil))

(provide 'emacs-anki-mchoice)
;;; emacs-anki-mchoice.el ends here
