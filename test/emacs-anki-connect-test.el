;;; emacs-anki-connect-test.el --- The AnkiConnect-shaped endpoint -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-addon-absorption.allium (ConnectShim)
;; Plan:     docs/plans/2026-09-13-addon-absorption-plan.md (Task 7)
;;
;; Every test here opens a real socket and speaks HTTP over it.  The contract
;; is about what a program on this machine receives when it connects, and a
;; handler called directly from Lisp cannot testify to that: it would pass
;; with no listener at all, which is the one outcome that matters most.
;;
;; Each test stops the listener from an `unwind-protect', and the client
;; process is deleted the same way.  A failing assertion must not leave a
;; port held for the rest of the session.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'seq)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki-connect)

;;; Talking to it

(defconst emacs-anki-connect-test--deadline 5.0
  "Seconds a test waits for a reply before giving up on the listener.")

(defun emacs-anki-connect-test--declared-length (head)
  "Return the Content-Length HEAD declares, or nil when it declares none.

Parsed here rather than borrowed from the shim: a test that reads a reply
with the same code that wrote it cannot notice the two disagreeing."
  (let ((folded (downcase head)))
    (when (string-match "^content-length:[ \t]*\\([0-9]+\\)" folded)
      (string-to-number (match-string 1 folded)))))

(defun emacs-anki-connect-test--post (port document)
  "POST DOCUMENT to the shim on PORT and return the reply object.

DOCUMENT is JSON text.  It is sent as UTF-8 bytes with the byte count in
Content-Length, as a real client sends it, so a shim that counted characters
would be caught by any request carrying a character outside ASCII."
  (let* ((reply "")
         (body (encode-coding-string document 'utf-8 t))
         (proc (make-network-process
                :name "emacs-anki-connect-test-client"
                :host "127.0.0.1" :service port :family 'ipv4
                :coding 'binary :noquery t
                :filter (lambda (_proc chunk) (setq reply (concat reply chunk)))))
         (deadline (+ (float-time) emacs-anki-connect-test--deadline))
         (split nil) (declared nil))
    (unwind-protect
        (progn
          (process-send-string
           proc (concat "POST / HTTP/1.1\r\n"
                        "Host: 127.0.0.1\r\n"
                        "Content-Type: application/json\r\n"
                        (format "Content-Length: %d\r\n" (length body))
                        "\r\n" body))
          (while (and (< (float-time) deadline)
                      (progn
                        (setq split (string-match "\r\n\r\n" reply))
                        (when split
                          (setq declared (emacs-anki-connect-test--declared-length
                                          (substring reply 0 split))))
                        (or (null split) (null declared)
                            (< (- (length reply) (+ split 4)) declared))))
            (accept-process-output proc 0.05))
          (unless (and split declared)
            (error "No complete reply from the shim within %s seconds"
                   emacs-anki-connect-test--deadline))
          (json-parse-string
           (decode-coding-string
            (substring reply (+ split 4) (+ split 4 declared)) 'utf-8)
           :object-type 'alist :array-type 'array
           :null-object :null :false-object nil))
      (delete-process proc))))

(defmacro emacs-anki-connect-test--with-shim (&rest body)
  "Run BODY with the shim listening, its port bound to `port'.

