;;; emacs-anki-io-terminal-test.el --- Image Occlusion in a terminal -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-15-image-occlusion-terminal.allium
;; Spec:     docs/specs/2026-09-15-image-occlusion-terminal-design.md
;;
;; Batch Emacs is a non-graphical frame on a build that can draw SVG -- the
;; same situation as `emacs -nw' on a desktop build, and the one both IO
;; guards got wrong.  So the terminal paths are tested as they are, and the
;; graphical path by binding `display-graphic-p', with an assertion that the
;; image really is produced there: a guard that simply always fell back
;; would otherwise pass every test in this file.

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
(require 'emacs-anki-io-editor)
(require 'org)

(defun emacs-anki-io-terminal-test--png (path)
  "Write a small valid PNG to PATH."
  (let ((coding-system-for-write 'binary))
    (with-temp-file path
      (set-buffer-multibyte nil)
      ;; 1x1 RGB PNG.
      (insert (unibyte-string
               #x89 #x50 #x4e #x47 #x0d #x0a #x1a #x0a
               #x00 #x00 #x00 #x0d #x49 #x48 #x44 #x52
               #x00 #x00 #x00 #x01 #x00 #x00 #x00 #x01
               #x08 #x02 #x00 #x00 #x00 #x90 #x77 #x53 #xde
               #x00 #x00 #x00 #x0c #x49 #x44 #x41 #x54
               #x08 #xd7 #x63 #xf8 #xcf #xc0 #x00 #x00
               #x03 #x01 #x01 #x00 #x18 #xdd #x8d #xb0
               #x00 #x00 #x00 #x00 #x49 #x45 #x4e #x44
               #xae #x42 #x60 #x82)))))

(defmacro emacs-anki-io-terminal-test--with-image (dir &rest body)
  "Bind DIR to a media directory holding io.png, and run BODY."
  (declare (indent 1))
  `(let ((,dir (make-temp-file "emacs-anki-io-term" t)))
     (unwind-protect
         (progn
           (emacs-anki-io-terminal-test--png (expand-file-name "io.png" ,dir))
           (cl-letf (((symbol-function 'emacs-anki--media-dir) (lambda () ,dir)))
             ,@body))
       (delete-directory ,dir t))))

(defconst emacs-anki-io-terminal-test--card
  '((noteType . "Image Occlusion")
    (ord . 0)
    (fields . (("Image" . "<img src=\"io.png\">")
               ("Occlusion" . "{{c1::image-occlusion:rect:left=.1:top=.1:width=.2:height=.2:oi=1}}")
               ("Header" . "HEAD")
               ("Back Extra" . "the answer's note"))))
  "A built-in Image Occlusion card with one mask.")

(defun emacs-anki-io-terminal-test--has-image-p (string)
  "Return non-nil when STRING carries an image display property."
  (and (stringp string)
       (text-property-not-all 0 (length string) 'display nil string)))

;;; Studying

(ert-deftest emacs-anki-io-terminal-test-studies-in-a-terminal ()
  "A card in a frame that cannot show images is text that says which card.

Measured before the fix: this returned an image `display' property and the
text `HEAD [Image Occlusion]' -- no image name, no card number, no mode."
  (emacs-anki-io-terminal-test--with-image _dir
    (should-not (display-graphic-p))
    (let ((front (emacs-anki-io--render-card emacs-anki-io-terminal-test--card nil))
          (back (emacs-anki-io--render-card emacs-anki-io-terminal-test--card t)))
      (should (stringp front))
      (should-not (emacs-anki-io-terminal-test--has-image-p front))
      (should (string-search "io.png" front))
      (should (string-search "card 1/1" front))
      (should (string-search "HEAD" front))
      ;; The back carries what the front withholds.
      (should-not (string-search "the answer's note" front))
      (should (string-search "the answer's note" back)))))

(ert-deftest emacs-anki-io-terminal-test-reads-fields-by-either-key ()
  "The terminal fallback finds a field whether it is keyed by string or symbol.

Cards arrive both ways -- JSON parsed to an alist gives symbols, and the
study code builds string-keyed alists -- and the graphical path accepts both.
The fallback asked only for symbols, so a string-keyed card lost its header
and every note on its back, without a word."
  (emacs-anki-io-terminal-test--with-image _dir
    (let* ((card `((noteType . "Image Occlusion")
                   (ord . 0)
                   (fields . ((Image . "<img src=\"io.png\">")
                              (Occlusion . ,(alist-get "Occlusion"
                                                       (alist-get 'fields emacs-anki-io-terminal-test--card)
                                                       nil nil #'equal))
                              (Header . "SYMBOL-HEAD")
                              (Back\ Extra . "symbol back note")))))
           (back (emacs-anki-io--render-card card t)))
      (should (string-search "SYMBOL-HEAD" back))
      (should (string-search "symbol back note" back)))))

(ert-deftest emacs-anki-io-terminal-test-still-draws-where-it-can ()
  "A frame that can show images still gets the composited image.

Without this, a guard that fell back unconditionally would satisfy the
terminal test and quietly remove the picture from every graphical user."
  (skip-unless (image-type-available-p 'svg))
  (emacs-anki-io-terminal-test--with-image _dir
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t)))
      (let ((front (emacs-anki-io--render-card emacs-anki-io-terminal-test--card nil)))
        (should (emacs-anki-io-terminal-test--has-image-p front))
        (should-not (string-search "card 1/1" front))))))

(ert-deftest emacs-anki-io-terminal-test-asks-about-the-frame-not-the-build ()
  "The predicate needs both a graphical frame and an SVG-capable build."
  (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) nil))
            ((symbol-function 'image-type-available-p) (lambda (&rest _) t)))
    (should-not (emacs-anki-io--can-show-images-p)))
  (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
            ((symbol-function 'image-type-available-p) (lambda (&rest _) nil)))
    (should-not (emacs-anki-io--can-show-images-p)))
  (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
            ((symbol-function 'image-type-available-p) (lambda (&rest _) t)))
    (should (emacs-anki-io--can-show-images-p))))

;;; The mask editor

(ert-deftest emacs-anki-io-terminal-test-editor-refuses-a-frame-it-cannot-draw-in ()
  "Opening the editor in a terminal refuses by name, pointing at the masks block.

Measured before the fix: it failed with `Window system frame should be used',
an internal error from `image-size' surfacing as the user's answer."
  (emacs-anki-io-terminal-test--with-image dir
    (let ((err (should-error (emacs-anki-io-editor-open
                              (expand-file-name "io.png" dir))
                             :type 'user-error)))
      (should (string-search "cannot show images" (error-message-string err)))
      (should (string-search "begin_io_masks" (error-message-string err))))))

(defun emacs-anki-io-terminal-test--editor-size (factor)
  "Return the image size the editor records with `image-scaling-factor' FACTOR.
The display is simulated: `image-size' reports 800x600 times the image's own
`:scale', or times FACTOR when it has none -- what Emacs 29 does."
  (emacs-anki-io-terminal-test--with-image dir
    (let ((image-scaling-factor factor)
          (buffer-name "*IO Mask Editor: io.png*"))
      (cl-letf (((symbol-function 'emacs-anki-io--can-show-images-p) (lambda () t))
                ((symbol-function 'create-image)
                 (lambda (file &optional _type _data-p &rest props)
                   `(image :file ,file ,@props)))
                ((symbol-function 'image-size)
                 (lambda (spec &optional _pixels)
                   (let ((scale (or (plist-get (cdr spec) :scale) image-scaling-factor)))
                     (cons (round (* 800 scale)) (round (* 600 scale))))))
                ((symbol-function 'window-pixel-width) (lambda (&rest _) 1000))
                ((symbol-function 'switch-to-buffer) #'ignore))
        (unwind-protect
            (progn
              (emacs-anki-io-editor-open (expand-file-name "io.png" dir))
              (with-current-buffer buffer-name
                (cons emacs-anki-io-editor--image-width
                      emacs-anki-io-editor--image-height)))
          (when (get-buffer buffer-name)
            (kill-buffer buffer-name)))))))

(ert-deftest emacs-anki-io-terminal-test-editor-measures-the-image-unscaled ()
  "The editor records the image's own pixel size whatever the display scaling.

Export measures at scale 1 and warns about exactly this: measured without it,
a display with `image-scaling-factor' 2 reports an image twice its size, and
every mask the editor stores is in pixels the exporter will not read as the
image's."
  (should (equal (emacs-anki-io-terminal-test--editor-size 1.0) '(800 . 600)))
  (should (equal (emacs-anki-io-terminal-test--editor-size 2.0) '(800 . 600))))

(ert-deftest emacs-anki-io-terminal-test-editor-advertises-the-keys-it-binds ()
  "Every key the editor's header line names is bound to a command.

The header advertised `[/]' for cloze order while the key bound was `#', so
pressing what the screen said did nothing."
  (let* ((header (with-temp-buffer
                   (emacs-anki-io-editor-mode)
                   ;; `format-mode-line' renders nothing without a window, and
                   ;; batch has none; the header is one `:eval' form, so evaluate
                   ;; that directly.
                   (should (eq (car header-line-format) :eval))
                   (eval (cadr header-line-format) t)))
         (keys nil)
         (start 0)
         ;; Batch Emacs folds case in searches by default, which would let
         ;; `[a-z]' match a capital and hide what the capital means.
         (case-fold-search nil))
    (while (string-match "\\[\\([^]a-zA-Z0-9 ]\\|[a-zA-Z]\\)\\]" header start)
      ;; A capital is the header marking the tool in use -- `[R]ect' when
      ;; drawing rectangles -- and the key is still the lower-case letter.
      (push (downcase (match-string 1 header)) keys)
      (setq start (match-end 0)))
    (should keys)
    (dolist (key keys)
      (should (commandp (lookup-key emacs-anki-io-editor-mode-map (kbd key)))))))

;;; Creating an occlusion without a drawing surface

(ert-deftest emacs-anki-io-terminal-test-create-offers-the-text-route ()
  "In a terminal org buffer, create inserts a heading with an empty masks block.

It must not open the editor, which cannot draw here."
  (emacs-anki-io-terminal-test--with-image dir
    (let ((image (expand-file-name "io.png" dir)))
      (with-temp-buffer
        (org-mode)
        (cl-letf (((symbol-function 'read-file-name) (lambda (&rest _) image))
                  ((symbol-function 'emacs-anki-io-editor-open)
                   (lambda (&rest _) (error "The editor must not open in a terminal"))))
          (emacs-anki-image-occlusion-create))
        (let ((text (buffer-string)))
          (should (string-search (format ":ANKI_IO_IMAGE: %s" image) text))
          (should (string-search "#+begin_io_masks" text))
          (should (string-search "#+end_io_masks" text)))))))

(ert-deftest emacs-anki-io-terminal-test-the-text-route-is-real ()
  "A mask written into the inserted block is what the exporter reads back.

A heading that looks right and is not read would be a message dressed as a
feature."
  (emacs-anki-io-terminal-test--with-image dir
    (let ((image (expand-file-name "io.png" dir)))
      (with-temp-buffer
        (org-mode)
        (cl-letf (((symbol-function 'read-file-name) (lambda (&rest _) image)))
          (emacs-anki-image-occlusion-create))
        (goto-char (point-min))
        (re-search-forward "^#\\+begin_io_masks\n")
        (insert "(:id 1 :type rect :x 10 :y 20 :width 30 :height 40)\n")
        (goto-char (point-min))
        (re-search-forward "^\\* ")
        (let ((masks (emacs-anki-io--parse-org-masks-block
                      (emacs-anki-io--read-org-masks-block))))
          (should (equal (length masks) 1))
          (should (eq (plist-get (car masks) :type) 'rect))
          (should (equal (plist-get (car masks) :width) 30)))))))

(ert-deftest emacs-anki-io-terminal-test-create-names-the-route-outside-org ()
  "Outside org, create refuses in a terminal and names the masks block."
  (emacs-anki-io-terminal-test--with-image dir
    (let ((image (expand-file-name "io.png" dir)))
      (with-temp-buffer
        (fundamental-mode)
        (cl-letf (((symbol-function 'read-file-name) (lambda (&rest _) image)))
          (let ((err (should-error (emacs-anki-image-occlusion-create)
                                   :type 'user-error)))
            (should (string-search "begin_io_masks" (error-message-string err)))))
        (should (equal (buffer-string) ""))))))

(provide 'emacs-anki-io-terminal-test)
;;; emacs-anki-io-terminal-test.el ends here
