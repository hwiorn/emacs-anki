;;; emacs-anki-elisp-sync-wire-test.el --- The sync transport on real sockets -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-native-backend.allium (NativeSync)
;;
;; `emacs-anki-elisp-sync--url-transport' is the one function that reaches
;; url.el for sync.  What it does while it waits -- what another request in
;; the same Emacs inherits, what is left behind by a timeout or a quit, what a
;; late reply does -- is only visible on the wire.  These tests run it against
;; servers listening on 127.0.0.1 inside the test process; no real sync server
;; and no AnkiWeb is involved.

;;; Code:

(require 'ert)
(require 'cl-lib)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki-elisp-sync)

(defconst emacs-anki-elisp-sync-wire-test--body "CREDENTIAL-IN-THE-BODY"
  "What a sync request carries that no other request may see.")

(defvar emacs-anki-elisp-sync-wire-test--log nil
  "Newest-first (NAME . REQUEST) for every whole request a stub server saw.")

(defvar emacs-anki-elisp-sync-wire-test--processes nil
  "Every server and accepted connection the stub servers own.")

(defun emacs-anki-elisp-sync-wire-test--take-request (client)
  "Return the first whole request CLIENT has received and drop it, or nil."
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

(defun emacs-anki-elisp-sync-wire-test--serve (name handler)
  "Listen on a free localhost port as NAME and return the base URL.
HANDLER is called with (CLIENT REQUEST) for every whole request."
  (let ((server (make-network-process
                 :name (symbol-name name) :server t :host "127.0.0.1" :service t
                 :family 'ipv4 :noquery t :coding 'binary
                 :log (lambda (_server client _message)
                        (push client emacs-anki-elisp-sync-wire-test--processes)
                        (process-put client :request ""))
                 :filter (lambda (client chunk)
                           (process-put client :request
                                        (concat (process-get client :request) chunk))
                           (let (request)
                             (while (setq request
                                          (emacs-anki-elisp-sync-wire-test--take-request client))
                               (push (cons name request) emacs-anki-elisp-sync-wire-test--log)
                               (funcall handler client request)))))))
    (push server emacs-anki-elisp-sync-wire-test--processes)
    (format "http://127.0.0.1:%d/sync/meta" (process-contact server :service))))

(defmacro emacs-anki-elisp-sync-wire-test--with-wire (bindings &rest body)
  "Run BODY with stub servers started from BINDINGS, then stop them all.
BINDINGS is a list of (URL-VAR NAME HANDLER); URL-VAR is bound in order, so a
later HANDLER can name an earlier server's URL."
  (declare (indent 1))
  `(let ((emacs-anki-elisp-sync-wire-test--log nil)
         (emacs-anki-elisp-sync-wire-test--processes nil))
     (unwind-protect
         (let* ,(mapcar (lambda (binding)
                          `(,(nth 0 binding)
                            (emacs-anki-elisp-sync-wire-test--serve
                             ',(nth 1 binding) ,(nth 2 binding))))
                        bindings)
           ,@body)
       (mapc #'delete-process emacs-anki-elisp-sync-wire-test--processes))))

(defun emacs-anki-elisp-sync-wire-test--reply (client status &optional headers body)
  "Send CLIENT an HTTP/1.1 reply: STATUS line text, HEADERS alist, BODY."
  (process-send-string
   client
   (concat "HTTP/1.1 " status "\r\n"
           (mapconcat (lambda (header) (format "%s: %s\r\n" (car header) (cdr header)))
                      headers "")
           (format "Content-Length: %d\r\n\r\n" (length (or body "")))
           (or body ""))))

(defun emacs-anki-elisp-sync-wire-test--idle (seconds)
  "Let timers and sockets run for SECONDS, as an idle Emacs does."
  (let ((until (+ (float-time) seconds)))
    (while (< (float-time) until)
      (accept-process-output nil 0.05))))

(defun emacs-anki-elisp-sync-wire-test--seen (name)
  "Return the requests server NAME saw, oldest first."
  (nreverse (cl-loop for (who . request) in emacs-anki-elisp-sync-wire-test--log
                     when (eq who name) collect request)))

(defun emacs-anki-elisp-sync-wire-test--clients ()
  "Return the connections the stub servers accepted, not the servers."
  (cl-remove-if (lambda (process) (process-contact process :server))
                emacs-anki-elisp-sync-wire-test--processes))

(defun emacs-anki-elisp-sync-wire-test--stray-processes (processes)
  "Return live processes created since PROCESSES that are not stub servers'."
  (cl-remove-if-not
   #'process-live-p
   (cl-set-difference (cl-set-difference (process-list) processes)
                      emacs-anki-elisp-sync-wire-test--processes)))

(defun emacs-anki-elisp-sync-wire-test--stray-buffers (buffers)
  "Return url.el's request buffers created since BUFFERS."
  (cl-remove-if-not
   (lambda (buffer) (string-prefix-p " *http" (buffer-name buffer)))
   (cl-set-difference (buffer-list) buffers)))

(defun emacs-anki-elisp-sync-wire-test--post (url &optional timeout)
  "Run the transport against URL with the test body, waiting TIMEOUT seconds."
  (let ((emacs-anki-elisp-sync--timeout (or timeout 5)))
    (emacs-anki-elisp-sync--url-transport
     url (copy-sequence emacs-anki-elisp-sync-wire-test--body))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-reply-is-read-and-no-buffer-is-left ()
  (let ((buffers (buffer-list)))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((url a (lambda (client _request)
                  (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "the-reply"))))
      (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(200 . "the-reply")))
      (let ((request (car (emacs-anki-elisp-sync-wire-test--seen 'a))))
        (should (string-prefix-p "POST /sync/meta HTTP/1.1" request))
        (should (string-search "multipart/form-data" request))
        (should (string-suffix-p emacs-anki-elisp-sync-wire-test--body request)))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-buffers buffers)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-refusal-keeps-its-status ()
  (emacs-anki-elisp-sync-wire-test--with-wire
      ((url a (lambda (client _request)
                (emacs-anki-elisp-sync-wire-test--reply client "403 Forbidden" nil "no"))))
    (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(403 . "no")))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-refused-connection-is-status-zero ()
  (let ((port (let ((probe (make-network-process
                            :name "probe" :server t :host "127.0.0.1" :service t
                            :family 'ipv4 :noquery t)))
                (prog1 (process-contact probe :service) (delete-process probe))))
        (started (float-time)))
    (should (eq (car (emacs-anki-elisp-sync-wire-test--post
                      (format "http://127.0.0.1:%d/sync/meta" port)))
                0))
    (should (< (- (float-time) started) 3))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-redirect-is-still-followed ()
  "AnkiWeb answers a sync request with a redirect to the shard that holds the
account; url.el's own handling of it is part of how sync works and is kept.
The first server closes its connection after redirecting and the second takes
a moment to answer, so a wait that watched only the first request's process
would give up on a request that is still alive."
  (let ((buffers (buffer-list)))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((b-url b (lambda (client _request)
                    (run-at-time 0.3 nil
                                 (lambda ()
                                   (when (process-live-p client)
                                     (emacs-anki-elisp-sync-wire-test--reply
                                      client "200 OK" nil "from-b"))))))
         (url a (lambda (client _request)
                  (emacs-anki-elisp-sync-wire-test--reply
                   client "308 Permanent Redirect"
                   `(("Location" . ,b-url) ("Connection" . "close")))
                  (delete-process client))))
      (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(200 . "from-b")))
      (should (string-suffix-p emacs-anki-elisp-sync-wire-test--body
                               (car (emacs-anki-elisp-sync-wire-test--seen 'b))))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-buffers buffers)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-timeout-after-a-redirect-ends-the-redirected-request ()
  (let ((processes (process-list)) (buffers (buffer-list)))
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((b-url b (lambda (&rest _) nil))
         (url a (lambda (client _request)
                  (emacs-anki-elisp-sync-wire-test--reply
                   client "308 Permanent Redirect"
                   `(("Location" . ,b-url) ("Connection" . "close")))
                  (delete-process client))))
      (should (equal (emacs-anki-elisp-sync-wire-test--post url 0.5) '(0)))
      (should (= (length (emacs-anki-elisp-sync-wire-test--seen 'b)) 1))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-processes processes))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-buffers buffers))
      (emacs-anki-elisp-sync-wire-test--idle 0.4)
      (should (= (length (emacs-anki-elisp-sync-wire-test--seen 'b)) 1))
      (should-not (cl-some #'process-live-p (emacs-anki-elisp-sync-wire-test--clients))))))

(ert-deftest emacs-anki-elisp-sync-wire-test-an-answered-request-leaves-its-connection-for-the-next ()
  "Sync makes several requests in a row; url.el's pooled connection serves them."
  (emacs-anki-elisp-sync-wire-test--with-wire
      ((url a (lambda (client _request)
                (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "ok"))))
    (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(200 . "ok")))
    (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(200 . "ok")))
    (should (= (length (emacs-anki-elisp-sync-wire-test--seen 'a)) 2))
    (should (= (length (emacs-anki-elisp-sync-wire-test--clients)) 1))))

(ert-deftest emacs-anki-elisp-sync-wire-test-another-request-started-while-waiting-gets-nothing-of-this-one ()
  "A timer's own request, made in the middle of the wait, goes out as url.el's
defaults would send it: not a POST, with no multipart header and no body.
The method, headers and body used to stay bound for the whole wait, so the
other request carried the credential to its own host."
  (emacs-anki-elisp-sync-wire-test--with-wire
      ((b-url b (lambda (client _request)
                  (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "{}")))
       (url a (lambda (client _request)
                (run-at-time 0.5 nil
                             (lambda ()
                               (when (process-live-p client)
                                 (emacs-anki-elisp-sync-wire-test--reply
                                  client "200 OK" nil "the-reply")))))))
    (run-at-time 0.2 nil
                 (lambda ()
                   (url-retrieve (concat b-url "/poll")
                                 (lambda (_events) (kill-buffer (current-buffer)))
                                 nil t t)))
    (should (equal (emacs-anki-elisp-sync-wire-test--post url) '(200 . "the-reply")))
    (emacs-anki-elisp-sync-wire-test--idle 0.3)
    (let ((polls (emacs-anki-elisp-sync-wire-test--seen 'b)))
      (should (= (length polls) 1))
      (should (string-prefix-p "GET /sync/meta/poll HTTP/1.1" (car polls)))
      (should-not (string-search emacs-anki-elisp-sync-wire-test--body (car polls)))
      (should-not (string-match-p "^Content-Type:\\|^Content-Length:" (car polls))))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-timeout-leaves-no-process-or-buffer-behind ()
  (let ((processes (process-list)) (buffers (buffer-list)))
    (emacs-anki-elisp-sync-wire-test--with-wire ((url a (lambda (&rest _) nil)))
      (should (equal (emacs-anki-elisp-sync-wire-test--post url 0.3) '(0)))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-processes processes))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-buffers buffers))
      (emacs-anki-elisp-sync-wire-test--idle 0.4)
      (should (= (length (emacs-anki-elisp-sync-wire-test--seen 'a)) 1))
      (should-not (cl-some #'process-live-p (emacs-anki-elisp-sync-wire-test--clients))))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-late-redirect-after-the-timeout-never-reaches-the-second-host ()
  "The reproduction of the credential following a redirect that arrived after
the timeout: `url-retrieve-synchronously' gives up without ending the request,
and a 307 arriving later was followed, body and headers included."
  (let (late-reply-sent)
    (emacs-anki-elisp-sync-wire-test--with-wire
        ((b-url b (lambda (client _request)
                    (emacs-anki-elisp-sync-wire-test--reply client "200 OK" nil "{}")))
         (url a (lambda (client _request)
                  (run-at-time
                   0.9 nil
                   (lambda ()
                     (when (process-live-p client)
                       (setq late-reply-sent t)
                       (emacs-anki-elisp-sync-wire-test--reply
                        client "307 Temporary Redirect" `(("Location" . ,b-url)))))))))
      (let ((started (float-time)))
        (should (equal (emacs-anki-elisp-sync-wire-test--post url 0.2) '(0)))
        (should (< (- (float-time) started) 0.7)))
      (emacs-anki-elisp-sync-wire-test--idle 1.5)
      (should-not late-reply-sent)
      (should-not (emacs-anki-elisp-sync-wire-test--seen 'b)))))

(ert-deftest emacs-anki-elisp-sync-wire-test-a-quit-while-waiting-cleans-up ()
  (let ((processes (process-list)) (buffers (buffer-list)))
    (emacs-anki-elisp-sync-wire-test--with-wire ((url a (lambda (&rest _) nil)))
      (run-at-time 0.2 nil (lambda () (signal 'quit nil)))
      (should (eq (condition-case nil
                      (emacs-anki-elisp-sync-wire-test--post url)
                    (quit 'quit))
                  'quit))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-processes processes))
      (should-not (emacs-anki-elisp-sync-wire-test--stray-buffers buffers))
      (emacs-anki-elisp-sync-wire-test--idle 0.4)
      (should-not (cl-some #'process-live-p (emacs-anki-elisp-sync-wire-test--clients))))))

(provide 'emacs-anki-elisp-sync-wire-test)
;;; emacs-anki-elisp-sync-wire-test.el ends here
