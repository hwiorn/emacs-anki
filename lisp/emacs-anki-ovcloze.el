;;; emacs-anki-ovcloze.el --- OVCloze model and style helpers -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;; Author: emacs-anki contributors

(require 'cl-lib)
(require 'subr-x)

(defvar emacs-anki-org-ovcloze-source)
(defvar emacs-anki-org-ovcloze-line-end)
(defvar emacs-anki-org-ovcloze-context-size)
(defvar emacs-anki-org-ovcloze-template-style)
(defvar emacs-anki-org-ovcloze-note-type)
(defvar emacs-anki-org-ovcloze-max-fields)
(defvar org-list-allow-alphabetical)

(declare-function org-entry-get "org" (pom property &optional inherit literal-nil))
(declare-function org-get-heading "org" (&optional no-tags no-todo no-priority no-comment))
(declare-function org-mode "org" ())

(declare-function org-element-parse-buffer "org-element" (&optional granularity visible-only keep-deferred))
(declare-function org-element-map "org-element" (data types fun &optional info first-match no-recursion with-affiliated))
(declare-function org-element-property "org-element" (property element &optional dflt force-undefer))
(declare-function org-element-type "org-element" (datum))
(declare-function org-element-contents "org-element" (element))

(declare-function emacs-anki--org-subtree-body-raw "emacs-anki" ())
(declare-function emacs-anki--study-ovcloze-collect-tokens "emacs-anki" (original))

(defconst emacs-anki-ovcloze-front-template
  (mapconcat
   #'identity
   '("{{#Title}}<div class=\"ovcloze-title\">{{Title}}</div>{{/Title}}"
      "<div id=\"ovcloze-original\" hidden>{{Original}}</div>"
      "<div id=\"ovcloze-settings\" hidden>{{Settings}}</div>"
      "<div id=\"ovcloze-anki-rendered\" hidden>{{cloze:Original}}</div>"
      "<div id=\"ovcloze-question\"></div>"
     ""
     "<script>"
     "(function() {"
     "  function parseConfig(raw) {"
     "    var parts = String(raw || '').split(/[,\\s|;]+/);"
     "    var context = parseInt(parts[0] || '1', 10);"
     "    var mode = String(parts[1] || 'list').toLowerCase();"
     "    var lineEnd = String(parts[2] || 'line').toLowerCase();"
     "    var windowSize = parseInt(parts[3] || '20', 10);"
      "    if (!Number.isFinite(context) || context < 0) context = 0;"
      "    if (!Number.isFinite(windowSize) || windowSize < 1) windowSize = 20;"
      "    if (!mode) mode = 'list';"
      "    if (!lineEnd) lineEnd = 'line';"
      "    if (['list', 'auto', 'unordered', 'paragraph', 'line'].indexOf(mode) < 0) mode = 'list';"
      "    if (['line', 'punctuation', 'paragraph'].indexOf(lineEnd) < 0) lineEnd = 'line';"
      "    return { context: context, mode: mode, lineEnd: lineEnd, windowSize: windowSize };"
      "  }"
     ""
     "  function currentClozeIndex() {"
     "    var bodyClass = (document.body && document.body.className) || '';"
     "    var bodyMatch = bodyClass.match(/(^|\\s)card(\\d+)(\\s|$)/);"
     "    if (bodyMatch && bodyMatch[2]) return Math.max(1, parseInt(bodyMatch[2], 10) || 1);"
     "    var qa = document.getElementById('qa_box');"
     "    if (qa && qa.className) {"
     "      var qaMatch = qa.className.match(/(^|\\s)card(\\d+)(\\s|$)/);"
     "      if (qaMatch && qaMatch[2]) return Math.max(1, parseInt(qaMatch[2], 10) || 1);"
     "    }"
     "    return 1;"
     "  }"
     ""
     "  function collectClozes(originalHtml) {"
      "    var pattern = /\\{\\{c(\\d+)::([\\s\\S]*?)(::([\\s\\S]*?))?\\}\\}/g;"
      "    var raw = String(originalHtml || '');"
      "    var lastEnd = 0;"
      "    var parsed = [];"
      "    var m;"
      "    while ((m = pattern.exec(raw)) !== null) {"
      "      var idx = parseInt(m[1], 10);"
      "      if (!Number.isFinite(idx) || idx < 1) continue;"
      "      var between = raw.slice(lastEnd, m.index);"
      "      var nlCount = (between.match(/\\n/g) || []).length;"
      "      var brCount = (between.match(/<br\\s*\\/?>/gi) || []).length;"
      "      var gapBefore = Math.max(0, (nlCount + brCount) - 1);"
      "      parsed[idx - 1] = {"
      "        content: m[2] || '',"
      "        placeholder: m[4] || '...',"
      "        gapBefore: gapBefore"
      "      };"
      "      lastEnd = pattern.lastIndex;"
      "    }"
     "    var compacted = [];"
     "    for (var i = 0; i < parsed.length; i++) {"
     "      if (parsed[i]) compacted.push(parsed[i]);"
     "    }"
     "    return compacted;"
     "  }"
     ""
      "  function windowRange(total, current, windowSize, context) {"
      "    if (total <= windowSize) return { start: 0, end: total };"
      "    var ctx = Math.max(0, Number(context || 0));"
      "    var start = Math.min(Math.max(0, (current - 1) - ctx), total - windowSize);"
      "    return { start: start, end: start + windowSize };"
      "  }"
     ""
     "  function render() {"
     "    var originalNode = document.getElementById('ovcloze-original');"
     "    var settingsNode = document.getElementById('ovcloze-settings');"
     "    var targetNode = document.getElementById('ovcloze-question');"
     "    if (!originalNode || !targetNode) return;"
     ""
     "    var cfg = parseConfig(settingsNode ? settingsNode.textContent : '');"
     "    var clozes = collectClozes(originalNode.innerHTML);"
     "    var total = clozes.length;"
     "    if (!total) {"
     "      targetNode.innerHTML = '';"
     "      return;"
     "    }"
     ""
     "    var current = Math.max(1, Math.min(total, currentClozeIndex()));"
     "    var isBack = !!document.getElementById('ovcloze-is-back');"
      "    var range = windowRange(total, current, cfg.windowSize, cfg.context);"
     ""
      "    var unorderedMode = (cfg.mode === 'unordered');"
      "    var listMode = (cfg.mode === 'list' || cfg.mode === 'auto');"
      "    var lineMode = (cfg.mode === 'line');"
      "    var paragraphBlockMode = (cfg.mode === 'paragraph' && cfg.lineEnd === 'paragraph');"
      "    var html = [];"
     ""
      "    if (range.start === 0) {"
      "      html.push('<div class=\"ovcloze-edge\">[Beginning]</div>');"
      "    }"
     ""
     "    for (var i = range.start; i < range.end; i++) {"
     "      var active = (i + 1) === current;"
     "      var token = clozes[i];"
      "      var inContext = i < (current - 1) && i >= ((current - 1) - cfg.context);"
      "      var shown = active"
      "        ? (isBack ? token.content : ('[' + token.placeholder + ']'))"
      "        : (inContext ? token.content : '[...]');"
      "      var idxLabel = String(i + 1);"
      "      var gapBefore = Number(token.gapBefore || 0);"

      "      if (lineMode && gapBefore > 0) {"
      "        for (var g = 0; g < gapBefore; g++) {"
      "          html.push('<div class=\"ovcloze-line-gap\"></div>');"
      "        }"
      "      }"
     ""
      "      if (unorderedMode) {"
      "        html.push("
      "          '<div class=\"ovcloze-row' + (active ? ' ovcloze-active' : '') + '\">' +"
      "          '<span class=\"ovcloze-bullet\">•</span> ' +"
      "          '<span class=\"ovcloze-body\">' + shown + '</span>' +"
      "          '</div>'"
      "        );"
      "      } else if (listMode) {"
      "        html.push("
      "          '<div class=\"ovcloze-row' + (active ? ' ovcloze-active' : '') + '\">' +"
      "          '<span class=\"ovcloze-index\">' + idxLabel + '.</span> ' +"
     "          '<span class=\"ovcloze-body\">' + shown + '</span>' +"
     "          '</div>'"
     "        );"
      "      } else if (lineMode) {"
      "        html.push("
      "          '<div class=\"ovcloze-line' + (active ? ' ovcloze-active' : '') + '\">' +"
      "          '<span class=\"ovcloze-index\">' + idxLabel + '.</span> ' +"
      "          '<span class=\"ovcloze-line-body\">' + shown + '</span>' +"
      "          '</div>'"
      "        );"
      "      } else if (paragraphBlockMode) {"
      "        html.push("
      "          '<p class=\"ovcloze-paragraph' + (active ? ' ovcloze-active' : '') + '\">' + shown + '</p>'"
      "        );"
      "      } else {"
      "        html.push("
      "          '<span class=\"ovcloze-sentence-part' + (active ? ' ovcloze-active' : '') + '\">' + shown + '</span>'"
      "        );"
      "      }"
     "    }"
     ""
      "    if (range.end === total) {"
      "      html.push('<div class=\"ovcloze-edge\">[End]</div>');"
      "    }"
     ""
      "    if (listMode || unorderedMode || lineMode || paragraphBlockMode) {"
      "      targetNode.innerHTML = html.join('\\n');"
      "    } else {"
      "      targetNode.innerHTML = '<div class=\"ovcloze-sentence\">' + html.join(' ') + '</div>';"
      "    }"
     ""
     "    var activeNode = targetNode.querySelector('.ovcloze-active');"
     "    if (activeNode && activeNode.scrollIntoView) {"
     "      try {"
     "        activeNode.scrollIntoView({ block: 'center', inline: 'nearest' });"
     "      } catch (_err) {"
     "        activeNode.scrollIntoView(true);"
     "      }"
     "    }"
     "  }"
     ""
     "  if (document.readyState === 'complete') render();"
     "  else document.addEventListener('DOMContentLoaded', render);"
     "  window.addEventListener('load', render);"
     "})();"
     "</script>")
   "\n")
  "Front template for the generated ovcloze note type.")

(defconst emacs-anki-ovcloze-back-template
  (mapconcat
   #'identity
   '("<div id=\"ovcloze-is-back\" hidden>{{cloze:Original}}</div>"
      "{{FrontSide}}"
      "{{#Sources}}<div class=\"ovcloze-meta ovcloze-sources\">{{Sources}}</div>{{/Sources}}"
      "{{#Remarks}}<div class=\"ovcloze-meta ovcloze-remarks\">{{Remarks}}</div>{{/Remarks}}"
      "{{#Extra}}<div class=\"ovcloze-extra\">{{Extra}}</div>{{/Extra}}")
   "\n")
  "Back template for the generated ovcloze note type.")

