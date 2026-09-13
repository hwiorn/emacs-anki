;;; emacs-anki-cloze-overlapper.el --- Cloze overlapper style/model helpers -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;; Author: emacs-anki contributors

;; The core rendering script is adapted from:
;; https://github.com/michalrus/anki-simple-cloze-overlapper
;; (Apache-2.0)

(require 'subr-x)

(defvar emacs-anki-org-overlapper-note-type)

(declare-function org-get-heading "org" (&optional no-tags no-todo no-priority no-comment))

(declare-function emacs-anki--org-subtree-body-raw "emacs-anki" ())
(declare-function emacs-anki--org-overlap-settings-from-entry "emacs-anki-ovcloze" (&rest _ignored))
(declare-function emacs-anki--org-overlap-settings-resolved "emacs-anki-ovcloze" (&optional value &rest _ignored))
(declare-function emacs-anki--org-ovcloze-segments "emacs-anki-ovcloze" (body source line-end))
(declare-function emacs-anki--org-ovcloze-build-overlapper-original "emacs-anki-ovcloze" (segments &optional source-mode))

(defconst emacs-anki-cloze-overlapper-front-template
  (mapconcat
   #'identity
   '("<div id=\"cloze-original\" hidden=\"\">{{Original}}</div>"
     "<div id=\"cloze-anki-rendered\" hidden=\"\">{{cloze:Original}}</div>"
     "<div id=\"cloze-overlapping-config\" hidden=\"\">{{Settings}}</div>"
     "<div id=\"cloze-js-rendered\"></div>"
     ""
     "<script>"
     "  (function() {"
     "    function escapeRegExp(string) {"
     "      return string.replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\$&');"
     "    }"
     ""
     "    var alreadyRendered = false;"
     ""
     "    function render() {"
     "      if (alreadyRendered) return;"
     ""
     "      var config = document.getElementById('cloze-overlapping-config').innerText.split(/[,\\s|.]+/);"
     "      var leadingClozes = config[0] === '0' ? 0 : (+config[0] || 1);"
     "      var followingClozes = +config[1] || 0;"
     "      var numHiddenClozes = (config[2] || 'true').toLowerCase() === 'true' ? 9999999 : (+config[2] || 0);"
     "      var revealAllClozes = (config[3] || 'false').toLowerCase() === 'true';"
     "      var revealAllCustomPlaceholders = (config[4] || 'false').toLowerCase() === 'true';"
     "      var clozesPerCard = +config[5] || 1;"
     "      var showNextClozesInAnswer = (config[6] === undefined || config[6] === '') ? 0 : (+config[6] || 0);"
     ""
     "      var divOriginal = document.getElementById('cloze-original');"
     "      var divJsRendered = document.getElementById('cloze-js-rendered');"
     ""
     "      var currentCloze = +("
     "          (document.body.className.match(/(^|\\s)card(\\d+)(\\s|$)/) || [])[2] ||"
     "          ((document.getElementById('qa_box') && document.getElementById('qa_box').className && document.getElementById('qa_box').className.match(/(^|\\s)card(\\d+)(\\s|$)/)) || [])[2] ||"
     "          0"
     "      );"
     ""
     "      var allClozes = (function(){"
     "        var allMatches = divOriginal.innerHTML.match(/\\{\\{c\\d+::[\\s\\S]*?\\}\\}/g) || [];"
     "        var res = {};"
     "        for (var i = 0; i < allMatches.length; i++) {"
     "          var match = allMatches[i].match(/\\{\\{c(\\d+)::([\\s\\S]*?)(::([\\s\\S]*?))?\\}\\}/);"
     "          if (!match) continue;"
     "          res[+match[1]] = res[+match[1]] || {askAll: false, clozes: {}};"
     "          if (match[2] === 'ask-all')"
     "            res[+match[1]].askAll = true;"
     "          res[+match[1]].clozes[allMatches[i]] = {content: match[2], placeholder: match[4] ? match[4] : '...'};"
     "        }"
     "        return res;"
     "      })();"
     ""
     "      var isBackSide = document.getElementById('cloze-is-back') ? true : false;"
     ""
     "      var question = divOriginal.innerHTML;"
     "      for (var j in allClozes) {"
     "        for (var orig in allClozes[j].clozes) {"
     "          var replacement = '';"
     "          var markBlue = false;"
     "          var needle = new RegExp(escapeRegExp(orig), 'g');"
     "          if (allClozes[j].askAll)"
     "            replacement = '';"
     "          else if ((currentCloze <= j && j < currentCloze + clozesPerCard) || (allClozes[currentCloze] && allClozes[currentCloze].askAll)) {"
     "            markBlue = true;"
     "            replacement = isBackSide ? allClozes[j].clozes[orig].content : '[' + allClozes[j].clozes[orig].placeholder + ']';"
     "          } else if (currentCloze - leadingClozes <= j && j <= currentCloze + followingClozes + (clozesPerCard - 1))"
     "            replacement = allClozes[j].clozes[orig].content;"
     "          else if (isBackSide && showNextClozesInAnswer > 0 && currentCloze + clozesPerCard <= j && j < currentCloze + clozesPerCard + showNextClozesInAnswer && !allClozes[j].askAll)"
     "            replacement = '(' + allClozes[j].clozes[orig].content + ')';"
     "          else if (currentCloze - numHiddenClozes - leadingClozes <= j && j <= currentCloze + numHiddenClozes + clozesPerCard + followingClozes - 1 && !allClozes[j].askAll)"
     "            replacement = (isBackSide && revealAllClozes) ? allClozes[j].clozes[orig].content : '[' + (revealAllCustomPlaceholders ? allClozes[j].clozes[orig].placeholder : '...') + ']';"
     "          else {"
     "            replacement = '';"
     "            needle = new RegExp(escapeRegExp(orig) + '(<br>|[\\\\s,.])*', 'g');"
     "          }"
     "          question = question.replace(needle, function () {"
     "            return (markBlue ? '<span class=\"cloze\">' : '') + replacement + (markBlue ? '</span>' : '');"
     "          });"
     "        }"
     "      }"
     ""
     "      alreadyRendered = true;"
     "      divJsRendered.innerHTML = question;"
     ""
     "      var activeCloze = divJsRendered.querySelector('.cloze');"
     "      if (activeCloze && activeCloze.scrollIntoView) {"
     "        try {"
     "          activeCloze.scrollIntoView({block: 'center', inline: 'nearest'});"
     "        } catch (e) {"
     "          activeCloze.scrollIntoView(true);"
     "        }"
     "      }"
     "    }"
     ""
     "    function delayedRender() {"
     "      if (window.requestAnimationFrame) window.requestAnimationFrame(render);"
     "      else window.setTimeout(render, 0);"
     "    }"
     ""
     "    window.onload = delayedRender();"
     "    if (document.readyState === 'complete') delayedRender();"
     "    else document.addEventListener('DOMContentLoaded', delayedRender);"
     ""
     "    const observer = new MutationObserver(function(mutationsList) {"
     "      for (let mutation of mutationsList) {"
     "        if (mutation.type === 'attributes' && mutation.attributeName === 'class') {"
     "          delayedRender();"
     "        }"
     "      }"
     "    });"
     "    observer.observe(document.body, { attributes: true });"
     "  })();"
     "</script>")
   "\n")
  "Front template for the generated overlapper note type.")

