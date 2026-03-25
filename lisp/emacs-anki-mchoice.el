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
     "  cursor: default;"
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
     "  var choicesRaw = (document.getElementById('mchoice-choices') || {}).textContent || '';"
     "  var answersRaw = (document.getElementById('mchoice-answers') || {}).textContent || '';"
     "  var settingsRaw = (document.getElementById('mchoice-settings') || {}).textContent || '';"
     "  var container = document.getElementById('mchoice-container');"
     "  if (!container) return;"
     ""
     "  var choices = choicesRaw.split(/<br\\s*\\/?>|\\n/).map(function(s) { return s.trim(); }).filter(Boolean);"
     "  if (!choices.length) { container.textContent = '(no choices)'; return; }"
     ""
     "  var answerBits = parseInt(answersRaw.trim(), 10);"
     "  if (!Number.isFinite(answerBits) || answerBits < 0) answerBits = 0;"
     "  var numChoices = choices.length;"
     "  var answerFlags = [];"
     "  for (var i = 0; i < numChoices; i++) {"
     "    answerFlags.push(!!(answerBits & (1 << i)));"
     "  }"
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
     "    div.appendChild(marker);"
     "    div.appendChild(inputEl);"
     "    div.appendChild(label);"
     "    container.appendChild(div);"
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
     "  var choicesRaw = (document.getElementById('mchoice-choices') || {}).textContent || '';"
     "  var answersRaw = (document.getElementById('mchoice-answers') || {}).textContent || '';"
     "  var container = document.getElementById('mchoice-container');"
     "  var resultDiv = document.getElementById('mchoice-result');"
     "  if (!container) return;"
     ""
     "  var choices = choicesRaw.split(/<br\\s*\\/?>|\\n/).map(function(s) { return s.trim(); }).filter(Boolean);"
     "  if (!choices.length) { container.textContent = '(no choices)'; return; }"
     ""
     "  var answerBits = parseInt(answersRaw.trim(), 10);"
     "  if (!Number.isFinite(answerBits) || answerBits < 0) answerBits = 0;"
     "  var numChoices = choices.length;"
     "  var answerFlags = [];"
     "  for (var i = 0; i < numChoices; i++) {"
     "    answerFlags.push(!!(answerBits & (1 << i)));"
     "  }"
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
  (let* ((raw (org-entry-get nil "ANKI_MCHOICE_SHUFFLE"))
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
                       (checked (or (eq checkbox 'on)
                                    (and item-begin
                                         (save-excursion
                                           (goto-char item-begin)
                                           (looking-at "[ \t]*[-+*][ \t]+\\[x\\]")))))
                       (text (when (and cb-begin cb-end)
                               (string-trim
                                (buffer-substring-no-properties cb-begin cb-end)))))
                  (when text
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

(provide 'emacs-anki-mchoice)
;;; emacs-anki-mchoice.el ends here