The host is deliberately left at whatever the option says, so a test can
assert what an unconfigured listener does with it."
  (declare (indent 0) (debug t))
  `(let ((emacs-anki-connect-port t))
     (unwind-protect
         (progn
           (emacs-anki-connect-start)
           (let ((port (cdr (emacs-anki-connect-address))))
             ,@body))
       (emacs-anki-connect-stop))))

;;; answers-known-actions

(ert-deftest emacs-anki-connect-test-answers-known-action ()
  "A known action is served from the active backend in AnkiConnect's shape."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional args &rest _)
                 (push (cons api args) asked)
                 (if (equal api "deck_tree_flat")
                     '(((fullname . "Default"))
                       ((fullname . "JP::Core")))
                   (error "Unexpected API %s" api)))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port "{\"action\":\"deckNames\",\"version\":6}")))
          (should (equal (alist-get 'result reply) ["Default" "JP::Core"]))
          (should (eq (alist-get 'error reply) :null))
          (should (equal (mapcar #'car asked) '("deck_tree_flat"))))))))

(ert-deftest emacs-anki-connect-test-find-notes-folds-cards-onto-notes ()
  "`findNotes' carries the query to the backend and answers note ids once."
  (let (queries)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &optional args &rest _)
                 (push (list api (alist-get 'query args)) queries)
                 '((total . 3)
                   (rows . (((cardId . 11) (noteId . 1483959289817))
                            ((cardId . 12) (noteId . 1483959289817))
                            ((cardId . 13) (noteId . 1483959291695))))))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (concat "{\"action\":\"findNotes\",\"version\":6,"
                                   "\"params\":{\"query\":\"猫\"}}"))))
          (should (equal (alist-get 'result reply)
                         [1483959289817 1483959291695]))
          (should (eq (alist-get 'error reply) :null))
          (should (equal queries '(("browser_search" "猫")))))))))

(ert-deftest emacs-anki-connect-test-add-note-reaches-the-backend ()
  "`addNote' hands the backend the note and answers its identifier."
  (let (args)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (_api &optional a &rest _)
                 (setq args a)
                 '((noteId . 1496198395707) (deckId . 1)))))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "addNote")
                              (version . 6)
                              (params
                               . ((note . ((deckName . "Default")
                                           (modelName . "Basic")
                                           (fields . ((Front . "front content")
                                                      (Back . "back content")))
                                           (tags . ["yomichan"]))))))))))
          (should (equal (alist-get 'result reply) 1496198395707))
          (should (eq (alist-get 'error reply) :null))
          (should (equal (alist-get 'deck args) "Default"))
          (should (equal (alist-get 'noteType args) "Basic"))
          ;; String keys, because that is the shape every other caller of
          ;; `note_create' in this tree already sends.
          (should (equal (alist-get 'fields args)
                         '(("Front" . "front content")
                           ("Back" . "back content"))))
          (should (equal (alist-get 'tags args) ["yomichan"])))))))

(ert-deftest emacs-anki-connect-test-version-needs-no-backend ()
  "`version' is answered without asking any backend, because it is about us."
  (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
             (lambda (&rest _) nil))
            ((symbol-function 'emacs-anki--rpc)
             (lambda (&rest _) (error "version must not reach a backend"))))
    (emacs-anki-connect-test--with-shim
      (let ((reply (emacs-anki-connect-test--post
                    port "{\"action\":\"version\",\"version\":6}")))
        (should (equal (alist-get 'result reply) 6))
        (should (eq (alist-get 'error reply) :null))))))

;;; refuses-unknown-actions

(ert-deftest emacs-anki-connect-test-refuses-unknown-action-by-name ()
  "An action the shim does not implement is refused, and named in the refusal."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (&rest _) t))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &rest _) (push api asked) nil)))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (concat "{\"action\":\"guiBrowse\",\"version\":6,"
                                   "\"params\":{\"query\":\"deck:current\"}}"))))
          ;; Not an empty result reading as success.
          (should (eq (alist-get 'result reply) :null))
          (should (stringp (alist-get 'error reply)))
          (should (string-match-p "guiBrowse" (alist-get 'error reply)))
          (should (null asked)))))))

(ert-deftest emacs-anki-connect-test-refuses-what-the-backend-cannot-serve ()
  "An implemented action is refused by name when the backend cannot serve it."
  (let (asked)
    (cl-letf (((symbol-function 'emacs-anki-backend-supports-p)
               (lambda (api &rest _) (not (equal api "note_create"))))
              ((symbol-function 'emacs-anki--rpc)
               (lambda (api &rest _) (push api asked) nil)))
      (emacs-anki-connect-test--with-shim
        (let ((reply (emacs-anki-connect-test--post
                      port (json-serialize
                            '((action . "addNote")
                              (version . 6)
                              (params
                               . ((note . ((deckName . "Default")
                                           (modelName . "Basic")
                                           (fields . ((Front . "front"))))))))))))
          (should (eq (alist-get 'result reply) :null))
          (should (string-match-p "addNote" (alist-get 'error reply)))
          ;; The API it needed is named too, so the user can tell which
          ;; backend to switch to rather than guess.
          (should (string-match-p "note_create" (alist-get 'error reply)))
          (should (null asked)))))))

;;; binds-locally-by-default

(ert-deftest emacs-anki-connect-test-binds-loopback-by-default ()
  "Started with no address configured, the listener is on loopback only."
  (should (equal (default-value 'emacs-anki-connect-host) "127.0.0.1"))
  (let ((emacs-anki-connect-port t))
    (unwind-protect
        (progn
          (emacs-anki-connect-start)
          ;; Read back from the socket rather than from the option: the
          ;; option says what was asked for, and this says where the kernel
          ;; actually put it.  A listener on 0.0.0.0 fails here.
          (should (equal (car (emacs-anki-connect-address)) "127.0.0.1")))
      (emacs-anki-connect-stop))))

;;; Cleaning up after itself

(ert-deftest emacs-anki-connect-test-stop-releases-the-port ()
  "Stopping closes the listener, so nothing is left holding the port."
  (let ((emacs-anki-connect-port t) port)
    (unwind-protect
        (progn
          (emacs-anki-connect-start)
          (setq port (cdr (emacs-anki-connect-address))))
      (emacs-anki-connect-stop))
    (should-not (emacs-anki-connect-running-p))
    (should-not (emacs-anki-connect-address))
    (let ((proc (ignore-errors
                  (make-network-process
                   :name "emacs-anki-connect-test-vacancy"
                   :host "127.0.0.1" :service port :family 'ipv4
                   :coding 'binary :noquery t))))
      (when proc (delete-process proc))
      (should-not proc))))

(provide 'emacs-anki-connect-test)
;;; emacs-anki-connect-test.el ends here