(defconst emacs-anki-ovcloze-css
  (mapconcat
   #'identity
   '(".card {"
     "  text-align: left;"
     "}"
     ""
     ".ovcloze-title {"
     "  font-size: 1.05em;"
     "  font-weight: 700;"
     "  margin-bottom: 0.5em;"
     "}"
     ""
     ".ovcloze-row {"
     "  margin: 0.22em 0;"
     "  padding: 0.22em 0.48em;"
     "  border-left: 3px solid #6b7280;"
     "  background: #f8fafc;"
     "}"

      ".ovcloze-line {"
      "  margin: 0.22em 0;"
      "  padding: 0.22em 0.48em;"
      "  border-left: 3px solid #6b7280;"
      "  background: #f8fafc;"
      "}"

      ".ovcloze-line-body {"
      "  white-space: pre-wrap;"
      "}"

      ".ovcloze-line-gap {"
      "  height: 0.9em;"
      "}"
     ""
     ".ovcloze-index {"
     "  color: #6b7280;"
     "  font-weight: 600;"
     "}"
     ""
     ".ovcloze-active {"
     "  color: #1d4ed8;"
     "  font-weight: 700;"
     "}"
     ""
     ".ovcloze-edge {"
     "  color: #6b7280;"
     "  font-style: italic;"
     "  margin: 0.3em 0;"
     "}"
     ""
     ".ovcloze-sentence {"
     "  line-height: 1.7;"
     "}"
     ""
      ".ovcloze-sentence-part {"
      "  display: inline;"
      "}"
      ""
      ".ovcloze-paragraph {"
      "  margin: 0.95em 0;"
      "  line-height: 1.65;"
      "}"
     ""
     ".ovcloze-extra {"
     "  margin-top: 0.8em;"
     "  color: #4b5563;"
     "}"
     ""
     ".ovcloze-meta {"
     "  margin-top: 0.6em;"
     "  color: #4b5563;"
     "  font-size: 0.95em;"
     "}")
   "\n")
  "CSS for the generated ovcloze note type.")