(defconst emacs-anki-cloze-overlapper-back-template
  (mapconcat
   #'identity
   '("<div id=\"cloze-is-back\" hidden=\"\">{{cloze:Original}}</div>"
     "{{FrontSide}}"
     "{{Back Extra}}")
   "\n")
  "Back template for the generated overlapper note type.")

(defconst emacs-anki-cloze-overlapper-css
  (mapconcat
   #'identity
   '(".card {"
     "  text-align: left;"
     "}"
     ""
     ".cloze {"
     "  color: #1d4ed8;"
     "  font-weight: 700;"
     "}")
   "\n")
  "CSS for the generated overlapper note type.")

(defun emacs-anki-cloze-overlapper-note-type-spec (&optional note-type-name)
  "Return overlapper note-type provisioning spec for the bridge."
  (let* ((name (string-trim (or note-type-name emacs-anki-org-overlapper-note-type "")))
         (resolved-name (if (string-empty-p name)
                            "Cloze (overlapping)"
                          name)))
    `((name . ,resolved-name)
      (type . "cloze")
      (fields . ("Original" "Settings" "TextN" "Full" "Back Extra"))
      (templates . (((name . "Card 1")
                     (qfmt . ,emacs-anki-cloze-overlapper-front-template)
                     (afmt . ,emacs-anki-cloze-overlapper-back-template))))
      (css . ,emacs-anki-cloze-overlapper-css))))

(defun emacs-anki--org-overlap-settings-overlapper-config (settings)
  (let* ((context (max 0 (or (alist-get 'context settings nil nil #'equal) 0)))
         (leading context)
         (following 0)
         (only-context "false")
         (reveal-all "false")
         (inactive-hints "false")
         (no-hint-brackets "false"))
    (format "%d|%d|%s|%s|%s|%s"
            leading
            following
            only-context
            reveal-all
            inactive-hints
            no-hint-brackets)))

(defun emacs-anki--org-ovcloze-overlapper-fields (segments heading settings)
  (let* ((original (emacs-anki--org-ovcloze-build-overlapper-original segments 'list))
         (full (string-join segments "\n"))
         (config (emacs-anki--org-overlap-settings-overlapper-config settings))
         (textn (format "Text%d" (max 1 (min 20 (length segments)))))
         fields)
    (push (cons "Original" original) fields)
    (push (cons "Settings" config) fields)
    (push (cons "TextN" textn) fields)
    (push (cons "Full" full) fields)
    (unless (string-empty-p heading)
      (push (cons "Back Extra" heading) fields))
    (nreverse fields)))

(defun emacs-anki--org-subtree-fields-overlapper (&optional settings)
  (let* ((body (emacs-anki--org-subtree-body-raw))
         (heading (string-trim (org-get-heading t t t t)))
         (resolved-settings (or settings (emacs-anki--org-overlap-settings-from-entry)))
         (source (alist-get 'mode resolved-settings nil nil #'equal))
         (line-end (alist-get 'lineEnd resolved-settings nil nil #'equal))
         (segments (emacs-anki--org-ovcloze-segments body source line-end))
         (fields (emacs-anki--org-ovcloze-overlapper-fields segments heading resolved-settings)))
    (list :fields fields
          :settings (emacs-anki--org-overlap-settings-resolved resolved-settings)
          :segments (or segments nil))))

(provide 'emacs-anki-cloze-overlapper)

;;; emacs-anki-cloze-overlapper.el ends here
