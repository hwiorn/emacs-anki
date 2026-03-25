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