(defun emacs-anki-ovcloze-note-type-spec (&optional note-type-name)
  "Return ovcloze note-type provisioning spec for the bridge.

The templates render every card from `Original\' alone, so the note type
carries no per-deletion field: a field per deletion would store the whole
text once per deletion, which is what turns a long note into a huge one.
`Full\' stays declared because notes written before that stored their text
there, and the study renderer still falls back to it."
  (let* ((name (string-trim (or note-type-name emacs-anki-org-ovcloze-note-type "")))
         (resolved-name (if (string-empty-p name)
                            "Cloze (ovcloze)"
                          name)))
    `((name . ,resolved-name)
      (type . "cloze")
      (fields . ("Title" "Front" "Original" "Sequence"
                 "Full" "Sources" "Remarks" "Settings" "Extra"))
      (templates . (((name . "Card 1")
                     (qfmt . ,emacs-anki-ovcloze-front-template)
                     (afmt . ,emacs-anki-ovcloze-back-template))))
      (css . ,emacs-anki-ovcloze-css))))

(defun emacs-anki--org-style-name (style &optional _target)
  (pcase style
    ('field-headings "field-headings")
    ('heading-body "heading-body")
    ('remnote "heading-body")
    ('ovcloze "ovcloze")
    ('overlapper "overlap")
    ('lpcg "lpcg")
    ('mchoice "mchoice")
    (_ "heading-body")))

(defun emacs-anki--org-overlap-derived-style-p (style)
  (memq style '(ovcloze overlapper lpcg)))

(defun emacs-anki--org-overlap-defaults ()
  `((mode . ,emacs-anki-org-ovcloze-source)
    (lineEnd . ,emacs-anki-org-ovcloze-line-end)
    (context . ,(max 0 emacs-anki-org-ovcloze-context-size))
    (templateStyle . ,emacs-anki-org-ovcloze-template-style)))

(defun emacs-anki--org-overlap-mode-normalize (value default)
  (let ((raw (downcase (string-trim (format "%s" (or value ""))))))
    (pcase raw
      ((or "" "default") default)
      ((or "auto") 'auto)
      ((or "list" "items") 'list)
      ((or "line" "lines") 'line)
      ((or "unordered" "bullet" "bullets") 'unordered)
      ((or "paragraph" "text") 'paragraph)
      (_ default))))

(defun emacs-anki--org-overlap-line-end-normalize (value default)
  (let ((raw (downcase (string-trim (format "%s" (or value ""))))))
    (pcase raw
      ((or "" "default") default)
      ((or "line" "line-end") 'line)
      ((or "sentence" "punctuation") 'punctuation)
      ((or "paragraph" "paragraph-break") 'paragraph)
      (_ default))))

(defun emacs-anki--org-overlap-context-normalize (value default)
  (let* ((raw (string-trim (format "%s" (or value ""))))
         (parsed (and (not (string-empty-p raw))
                      (string-match-p "\\`[0-9]+\\'" raw)
                      (string-to-number raw))))
    (max 0 (or parsed default 0))))

(defun emacs-anki--org-overlap-template-style-normalize (value default)
  (let ((raw (downcase (string-trim (format "%s" (or value ""))))))
    (pcase raw
      ((or "" "default") default)
      ((or "anki") 'anki)
      ((or "emacs-anki" "emacs_anki" "emacsanki") 'emacs-anki)
      ((or "overlapper" "cloze-overlapper" "cloze_overlapper") 'overlapper)
      (_ default))))

(defun emacs-anki--org-overlap-settings-resolved (&optional value &rest _ignored)
  (let* ((defaults (emacs-anki--org-overlap-defaults))
         (mode-default (alist-get 'mode defaults nil nil #'equal))
         (line-end-default (alist-get 'lineEnd defaults nil nil #'equal))
         (context-default (alist-get 'context defaults nil nil #'equal))
         (template-style-default (alist-get 'templateStyle defaults nil nil #'equal))
         (mode-raw (and (listp value) (alist-get 'mode value nil nil #'equal)))
         (line-end-raw (and (listp value) (alist-get 'lineEnd value nil nil #'equal)))
         (context-raw (and (listp value) (alist-get 'context value nil nil #'equal)))
         (template-style-raw (and (listp value) (alist-get 'templateStyle value nil nil #'equal)))
         (mode (emacs-anki--org-overlap-mode-normalize mode-raw mode-default))
         (line-end (emacs-anki--org-overlap-line-end-normalize line-end-raw line-end-default))
         (context (emacs-anki--org-overlap-context-normalize context-raw context-default))
         (template-style (emacs-anki--org-overlap-template-style-normalize
                          template-style-raw
                          template-style-default)))
    `((mode . ,mode)
      (lineEnd . ,line-end)
      (context . ,context)
      (templateStyle . ,template-style))))

(defun emacs-anki--org-overlap-settings-from-entry (&rest _ignored)
  `((mode . ,(emacs-anki--org-overlap-mode-from-entry))
    (lineEnd . ,(emacs-anki--org-overlap-line-end-from-entry))
    (context . ,(emacs-anki--org-overlap-context-size-from-entry))
    (templateStyle . ,(emacs-anki--org-overlap-template-style-from-entry))))

(defun emacs-anki--org-entry-first-nonempty (keys)
  (let (value)
    (while (and keys (string-empty-p (or value "")))
      (setq value (string-trim (or (org-entry-get (point) (car keys) t) "")))
      (setq keys (cdr keys)))
    (or value "")))

(defun emacs-anki--org-overlap-mode-from-entry (&rest _ignored)
  (let* ((defaults (emacs-anki--org-overlap-defaults))
         (default-mode (alist-get 'mode defaults nil nil #'equal))
         (raw (emacs-anki--org-entry-first-nonempty
               '("ANKI_OVERLAP_MODE" "ANKI_OVCLOZE_SOURCE"))))
    (emacs-anki--org-overlap-mode-normalize raw default-mode)))

(defun emacs-anki--org-overlap-line-end-from-entry (&rest _ignored)
  (let* ((defaults (emacs-anki--org-overlap-defaults))
         (default-line-end (alist-get 'lineEnd defaults nil nil #'equal))
         (raw (emacs-anki--org-entry-first-nonempty
               '("ANKI_OVERLAP_LINE_END" "ANKI_OVCLOZE_LINE_END"))))
    (emacs-anki--org-overlap-line-end-normalize raw default-line-end)))

(defun emacs-anki--org-overlap-context-size-from-entry (&rest _ignored)
  (let* ((defaults (emacs-anki--org-overlap-defaults))
         (default (alist-get 'context defaults nil nil #'equal))
         (raw (emacs-anki--org-entry-first-nonempty
               '("ANKI_OVERLAP_CONTEXT" "ANKI_OVCLOZE_CONTEXT"))))
    (emacs-anki--org-overlap-context-normalize raw default)))

(defun emacs-anki--org-overlap-template-style-from-entry (&rest _ignored)
  (let* ((defaults (emacs-anki--org-overlap-defaults))
         (default-style (alist-get 'templateStyle defaults nil nil #'equal))
         (raw (emacs-anki--org-entry-first-nonempty
               '("ANKI_OVERLAP_TEMPLATE_STYLE" "ANKI_OVCLOZE_TEMPLATE_STYLE"))))
    (emacs-anki--org-overlap-template-style-normalize
     raw
     default-style)))

(defun emacs-anki--org-ovcloze-source-from-entry (&rest _ignored)
  (emacs-anki--org-overlap-mode-from-entry))

(defun emacs-anki--org-ovcloze-line-end-from-entry (&rest _ignored)
  (emacs-anki--org-overlap-line-end-from-entry))

(defun emacs-anki--org-ovcloze-context-size-from-entry (&rest _ignored)
  (emacs-anki--org-overlap-context-size-from-entry))

(defun emacs-anki--org-ovcloze-template-style-from-entry (&rest _ignored)
  (emacs-anki--org-overlap-template-style-from-entry))

(defun emacs-anki--org-ovcloze-clean-segment (value)
  (let ((text (string-trim (replace-regexp-in-string "[ \t\n]+" " " (or value "")))))
    (unless (string-empty-p text)
      text)))

(defun emacs-anki--org-ovcloze-split-line (text)
  (let (segments)
    (dolist (line (split-string (or text "") "\n" nil))
      (let ((segment (replace-regexp-in-string "\r$" "" line t t)))
        (unless (string-match-p "\\`[ \t]*\\'" segment)
          (push segment segments))))
    (nreverse segments)))

(defun emacs-anki--org-ovcloze-build-line-original (body)
  (let ((idx 1)
        parts)
    (dolist (line (split-string (or body "") "\n" nil))
      (let ((segment (replace-regexp-in-string "\r$" "" line t t)))
        (if (string-match-p "\\`[ \t]*\\'" segment)
            (when parts
              (push "" parts))
          (push (format "{{c%d::%s}}" idx segment) parts)
          (setq idx (1+ idx)))))
    (while (and parts (string-empty-p (car parts)))
      (setq parts (cdr parts)))
    (string-join (nreverse parts) "\n")))

(defun emacs-anki--org-ovcloze-split-paragraph (text)
  (let (segments)
    (dolist (paragraph (split-string (or text "") "\n[ \t]*\n+" t "[ \t\n]+"))
      (let ((segment (emacs-anki--org-ovcloze-clean-segment paragraph)))
        (when segment
          (push segment segments))))
    (nreverse segments)))

(defun emacs-anki--org-ovcloze-split-punctuation (text)
  (let ((value (replace-regexp-in-string "[ \t\n]+" " " (or text "")))
        (buffer "")
        segments)
    (dotimes (idx (length value))
      (let ((ch (aref value idx)))
        (setq buffer (concat buffer (string ch)))
        (when (memq ch '(?. ?! ??))
          (let ((segment (emacs-anki--org-ovcloze-clean-segment buffer)))
            (when segment
              (push segment segments)))
          (setq buffer ""))))
    (let ((tail (emacs-anki--org-ovcloze-clean-segment buffer)))
      (when tail
        (push tail segments)))
    (nreverse segments)))

(defun emacs-anki--org-ovcloze-element-segment (element begin-key end-key)
  (let ((beg (org-element-property begin-key element))
        (end (org-element-property end-key element)))
    (when (and beg end (> end beg))
      (emacs-anki--org-ovcloze-clean-segment
       (buffer-substring-no-properties beg end)))))

(defun emacs-anki--org-ovcloze-element-under-item-p (element)
  (let ((cursor (org-element-property :parent element))
        found)
    (while (and cursor (not found))
      (when (eq (org-element-type cursor) 'item)
        (setq found t))
      (setq cursor (org-element-property :parent cursor)))
    found))

(defun emacs-anki--org-ovcloze-list-segments-from-ast (ast list-type)
  (let ((list-element
         (org-element-map ast 'plain-list
           (lambda (element)
             (when (and (eq (org-element-property :type element) list-type)
                        (not (emacs-anki--org-ovcloze-element-under-item-p element)))
               element))
           nil 'first-match)))
    (when list-element
      (let (segments)
        (org-element-map (org-element-contents list-element) 'item
          (lambda (item)
            (let ((segment (emacs-anki--org-ovcloze-element-segment
                            item
                            :contents-begin
                            :contents-end)))
              (when segment
                (push segment segments))))
          nil nil t)
        (nreverse segments)))))

(defun emacs-anki--org-ovcloze-paragraph-segments-from-ast (ast)
  (let (segments)
    (org-element-map ast 'paragraph
      (lambda (paragraph)
        (unless (emacs-anki--org-ovcloze-element-under-item-p paragraph)
          (let ((segment (emacs-anki--org-ovcloze-element-segment
                          paragraph
                          :begin
                          :end)))
            (when segment
              (push segment segments)))))
      nil nil nil)
    (nreverse segments)))

(defun emacs-anki--org-ovcloze-auto-mode-from-ast (ast)
  (let ((first-element
         (org-element-map ast '(plain-list paragraph)
           (lambda (element)
             (unless (emacs-anki--org-ovcloze-element-under-item-p element)
               element))
           nil 'first-match)))
    (pcase (and first-element (org-element-type first-element))
      ('plain-list
       (if (eq (org-element-property :type first-element) 'unordered)
           'unordered
         'list))
      ('paragraph 'paragraph)
      (_ 'paragraph))))

(defun emacs-anki--org-ovcloze-source-analysis (body)
  (with-temp-buffer
    (let ((org-list-allow-alphabetical t))
      (insert (or body ""))
      (org-mode)
      (let* ((ast (org-element-parse-buffer 'element))
             (ordered (emacs-anki--org-ovcloze-list-segments-from-ast ast 'ordered))
             (unordered (emacs-anki--org-ovcloze-list-segments-from-ast ast 'unordered))
             (paragraphs (emacs-anki--org-ovcloze-paragraph-segments-from-ast ast))
             (auto-mode (emacs-anki--org-ovcloze-auto-mode-from-ast ast)))
        `((autoMode . ,auto-mode)
          (ordered . ,ordered)
          (unordered . ,unordered)
          (paragraphs . ,paragraphs))))))

(defun emacs-anki--org-ovcloze-sentence-segments (paragraphs)
  (let (segments)
    (dolist (paragraph paragraphs)
      (setq segments (append segments (emacs-anki--org-ovcloze-split-punctuation paragraph))))
    segments))

(defun emacs-anki--org-ovcloze-strip-item-marker (line)
  (let ((trimmed (string-trim-left (or line ""))))
    (cond
     ((or (string-prefix-p "- " trimmed)
          (string-prefix-p "+ " trimmed)
          (string-prefix-p "* " trimmed))
      (string-trim-left (substring trimmed 2)))
     (t
      (let* ((len (length trimmed))
             (idx 0))
        (while (and (< idx len)
                    (>= (aref trimmed idx) ?0)
                    (<= (aref trimmed idx) ?9))
          (setq idx (1+ idx)))
        (when (and (> idx 0)
                   (< idx (1- len))
                   (memq (aref trimmed idx) '(?. ?\)))
                   (memq (aref trimmed (1+ idx)) '(?\s ?\t)))
          (string-trim-left (substring trimmed (1+ idx)))))))))

(defun emacs-anki--org-ovcloze-items-from-list (body)
  (let ((lines (split-string (or body "") "\n" nil))
        current
        items)
    (dolist (line lines)
      (let ((marker-stripped (emacs-anki--org-ovcloze-strip-item-marker line)))
        (cond
         (marker-stripped
          (when current
            (let ((item (emacs-anki--org-ovcloze-clean-segment current)))
              (when item
                (push item items))))
          (setq current marker-stripped))
         ((and current (not (string-empty-p (string-trim line))))
          (setq current (concat current " " (string-trim line))))
         (current
          (let ((item (emacs-anki--org-ovcloze-clean-segment current)))
            (when item
              (push item items)))
          (setq current nil)))))
    (when current
      (let ((item (emacs-anki--org-ovcloze-clean-segment current)))
        (when item
          (push item items))))
    (nreverse items)))

(defun emacs-anki--org-ovcloze-effective-mode (body source)
  (if (eq source 'auto)
      (or (alist-get 'autoMode
                     (emacs-anki--org-ovcloze-source-analysis body)
                     nil nil #'equal)
          'paragraph)
    source))

(defun emacs-anki--org-ovcloze-segments (body source line-end)
  (let* ((analysis (emacs-anki--org-ovcloze-source-analysis body))
         (mode (if (eq source 'auto)
                   (or (alist-get 'autoMode analysis nil nil #'equal) 'paragraph)
                 source))
         (paragraphs (or (alist-get 'paragraphs analysis nil nil #'equal) '()))
         (segments
          (pcase mode
            ('list (or (alist-get 'ordered analysis nil nil #'equal)
                       (emacs-anki--org-ovcloze-items-from-list body)))
            ('unordered (or (alist-get 'unordered analysis nil nil #'equal)
                            (emacs-anki--org-ovcloze-items-from-list body)))
            ('line (emacs-anki--org-ovcloze-split-line body))
            (_ (pcase line-end
                 ('paragraph paragraphs)
                 ('punctuation (emacs-anki--org-ovcloze-sentence-segments paragraphs))
                 (_ paragraphs))))))
    (or segments
        (pcase mode
          ((or 'list 'unordered)
           (emacs-anki--org-ovcloze-items-from-list body))
          ('line (emacs-anki--org-ovcloze-split-line body))
          (_ (pcase line-end
               ('line (emacs-anki--org-ovcloze-split-line body))
               ('paragraph (emacs-anki--org-ovcloze-split-paragraph body))
               (_ (emacs-anki--org-ovcloze-split-punctuation body))))))))

(defun emacs-anki--org-ovcloze-window-size ()
  (max 1 emacs-anki-org-ovcloze-max-fields))

(defun emacs-anki--org-ovcloze-window-range (count idx &optional window-size)
  (let* ((size (max 1 (or window-size (emacs-anki--org-ovcloze-window-size))))
         (safe-count (max 0 count))
         (safe-idx (max 1 (min (max safe-count 1) idx))))
    (if (<= safe-count size)
        (cons 0 safe-count)
      (let* ((start (min (max 0 (1- safe-idx)) (- safe-count size)))
             (end (+ start size)))
        (cons start end)))))

(defun emacs-anki--org-ovcloze-question-parts (segments idx)
  (let* ((count (length segments))
         (range (emacs-anki--org-ovcloze-window-range count idx))
         (start (car range))
         (end (cdr range))
         parts)
    (when (= start 0)
      (push "[Beginning]" parts))
    (let ((cursor start))
      (while (< cursor end)
        (let ((segment (nth cursor segments)))
          (push (if (= cursor (1- idx))
                    (format "{{c%d::%s}}" idx segment)
                  segment)
                parts))
        (setq cursor (1+ cursor))))
    (when (= end count)
      (push "[End]" parts))
    (nreverse parts)))

(defun emacs-anki--org-ovcloze-row-separator (style source-mode)
  (if (memq source-mode '(list unordered line))
      (pcase style
        ((or 'anki 'overlapper) " :: ")
        (_ " / "))
    " "))

(defun emacs-anki--org-ovcloze-build-text (segments context-size &optional template-style source-mode)
  (let ((idx 0)
        (style (or template-style emacs-anki-org-ovcloze-template-style))
        (mode (or source-mode 'list))
        lines)
    (dolist (_segment segments)
      (setq idx (1+ idx))
      (push (emacs-anki--org-ovcloze-build-question-row
             segments
             idx
             context-size
             style
             mode)
            lines))
    (string-join (nreverse lines) "\n")))

(defun emacs-anki--org-ovcloze-build-original (segments &optional source-mode)
  (let ((sep (if (memq source-mode '(list unordered line)) "\n" " ")))
    (string-join
     (cl-loop for segment in segments
              for idx from 1
              collect (format "{{c%d::%s}}" idx segment))
     sep)))

(defun emacs-anki--org-ovcloze-build-overlapper-original (segments &optional source-mode)
  (emacs-anki--org-ovcloze-build-original segments source-mode))

(defun emacs-anki--org-ovcloze-build-question-row (segments idx context-size &optional template-style source-mode)
  (ignore context-size)
  (let* ((style (or template-style emacs-anki-org-ovcloze-template-style))
         (mode (or source-mode 'list))
         (parts (emacs-anki--org-ovcloze-question-parts segments idx))
         (separator (emacs-anki--org-ovcloze-row-separator style mode))
         (row-body (string-join parts separator)))
    row-body))

(defun emacs-anki--org-overlap-settings-ovcloze-config (settings)
  (let* ((context (max 0 (or (alist-get 'context settings nil nil #'equal) 0)))
         (mode (or (alist-get 'mode settings nil nil #'equal) 'list))
         (line-end (or (alist-get 'lineEnd settings nil nil #'equal) 'line))
         (window (emacs-anki--org-ovcloze-window-size)))
    (format "%d|%s|%s|%d"
            context
            (symbol-name mode)
            (symbol-name line-end)
            window)))

(defun emacs-anki--org-overlap-settings-with-effective-mode (settings mode)
  (cons (cons 'mode mode)
        (assq-delete-all 'mode (copy-tree settings))))

(defun emacs-anki--org-subtree-fields-ovcloze (&optional settings)
  "Return the ovcloze fields, settings and segments of the subtree at point.

The text lands in `Original\' and nowhere else, whatever the number of
deletions: `Full\' is left empty because it held a second copy of the same
text, and the per-deletion fields are gone because they held one copy each.
SETTINGS overrides what the entry\'s own properties would resolve to."
  (let* ((body (emacs-anki--org-subtree-body-raw))
         (heading (string-trim (org-get-heading t t t t)))
         (raw-settings (or settings (emacs-anki--org-overlap-settings-from-entry)))
         (resolved-settings (emacs-anki--org-overlap-settings-resolved raw-settings))
         (source (alist-get 'mode resolved-settings nil nil #'equal))
         (line-end (alist-get 'lineEnd resolved-settings nil nil #'equal))
         (effective-mode (emacs-anki--org-ovcloze-effective-mode body source))
         (effective-settings (emacs-anki--org-overlap-settings-with-effective-mode
                              resolved-settings
                              effective-mode))
         (segments (emacs-anki--org-ovcloze-segments body effective-mode line-end))
         (front (if (string-empty-p heading) "OVCloze" heading))
         (fields nil))
    (push (cons "Title" front) fields)
    (push (cons "Front" front) fields)
    (push (cons "Original" (if (eq effective-mode 'line)
                                (emacs-anki--org-ovcloze-build-line-original body)
                              (emacs-anki--org-ovcloze-build-original segments effective-mode))) fields)
    (push (cons "Sequence" "001") fields)
    (push (cons "Full" "") fields)
    (push (cons "Sources" (symbol-name effective-mode)) fields)
    (push (cons "Remarks" "") fields)
    (push (cons "Settings" (emacs-anki--org-overlap-settings-ovcloze-config effective-settings)) fields)
    (push (cons "Extra" "") fields)
    (list :fields fields
          :settings effective-settings
          :segments (or segments nil))))

(defun emacs-anki--org-digits-only-p (value)
  (let ((text (or value ""))
        (idx 0)
        (len (length (or value "")))
        ok)
    (when (> len 0)
      (setq ok t)
      (while (and ok (< idx len))
        (let ((ch (aref text idx)))
          (unless (and (>= ch ?0) (<= ch ?9))
            (setq ok nil)))
        (setq idx (1+ idx))))
    ok))

(defun emacs-anki--org-import-ovcloze-items (text)
  (let ((value (or text ""))
        (start 0)
        items)
    (while (and (< start (length value))
                (string-search "{{" value start))
      (let* ((open (string-search "{{" value start))
             (tag-start (+ open 2))
             (sep (and (<= tag-start (length value))
                       (string-search "::" value tag-start)))
             (close (and sep (string-search "}}" value (+ sep 2)))))
        (if (and sep close)
            (let* ((token (substring value (+ sep 2) close))
                   (tag (downcase (substring value tag-start sep)))
                   (valid-tag (or (string= tag "ocloze")
                                  (and (string-prefix-p "c" tag)
                                       (emacs-anki--org-digits-only-p (substring tag 1)))))
                   (hint-sep (string-search "::" token))
                   (term (if hint-sep
                             (substring token 0 hint-sep)
                           token))
                   (item (emacs-anki--org-ovcloze-clean-segment term)))
              (when (and valid-tag item)
                (push item items))
              (setq start (+ close 2)))
          (setq start (+ open 2)))))
    (or (nreverse items)
        (emacs-anki--org-ovcloze-split-line text))))

(defun emacs-anki--org-import-ovcloze-body (text &optional mode)
  (let* ((items (emacs-anki--org-import-ovcloze-items text))
         (resolved-mode (or mode 'list)))
    (if items
        (pcase resolved-mode
          ((or 'list 'unordered 'auto)
           (mapconcat (lambda (item) (concat "- " item)) items "\n"))
          ('line
           (string-join items "\n"))
          ('paragraph
           (string-join items " "))
          (_
           (string-join items "\n")))
      "")))

;;; Incremental reveal

;; A deletion the learner has already answered stays readable; the ones
;; still to come stay hidden.  The revealed set is what accumulates, so the
;; text itself is stored once and only the small set of numbers grows.

(defvar emacs-anki-ovcloze--revealed (make-hash-table :test #'equal)
  "Cloze numbers already revealed, keyed by note.

This lives for the length of the Emacs session only.  Writing it to the
collection would put study progress in the note, which is where the
scheduler's own record already is.")

(defun emacs-anki-ovcloze-cloze-number-from-ord (ord)
  "Return the cloze number that the card ordinal ORD asks for.

A card's `ord' counts from zero and the `{{cN::}}' marker counts from one.
That off-by-one shows up as a note whose first deletion never appears, so
it is spelled out here rather than done at each call site."
  (unless (and (integerp ord) (>= ord 0))
    (user-error "Ovcloze: %S is not a card ordinal" ord))
  (1+ ord))

(defun emacs-anki-ovcloze-reveal-plan (source number &optional revealed context)
  "Return what each deletion of SOURCE shows while NUMBER is asked.

SOURCE is the stored text, the one field that carries the `{{cN::}}'
markers.  NUMBER is one-based, counting the deletions in the order they
appear, which is how the study renderer already counts them; a number
outside the note is clamped to it.

REVEALED is the list of numbers already answered on this note: they stay
revealed however far back they are.  CONTEXT keeps the older setting of
the same name working, revealing that many deletions immediately before
NUMBER even when they were never answered.

Each entry is an alist of `number', `content', `hint' and `state', where
state is `active', `revealed' or `hidden'.  A source with no deletion
returns nil, which is the honest answer rather than an empty render."
  (let* ((tokens (emacs-anki--study-ovcloze-collect-tokens (or source "")))
         (count (length tokens))
         (window (max 0 (or context 0)))
         (current (and (> count 0) (max 1 (min count (or number 1)))))
         (idx 0)
         (plan nil))
    (dolist (token tokens)
      (setq idx (1+ idx))
      (push `((number . ,idx)
              (content . ,(or (alist-get 'content token nil nil #'equal) ""))
              (hint . ,(or (alist-get 'hint token nil nil #'equal) "..."))
              (state . ,(cond
                         ((eq idx current) 'active)
                         ((memql idx revealed) 'revealed)
                         ((and (< idx current) (>= idx (- current window)))
                          'revealed)
                         (t 'hidden))))
            plan))
    (nreverse plan)))

(defun emacs-anki-ovcloze-reveal-shown (entry &optional is-back)
  "Return the text ENTRY of a reveal plan puts on the card.

IS-BACK means the answer side, the one side on which the deletion being
asked is readable."
  (let ((state (alist-get 'state entry))
        (content (or (alist-get 'content entry) ""))
        (hint (or (alist-get 'hint entry) "...")))
    (pcase state
      ('revealed content)
      ('active (if is-back content (format "[%s]" hint)))
      ('hidden "[...]")
      (_ (user-error "Ovcloze: unknown reveal state %S" state)))))

(defun emacs-anki-ovcloze-revealed-ordinals (note)
  "Return the cloze numbers revealed so far on NOTE, in order.

A note nothing was recorded for returns nil rather than signalling: not
having studied it yet is an ordinary state."
  (copy-sequence (gethash note emacs-anki-ovcloze--revealed)))

(defun emacs-anki-ovcloze-record-reveal (note number)
  "Remember that NUMBER was revealed on NOTE, and return every such number.

Recording the same number twice leaves the record as it was."
  (unless note
    (user-error "Ovcloze: cannot remember a reveal without a note"))
  (unless (and (integerp number) (> number 0))
    (user-error "Ovcloze: %S is not a cloze number" number))
  (let ((seen (gethash note emacs-anki-ovcloze--revealed)))
    (unless (memql number seen)
      (setq seen (sort (cons number seen) #'<))
      (puthash note seen emacs-anki-ovcloze--revealed))
    (copy-sequence seen)))

(defun emacs-anki-ovcloze-forget-reveals (&optional note)
  "Forget what was revealed on NOTE, or on every note when NOTE is nil."
  (if note
      (remhash note emacs-anki-ovcloze--revealed)
    (clrhash emacs-anki-ovcloze--revealed))
  nil)

(provide 'emacs-anki-ovcloze)

;;; emacs-anki-ovcloze.el ends here
