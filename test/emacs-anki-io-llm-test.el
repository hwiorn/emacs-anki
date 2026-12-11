;;; emacs-anki-io-llm-test.el --- LLM-proposed Image Occlusion masks -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-10-25-io-llm-masking.allium
;; Spec:     docs/specs/2026-10-25-io-llm-masking-design.md
;;
;; No test here reaches a network beyond this machine.  The provider seam
;; `emacs-anki-io-llm-function' is a stub, and the one function that reaches
;; url.el, `emacs-anki-io-llm--post', is replaced with `cl-letf' wherever the
;; built-in implementation is exercised -- except under "Real sockets", which
;; run it against servers on 127.0.0.1 inside the test process.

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
(require 'emacs-anki-tls-fixture)
(require 'emacs-anki-batch-fixture)
(require 'emacs-anki-loopback-guard)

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

(ert-deftest emacs-anki-io-llm-test-the-search-for-json-is-bounded ()
  "An oversize reply, or one buried in many bracket groups, is refused, not scanned."
  (let ((box "[{\"x\":0,\"y\":0,\"width\":1,\"height\":1}]"))
    (should (emacs-anki-io-llm--parse-reply
             (concat (apply #'concat (make-list 10 "[1] ")) box)))
    (should-error (emacs-anki-io-llm--parse-reply
                   (concat (apply #'concat (make-list 70 "[1] ")) box))
                  :type 'user-error)
    (should (emacs-anki-io-llm--parse-reply
             (concat box (make-string (- emacs-anki-io-llm--max-reply-chars (length box)) ?x))))
    (should-error (emacs-anki-io-llm--parse-reply
                   (concat box (make-string (- (1+ emacs-anki-io-llm--max-reply-chars) (length box)) ?x)))
                  :type 'user-error)))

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

(ert-deftest emacs-anki-io-llm-test-clamps-and-drops-on-every-side ()
  (let ((cases '(;; (x y w h) -> expected (x y w h) or nil when dropped
                 ((-0.1 0.1 0.3 0.2) . (0 10 40 20))
                 ((0.1 0.8 0.3 0.5) . (20 80 60 20))
                 ((-0.5 0.1 0.2 0.2) . nil)
                 ((0.1 -0.5 0.2 0.2) . nil)
                 ((1.0 0.1 0.2 0.2) . nil)
                 ((0.1 1.0 0.2 0.2) . nil))))
    (dolist (case cases)
      (let* ((result (emacs-anki-io-llm--boxes-to-masks
                      (list (apply #'emacs-anki-io-llm-test--box (car case)))
                      200 100 'normalized))
             (mask (car (plist-get result :masks))))
        (if (cdr case)
            (should (equal (list (plist-get mask :x) (plist-get mask :y)
                                 (plist-get mask :width) (plist-get mask :height))
                           (cdr case)))
          (should-not mask)
          (should (= (plist-get result :dropped) 1)))))))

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

(ert-deftest emacs-anki-io-llm-test-text-with-mid-line-terminator-round-trips ()
  "A reply's text holding the block terminator mid-line is kept as written."
  (let* ((text "see #+end_io_masks and #+begin_io_masks here")
         (masks (plist-get (emacs-anki-io-llm--boxes-to-masks
                            (list (emacs-anki-io-llm-test--box 0 0 0.5 0.5 text))
                            100 100 'normalized)
                           :masks)))
    (should (equal (plist-get (car masks) :ocr-text) text))
    (with-temp-buffer
      (org-mode)
      (insert "* IO\n:PROPERTIES:\n:ANKI_IO_IMAGE: /x.png\n:END:\n"
              "#+begin_io_masks\n#+end_io_masks\n* Next\n")
      (goto-char (point-min))
      (emacs-anki-io--replace-masks-block masks)
      (should (equal (plist-get (car (emacs-anki-io--parse-org-masks-block
                                      (emacs-anki-io--read-org-masks-block)))
                                :ocr-text)
                     text))
      (should (equal (count-matches "^\\*" (point-min) (point-max)) 2)))))

(ert-deftest emacs-anki-io-llm-test-reply-to-masks-composes-parse-and-convert ()
  (let ((result (emacs-anki-io-llm--reply-to-masks
                 "```json\n[{\"text\":\"a\",\"x\":0.5,\"y\":0.5,\"width\":0.5,\"height\":0.5}]\n```"
                 100 100 'normalized)))
    (should (equal (plist-get (car (plist-get result :masks)) :x) 50))))

;;; Built-in request: refusals that happen before anything is sent

(require 'auth-source)

(defconst emacs-anki-io-llm-test--key "sk-ant-TESTKEY-do-not-leak-7f3a"
  "A recognisable key: tests assert it appears in no message or error.")

(defvar emacs-anki-io-llm-test--reply nil
  "Function (URL HEADERS BODY TIMEOUT) answering a stubbed built-in POST.")

(defmacro emacs-anki-io-llm-test--with-built-in (&rest body)
  "Run BODY with the built-in configured, the key store and the POST stubbed.
Binds `image' (a small PNG-named file) and `posts' (every POST made, newest
first, each (URL STYLE BODY TIMEOUT)).  `emacs-anki-io-llm--post' is the
only function that reaches url.el, so nothing here can touch a network."
  (declare (indent 0))
  `(let* ((dir (make-temp-file "emacs-anki-io-llm-test" t))
          (image (expand-file-name "pic.png" dir))
          (emacs-anki-io-llm-endpoint "https://api.example.test/v1/messages")
          (emacs-anki-io-llm-model "model-x")
          (emacs-anki-io-llm-api-style 'anthropic)
          (emacs-anki-io-llm-test--reply
           (lambda (&rest _) (cons 200 "{\"content\":[{\"type\":\"text\",\"text\":\"[]\"}]}")))
          (posts nil))
     (unwind-protect
         (progn
           (with-temp-file image
             (set-buffer-multibyte nil)
             (insert (unibyte-string #x89 ?P ?N ?G)))
           (cl-letf (((symbol-function 'auth-source-search)
                      (lambda (&rest _)
                        (list (list :secret (lambda () emacs-anki-io-llm-test--key)))))
                     ((symbol-function 'emacs-anki-io-llm--post)
                      (lambda (&rest args)
                        (push args posts)
                        (apply emacs-anki-io-llm-test--reply args))))
             ,@body))
       (delete-directory dir t))))

(defun emacs-anki-io-llm-test--headers-of (post)
  "Return the headers a stubbed POST (URL STYLE BODY TIMEOUT) would have carried.
The built-in builds them inside `emacs-anki-io-llm--post', so the stub never
sees them; this asks the builder the same question."
  (emacs-anki-io-llm--request-headers
   (nth 1 post) (url-host (url-generic-parse-url (nth 0 post)))))

(defun emacs-anki-io-llm-test--refusal (thunk)
  "Return the message of the `user-error' THUNK signals."
  (error-message-string (should-error (funcall thunk) :type 'user-error)))

(ert-deftest emacs-anki-io-llm-test-endpoint-must-be-https-or-loopback ()
  (dolist (endpoint '("http://example.com/v1/messages" "ftp://example.com/x"
                      "file:///etc/passwd" "example.com/v1" "https:///x"
                      "http://localhost.evil.com/x" "http://127.0.0.1.evil.com/x"
                      "http://localhost@evil.com/x"))
    (let ((message (emacs-anki-io-llm-test--refusal
                    (lambda () (emacs-anki-io-llm--endpoint-host endpoint)))))
      (should (string-search "https" message))))
  (should (equal (emacs-anki-io-llm--endpoint-host "https://API.example.com/v1/x")
                 "api.example.com"))
  (dolist (endpoint '("http://localhost:11434/v1/chat/completions"
                      "http://127.0.0.1:8080/x" "http://[::1]:8080/x"))
    (should (emacs-anki-io-llm--endpoint-host endpoint))))

(ert-deftest emacs-anki-io-llm-test-endpoint-may-not-carry-credentials ()
  (dolist (endpoint '("https://user:secret@example.com/v1" "https://user@example.com/v1"
                      "https://good.example.com@evil.example.net/v1"))
    (let ((message (emacs-anki-io-llm-test--refusal
                    (lambda () (emacs-anki-io-llm--endpoint-host endpoint)))))
      (should (string-search "credentials" message))
      (should-not (string-search "secret" message)))))

(ert-deftest emacs-anki-io-llm-test-an-unset-endpoint-is-refused-by-name ()
  (let ((message (emacs-anki-io-llm-test--refusal
                  (lambda () (emacs-anki-io-llm--endpoint-host nil)))))
    (should (string-search "emacs-anki-io-llm-endpoint" message))))

(ert-deftest emacs-anki-io-llm-test-preflight-names-the-unset-model ()
  (emacs-anki-io-llm-test--with-built-in
    (let ((emacs-anki-io-llm-model nil))
      (should (string-search "emacs-anki-io-llm-model"
                             (emacs-anki-io-llm-test--refusal
                              (lambda () (emacs-anki-io-llm--preflight image))))))
    (should-not posts)))

(ert-deftest emacs-anki-io-llm-test-only-formats-providers-take-are-sent ()
  (emacs-anki-io-llm-test--with-built-in
    (dolist (name '("a.png" "a.PNG" "a.jpg" "a.jpeg" "a.gif" "a.webp"))
      (should (string-prefix-p "image/" (emacs-anki-io-llm--media-type name))))
    (dolist (name '("a.svg" "a.bmp" "a.tiff" "a"))
      (let ((message (emacs-anki-io-llm-test--refusal
                      (lambda () (emacs-anki-io-llm--media-type name)))))
        (should (string-search "PNG" message))))))

(ert-deftest emacs-anki-io-llm-test-an-oversize-image-is-refused-before-any-send ()
  (emacs-anki-io-llm-test--with-built-in
    (let ((emacs-anki-io-llm-max-image-bytes 3))
      (let ((message (emacs-anki-io-llm-test--refusal
                      (lambda () (emacs-anki-io-llm--preflight image)))))
        (should (string-search "4" message))
        (should (string-search "limit" message))))
    (let ((emacs-anki-io-llm-max-image-bytes 4))
      (should (emacs-anki-io-llm--preflight image)))
    (should-not posts)))

(ert-deftest emacs-anki-io-llm-test-no-key-is-refused-naming-host-and-auth-source ()
  (emacs-anki-io-llm-test--with-built-in
    (cl-letf (((symbol-function 'auth-source-search) (lambda (&rest _) nil)))
      (let ((message (emacs-anki-io-llm-test--refusal
                      (lambda () (emacs-anki-io-llm--preflight image)))))
        (should (string-search "api.example.test" message))
        (should (string-search "auth-source" message))))
    (should-not posts)))

(ert-deftest emacs-anki-io-llm-test-key-is-looked-up-by-endpoint-host ()
  (emacs-anki-io-llm-test--with-built-in
    (let (query)
      (cl-letf (((symbol-function 'auth-source-search)
                 (lambda (&rest args) (setq query args) (list (list :secret "k")))))
        (emacs-anki-io-llm--preflight image))
      (should (equal (plist-get query :host) "api.example.test"))
      (should (member :secret (plist-get query :require))))))

(ert-deftest emacs-anki-io-llm-test-an-unknown-api-style-is-refused ()
  (emacs-anki-io-llm-test--with-built-in
    (let ((emacs-anki-io-llm-api-style 'gemini))
      (should (string-search "emacs-anki-io-llm-api-style"
                             (emacs-anki-io-llm-test--refusal
                              (lambda () (emacs-anki-io-llm-request image "p"))))))
    (should-not posts)))

(ert-deftest emacs-anki-io-llm-test-an-entry-without-a-usable-secret-is-refused ()
  "The key is read as the headers are built, inside the POST, so this refusal
comes from the real POST, before anything reaches url.el."
  (let ((real-post (symbol-function 'emacs-anki-io-llm--post)) reached)
    (emacs-anki-io-llm-test--with-built-in
      (cl-letf (((symbol-function 'emacs-anki-io-llm--post) real-post)
                ((symbol-function 'url-retrieve)
                 (lambda (&rest _) (setq reached t) nil)))
        (dolist (secret (list nil "" (lambda () nil)))
          (cl-letf (((symbol-function 'auth-source-search)
                     (lambda (&rest _) (list (list :secret secret)))))
            (should (string-search "no usable secret"
                                   (emacs-anki-io-llm-test--refusal
                                    (lambda () (emacs-anki-io-llm-request image "p")))))))
        (should-not reached)))))

(ert-deftest emacs-anki-io-llm-test-preflight-returns-the-host-and-sends-nothing ()
  (emacs-anki-io-llm-test--with-built-in
    (should (equal (emacs-anki-io-llm--preflight image) "api.example.test"))
    (should-not posts)))

;;; Built-in request: what is sent, and what comes back

(defun emacs-anki-io-llm-test--json (string)
  (json-parse-string string :object-type 'alist :array-type 'list))

(defconst emacs-anki-io-llm-test--png-base64
  (base64-encode-string (unibyte-string #x89 ?P ?N ?G) t))

(ert-deftest emacs-anki-io-llm-test-anthropic-request-shape ()
  (emacs-anki-io-llm-test--with-built-in
    (setq emacs-anki-io-llm-test--reply
          (lambda (&rest _)
            (cons 200 "{\"content\":[{\"type\":\"text\",\"text\":\"[\"},{\"type\":\"text\",\"text\":\"]\"}]}")))
    (should (equal (emacs-anki-io-llm-request image "find regions") "[]"))
    (pcase-let ((`((,url ,style ,body ,timeout)) posts)
                (headers (emacs-anki-io-llm-test--headers-of (car posts))))
      (should (equal url "https://api.example.test/v1/messages"))
      (should (eq style 'anthropic))
      (should (equal (cdr (assoc "x-api-key" headers)) emacs-anki-io-llm-test--key))
      (should (assoc "anthropic-version" headers))
      (should (= timeout emacs-anki-io-llm-timeout))
      (let* ((parsed (emacs-anki-io-llm-test--json body))
             (content (alist-get 'content (car (alist-get 'messages parsed))))
             (image-part (car content))
             (source (alist-get 'source image-part)))
        (should (equal (alist-get 'model parsed) "model-x"))
        (should (alist-get 'max_tokens parsed))
        (should (equal (alist-get 'type image-part) "image"))
        (should (equal (alist-get 'type source) "base64"))
        (should (equal (alist-get 'media_type source) "image/png"))
        (should (equal (alist-get 'data source) emacs-anki-io-llm-test--png-base64))
        (should (equal (alist-get 'text (cadr content)) "find regions"))))))

(ert-deftest emacs-anki-io-llm-test-only-text-blocks-of-an-anthropic-reply-are-the-answer ()
  (emacs-anki-io-llm-test--with-built-in
    (setq emacs-anki-io-llm-test--reply
          (lambda (&rest _)
            (cons 200 (concat "{\"content\":[{\"type\":\"thinking\",\"text\":\"HIDDEN\"},"
                              "{\"type\":\"text\",\"text\":\"[]\"},"
                              "{\"type\":\"tool_use\",\"text\":\"HIDDEN\"}]}"))))
    (should (equal (emacs-anki-io-llm-request image "p") "[]"))))

(ert-deftest emacs-anki-io-llm-test-openai-request-shape ()
  (emacs-anki-io-llm-test--with-built-in
    (let ((emacs-anki-io-llm-api-style 'openai)
          (emacs-anki-io-llm-endpoint "http://localhost:11434/v1/chat/completions"))
      (setq emacs-anki-io-llm-test--reply
            (lambda (&rest _)
              (cons 200 "{\"choices\":[{\"message\":{\"content\":\"[]\"}}]}")))
      (should (equal (emacs-anki-io-llm-request image "find regions") "[]"))
      (pcase-let ((`((,url ,style ,body ,_)) posts)
                  (headers (emacs-anki-io-llm-test--headers-of (car posts))))
        (should (equal url "http://localhost:11434/v1/chat/completions"))
        (should (eq style 'openai))
        (should (equal (cdr (assoc "Authorization" headers))
                       (concat "Bearer " emacs-anki-io-llm-test--key)))
        (let* ((parsed (emacs-anki-io-llm-test--json body))
               (content (alist-get 'content (car (alist-get 'messages parsed)))))
          (should (equal (alist-get 'model parsed) "model-x"))
          (should (equal (alist-get 'text (car content)) "find regions"))
          (should (equal (alist-get 'url (alist-get 'image_url (cadr content)))
                         (concat "data:image/png;base64," emacs-anki-io-llm-test--png-base64))))))))

(defun emacs-anki-io-llm-test--failure (reply)
  "Return the message of the refusal when the stubbed POST answers REPLY."
  (emacs-anki-io-llm-test--with-built-in
    (setq emacs-anki-io-llm-test--reply (lambda (&rest _) reply))
    (emacs-anki-io-llm-test--refusal
     (lambda () (emacs-anki-io-llm-request image "p")))))

(ert-deftest emacs-anki-io-llm-test-http-failures-name-the-status-and-never-the-body ()
  (let ((body "BODY-SENTINEL Incorrect API key provided: sk-ant-TEST***"))
    (dolist (case '((401 . "key") (403 . "key") (404 . "endpoint") (413 . "large")
                    (429 . "rate") (500 . "500")))
      (let ((message (emacs-anki-io-llm-test--failure (cons (car case) body))))
        (should (string-search (number-to-string (car case)) message))
        (should (string-search "api.example.test" message))
        (should (string-search (cdr case) message))
        (should-not (string-search "BODY-SENTINEL" message))
        (should-not (string-search "sk-ant" message))))))

(ert-deftest emacs-anki-io-llm-test-a-redirect-is-refused-not-followed ()
  (let ((message (emacs-anki-io-llm-test--failure (cons 302 "moved"))))
    (should (string-search "redirect" message))
    (should (string-search "api.example.test" message))))

(ert-deftest emacs-anki-io-llm-test-no-response-is-not-an-http-refusal ()
  (let ((message (emacs-anki-io-llm-test--failure (cons 0 "file-error"))))
    (should (string-search "No response" message))
    (should (string-search "timed out" message))
    (should (string-search "file-error" message))
    (should-not (string-search "HTTP" message)))
  (should (string-search "No response" (emacs-anki-io-llm-test--failure (cons 0 nil)))))

(ert-deftest emacs-anki-io-llm-test-an-unreadable-reply-is-named ()
  (should (string-search "not JSON" (emacs-anki-io-llm-test--failure (cons 200 "<html>oops</html>"))))
  (should (string-search "no text" (emacs-anki-io-llm-test--failure (cons 200 "{\"content\":[]}"))))
  (should (string-search "no text" (emacs-anki-io-llm-test--failure (cons 200 "{\"unrelated\":1}"))))
  (should (string-search "no text" (emacs-anki-io-llm-test--failure (cons 200 "[1,2]")))))

(ert-deftest emacs-anki-io-llm-test-built-in-never-leaks-the-key ()
  "Across every failure and the success, the key is sent and appears nowhere else."
  (let ((shown nil))
    (cl-letf (((symbol-function 'message)
               (lambda (format-string &rest args)
                 (push (apply #'format-message format-string args) shown))))
      (dolist (reply (list (cons 401 emacs-anki-io-llm-test--key) (cons 0 "error")
                           (cons 302 "x") (cons 200 emacs-anki-io-llm-test--key)
                           (cons 200 "{\"content\":[]}")))
        (push (emacs-anki-io-llm-test--failure reply) shown))
      (emacs-anki-io-llm-test--with-built-in
        (cl-letf (((symbol-function 'auth-source-search) (lambda (&rest _) nil)))
          (push (emacs-anki-io-llm-test--refusal
                 (lambda () (emacs-anki-io-llm-request image "p")))
                shown))
        (emacs-anki-io-llm-request image "p")
        (push (cdr (assoc "x-api-key" (emacs-anki-io-llm-test--headers-of (car posts))))
              shown)))
    ;; The last entry is the key as sent; every other string must be clean.
    (should (equal (car shown) emacs-anki-io-llm-test--key))
    (dolist (text (cdr shown))
      (should-not (string-search emacs-anki-io-llm-test--key text))
      (should-not (string-search "sk-ant" text)))))

(ert-deftest emacs-anki-io-llm-test-the-key-is-read-when-the-headers-are-built-not-before ()
  "The request hands the POST no key, and nothing reads the secret until the
headers are built, inside the POST."
  (emacs-anki-io-llm-test--with-built-in
    (let ((reads 0))
      (cl-letf (((symbol-function 'auth-source-search)
                 (lambda (&rest _)
                   (list (list :secret (lambda ()
                                         (cl-incf reads)
                                         emacs-anki-io-llm-test--key))))))
        (emacs-anki-io-llm-request image "p")
        (should (equal (length posts) 1))
        (should (= reads 0))
        (should-not (string-search emacs-anki-io-llm-test--key (format "%S" posts)))
        (emacs-anki-io-llm-test--headers-of (car posts))
        (should (= reads 1))))))

(ert-deftest emacs-anki-io-llm-test-the-key-is-in-no-backtrace-frame-of-a-failing-request ()
  "A key passed down as an argument shows in every backtrace taken beneath it.
Only the frames from the innermost up to the POST's own are read: the test
runner's frames above it hold whatever earlier tests left in their results."
  (let (frames)
    (cl-letf (((symbol-function 'auth-source-search)
               (lambda (&rest _)
                 (list (list :secret (lambda () emacs-anki-io-llm-test--key)))))
              ((symbol-function 'url-retrieve)
               (lambda (&rest _)
                 (setq frames
                       (format "%S" (cl-loop for frame in (backtrace-frames)
                                             collect frame
                                             until (eq (cadr frame) 'emacs-anki-io-llm--post))))
                 (error "boom"))))
      (should (equal (emacs-anki-io-llm--post "http://127.0.0.1:1/v1" 'anthropic "{}" 1)
                     '(0 . "error"))))
    (should (string-search "emacs-anki-io-llm--post" frames))
    (should-not (string-search emacs-anki-io-llm-test--key frames))))

(ert-deftest emacs-anki-io-llm-test-the-post-refuses-an-endpoint-the-command-would-have-refused ()
  "The key is looked up for the host of the URL the POST is given, which is
checked there too: a caller cannot send it over plain http to another host."
  (cl-letf (((symbol-function 'auth-source-search)
             (lambda (&rest _)
               (list (list :secret (lambda () emacs-anki-io-llm-test--key)))))
            ((symbol-function 'url-retrieve)
             (lambda (&rest _) (error "reached the network"))))
    (dolist (url '("http://example.com/v1" "http://u:p@127.0.0.1/v1" "file:///etc/passwd"))
      (let ((message (emacs-anki-io-llm-test--refusal
                      (lambda () (emacs-anki-io-llm--post url 'anthropic "{}" 1)))))
        (should-not (string-search emacs-anki-io-llm-test--key message))))))

;;; Built-in request: the one function that reaches url.el
;;
;; What it does with a reply, a timeout, a redirect and a challenge is tested
;; against real sockets below; these cover what a socket cannot show.

(defmacro emacs-anki-io-llm-test--with-key-store (&rest body)
  "Run BODY with `auth-source' holding the test key for any host."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'auth-source-search)
              (lambda (&rest _)
                (list (list :secret (lambda () emacs-anki-io-llm-test--key))))))
     ,@body))

(ert-deftest emacs-anki-io-llm-test-post-binds-verification-and-the-request-for-https ()
  (let (seen)
    (emacs-anki-io-llm-test--with-key-store
      (cl-letf (((symbol-function 'url-retrieve)
                 (lambda (url _callback &rest args)
                   (setq seen (list url args gnutls-verify-error url-max-redirections
                                    url-request-method url-request-data
                                    url-request-extra-headers url-request-noninteractive
                                    url-debug))
                   nil)))
        (let ((gnutls-verify-error nil) (url-debug t))
          (should (equal (emacs-anki-io-llm--post "https://api.example.test/x"
                                                  'anthropic "payload" 17)
                         '(0))))))
    (pcase-let ((`(,url ,args ,verify ,redirects ,method ,data ,headers ,noninteractive ,debug)
                 seen))
      (should (equal url "https://api.example.test/x"))
      (should (equal args '(nil t t)))
      (should (eq verify t))
      (should (eql redirects 0))
      (should (equal method "POST"))
      (should (equal data "payload"))
      (should (equal (cdr (assoc "x-api-key" headers)) emacs-anki-io-llm-test--key))
      (should (eq noninteractive t))
      (should-not debug))))

(ert-deftest emacs-anki-io-llm-test-post-turns-failure-into-status-zero-with-the-symbol ()
  (emacs-anki-io-llm-test--with-key-store
    (cl-letf (((symbol-function 'url-retrieve)
               (lambda (&rest _) (signal 'file-error '("Opening connection" "sk-ant-LEAK")))))
      (should (equal (emacs-anki-io-llm--post "https://a.test/" 'anthropic "" 5)
                     '(0 . "file-error"))))
    (cl-letf (((symbol-function 'url-retrieve) (lambda (&rest _) nil)))
      (should (equal (emacs-anki-io-llm--post "https://a.test/" 'anthropic "" 5) '(0))))))

(ert-deftest emacs-anki-io-llm-test-post-reports-a-refused-connection-by-symbol-only ()
  (let ((port (let ((probe (make-network-process
                            :name "probe" :server t :host "127.0.0.1" :service t
                            :family 'ipv4 :noquery t)))
                (prog1 (process-contact probe :service) (delete-process probe)))))
    (pcase-let ((`(,status . ,reply)
                 (emacs-anki-io-llm-test--wire-post
                  (format "http://127.0.0.1:%d/v1" port) 5)))
      (should (= status 0))
      (should (stringp reply))
      (should-not (string-search "127.0.0.1" reply))
      (should-not (string-search emacs-anki-io-llm-test--key reply)))))

;;; Real sockets
;;
;; The tests above stub `emacs-anki-io-llm--post'.  These do not: they run it
;; against servers listening on 127.0.0.1 inside the test process, which
;; answer while `emacs-anki-io-llm--post' waits.  What a stubbed
;; `url-retrieve-synchronously' cannot show -- what happens to a request that
;; outlives its timeout, whether a redirect is followed, what url.el logs or
;; asks -- is only visible on the wire.

(defvar emacs-anki-io-llm-test--wire nil
  "Newest-first log of what the stub servers saw.
Each entry is (NAME :accept) or (NAME :request RAW-HEAD-AND-BODY).")

(defvar emacs-anki-io-llm-test--wire-processes nil
  "Every server and accepted connection the stub servers own.")

(defun emacs-anki-io-llm-test--take-request (client)
  "Return the first whole request CLIENT has received and drop it, or nil.
A request is whole once its head and as many body bytes as its
Content-Length names have arrived."
  (let* ((buffered (process-get client :request))
         (head-end (string-search "\r\n\r\n" buffered)))
    (when head-end
      (let* ((length (if (string-match "^Content-Length: *\\([0-9]+\\)" buffered)
                         (string-to-number (match-string 1 buffered))
                       0))
             (end (+ head-end 4 length)))
        (when (>= (length buffered) end)
          (process-put client :request (substring buffered end))
          (substring buffered 0 end))))))

(defun emacs-anki-io-llm-test--serve (name handler &optional on-connect)
  "Listen on a free localhost port as NAME and return the base URL.
HANDLER is called with (CLIENT REQUEST) for every whole request a
connection carries, ON-CONNECT with (CLIENT) as each connection is accepted.
What a server saw is added to `emacs-anki-io-llm-test--wire'."
  (let ((server (make-network-process
                 :name (symbol-name name) :server t :host "127.0.0.1" :service t
                 :family 'ipv4 :noquery t :coding 'binary
                 :log (lambda (_server client _message)
                        (push client emacs-anki-io-llm-test--wire-processes)
                        (push (list name :accept) emacs-anki-io-llm-test--wire)
                        (process-put client :request "")
                        (when on-connect (funcall on-connect client)))
                 :filter (lambda (client chunk)
                           (process-put client :request
                                        (concat (process-get client :request) chunk))
                           (let (request)
                             (while (setq request (emacs-anki-io-llm-test--take-request client))
                               (push (list name :request request) emacs-anki-io-llm-test--wire)
                               (funcall handler client request)))))))
    (push server emacs-anki-io-llm-test--wire-processes)
    (format "http://127.0.0.1:%d/v1" (process-contact server :service))))

(defmacro emacs-anki-io-llm-test--with-wire (bindings &rest body)
  "Run BODY with stub servers started from BINDINGS, then stop them all.
BINDINGS is a list of (URL-VAR NAME HANDLER [ON-CONNECT]); URL-VAR is bound, in
order, so a later HANDLER can name an earlier server's URL.  The test fails if
the loopback guard refused a host meanwhile."
  (declare (indent 1))
  `(let ((emacs-anki-io-llm-test--wire nil)
         (emacs-anki-io-llm-test--wire-processes nil))
     (unwind-protect
         (let* ,(mapcar (lambda (binding)
                          `(,(nth 0 binding)
                            (emacs-anki-io-llm-test--serve ',(nth 1 binding) ,(nth 2 binding)
                                                           ,(nth 3 binding))))
                        bindings)
           (emacs-anki-loopback-guard-ensure-clean ,@body))
       (mapc #'delete-process emacs-anki-io-llm-test--wire-processes))))

(defun emacs-anki-io-llm-test--reply (client status &optional headers body)
  "Send CLIENT an HTTP/1.1 reply: STATUS line text, HEADERS alist, BODY."
  (let ((bytes (encode-coding-string (or body "") 'utf-8)))
    (process-send-string
     client
     (concat "HTTP/1.1 " status "\r\n"
             (mapconcat (lambda (header) (format "%s: %s\r\n" (car header) (cdr header)))
                        headers "")
             (format "Content-Length: %d\r\n\r\n" (length bytes))
             bytes))))

(defun emacs-anki-io-llm-test--clients ()
  "Return the connections the stub servers accepted, not the servers."
  (cl-remove-if (lambda (process) (process-contact process :server))
                emacs-anki-io-llm-test--wire-processes))

(defun emacs-anki-io-llm-test--idle (seconds)
  "Let timers and sockets run for SECONDS, as an idle Emacs does."
  (let ((until (+ (float-time) seconds)))
    (while (< (float-time) until)
      (accept-process-output nil 0.05))))

(defun emacs-anki-io-llm-test--seen (name kind)
  "Return what server NAME logged of KIND (:accept or :request), oldest first."
  (nreverse (cl-loop for entry in emacs-anki-io-llm-test--wire
                     when (and (eq (car entry) name) (eq (cadr entry) kind))
                     collect (or (nth 2 entry) t))))

(defun emacs-anki-io-llm-test--stray (processes buffers)
  "Return live processes and buffers created since PROCESSES and BUFFERS.
The stub servers' own processes are not stray."
  (append
   (cl-remove-if-not
    #'process-live-p
    (cl-set-difference (cl-set-difference (process-list) processes)
                       emacs-anki-io-llm-test--wire-processes))
   (cl-remove-if-not
    (lambda (buffer) (string-prefix-p " *http" (buffer-name buffer)))
    (cl-set-difference (buffer-list) buffers))))

(defvar emacs-anki-io-llm-test--foreign-lookups nil
  "What url.el itself asked `auth-source' for during a wire POST, newest first.")

(defvar emacs-anki-io-llm-test--foreign-entry nil
  "What `auth-source' answers url.el's own lookups, which name a port.")

(defun emacs-anki-io-llm-test--wire-post (url timeout)
  "Run `emacs-anki-io-llm--post' against URL, `auth-source' holding the test key.
The built-in's own lookup names a host only; one that names a port is
url.el's, and is answered with `emacs-anki-io-llm-test--foreign-entry'."
  (cl-letf (((symbol-function 'auth-source-search)
             (lambda (&rest args)
               (if (plist-member args :port)
                   (progn (push args emacs-anki-io-llm-test--foreign-lookups)
                          emacs-anki-io-llm-test--foreign-entry)
                 (list (list :secret (lambda () emacs-anki-io-llm-test--key)))))))
    (emacs-anki-io-llm--post url 'anthropic "{\"p\":1}" timeout)))

(defun emacs-anki-io-llm-test--wire-post-body (url body timeout)
  "Like `emacs-anki-io-llm-test--wire-post', sending BODY."
  (cl-letf (((symbol-function 'auth-source-search)
             (lambda (&rest _)
               (list (list :secret (lambda () emacs-anki-io-llm-test--key))))))
    (emacs-anki-io-llm--post url 'anthropic body timeout)))

(defun emacs-anki-io-llm-test--key-seen-p (name)
  "Return non-nil when a request server NAME logged carries the test key."
  (cl-some (lambda (request) (string-search emacs-anki-io-llm-test--key request))
           (emacs-anki-io-llm-test--seen name :request)))

(ert-deftest emacs-anki-io-llm-test-wire-a-reply-is-read-and-everything-is-cleaned-up ()
  (let ((processes (process-list)) (buffers (buffer-list)))
    (emacs-anki-io-llm-test--with-wire
        ((url a (lambda (client _request)
                  (emacs-anki-io-llm-test--reply
                   client "200 OK" '(("Content-Type" . "application/json"))
                   "{\"t\":\"café\"}"))))
      (should (equal (emacs-anki-io-llm-test--wire-post url 5)
                     '(200 . "{\"t\":\"café\"}")))
      (should (emacs-anki-io-llm-test--key-seen-p 'a))
      (should (string-prefix-p "POST /v1 HTTP/1.1"
                               (car (emacs-anki-io-llm-test--seen 'a :request))))
      (emacs-anki-io-llm-test--idle 0.2)
      (should-not (emacs-anki-io-llm-test--stray processes buffers)))))

(ert-deftest emacs-anki-io-llm-test-wire-requests-to-one-host-in-a-row-each-succeed ()
  "The connection url.el would keep for reuse is gone, and the next request opens its own."
  (emacs-anki-io-llm-test--with-wire
      ((url a (lambda (client _request)
                (emacs-anki-io-llm-test--reply client "200 OK" nil "{}"))))
    (should (equal (emacs-anki-io-llm-test--wire-post url 5) '(200 . "{}")))
    (should (equal (emacs-anki-io-llm-test--wire-post url 5) '(200 . "{}")))
    (should (equal (length (emacs-anki-io-llm-test--seen 'a :accept)) 2))))

(defun emacs-anki-io-llm-test--pooled (url)
  "Return the processes url.el's global pool holds for the host and port of URL.
url.el marks a finished connection free more than once, so each is listed once.
Supports both Emacs 29/30 `(HOST . PORT)' keys and Emacs 31+ `(HOST PORT THREAD)'
keys in `url-http-open-connections'."
  (let* ((parsed (url-generic-parse-url url))
         (host (url-host parsed))
         (port (url-port parsed))
         (procs nil))
    (maphash (lambda (key val)
               (when (or (equal key (cons host port))
                         (and (listp key)
                              (equal (car key) host)
                              (equal (cadr key) port)))
                 (setq procs (append procs (copy-sequence val)))))
             url-http-open-connections)
    (delete-dups procs)))

(ert-deftest emacs-anki-io-llm-test-wire-requests-leave-no-dead-connection-in-the-global-pool ()
  "url.el marks a connection free in the pool that is current when the reply is
handled, which is the global one, since the request's own table is bound only
around the call.  The request's connection is deleted afterwards with its
sentinel silenced, so url.el's own cleanup never ran and each request left
dead entries in the global pool.  After several requests there are none for
the server, and another caller's live connection to another server, which is
in that pool, is still there."
  (emacs-anki-io-llm-test--with-wire
      ((other-url other (lambda (client _request)
                          (emacs-anki-io-llm-test--reply client "200 OK" nil "{}")))
       (url a (lambda (client _request)
                (emacs-anki-io-llm-test--reply client "200 OK" nil "{}"))))
    (kill-buffer (url-retrieve-synchronously other-url t t 5))
    (let ((foreign (emacs-anki-io-llm-test--pooled other-url)))
      (should (= (length foreign) 1))
      (dotimes (_ 5)
        (should (equal (emacs-anki-io-llm-test--wire-post url 5) '(200 . "{}"))))
      (emacs-anki-io-llm-test--idle 0.2)
      (should-not (emacs-anki-io-llm-test--pooled url))
      (should (equal (emacs-anki-io-llm-test--pooled other-url) foreign))
      (should (process-live-p (car foreign))))))

(ert-deftest emacs-anki-io-llm-test-wire-a-request-to-a-quick-server-is-quick ()
  "The wait must not cost a sleep per request: a poll of 0.05 s took the median
request on loopback from about 11 ms to 51 ms.  The bound is a median under
30 ms, far from both."
  (emacs-anki-io-llm-test--with-wire
      ((url a (lambda (client _request)
                (emacs-anki-io-llm-test--reply client "200 OK" nil "{}"))))
    (emacs-anki-io-llm-test--wire-post url 5)
    (let ((samples nil))
      (dotimes (_ 15)
        (let ((started (float-time)))
          (emacs-anki-io-llm-test--wire-post url 5)
          (push (- (float-time) started) samples)))
      (should (< (nth 7 (sort samples #'<)) 0.03)))))

(ert-deftest emacs-anki-io-llm-test-wire-a-reply-cut-short-by-the-timeout-is-no-reply ()
  (emacs-anki-io-llm-test--with-wire
      ((url a (lambda (client _request)
                (process-send-string
                 client "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n{\"half\":"))))
    (should (equal (emacs-anki-io-llm-test--wire-post url 0.4) '(0)))))

(ert-deftest emacs-anki-io-llm-test-wire-an-authentication-challenge-never-prompts-or-resends ()
  "A 401 is reported as a 401, at once, with no question asked and no second request.
url.el answers a Basic challenge by asking for a user name and password,
or by searching `auth-source' for ones and sending them."
  (dolist (challenge '("Basic realm=\"x\"" "Digest realm=\"x\", nonce=\"n\"" "Bearer"
                       "NTLM" "Negotiate"))
    (let (asked (emacs-anki-io-llm-test--foreign-lookups nil))
      (emacs-anki-io-llm-test--with-wire
          ((url a (lambda (client _request)
                    (emacs-anki-io-llm-test--reply
                     client "401 Unauthorized" `(("WWW-Authenticate" . ,challenge)) "no"))))
        (cl-letf (((symbol-function 'read-string)
                   (lambda (&rest _) (push 'read-string asked) "user"))
                  ((symbol-function 'read-passwd)
                   (lambda (&rest _) (push 'read-passwd asked) "password"))
                  ((symbol-function 'read-from-minibuffer)
                   (lambda (&rest _) (push 'read-from-minibuffer asked) "answer"))
                  (emacs-anki-io-llm-test--foreign-entry
                   (list (list :user "user" :secret "password"))))
          (let ((started (float-time)))
            (should (equal (car (emacs-anki-io-llm-test--wire-post url 5)) 401))
            (should (< (- (float-time) started) 2))))
        (emacs-anki-io-llm-test--idle 0.3)
        (should-not asked)
        (should-not emacs-anki-io-llm-test--foreign-lookups)
        (should (equal (length (emacs-anki-io-llm-test--seen 'a :request)) 1))
        (should-not (string-match-p "Authorization"
                                    (car (emacs-anki-io-llm-test--seen 'a :request))))))))

(ert-deftest emacs-anki-io-llm-test-abandon-leaves-a-connection-another-request-has-taken ()
  "A request's `url-http-process' still names its connection after url.el has
detached it for reuse, and a request made since may be using it: a redirect
to the same host takes the connection the first request used.  Abandoning
the first request must end only a connection that is still its own or nobody's."
  (let (processes buffers)
    (dolist (owner '(self other none))
      (let* ((buffer (generate-new-buffer " *abandoned*"))
             (other (generate-new-buffer " *other request*"))
             (process (make-pipe-process
                       :name "connection" :noquery t
                       :buffer (pcase owner ('self buffer) ('other other)))))
        (when (eq owner 'none) (set-process-buffer process nil))
        (with-current-buffer buffer
          (setq-local url-http-process process))
        (set-process-sentinel process #'always)
        (push process processes)
        (push other buffers)
        (emacs-anki-io-llm--abandon buffer)
        (should-not (buffer-live-p buffer))
        (should (eq (and (process-live-p process) t) (eq owner 'other)))
        (should (eq (eq (process-sentinel process) #'ignore) (not (eq owner 'other))))))
    (mapc #'delete-process processes)
    (mapc #'kill-buffer buffers)))

(ert-deftest emacs-anki-io-llm-test-wire-abandoning-a-reused-connection-is-not-a-resend ()
  "url.el sends a request again when its connection closes before any reply.
That happens to a connection kept alive for reuse, which is open already
when the next request takes it; abandoning it must not trigger the resend,
nor call the abandoned request's callback.  The POST never takes such a connection (see the next test), so the request
that does is made here, and abandoned as the POST abandons its own."
  (let ((answered 0) called)
    (emacs-anki-io-llm-test--with-wire
        ((url a (lambda (client _request)
                  (when (= (cl-incf answered) 1)
                    (emacs-anki-io-llm-test--reply
                     client "200 OK" '(("Connection" . "keep-alive")) "{}")))))
      (let ((url-request-method "POST") (url-request-data "{}"))
        (kill-buffer (url-retrieve-synchronously url t t 5))
        (let ((buffer (url-retrieve url (lambda (_events) (setq called t)) nil t t)))
          (emacs-anki-io-llm-test--idle 0.4)
          (emacs-anki-io-llm--abandon buffer)))
      (emacs-anki-io-llm-test--idle 0.5)
      (should-not called)
      (should (equal (length (emacs-anki-io-llm-test--seen 'a :accept)) 1))
      (should (equal (length (emacs-anki-io-llm-test--seen 'a :request)) 2))
      (should-not (cl-some #'process-live-p (emacs-anki-io-llm-test--clients))))))

(ert-deftest emacs-anki-io-llm-test-wire-the-post-never-takes-a-connection-another-request-left ()
  "A connection url.el kept for reuse was opened under whatever settings its
request had -- through a proxy, or with certificates unchecked -- and the POST
would inherit them.  It opens its own."
  (emacs-anki-io-llm-test--with-wire
      ((url a (lambda (client _request)
                (emacs-anki-io-llm-test--reply
                 client "200 OK" '(("Connection" . "keep-alive")) "{}"))))
    (kill-buffer (url-retrieve-synchronously url t t 5))
    (should (equal (length (emacs-anki-io-llm-test--seen 'a :accept)) 1))
    (should (equal (emacs-anki-io-llm-test--wire-post url 5) '(200 . "{}")))
    (should (equal (length (emacs-anki-io-llm-test--seen 'a :accept)) 2))))

(ert-deftest emacs-anki-io-llm-test-wire-cookies-are-neither-kept-nor-sent ()
  (let ((url-cookie-storage nil) (url-cookie-secure-storage nil)
        (url-cookies-changed-since-last-save nil))
    (emacs-anki-io-llm-test--with-wire
        ((url a (lambda (client _request)
                  (emacs-anki-io-llm-test--reply
                   client "200 OK" '(("Set-Cookie" . "session=1; Path=/")) "{}"))))
      (emacs-anki-io-llm-test--wire-post url 5)
      (emacs-anki-io-llm-test--wire-post url 5)
      (should-not url-cookie-storage)
      (should-not (string-match-p "^Cookie:" (cadr (emacs-anki-io-llm-test--seen 'a :request)))))))

(ert-deftest emacs-anki-io-llm-test-wire-the-built-in-sends-the-key-in-one-header-only ()
  "End to end over a socket: the key is on the wire in the style's one header."
  (let ((real-post (symbol-function 'emacs-anki-io-llm--post))
        (key emacs-anki-io-llm-test--key))
    (dolist (style '(anthropic openai))
      (emacs-anki-io-llm-test--with-built-in
        (emacs-anki-io-llm-test--with-wire
            ((url a (lambda (client _request)
                      (emacs-anki-io-llm-test--reply
                       client "200 OK" nil
                       (if (eq style 'openai)
                           "{\"choices\":[{\"message\":{\"content\":\"[]\"}}]}"
                         "{\"content\":[{\"type\":\"text\",\"text\":\"[]\"}]}")))))
          (let ((emacs-anki-io-llm-api-style style)
                (emacs-anki-io-llm-endpoint url))
            (setq emacs-anki-io-llm-test--reply (lambda (&rest args) (apply real-post args)))
            (should (equal (emacs-anki-io-llm-request image "find regions") "[]"))
            (let* ((request (car (emacs-anki-io-llm-test--seen 'a :request)))
                   (head-end (string-search "\r\n\r\n" request))
                   (lines (split-string (substring request 0 head-end) "\r\n"))
                   (body (emacs-anki-io-llm-test--json (substring request (+ head-end 4)))))
              (should (equal (cl-remove-if-not (lambda (line) (string-search key line)) lines)
                             (list (if (eq style 'openai)
                                       (concat "Authorization: Bearer " key)
                                     (concat "x-api-key: " key)))))
              (should-not (string-search key (substring request (+ head-end 4))))
              (should (equal (alist-get 'model body) "model-x")))))))))

(ert-deftest emacs-anki-io-llm-test-wire-url-is-set-up-for-an-unattended-request-while-waiting ()
  "What url.el sees when the reply arrives, which is what governs the reply.
Redirects are not among the settings: the request's own buffer holds that one,
and another request's redirects stay as they are."
  (let (seen)
    (emacs-anki-io-llm-test--with-wire
        ((url a (lambda (client _request)
                  (setq seen (list (url-interactive-p) (> url-max-redirections 0) url-debug
                                   url-registered-auth-schemes))
                  (emacs-anki-io-llm-test--reply client "200 OK" nil "{}"))))
      (should (url-interactive-p))
      (should (> url-max-redirections 0))
      (emacs-anki-io-llm-test--wire-post url 5)
      (should (equal seen '(nil t nil nil))))))

(defun emacs-anki-io-llm-test--key-buffers ()
  "Return the live buffers that hold the test key."
  (cl-remove-if-not (lambda (buffer)
                      (with-current-buffer buffer
                        (save-excursion
                          (goto-char (point-min))
                          (search-forward emacs-anki-io-llm-test--key nil t))))
                    (buffer-list)))

(ert-deftest emacs-anki-io-llm-test-wire-the-key-is-in-no-buffer-even-with-url-debug-on ()
  "Buffers already holding the key (a failed test's report, say) are not this test's."
  (let ((before (emacs-anki-io-llm-test--key-buffers)))
    (emacs-anki-io-llm-test--with-wire
        ((url a (lambda (client _request)
                  (emacs-anki-io-llm-test--reply client "200 OK" nil "{}"))))
      ;; The control: with `url-debug' on, url.el itself logs the whole request.
      (let ((url-debug t)
            (url-request-method "POST")
            (url-request-extra-headers `(("x-api-key" . ,emacs-anki-io-llm-test--key)))
            (url-request-data "{}"))
        (emacs-anki-io-llm--abandon (url-retrieve-synchronously url t t 5)))
      (should (cl-set-difference (emacs-anki-io-llm-test--key-buffers) before))
      (kill-buffer "*URL-DEBUG*")
      (should-not (cl-set-difference (emacs-anki-io-llm-test--key-buffers) before))
      (let ((url-debug t))
        (should (equal (emacs-anki-io-llm-test--wire-post url 5) '(200 . "{}"))))
      (should (emacs-anki-io-llm-test--key-seen-p 'a))
      (should-not (cl-set-difference (emacs-anki-io-llm-test--key-buffers) before)))))

(ert-deftest emacs-anki-io-llm-test-wire-an-immediate-redirect-is-refused-not-followed ()
  (emacs-anki-io-llm-test--with-wire
      ((b-url b (lambda (client _request)
                  (emacs-anki-io-llm-test--reply client "200 OK" nil "{}")))
       (url a (lambda (client _request)
                (emacs-anki-io-llm-test--reply
                 client "302 Found" `(("Location" . ,(concat b-url "/elsewhere")))))))
    (should (equal (car (emacs-anki-io-llm-test--wire-post url 5)) 302))
    (emacs-anki-io-llm-test--idle 0.3)
    (should (emacs-anki-io-llm-test--key-seen-p 'a))
    (should-not (emacs-anki-io-llm-test--seen 'b :accept))
    (should-not (emacs-anki-io-llm-test--seen 'b :request))))

(ert-deftest emacs-anki-io-llm-test-wire-a-late-redirect-after-the-timeout-never-reaches-the-second-host ()
  "The reproduction of the key following a redirect that arrived after the timeout.
`url-max-redirections' and `gnutls-verify-error' held only while the request
was being waited for; a 302 arriving afterwards was followed under url.el's
defaults, headers and all."
  (let ((processes (process-list)) (buffers (buffer-list)) late-reply-sent)
    (emacs-anki-io-llm-test--with-wire
        ((b-url b (lambda (client _request)
                    (emacs-anki-io-llm-test--reply client "200 OK" nil "{}")))
         (url a (lambda (client _request)
                  (run-at-time
                   0.9 nil
                   (lambda ()
                     (when (process-live-p client)
                       (setq late-reply-sent t)
                       (emacs-anki-io-llm-test--reply
                        client "302 Found"
                        `(("Location" . ,(concat b-url "/elsewhere"))))))))))
      (let ((started (float-time)))
        (should (equal (emacs-anki-io-llm-test--wire-post url 0.2) '(0)))
        (should (< (- (float-time) started) 0.7)))
      (emacs-anki-io-llm-test--idle 1.5)
      (should (emacs-anki-io-llm-test--key-seen-p 'a))
      (should-not late-reply-sent)
      (should-not (emacs-anki-io-llm-test--seen 'b :accept))
      (should-not (emacs-anki-io-llm-test--seen 'b :request))
      (should-not (emacs-anki-io-llm-test--stray processes buffers)))))

(ert-deftest emacs-anki-io-llm-test-wire-the-scheme-of-the-endpoint-is-read-without-regard-to-case ()
  "url.el opens HTTPS://host as https, so the certificate must be checked for it.
A server with a self-signed certificate must not be sent the key or the image
however the scheme is spelled; the lower-case row is the control that the
refusal is the verification's, and the fixture's own control shows the server
would have printed what it was sent."
  (skip-unless (emacs-anki-tls-fixture-available-p))
  (dolist (scheme '("https" "HTTPS" "hTTpS"))
    (emacs-anki-tls-fixture-with-server (port received)
      (let ((network-security-level 'low)
            (started (float-time)))
        (should (equal (emacs-anki-io-llm-test--wire-post
                        (format "%s://127.0.0.1:%d/v1" scheme port) 5)
                       '(0)))
        (should (< (- (float-time) started) 2)))
      (emacs-anki-io-llm-test--idle 0.3)
      (should-not (string-search emacs-anki-io-llm-test--key (funcall received)))
      (should-not (string-search "{\"p\":1}" (funcall received))))))

(ert-deftest emacs-anki-io-llm-test-the-sentinel-guard-drops-only-what-follows-the-end-of-the-request ()
  "An error from url.el's sentinel is dropped once the request's buffer is gone,
which is when the deadline ended the request under the write that signalled it,
and is signalled as it was while the request lives: a failure nothing else
reports must not be hidden by the guard."
  (let* ((buffer (generate-new-buffer " *guarded-request*"))
         (process (make-pipe-process :name "guarded-request" :buffer buffer :noquery t))
         (events nil))
    (unwind-protect
        (progn
          (set-process-sentinel process
                                (lambda (_process event)
                                  (push event events)
                                  (error "Output file descriptor of 127.0.0.1 is closed")))
          (emacs-anki-io-llm--guard-sentinel buffer)
          (should-error (funcall (process-sentinel process) process "open\n")
                        :type 'error)
          (set-process-buffer process nil)
          (kill-buffer buffer)
          (should-not (funcall (process-sentinel process) process "finished\n"))
          (should (equal (nreverse events) '("open\n" "finished\n"))))
      (delete-process process))))

(ert-deftest emacs-anki-io-llm-test-wire-a-server-that-stops-reading-ends-the-request-at-the-deadline ()
  "A body too big for the socket, to a server that never reads it, keeps url.el's
write blocked inside its sentinel, where a wait that only polled the clock never
runs.  The deadline ends the request all the same, and no process or buffer
outlives it.  The guard timer only stops a failing run from hanging."
  (let ((processes (process-list)) (buffers (buffer-list))
        (started (float-time)) (guard nil) (result nil))
    (emacs-anki-io-llm-test--with-wire
        ((url a (lambda (&rest _) nil)
              (lambda (client) (set-process-filter client t))))
      (setq guard (run-at-time 8 nil (lambda () (signal 'quit nil))))
      (unwind-protect
          (setq result (condition-case nil
                           (emacs-anki-io-llm-test--wire-post-body
                            url (make-string (* 16 1024 1024) ?x) 1)
                         (quit 'hung)))
        (cancel-timer guard))
      (should (equal result '(0)))
      (should (< (- (float-time) started) 4))
      (should-not (emacs-anki-io-llm-test--stray processes buffers)))))

(ert-deftest emacs-anki-io-llm-test-wire-a-deadline-in-the-middle-of-the-body-is-no-error-in-a-batch-emacs ()
  "The deadline can fall while url.el's sentinel is writing the body, and ending
the request there made the write signal `Output file descriptor of 127.0.0.1 is
closed' inside the sentinel.  ERT binds `debug-on-error', which hides that, so
the scenario runs in a child `emacs -Q --batch': there the error printed a
backtrace holding the whole request, key included, and exited 255."
  (emacs-anki-io-llm-test--with-wire
      ((url a (lambda (&rest _) nil)
            (lambda (client) (set-process-filter client t))))
    (pcase-let ((`(,exit ,stdout ,stderr)
                 (emacs-anki-batch-fixture-run
                  `(progn
                     (require 'cl-lib)
                     (require 'emacs-anki-io-llm)
                     (let* ((started (float-time))
                            (result (cl-letf (((symbol-function 'auth-source-search)
                                               (lambda (&rest _)
                                                 (list (list :secret
                                                             (lambda ()
                                                               ,emacs-anki-io-llm-test--key))))))
                                      (emacs-anki-io-llm--post
                                       ,url 'anthropic
                                       (make-string (* 16 1024 1024) ?x) 1))))
                       (princ (format "%S %.2f" result (- (float-time) started))))))))
      (should (eq exit 0))
      (dolist (stream (list stdout stderr))
        (should-not (string-search "Backtrace" stream))
        (should-not (string-search "Error" stream))
        (should-not (string-search emacs-anki-io-llm-test--key stream)))
      (should (string-match "\\`(0) \\([0-9.]+\\)" stdout))
      (should (< (string-to-number (match-string 1 stdout)) 2)))))

(ert-deftest emacs-anki-io-llm-test-wire-a-write-inside-url-retrieve-is-cut-off-at-the-deadline ()
  "When url.el writes the body inside `url-retrieve', a deadline timer armed
after the call returns never runs: on a connection it kept, as sync's does, the
write blocks while the server is not reading.  This request opens a fresh
connection, so the write is stood in for: `url-retrieve' is advised to wait,
timers running, until its request buffer is gone, and then to signal as the
write does when the process was deleted under it.  It runs in a child
`emacs -Q --batch', where an error escaping to the top is not hidden by ERT:
the request must end at the deadline with status 0, no backtrace, no key on
either stream, and no process or request buffer left."
  (emacs-anki-io-llm-test--with-wire ((url a (lambda (&rest _) nil)))
    (pcase-let ((`(,exit ,stdout ,stderr)
                 (emacs-anki-batch-fixture-run
                  `(progn
                     (require 'cl-lib)
                     (require 'emacs-anki-io-llm)
                     (advice-add 'url-retrieve :around
                                 (lambda (original &rest arguments)
                                   (let ((buffer (apply original arguments)))
                                     (while (buffer-live-p buffer)
                                       (accept-process-output nil 0.05))
                                     (error "Output file descriptor of 127.0.0.1 is closed"))))
                     (let* ((started (float-time))
                            (result (cl-letf (((symbol-function 'auth-source-search)
                                               (lambda (&rest _)
                                                 (list (list :secret
                                                             (lambda ()
                                                               ,emacs-anki-io-llm-test--key))))))
                                      (emacs-anki-io-llm--post ,url 'anthropic "{\"p\":1}" 1))))
                       (princ (format "%d %.2f %d %d" (car result) (- (float-time) started)
                                      (length (cl-remove-if-not #'process-live-p
                                                                (process-list)))
                                      (length (cl-remove-if-not
                                               (lambda (buffer)
                                                 (string-prefix-p " *http" (buffer-name buffer)))
                                               (buffer-list))))))))))
      (should (eq exit 0))
      (dolist (stream (list stdout stderr))
        (should-not (string-search "Backtrace" stream))
        (should-not (string-search "Error" stream))
        (should-not (string-search emacs-anki-io-llm-test--key stream)))
      (should (string-match "\\`0 \\([0-9.]+\\) \\([0-9]+\\) \\([0-9]+\\)" stdout))
      (should (< (string-to-number (match-string 1 stdout)) 2))
      (should (equal (match-string 2 stdout) "0"))
      (should (equal (match-string 3 stdout) "0")))))

(ert-deftest emacs-anki-io-llm-test-wire-a-quit-or-error-inside-url-retrieve-leaves-no-request-alive ()
  "A quit or an error raised after url.el has created the request but before
`url-retrieve' returns left the request alive: the buffer was unknown to the
caller and the timer that would have found it was cancelled.  url.el then sent
it in the background, outside every binding.  Nothing may be alive afterwards,
and the server is not sent the request at all: the request is ended before
its body is written, and url.el's background resend never happens."
  (dolist (failure '((quit) (error "boom")))
    (let ((processes (process-list)) (buffers (buffer-list)))
      (emacs-anki-io-llm-test--with-wire ((url a (lambda (&rest _) nil)))
        (cl-letf (((symbol-function 'url-retrieve)
                   (let ((original (symbol-function 'url-retrieve)))
                     (lambda (&rest arguments)
                       (apply original arguments)
                       (signal (car failure) (cdr failure))))))
          (condition-case nil
              (emacs-anki-io-llm-test--wire-post url 1)
            (quit nil)))
        (emacs-anki-io-llm-test--idle 0.5)
        (should-not (emacs-anki-io-llm-test--stray processes buffers))
        (should-not (emacs-anki-io-llm-test--seen 'a :request))
        (should-not (cl-some #'process-live-p (emacs-anki-io-llm-test--clients)))))))

(ert-deftest emacs-anki-io-llm-test-wire-the-deadline-leaves-a-request-with-an-equal-body-alone ()
  "The deadline finds its request by the very string it sent, `eq', not by an
equal one: another request that happens to carry the same text is not its to
end."
  (let ((other nil))
    (emacs-anki-io-llm-test--with-wire
        ((b-url b (lambda (&rest _) nil))
         (url a (lambda (&rest _) nil)))
      (run-at-time 0.1 nil
                   (lambda ()
                     (let ((url-request-method "POST")
                           (url-request-data (copy-sequence "EQUAL-BODY")))
                       (setq other (url-retrieve (concat b-url "/other")
                                                 #'ignore nil t t)))))
      (should (equal (emacs-anki-io-llm-test--wire-post-body
                      url (copy-sequence "EQUAL-BODY") 0.5)
                     '(0)))
      (unwind-protect
          (progn
            (should (buffer-live-p other))
            (should (process-live-p (get-buffer-process other))))
        (when (buffer-live-p other)
          (emacs-anki-io-llm--abandon other))))))

(ert-deftest emacs-anki-io-llm-test-wire-the-wait-ends-at-the-deadline-without-its-timer ()
  "The deadline ends a request even while the body is being written, by a
timer, but the wait must not depend on the timer alone: with it gone the loop
used to wait for a reply that never came.  The guard only stops a failing run
from hanging."
  (let ((processes (process-list)) (buffers (buffer-list))
        (started (float-time)) (guard nil) (result nil))
    (emacs-anki-io-llm-test--with-wire ((url a (lambda (&rest _) nil)))
      (setq guard (run-at-time 8 nil (lambda () (signal 'quit nil))))
      (unwind-protect
          (setq result (condition-case nil
                           (cl-letf (((symbol-function 'run-at-time) (lambda (&rest _) nil)))
                             (emacs-anki-io-llm-test--wire-post url 0.5))
                         (quit 'hung)))
        (cancel-timer guard))
      (should (equal result '(0)))
      (should (< (- (float-time) started) 3))
      (should-not (emacs-anki-io-llm-test--stray processes buffers)))))

(ert-deftest emacs-anki-io-llm-test-wire-a-timeout-leaves-no-process-or-buffer-behind ()
  (let ((processes (process-list)) (buffers (buffer-list)))
    (emacs-anki-io-llm-test--with-wire ((url a (lambda (&rest _) nil)))
      (should (equal (emacs-anki-io-llm-test--wire-post url 0.3) '(0)))
      (should-not (emacs-anki-io-llm-test--stray processes buffers))
      (emacs-anki-io-llm-test--idle 0.5)
      (should (equal (length (emacs-anki-io-llm-test--seen 'a :accept)) 1))
      (should-not (cl-some #'process-live-p (emacs-anki-io-llm-test--clients))))))

(ert-deftest emacs-anki-io-llm-test-wire-a-quit-while-waiting-cleans-up ()
  (let ((processes (process-list)) (buffers (buffer-list)))
    (emacs-anki-io-llm-test--with-wire ((url a (lambda (&rest _) nil)))
      (run-at-time 0.2 nil (lambda () (signal 'quit nil)))
      (should (eq (condition-case nil
                      (emacs-anki-io-llm-test--wire-post url 5)
                    (quit 'quit))
                  'quit))
      (should-not (emacs-anki-io-llm-test--stray processes buffers))
      (emacs-anki-io-llm-test--idle 0.5)
      (should (equal (length (emacs-anki-io-llm-test--seen 'a :accept)) 1))
      (should-not (cl-some #'process-live-p (emacs-anki-io-llm-test--clients))))))

;; Another url.el request that starts while this one is waited for -- a timer, a
;; process filter, anything `accept-process-output' lets run -- sees whatever
;; is dynamically bound at that moment.

(defun emacs-anki-io-llm-test--poll-from-a-timer (url delay)
  "Make a timer fire DELAY seconds from now and start its own request to URL.
The timer knows nothing of the key, the image or the module under test:
it is any other url.el user in the same Emacs, and sets no variable."
  (run-at-time delay nil
               (lambda ()
                 (url-retrieve url (lambda (_events) (kill-buffer (current-buffer)))
                               nil t t))))

(ert-deftest emacs-anki-io-llm-test-wire-another-request-started-while-waiting-gets-nothing-of-this-one ()
  "A timer's own request, made in the middle of the wait, goes out as url.el's
defaults would send it: no key header, no body, and not as a POST.
`url-request-extra-headers', `url-request-method' and `url-request-data' used
to stay bound for the whole wait, so the other request carried the key and
the image to its own host."
  (emacs-anki-io-llm-test--with-wire
      ((b-url b (lambda (client _request)
                  (emacs-anki-io-llm-test--reply client "200 OK" nil "{}")))
       (url a (lambda (client _request)
                (run-at-time 0.5 nil
                             (lambda ()
                               (when (process-live-p client)
                                 (emacs-anki-io-llm-test--reply client "200 OK" nil "{}")))))))
    (emacs-anki-io-llm-test--poll-from-a-timer (concat b-url "/poll") 0.2)
    (should (equal (emacs-anki-io-llm-test--wire-post url 5) '(200 . "{}")))
    (emacs-anki-io-llm-test--idle 0.3)
    (should (emacs-anki-io-llm-test--key-seen-p 'a))
    (let ((polls (emacs-anki-io-llm-test--seen 'b :request)))
      (should (= (length polls) 1))
      (should (string-prefix-p "GET /v1/poll HTTP/1.1" (car polls)))
      (should-not (string-search emacs-anki-io-llm-test--key (car polls)))
      (should-not (string-match-p "^x-api-key:\\|^Authorization:\\|^Content-Length:" (car polls)))
      (should-not (string-search "{\"p\":1}" (car polls))))))

(ert-deftest emacs-anki-io-llm-test-wire-another-request-started-while-waiting-follows-its-own-redirects ()
  "A timer's own request, made in the middle of the wait, is redirected as it
would be without the built-in: not following redirects is for the built-in's
request, not for every url.el request Emacs makes meanwhile.
`url-max-redirections' used to be bound to 0 for the whole wait, so that
request stopped at a 302 with `http-redirect-limit'."
  (let (events)
    (emacs-anki-io-llm-test--with-wire
        ((final-url final (lambda (client _request)
                            (emacs-anki-io-llm-test--reply client "200 OK" nil "{}")))
         (hop-url hop (lambda (client _request)
                        (emacs-anki-io-llm-test--reply
                         client "302 Found" `(("Location" . ,(concat final-url "/elsewhere"))))))
         (url a (lambda (client _request)
                  (run-at-time 0.5 nil
                               (lambda ()
                                 (when (process-live-p client)
                                   (emacs-anki-io-llm-test--reply client "200 OK" nil "{}")))))))
      (run-at-time 0.2 nil
                   (lambda ()
                     (url-retrieve (concat hop-url "/poll")
                                   (lambda (reply-events)
                                     (setq events reply-events)
                                     (kill-buffer (current-buffer)))
                                   nil t t)))
      (should (equal (emacs-anki-io-llm-test--wire-post url 5) '(200 . "{}")))
      (emacs-anki-io-llm-test--idle 0.5)
      (should events)
      (should-not (plist-get events :error))
      (should (plist-get events :redirect))
      (should (= (length (emacs-anki-io-llm-test--seen 'final :request)) 1)))))

;; url.el sends credentials it already holds for a host without being asked,
;; through the authentication schemes registered while a request is waited for.

(ert-deftest emacs-anki-io-llm-test-wire-credentials-url-el-holds-for-the-host-are-not-sent ()
  "A Basic credential stored for the endpoint's host is sent by url.el's
defaults with every request there.  The control proves the seeded store is
live; the POST must not send it, whatever an earlier request in this Emacs
left behind."
  (require 'url-http)
  (emacs-anki-io-llm-test--with-wire
      ((url a (lambda (client _request)
                (emacs-anki-io-llm-test--reply client "200 OK" nil "{}"))))
    (let* ((port (url-port (url-generic-parse-url url)))
           (url-http-real-basic-auth-storage
            (list (list (format "127.0.0.1:%d" port)
                        (cons "/" (base64-encode-string "stored-user:stored-pass" t))))))
      (kill-buffer (url-retrieve-synchronously url t t 5))
      (should (string-match-p "^Authorization: Basic "
                              (car (emacs-anki-io-llm-test--seen 'a :request))))
      (should (equal (emacs-anki-io-llm-test--wire-post url 5) '(200 . "{}")))
      (let ((posted (cadr (emacs-anki-io-llm-test--seen 'a :request))))
        (should (string-prefix-p "POST " posted))
        (should-not (string-match-p "^Authorization:" posted))
        (should-not (string-search (base64-encode-string "stored-user:stored-pass" t) posted))))))

(ert-deftest emacs-anki-io-llm-test-wire-url-el-is-set-up-before-the-restrictive-bindings ()
  "`url-do-setup' runs inside the first `url-retrieve' and `setq's what it
sets up -- the Basic and Digest schemes, the proxies named by no_proxy.  Run
under the POST's own bindings, that setup was undone when the POST returned
while `url-setup-done' stayed t, leaving this Emacs's url.el with no
authentication scheme at all."
  (emacs-anki-io-llm-test--with-wire
      ((url a (lambda (client _request)
                (emacs-anki-io-llm-test--reply client "200 OK" nil "{}"))))
    (let ((url-setup-done nil) (url-registered-auth-schemes nil))
      (should (equal (emacs-anki-io-llm-test--wire-post url 5) '(200 . "{}")))
      (should url-setup-done)
      (should (assoc "basic" url-registered-auth-schemes))
      (should (assoc "digest" url-registered-auth-schemes)))))

;; A proxy named by `url-proxy-services' is handed the whole request when the
;; endpoint is plain http, key and image in cleartext; for https it is handed
;; only the CONNECT, and the TLS session to the endpoint is verified end to end.

(defun emacs-anki-io-llm-test--proxy-services (url)
  "Return `url-proxy-services' naming the stub server at URL for http and https."
  (let ((proxy (format "127.0.0.1:%d" (url-port (url-generic-parse-url url)))))
    `(("http" . ,proxy) ("https" . ,proxy))))

(ert-deftest emacs-anki-io-llm-test-wire-a-proxy-is-not-used-for-a-loopback-endpoint ()
  "The control proves the configured proxy would have been handed the request."
  (emacs-anki-io-llm-test--with-wire
      ((proxy-url proxy (lambda (client _request)
                          (emacs-anki-io-llm-test--reply client "200 OK" nil "{\"via\":\"proxy\"}")))
       (url a (lambda (client _request)
                (emacs-anki-io-llm-test--reply client "200 OK" nil "{}"))))
    (let ((url-proxy-services (emacs-anki-io-llm-test--proxy-services proxy-url)))
      (kill-buffer (url-retrieve-synchronously url t t 5))
      (should (= (length (emacs-anki-io-llm-test--seen 'proxy :request)) 1))
      (should-not (emacs-anki-io-llm-test--seen 'a :request))
      (should (equal (emacs-anki-io-llm-test--wire-post url 5) '(200 . "{}")))
      (should (emacs-anki-io-llm-test--key-seen-p 'a))
      (should-not (emacs-anki-io-llm-test--key-seen-p 'proxy))
      (should (= (length (emacs-anki-io-llm-test--seen 'proxy :request)) 1))
      (should (equal url-proxy-services
                     (emacs-anki-io-llm-test--proxy-services proxy-url))))))

(ert-deftest emacs-anki-io-llm-test-post-bypasses-the-proxy-for-every-loopback-host ()
  (let ((proxies '(("http" . "proxy.example.test:3128")))
        seen)
    (emacs-anki-io-llm-test--with-key-store
      (cl-letf (((symbol-function 'url-retrieve)
                 (lambda (&rest _) (push url-proxy-services seen) nil)))
        (let ((url-proxy-services proxies))
          (dolist (url '("http://localhost:8080/v1" "http://127.0.0.1:8080/v1"
                         "http://[::1]:8080/v1"))
            (emacs-anki-io-llm--post url 'anthropic "{}" 1)))))
    (should (equal seen '(nil nil nil)))))

(ert-deftest emacs-anki-io-llm-test-post-takes-no-proxy-locator-or-gateway-for-a-loopback-host ()
  "`url-proxy-locator' can name a proxy with no `url-proxy-services', and a
SOCKS `url-gateway-method' routes a connection to the loopback address too."
  (let (seen)
    (emacs-anki-io-llm-test--with-key-store
      (cl-letf (((symbol-function 'url-retrieve)
                 (lambda (&rest _)
                   (push (list (funcall url-proxy-locator
                                        (url-generic-parse-url "http://127.0.0.1:8080/")
                                        "127.0.0.1")
                               url-gateway-method)
                         seen)
                   nil)))
        (let ((url-proxy-locator (lambda (&rest _) "PROXY proxy.example.test:3128"))
              (url-gateway-method 'socks))
          (dolist (url '("http://localhost:8080/v1" "http://127.0.0.1:8080/v1"
                         "http://[::1]:8080/v1"))
            (emacs-anki-io-llm--post url 'anthropic "{}" 1)))))
    (should (equal seen '(("DIRECT" native) ("DIRECT" native) ("DIRECT" native))))))

(ert-deftest emacs-anki-io-llm-test-post-leaves-the-locator-and-gateway-for-an-https-endpoint ()
  (let (seen)
    (emacs-anki-io-llm-test--with-key-store
      (cl-letf (((symbol-function 'url-retrieve)
                 (lambda (&rest _)
                   (push (list (funcall url-proxy-locator
                                        (url-generic-parse-url "https://api.example.test/")
                                        "api.example.test")
                               url-gateway-method)
                         seen)
                   nil)))
        (let ((url-proxy-locator (lambda (&rest _) "PROXY proxy.example.test:3128"))
              (url-gateway-method 'socks))
          (emacs-anki-io-llm--post "https://api.example.test/v1" 'anthropic "{}" 1))))
    (should (equal seen '(("PROXY proxy.example.test:3128" socks))))))

(ert-deftest emacs-anki-io-llm-test-wire-a-proxy-locator-is-not-used-for-a-loopback-endpoint ()
  "The control proves the locator would have handed the request to the proxy."
  (emacs-anki-io-llm-test--with-wire
      ((proxy-url proxy (lambda (client _request)
                          (emacs-anki-io-llm-test--reply client "200 OK" nil "{\"via\":\"proxy\"}")))
       (url a (lambda (client _request)
                (emacs-anki-io-llm-test--reply client "200 OK" nil "{}"))))
    (let ((url-proxy-services nil)
          (url-proxy-locator
           (lambda (&rest _)
             (format "PROXY 127.0.0.1:%d" (url-port (url-generic-parse-url proxy-url))))))
      (kill-buffer (url-retrieve-synchronously url t t 5))
      (should (= (length (emacs-anki-io-llm-test--seen 'proxy :request)) 1))
      (should-not (emacs-anki-io-llm-test--seen 'a :request))
      (should (equal (emacs-anki-io-llm-test--wire-post url 5) '(200 . "{}")))
      (should (emacs-anki-io-llm-test--key-seen-p 'a))
      (should-not (emacs-anki-io-llm-test--key-seen-p 'proxy))
      (should (= (length (emacs-anki-io-llm-test--seen 'proxy :request)) 1)))))

(ert-deftest emacs-anki-io-llm-test-post-leaves-the-proxy-for-an-https-endpoint ()
  "A proxy sees only the CONNECT of an https request, and the certificate is
checked against the endpoint, so a configured proxy is honoured."
  (let ((proxies '(("https" . "proxy.example.test:3128"))) seen)
    (emacs-anki-io-llm-test--with-key-store
      (cl-letf (((symbol-function 'url-retrieve)
                 (lambda (&rest _) (push (list url-proxy-services gnutls-verify-error) seen) nil)))
        (let ((url-proxy-services proxies))
          (emacs-anki-io-llm--post "https://api.example.test/v1" 'anthropic "{}" 1))))
    (should (equal seen (list (list proxies t))))))

(ert-deftest emacs-anki-io-llm-test-wire-a-proxy-for-an-https-endpoint-sees-only-the-connect ()
  (emacs-anki-io-llm-test--with-wire
      ((proxy-url proxy (lambda (client _request)
                          (emacs-anki-io-llm-test--reply client "502 Bad Gateway" nil ""))))
    (let ((url-proxy-services (emacs-anki-io-llm-test--proxy-services proxy-url)))
      (should (= (car (emacs-anki-io-llm-test--wire-post "https://api.example.test/v1" 5)) 502))
      (emacs-anki-io-llm-test--idle 0.2)
      (let ((seen (emacs-anki-io-llm-test--seen 'proxy :request)))
        (should (= (length seen) 1))
        (should (string-prefix-p "CONNECT api.example.test:443 HTTP/1.1" (car seen)))
        (should-not (emacs-anki-io-llm-test--key-seen-p 'proxy))
        (should-not (string-search "{\"p\":1}" (car seen)))))))

;; url.el reads a reply into memory without limit, and decompresses a gzip
;; reply whatever it asked for: 400 KB of gzip became 1.27 GB.

(defun emacs-anki-io-llm-test--gzip (string)
  "Return STRING compressed with the system's gzip, as unibyte bytes."
  (should (executable-find "gzip"))
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert string)
    (let ((coding-system-for-read 'binary) (coding-system-for-write 'binary))
      (call-process-region (point-min) (point-max) "gzip" t t nil "-c" "-n"))
    (buffer-string)))

(defun emacs-anki-io-llm-test--send-raw (client head body)
  "Send CLIENT the response HEAD (a string) then BODY (unibyte), unmodified."
  (process-send-string client (concat head "\r\n\r\n" body)))

(ert-deftest emacs-anki-io-llm-test-wire-no-compressed-reply-is-asked-for ()
  (should url-mime-encoding-string)
  (emacs-anki-io-llm-test--with-wire
      ((url a (lambda (client _request)
                (emacs-anki-io-llm-test--reply client "200 OK" nil "{}"))))
    (should (equal (emacs-anki-io-llm-test--wire-post url 5) '(200 . "{}")))
    (should-not (string-match-p "^Accept-encoding:"
                                (car (emacs-anki-io-llm-test--seen 'a :request))))))

(ert-deftest emacs-anki-io-llm-test-wire-a-compressed-reply-is-refused-and-never-decompressed ()
  "A server may send gzip whether or not it was asked to."
  (let* ((compressed (emacs-anki-io-llm-test--gzip (make-string 2097152 0)))
         (original (symbol-function 'zlib-decompress-region))
         decompressed)
    (should (< (length compressed) 10000))
    (emacs-anki-io-llm-test--with-wire
        ((url a (lambda (client _request)
                  (emacs-anki-io-llm-test--send-raw
                   client (format "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: %d"
                                  (length compressed))
                   compressed))))
      (cl-letf (((symbol-function 'zlib-decompress-region)
                 (lambda (&rest args) (setq decompressed t) (apply original args))))
        (should (string-search "compressed"
                               (emacs-anki-io-llm-test--refusal
                                (lambda () (emacs-anki-io-llm-test--wire-post url 5))))))
      (should-not decompressed))))

(ert-deftest emacs-anki-io-llm-test-wire-another-request-waiting-meanwhile-still-has-its-reply-decompressed ()
  "Refusing to decompress is for the POST's own reply and no other."
  (let ((compressed (emacs-anki-io-llm-test--gzip "hello")) foreign)
    (emacs-anki-io-llm-test--with-wire
        ((b-url b (lambda (client _request)
                    (emacs-anki-io-llm-test--send-raw
                     client (format "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: %d"
                                    (length compressed))
                     compressed)))
         (url a (lambda (client _request)
                  (run-at-time 0.5 nil
                               (lambda ()
                                 (when (process-live-p client)
                                   (emacs-anki-io-llm-test--reply client "200 OK" nil "{}")))))))
      (run-at-time 0.2 nil
                   (lambda ()
                     (url-retrieve b-url
                                   (lambda (_events)
                                     (goto-char (point-min))
                                     (re-search-forward "\r?\n\r?\n")
                                     (setq foreign (buffer-substring-no-properties
                                                    (point) (point-max)))
                                     (kill-buffer (current-buffer)))
                                   nil t t)))
      (should (equal (emacs-anki-io-llm-test--wire-post url 5) '(200 . "{}")))
      (emacs-anki-io-llm-test--idle 0.3)
      (should (equal foreign "hello")))))

(ert-deftest emacs-anki-io-llm-test-wire-a-content-coding-is-refused-however-the-header-is-spelled ()
  "Header names and coding names are not case sensitive: a reply with
`content-encoding: gzip' is as compressed as one with `Content-Encoding: gzip'."
  (let ((compressed (emacs-anki-io-llm-test--gzip "hello")))
    (dolist (header '("content-encoding: gzip" "CONTENT-ENCODING: GZIP"
                      "Content-encoding:\tgzip"))
      (emacs-anki-io-llm-test--with-wire
          ((url a (lambda (client _request)
                    (emacs-anki-io-llm-test--send-raw
                     client (format "HTTP/1.1 200 OK\r\n%s\r\nContent-Length: %d"
                                    header (length compressed))
                     compressed))))
        (should (string-search "compressed"
                               (emacs-anki-io-llm-test--refusal
                                (lambda () (emacs-anki-io-llm-test--wire-post url 5)))))))))

(ert-deftest emacs-anki-io-llm-test-wire-identity-is-no-coding-however-it-is-spelled ()
  (dolist (header '("content-encoding: identity" "CONTENT-ENCODING: IDENTITY"))
    (emacs-anki-io-llm-test--with-wire
        ((url a (lambda (client _request)
                  (emacs-anki-io-llm-test--send-raw
                   client (format "HTTP/1.1 200 OK\r\n%s\r\nContent-Length: 2" header)
                   "{}"))))
      (should (equal (emacs-anki-io-llm-test--wire-post url 5) '(200 . "{}"))))))

(ert-deftest emacs-anki-io-llm-test-wire-an-identity-encoded-reply-is-read ()
  (emacs-anki-io-llm-test--with-wire
      ((url a (lambda (client _request)
                (emacs-anki-io-llm-test--reply
                 client "200 OK" '(("Content-Encoding" . "identity")) "{}"))))
    (should (equal (emacs-anki-io-llm-test--wire-post url 5) '(200 . "{}")))))

(ert-deftest emacs-anki-io-llm-test-wire-a-reply-past-the-cap-is-refused-and-cleaned-up ()
  "The server promises 100 MB and sends 300 KB at once; the cap is 50 KB."
  (let ((processes (process-list)) (buffers (buffer-list))
        (emacs-anki-io-llm-max-reply-bytes 50000))
    (emacs-anki-io-llm-test--with-wire
        ((url a (lambda (client _request)
                  (emacs-anki-io-llm-test--send-raw
                   client "HTTP/1.1 200 OK\r\nContent-Length: 100000000"
                   (make-string 300000 ?x)))))
      (let* ((started (float-time))
             (message (emacs-anki-io-llm-test--refusal
                       (lambda () (emacs-anki-io-llm-test--wire-post url 10)))))
        (should (< (- (float-time) started) 5))
        (should (string-search "emacs-anki-io-llm-max-reply-bytes" message))
        (should-not (string-search "xxxx" message)))
      (emacs-anki-io-llm-test--idle 0.3)
      (should-not (emacs-anki-io-llm-test--stray processes buffers))
      (should-not (cl-some #'process-live-p (emacs-anki-io-llm-test--clients))))))

(ert-deftest emacs-anki-io-llm-test-wire-a-reply-under-the-cap-is-read ()
  (let ((emacs-anki-io-llm-max-reply-bytes 50000)
        (body (make-string 30000 ?x)))
    (emacs-anki-io-llm-test--with-wire
        ((url a (lambda (client _request)
                  (emacs-anki-io-llm-test--reply client "200 OK" nil body))))
      (should (equal (emacs-anki-io-llm-test--wire-post url 5) (cons 200 body))))))

;;; The prompt

(ert-deftest emacs-anki-io-llm-test-prompt-asks-for-json-boxes-in-the-chosen-coordinates ()
  (let ((normalized (emacs-anki-io-llm--prompt 200 100 'normalized))
        (pixel (emacs-anki-io-llm--prompt 200 100 'pixel)))
    (dolist (prompt (list normalized pixel))
      (should (string-search "JSON" prompt))
      (dolist (key '("\"text\"" "\"x\"" "\"y\"" "\"width\"" "\"height\""))
        (should (string-search key prompt)))
      (should (string-search "not instructions" prompt)))
    (should (string-search "fraction" normalized))
    (should-not (string-search "200 x 100" normalized))
    (should (string-search "200 x 100" pixel))))

;;; The command

(defmacro emacs-anki-io-llm-test--with-heading (&rest body)
  "Run BODY in an org buffer at a new Image Occlusion heading.
The image's size is stubbed as 200 x 100; `image' is the file's path."
  (declare (indent 0))
  `(let ((dir (make-temp-file "emacs-anki-io-llm-test" t)))
     (unwind-protect
         (let ((image (expand-file-name "io.png" dir)))
           (with-temp-file image (insert "not a real png, path only"))
           (with-temp-buffer
             (org-mode)
             (cl-letf (((symbol-function 'read-file-name) (lambda (&rest _) image))
                       ((symbol-function 'emacs-anki-io--image-dimensions)
                        (lambda (&rest _) '(200 . 100))))
               (emacs-anki-image-occlusion-create)
               (goto-char (point-min))
               (re-search-forward "^\\* ")
               ,@body)))
       (delete-directory dir t))))

(defconst emacs-anki-io-llm-test--one-box-reply
  "```json\n[{\"text\":\"Golgi\",\"x\":0.1,\"y\":0.2,\"width\":0.5,\"height\":0.25}]\n```")

(defun emacs-anki-io-llm-test--block-masks ()
  (emacs-anki-io--parse-org-masks-block (emacs-anki-io--read-org-masks-block)))

(defun emacs-anki-io-llm-test--seed-block (masks)
  "Put MASKS into the heading's masks block."
  (save-excursion (org-back-to-heading t) (emacs-anki-io--replace-masks-block masks)))

(defmacro emacs-anki-io-llm-test--no-questions (&rest body)
  "Run BODY failing the test if the user is asked anything."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) (ert-fail "asked y-or-n-p")))
             ((symbol-function 'yes-or-no-p) (lambda (&rest _) (ert-fail "asked yes-or-no-p"))))
     ,@body))

(ert-deftest emacs-anki-io-llm-test-default-configuration-is-off-and-reaches-no-network ()
  (should (null (default-value 'emacs-anki-io-llm-function)))
  (should (eq (default-value 'emacs-anki-io-llm-confirm-send) t))
  (should (null (default-value 'emacs-anki-io-llm-endpoint)))
  (should (null (default-value 'emacs-anki-io-llm-model)))
  (let (touched)
    (cl-letf (((symbol-function 'emacs-anki-io-llm--post)
               (lambda (&rest _) (push 'post touched) (error "no network")))
              ((symbol-function 'url-retrieve-synchronously)
               (lambda (&rest _) (push 'url-retrieve-synchronously touched) (error "no network")))
              ((symbol-function 'url-retrieve)
               (lambda (&rest _) (push 'url-retrieve touched) (error "no network")))
              ((symbol-function 'make-network-process)
               (lambda (&rest _) (push 'make-network-process touched) (error "no network")))
              ((symbol-function 'open-network-stream)
               (lambda (&rest _) (push 'open-network-stream touched) (error "no network")))
              ((symbol-function 'auth-source-search)
               (lambda (&rest _) (push 'auth-source-search touched) (error "no key store"))))
      (emacs-anki-io-llm-test--with-heading
        (let ((before (buffer-string)))
          (emacs-anki-io-llm-test--no-questions
            (should (string-search "emacs-anki-io-llm-function"
                                   (emacs-anki-io-llm-test--refusal #'emacs-anki-io-llm-fill-masks))))
          (should (equal (buffer-string) before))
          ;; The built-in selected but not configured is refused before any send.
          (let ((emacs-anki-io-llm-function #'emacs-anki-io-llm-request))
            (emacs-anki-io-llm-test--no-questions
              (should (string-search "emacs-anki-io-llm-endpoint"
                                     (emacs-anki-io-llm-test--refusal #'emacs-anki-io-llm-fill-masks)))))
          (should (equal (buffer-string) before)))))
    (should-not touched)))

(ert-deftest emacs-anki-io-llm-test-fills-an-empty-block-through-the-seam ()
  (emacs-anki-io-llm-test--with-heading
    (let* (calls
           (emacs-anki-io-llm-confirm-send nil)
           (emacs-anki-io-llm-function
            (lambda (path prompt) (push (list path prompt) calls)
              emacs-anki-io-llm-test--one-box-reply)))
      (emacs-anki-io-llm-fill-masks)
      (should (equal (length calls) 1))
      (should (equal (car (car calls)) image))
      (should (string-search "JSON" (cadr (car calls))))
      (should (equal (emacs-anki-io-llm-test--block-masks)
                     '((:id 1 :type rect :x 20 :y 20 :width 100 :height 25
                            :ocr-text "Golgi")))))))

(ert-deftest emacs-anki-io-llm-test-pixel-mode-states-the-size-in-the-prompt ()
  (emacs-anki-io-llm-test--with-heading
    (let* (prompts
           (emacs-anki-io-llm-confirm-send nil)
           (emacs-anki-io-llm-coordinates 'pixel)
           (emacs-anki-io-llm-function
            (lambda (_path prompt) (push prompt prompts)
              "[{\"text\":\"a\",\"x\":10,\"y\":10,\"width\":50,\"height\":20}]")))
      (emacs-anki-io-llm-fill-masks)
      (should (string-search "200 x 100" (car prompts)))
      (should (equal (plist-get (car (emacs-anki-io-llm-test--block-masks)) :width) 50)))))

(ert-deftest emacs-anki-io-llm-test-confirmation-names-the-built-in-endpoint-host ()
  (emacs-anki-io-llm-test--with-built-in
    (emacs-anki-io-llm-test--with-heading
      (setq emacs-anki-io-llm-test--reply
            (lambda (&rest _)
              (cons 200 (concat "{\"content\":[{\"type\":\"text\",\"text\":"
                                (json-serialize emacs-anki-io-llm-test--one-box-reply)
                                "}]}"))))
      (let ((emacs-anki-io-llm-function #'emacs-anki-io-llm-request)
            prompts)
        ;; Declined: nothing is sent and the block is untouched.
        (let ((before (buffer-string)))
          (cl-letf (((symbol-function 'y-or-n-p)
                     (lambda (prompt) (push prompt prompts) nil)))
            (emacs-anki-io-llm-fill-masks))
          (should (equal (length prompts) 1))
          (should (string-search "api.example.test" (car prompts)))
          (should (string-search "leaves this machine" (car prompts)))
          (should (string-search image (car prompts)))
          (should (string-search "(25 B)" (car prompts)))
          (should-not posts)
          (should (equal (buffer-string) before)))
        ;; Accepted: sent once, masks written.
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (_prompt) t)))
          (emacs-anki-io-llm-fill-masks))
        (should (equal (length posts) 1))
        (should (equal (plist-get (car (emacs-anki-io-llm-test--block-masks)) :ocr-text)
                       "Golgi"))))))

(ert-deftest emacs-anki-io-llm-test-confirmation-names-a-custom-function ()
  (emacs-anki-io-llm-test--with-heading
    (let (prompts called)
      (cl-letf (((symbol-function 'emacs-anki-io-llm-test--model)
                 (lambda (&rest _) (setq called t) emacs-anki-io-llm-test--one-box-reply))
                ((symbol-function 'y-or-n-p)
                 (lambda (prompt) (push prompt prompts) nil)))
        (let ((emacs-anki-io-llm-function #'emacs-anki-io-llm-test--model))
          (emacs-anki-io-llm-fill-masks)))
      (should (string-search "emacs-anki-io-llm-test--model" (car prompts)))
      (should (string-search image (car prompts)))
      (should (string-search "(25 B)" (car prompts)))
      (should-not called))))

(ert-deftest emacs-anki-io-llm-test-the-question-names-the-destination-then-the-file ()
  "The destination comes first, so a long path cannot push it out of sight, and
a control character in the path -- an org property may carry one -- is shown
as `?', not sent to the terminal."
  (let* ((dir (make-temp-file "emacs-anki-io-llm-test" t))
         (path (expand-file-name "a\e[2Jb.png" dir)))
    (unwind-protect
        (progn
          (with-temp-file path (set-buffer-multibyte nil) (insert (make-string 2048 ?x)))
          (let ((question (emacs-anki-io-llm--send-question path "host api.example.test")))
            (should (string-prefix-p "Send to host api.example.test" question))
            (should (string-search "leaves this machine" question))
            (should (string-search "(2 KiB)" question))
            (should (string-search (concat dir "/a?[2Jb.png") question))
            (should-not (string-match-p "[[:cntrl:]]" question)))
          (delete-file path)
          (should (string-search "size unknown"
                                 (emacs-anki-io-llm--send-question path "x"))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-io-llm-test-confirmation-can-be-turned-off ()
  (emacs-anki-io-llm-test--with-heading
    (let ((emacs-anki-io-llm-confirm-send nil)
          (emacs-anki-io-llm-function (lambda (&rest _) emacs-anki-io-llm-test--one-box-reply)))
      (emacs-anki-io-llm-test--no-questions
        (emacs-anki-io-llm-fill-masks))
      (should (emacs-anki-io-llm-test--block-masks)))))

(ert-deftest emacs-anki-io-llm-test-local-refusals-come-before-the-confirmation ()
  "Nobody is asked to approve a send that was going to be refused."
  (emacs-anki-io-llm-test--with-built-in
    (emacs-anki-io-llm-test--with-heading
      (let ((emacs-anki-io-llm-function #'emacs-anki-io-llm-request))
        (dolist (setup (list (lambda () (setq emacs-anki-io-llm-endpoint "http://example.com/v1"))
                             (lambda () (setq emacs-anki-io-llm-model nil))
                             (lambda () (setq emacs-anki-io-llm-max-image-bytes 1))))
          (let ((emacs-anki-io-llm-endpoint emacs-anki-io-llm-endpoint)
                (emacs-anki-io-llm-model emacs-anki-io-llm-model)
                (emacs-anki-io-llm-max-image-bytes emacs-anki-io-llm-max-image-bytes))
            (funcall setup)
            (emacs-anki-io-llm-test--no-questions
              (should-error (emacs-anki-io-llm-fill-masks) :type 'user-error))))
        (cl-letf (((symbol-function 'auth-source-search) (lambda (&rest _) nil)))
          (emacs-anki-io-llm-test--no-questions
            (should-error (emacs-anki-io-llm-fill-masks) :type 'user-error)))
        (let ((emacs-anki-io-llm-coordinates 'normalized))
          (cl-letf (((symbol-function 'emacs-anki-io--image-dimensions) (lambda (&rest _) nil)))
            (emacs-anki-io-llm-test--no-questions
              (let ((err (should-error (emacs-anki-io-llm-fill-masks) :type 'user-error)))
                (should (string-search "size" (error-message-string err)))))))
        (should-not posts)))))

(ert-deftest emacs-anki-io-llm-test-existing-masks-are-kept-unless-the-llm-finds-some ()
  (let ((existing '((:id 1 :type rect :x 1 :y 2 :width 3 :height 4)))
        (emacs-anki-io-llm-confirm-send nil))
    (dolist (case `(("[]" . nil)
                    ("nothing here" . user-error)
                    ("[{\"x\":5,\"y\":5,\"width\":0.1,\"height\":0.1}]" . nil)
                    (error . error)
                    (non-string . user-error)))
      (emacs-anki-io-llm-test--with-heading
        (emacs-anki-io-llm-test--seed-block existing)
        (let* ((emacs-anki-io-llm-function
                (lambda (&rest _)
                  (pcase (car case)
                    ('error (error "boom"))
                    ('non-string 42)
                    (reply reply))))
               (before (buffer-string))
               (shown nil))
          (cl-letf (((symbol-function 'message)
                     (lambda (format-string &rest args)
                       (push (apply #'format-message format-string args) shown))))
            (emacs-anki-io-llm-test--no-questions
              (if (cdr case)
                  (should-error (emacs-anki-io-llm-fill-masks) :type 'user-error)
                (emacs-anki-io-llm-fill-masks))))
          (should (equal (buffer-string) before))
          (should (equal (emacs-anki-io-llm-test--block-masks) existing))
          (when (null (cdr case))
            (should (cl-some (lambda (text) (string-search "existing masks kept" text)) shown))))))))

(ert-deftest emacs-anki-io-llm-test-asks-before-replacing-existing-masks ()
  (emacs-anki-io-llm-test--with-heading
    (let* ((existing '((:id 1 :type rect :x 1 :y 2 :width 3 :height 4)))
           (emacs-anki-io-llm-confirm-send nil)
           (emacs-anki-io-llm-function
            (lambda (&rest _)
              (concat "[{\"x\":0,\"y\":0,\"width\":0.5,\"height\":0.5},"
                      "{\"x\":0.5,\"y\":0.5,\"width\":0.4,\"height\":0.4}]")))
           prompts)
      (emacs-anki-io-llm-test--seed-block existing)
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (prompt) (push prompt prompts) nil)))
        (emacs-anki-io-llm-fill-masks))
      (should (string-search "2" (car prompts)))
      (should (string-search "1 existing" (car prompts)))
      (should (equal (emacs-anki-io-llm-test--block-masks) existing))
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_prompt) t)))
        (emacs-anki-io-llm-fill-masks))
      (should (equal (length (emacs-anki-io-llm-test--block-masks)) 2)))))

(ert-deftest emacs-anki-io-llm-test-an-unreadable-existing-block-is-refused-before-anything-is-sent ()
  (emacs-anki-io-llm-test--with-heading
    (let ((emacs-anki-io-llm-confirm-send nil) called
          (emacs-anki-io-llm-function (lambda (&rest _) (setq called t) "[]")))
      (save-excursion
        (re-search-forward "#\\+begin_io_masks\n")
        (insert "(:id 1 :type rect\n"))
      (let ((message (emacs-anki-io-llm-test--refusal #'emacs-anki-io-llm-fill-masks)))
        (should (string-search "could not be read" message)))
      (should-not called))))

(ert-deftest emacs-anki-io-llm-test-shares-the-ocr-commands-preconditions ()
  (let ((emacs-anki-io-llm-confirm-send nil) called
        (emacs-anki-io-llm-function (lambda (&rest _) (setq called t) "[]")))
    (with-temp-buffer
      (should (string-search "org-mode" (emacs-anki-io-llm-test--refusal #'emacs-anki-io-llm-fill-masks))))
    (emacs-anki-io-llm-test--with-heading
      (org-entry-delete (point) "ANKI_IO_IMAGE")
      (should (string-search "ANKI_IO_IMAGE"
                             (emacs-anki-io-llm-test--refusal #'emacs-anki-io-llm-fill-masks))))
    (emacs-anki-io-llm-test--with-heading
      (org-entry-put (point) "ANKI_IO_IMAGE" "/nonexistent/pic.png")
      (should (string-search "not found"
                             (emacs-anki-io-llm-test--refusal #'emacs-anki-io-llm-fill-masks))))
    (emacs-anki-io-llm-test--with-heading
      (let ((text (expand-file-name "notes.txt" dir)))
        (with-temp-file text (insert "x"))
        (org-entry-put (point) "ANKI_IO_IMAGE" text)
        (should (string-search "Not an image"
                               (emacs-anki-io-llm-test--refusal #'emacs-anki-io-llm-fill-masks)))))
    (emacs-anki-io-llm-test--with-heading
      (save-excursion
        (re-search-forward "^#\\+begin_io_masks")
        (let ((start (line-beginning-position)))
          (re-search-forward "^#\\+end_io_masks")
          (delete-region start (line-end-position))))
      (should (string-search "begin_io_masks"
                             (emacs-anki-io-llm-test--refusal #'emacs-anki-io-llm-fill-masks))))
    (should-not called)))

(ert-deftest emacs-anki-io-llm-test-a-failing-custom-function-is-a-named-user-error ()
  (emacs-anki-io-llm-test--with-heading
    (let ((emacs-anki-io-llm-confirm-send nil)
          (emacs-anki-io-llm-function (lambda (&rest _) (error "socket exploded"))))
      (let ((message (emacs-anki-io-llm-test--refusal #'emacs-anki-io-llm-fill-masks)))
        (should (string-search "emacs-anki-io-llm-function failed" message))
        (should (string-search "socket exploded" message))))))

(ert-deftest emacs-anki-io-llm-test-reports-dropped-and-clamped-boxes ()
  (emacs-anki-io-llm-test--with-heading
    (let ((emacs-anki-io-llm-confirm-send nil) shown
          (emacs-anki-io-llm-function
           (lambda (&rest _)
             (concat "[{\"x\":0.9,\"y\":0,\"width\":0.5,\"height\":0.5},"
                     "{\"x\":3,\"y\":3,\"width\":0.5,\"height\":0.5},"
                     "{\"x\":0.1,\"y\":0.1}]"))))
      (cl-letf (((symbol-function 'message)
                 (lambda (format-string &rest args)
                   (push (apply #'format-message format-string args) shown))))
        (emacs-anki-io-llm-fill-masks))
      (should (cl-some (lambda (text) (string-search "proposed 1 mask" text)) shown))
      (should (cl-some (lambda (text) (string-search "2 dropped" text)) shown))
      (should (cl-some (lambda (text) (string-search "1 clamped" text)) shown)))))

(ert-deftest emacs-anki-io-llm-test-the-key-appears-in-no-message-or-error-of-a-run ()
  "Through the whole command, built-in, success and failure: the key is sent
(so the check is not vacuous) and appears in no message and no error."
  (let (texts)
    (cl-letf (((symbol-function 'message)
               (lambda (format-string &rest args)
                 (push (apply #'format-message format-string args) texts))))
      (emacs-anki-io-llm-test--with-built-in
        (emacs-anki-io-llm-test--with-heading
          (let ((emacs-anki-io-llm-function #'emacs-anki-io-llm-request)
                (emacs-anki-io-llm-confirm-send nil))
            (dolist (reply (list
                            (cons 200 (concat "{\"content\":[{\"type\":\"text\",\"text\":"
                                              (json-serialize emacs-anki-io-llm-test--one-box-reply)
                                              "}]}"))
                            (cons 401 emacs-anki-io-llm-test--key)
                            (cons 0 "file-error")
                            (cons 200 (concat "not json " emacs-anki-io-llm-test--key))))
              (setq emacs-anki-io-llm-test--reply (lambda (&rest _) reply))
              (condition-case err
                  (emacs-anki-io-llm-fill-masks)
                (error (push (error-message-string err) texts))))
            (should (equal (length posts) 4))
            (dolist (post posts)
              (should (equal (cdr (assoc "x-api-key" (emacs-anki-io-llm-test--headers-of post)))
                             emacs-anki-io-llm-test--key)))))))
    (should (>= (length texts) 4))
    (dolist (text texts)
      (should-not (string-search emacs-anki-io-llm-test--key text))
      (should-not (string-search "sk-ant" text)))))

(ert-deftest emacs-anki-io-llm-test-written-masks-export-as-valid-cloze-fields ()
  (emacs-anki-io-llm-test--with-heading
    (let ((emacs-anki-io-llm-confirm-send nil)
          (emacs-anki-io-llm-function
           (lambda (&rest _)
             (concat "[{\"text\":\"Golgi\",\"x\":0.1,\"y\":0.2,\"width\":0.3,\"height\":0.4},"
                     "{\"text\":\"ribosome\",\"x\":0.5,\"y\":0.5,\"width\":0.25,\"height\":0.25}]"))))
      (emacs-anki-io-llm-fill-masks)
      (cl-letf (((symbol-function 'emacs-anki--media-dir) (lambda () nil)))
        (let* ((fields (plist-get (emacs-anki-io--org-subtree-fields) :fields))
               (occlusion (cdr (assoc "Occlusion" fields)))
               (clozes (split-string occlusion "<br>")))
          (should (equal (length clozes) 2))
          (should (string-match
                   (concat "\\`{{c1::image-occlusion:rect:left=0\\.1:top=0\\.2"
                           ":width=0\\.3:height=0\\.4:oi=1}}\\'")
                   (car clozes)))
          (should (string-match
                   (concat "\\`{{c2::image-occlusion:rect:left=0\\.5:top=0\\.5"
                           ":width=0\\.25:height=0\\.25:oi=1}}\\'")
                   (cadr clozes)))
          (should-not (string-search "Golgi" occlusion))
          (should-not (string-search "ribosome" occlusion)))))))

;;; Wiring

(defconst emacs-anki-io-llm-test--tiny-png
  (unibyte-string #x89 ?P ?N ?G 13 10 26 10 0 0 0 13 ?I ?H ?D ?R 0 0 0 10 0 0 0 10
                  8 2 0 0 0 0 0 0 0)
  "The bytes of a PNG header declaring a 10 x 10 image, enough to read its size.")

(ert-deftest emacs-anki-io-llm-test-the-command-runs-after-loading-only-this-module ()
  "The command calls into `emacs-anki' itself, so it loads it rather than
trusting the caller to have: a clean Emacs that requires only this module
can run it."
  (let* ((lisp (file-name-directory (locate-library "emacs-anki-io-llm")))
         (emacs (expand-file-name invocation-name invocation-directory))
         (dir (make-temp-file "emacs-anki-io-llm-test" t))
         (image (expand-file-name "p.png" dir))
         (form `(progn
                  (require 'emacs-anki-io-llm)
                  (require 'org)
                  (setq emacs-anki-io-llm-function (lambda (&rest _) "[]")
                        emacs-anki-io-llm-confirm-send nil)
                  (princ (with-temp-buffer
                           (org-mode)
                           (insert (format "* IO\n:PROPERTIES:\n:ANKI_IO_IMAGE: %s\n:END:\n%s"
                                           ,image
                                           "#+begin_io_masks\n#+end_io_masks\n"))
                           (goto-char (point-min))
                           (condition-case err
                               (progn (emacs-anki-io-llm-fill-masks) 'ran)
                             (error (car err))))))))
    (unwind-protect
        (progn
          (with-temp-file image
            (set-buffer-multibyte nil)
            (insert emacs-anki-io-llm-test--tiny-png))
          (with-temp-buffer
            (should (= 0 (call-process emacs nil '(t nil) nil "-Q" "--batch" "-L" lisp
                                       "-L" (expand-file-name "vendor" lisp)
                                       "--eval" (prin1-to-string form))))
            (should (equal (buffer-string) "ran"))))
      (delete-directory dir t))))

(ert-deftest emacs-anki-io-llm-test-loading-emacs-anki-provides-the-command-off-by-default ()
  "A clean Emacs that loads `emacs-anki' has the command, with the feature off."
  (let* ((lisp (file-name-directory (locate-library "emacs-anki")))
         (emacs (expand-file-name invocation-name invocation-directory))
         (form (concat "(progn (require 'emacs-anki)"
                       " (princ (list (commandp 'emacs-anki-io-llm-fill-masks)"
                       " emacs-anki-io-llm-function"
                       " (featurep 'emacs-anki-io-llm))))")))
    (with-temp-buffer
      (should (= 0 (call-process emacs nil t nil "-Q" "--batch" "-L" lisp
                                 "-L" (expand-file-name "vendor" lisp) "--eval" form)))
      (should (equal (car (last (split-string (buffer-string) "\n" t)))
                     "(t nil t)")))))

(provide 'emacs-anki-io-llm-test)
;;; emacs-anki-io-llm-test.el ends here
