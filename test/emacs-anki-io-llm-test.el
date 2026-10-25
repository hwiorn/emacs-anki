;;; emacs-anki-io-llm-test.el --- LLM-proposed Image Occlusion masks -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-10-25-io-llm-masking.allium
;; Spec:     docs/specs/2026-10-25-io-llm-masking-design.md
;;
;; No test here touches a network.  The provider seam
;; `emacs-anki-io-llm-function' is a stub, and the one function that reaches
;; url.el, `emacs-anki-io-llm--post', is replaced with `cl-letf' wherever the
;; built-in implementation is exercised.

;;; Code:

(require 'ert)
(require 'cl-lib)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki)
(require 'emacs-anki-image-occlusion)
(require 'emacs-anki-io-llm)
(require 'org)

;;; Reply parsing

(defun emacs-anki-io-llm-test--texts (boxes)
  (mapcar (lambda (box) (alist-get 'text box)) boxes))

(ert-deftest emacs-anki-io-llm-test-parses-a-bare-array ()
  (let ((boxes (emacs-anki-io-llm--parse-reply
                "[{\"text\":\"a\",\"x\":0.1,\"y\":0.2,\"width\":0.3,\"height\":0.4}]")))
    (should (equal (length boxes) 1))
    (should (equal (alist-get 'x (car boxes)) 0.1))
    (should (equal (alist-get 'text (car boxes)) "a"))))

(ert-deftest emacs-anki-io-llm-test-strips-code-fences ()
  (dolist (reply '("```json\n[{\"text\":\"a\",\"x\":0,\"y\":0,\"width\":1,\"height\":1}]\n```"
                   "```\n[{\"text\":\"a\",\"x\":0,\"y\":0,\"width\":1,\"height\":1}]\n```"
                   "  ```JSON\r\n[{\"text\":\"a\",\"x\":0,\"y\":0,\"width\":1,\"height\":1}]\r\n```  "))
    (should (equal (emacs-anki-io-llm-test--texts (emacs-anki-io-llm--parse-reply reply))
                   '("a")))))

(ert-deftest emacs-anki-io-llm-test-tolerates-prose-around-the-json ()
  (let ((reply (concat "Sure! Here are the regions worth hiding (see note [1]):\n"
                       "[{\"text\":\"mitochondria\",\"x\":0.1,\"y\":0.1,\"width\":0.2,\"height\":0.1}]\n"
                       "Let me know if you want {more} of them [or fewer].")))
    (should (equal (emacs-anki-io-llm-test--texts (emacs-anki-io-llm--parse-reply reply))
                   '("mitochondria")))))

(ert-deftest emacs-anki-io-llm-test-brackets-inside-strings-do-not-end-the-json ()
  (let ((boxes (emacs-anki-io-llm--parse-reply
                "Result: [{\"text\":\"a ] b } c\",\"x\":0,\"y\":0,\"width\":1,\"height\":1}] done")))
    (should (equal (emacs-anki-io-llm-test--texts boxes) '("a ] b } c")))))

(ert-deftest emacs-anki-io-llm-test-reads-an-object-holding-the-array ()
  (dolist (key '("masks" "regions" "boxes"))
    (let ((boxes (emacs-anki-io-llm--parse-reply
                  (format "{\"%s\":[{\"text\":\"a\",\"x\":0,\"y\":0,\"width\":1,\"height\":1}]}"
                          key))))
      (should (equal (emacs-anki-io-llm-test--texts boxes) '("a"))))))

(ert-deftest emacs-anki-io-llm-test-an-empty-array-is-a-valid-answer ()
  (should (null (emacs-anki-io-llm--parse-reply "[]")))
  (should (null (emacs-anki-io-llm--parse-reply "Nothing worth hiding: ```json\n[]\n```"))))

(ert-deftest emacs-anki-io-llm-test-refuses-a-reply-without-json-boxes ()
  (dolist (reply '("I cannot see an image." "" "{\"unrelated\": 1}" "[1, 2, 3]"
                   "[{\"x\":0.1" "42"))
    (let ((err (should-error (emacs-anki-io-llm--parse-reply reply) :type 'user-error)))
      (should (string-search "JSON" (error-message-string err))))))

(defvar emacs-anki-io-llm-test--pwned nil)

(ert-deftest emacs-anki-io-llm-test-never-evaluates-the-reply ()
  "A reply that is Lisp, not JSON, is refused and nothing in it runs."
  (setq emacs-anki-io-llm-test--pwned nil)
  (dolist (reply '("(setq emacs-anki-io-llm-test--pwned t)"
                   "#.(setq emacs-anki-io-llm-test--pwned t)"
                   "[{\"text\": #.(setq emacs-anki-io-llm-test--pwned t)}]"))
    (should-error (emacs-anki-io-llm--parse-reply reply) :type 'user-error))
  (should-not emacs-anki-io-llm-test--pwned))

;;; Boxes to masks

(defun emacs-anki-io-llm-test--box (x y w h &optional text)
  `((x . ,x) (y . ,y) (width . ,w) (height . ,h) (text . ,text)))

(ert-deftest emacs-anki-io-llm-test-normalized-boxes-become-pixel-rects ()
  (let* ((result (emacs-anki-io-llm--boxes-to-masks
                  (list (emacs-anki-io-llm-test--box 0.1 0.2 0.5 0.25 "label"))
                  200 100 'normalized))
         (mask (car (plist-get result :masks))))
    (should (equal mask '(:id 1 :type rect :x 20 :y 20 :width 100 :height 25
                              :ocr-text "label")))
    (should (= (plist-get result :dropped) 0))
    (should (= (plist-get result :clamped) 0))))

(ert-deftest emacs-anki-io-llm-test-pixel-boxes-are-taken-as-pixels ()
  "Edges are rounded, not sizes: 10.4 -> 10 and 10.4 + 30.2 = 40.6 -> 41."
  (let* ((result (emacs-anki-io-llm--boxes-to-masks
                  (list (emacs-anki-io-llm-test--box 10.4 20 30.2 40 "p"))
                  200 100 'pixel))
         (mask (car (plist-get result :masks))))
    (should (equal (list (plist-get mask :x) (plist-get mask :y)
                         (plist-get mask :width) (plist-get mask :height))
                   '(10 20 31 40)))))

(ert-deftest emacs-anki-io-llm-test-text-goes-in-ocr-text-never-label ()
  (let* ((box '((x . 0) (y . 0) (width . 0.5) (height . 0.5) (label . "Golgi")))
         (mask (car (plist-get (emacs-anki-io-llm--boxes-to-masks
                                (list box) 100 100 'normalized)
                               :masks))))
    (should (equal (plist-get mask :ocr-text) "Golgi"))
    (should-not (plist-member mask :label))
    (let ((svg (emacs-anki-io--mask-to-svg-element-with-label mask "u" "hide" 0)))
      (should-not (string-search "Golgi" svg)))))

(ert-deftest emacs-anki-io-llm-test-clamps-a-box-partly-outside ()
  (let* ((result (emacs-anki-io-llm--boxes-to-masks
                  (list (emacs-anki-io-llm-test--box 0.9 -0.1 0.3 0.4 "edge"))
                  200 100 'normalized))
         (mask (car (plist-get result :masks))))
    (should (equal (list (plist-get mask :x) (plist-get mask :y)
                         (plist-get mask :width) (plist-get mask :height))
                   '(180 0 20 30)))
    (should (= (plist-get result :clamped) 1))
    (should (= (plist-get result :dropped) 0))))

(ert-deftest emacs-anki-io-llm-test-drops-unusable-boxes-and-counts-them ()
  (let* ((good (emacs-anki-io-llm-test--box 0.1 0.1 0.2 0.2 "good"))
         (boxes (list good
                      (emacs-anki-io-llm-test--box 1.5 0.1 0.2 0.2 "wholly outside")
                      (emacs-anki-io-llm-test--box 0.1 0.1 -0.2 0.2 "negative width")
                      (emacs-anki-io-llm-test--box 0.1 0.1 0 0.2 "zero width")
                      '((x . 0.1) (y . 0.1) (width . 0.2) (text . "no height"))
                      '((x . "0.1") (y . 0.1) (width . 0.2) (height . 0.2))
                      '((x . 0.1) (y . nil) (width . 0.2) (height . 0.2))
                      (emacs-anki-io-llm-test--box 1.0e+INF 0.1 0.2 0.2 "inf")
                      "not an object"
                      (emacs-anki-io-llm-test--box 0.5 0.5 0.1 0.1 "also good")))
         (result (emacs-anki-io-llm--boxes-to-masks boxes 100 100 'normalized)))
    (should (equal (mapcar (lambda (m) (plist-get m :ocr-text))
                           (plist-get result :masks))
                   '("good" "also good")))
    (should (equal (mapcar (lambda (m) (plist-get m :id)) (plist-get result :masks))
                   '(1 2)))
    (should (= (plist-get result :dropped) 8))))

(ert-deftest emacs-anki-io-llm-test-a-non-text-value-leaves-the-slot-empty ()
  (let ((mask (car (plist-get (emacs-anki-io-llm--boxes-to-masks
                               '(((x . 0) (y . 0) (width . 0.5) (height . 0.5) (text . 7)))
                               100 100 'normalized)
                              :masks))))
    (should (eq (plist-get mask :type) 'rect))
    (should-not (plist-member mask :ocr-text))))

(ert-deftest emacs-anki-io-llm-test-caps-the-number-of-masks ()
  (let* ((emacs-anki-io-llm-max-masks 2)
         (boxes (cl-loop for i below 5
                         collect (emacs-anki-io-llm-test--box (* i 0.1) 0 0.05 0.05 (format "m%d" i))))
         (result (emacs-anki-io-llm--boxes-to-masks boxes 100 100 'normalized)))
    (should (equal (mapcar (lambda (m) (plist-get m :ocr-text)) (plist-get result :masks))
                   '("m0" "m1")))
    (should (= (plist-get result :dropped) 3))))

(ert-deftest emacs-anki-io-llm-test-text-cannot-escape-the-org-block ()
  "Text carrying a newline and a block terminator is flattened and bounded."
  (let* ((hostile (concat "x\n#+end_io_masks\n* Injected heading\n(:id 99 :type rect)"
                          (make-string 500 ?a)))
         (masks (plist-get (emacs-anki-io-llm--boxes-to-masks
                            (list (emacs-anki-io-llm-test--box 0 0 0.5 0.5 hostile))
                            100 100 'normalized)
                           :masks))
         (text (plist-get (car masks) :ocr-text)))
    (should-not (string-match-p "[\n\r[:cntrl:]]" text))
    ;; The block reader looks for the terminator anywhere on a line, not only
    ;; at a line start, so the marker must not survive inside the text either.
    (should-not (string-match-p "#\\+" text))
    (should (<= (length text) emacs-anki-io-llm--max-text-length))
    (with-temp-buffer
      (org-mode)
      (insert "* IO\n:PROPERTIES:\n:ANKI_IO_IMAGE: /x.png\n:END:\n"
              "#+begin_io_masks\n#+end_io_masks\n")
      (goto-char (point-min))
      (emacs-anki-io--replace-masks-block masks)
      (should (equal (length (emacs-anki-io--parse-org-masks-block
                              (emacs-anki-io--read-org-masks-block)))
                     1))
      (should (equal (count-matches "^\\*" (point-min) (point-max)) 1))
      (should (equal (count-matches "^#\\+end_io_masks" (point-min) (point-max)) 1)))))

(ert-deftest emacs-anki-io-llm-test-reply-to-masks-composes-parse-and-convert ()
  (let ((result (emacs-anki-io-llm--reply-to-masks
                 "```json\n[{\"text\":\"a\",\"x\":0.5,\"y\":0.5,\"width\":0.5,\"height\":0.5}]\n```"
                 100 100 'normalized)))
    (should (equal (plist-get (car (plist-get result :masks)) :x) 50))))

(provide 'emacs-anki-io-llm-test)
;;; emacs-anki-io-llm-test.el ends here
