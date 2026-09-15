;;; emacs-anki-elisp-html-test.el --- Stripping a field -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-note-editing.allium
;; Spec:     docs/research/2026-09-14-editing-a-note.md
;;
;; Every expectation here was printed by Anki 26.8.1 storing that exact field
;; and reading back what it put in `notes.sfld'.  Two of them look like bugs
;; and are the behaviour to match anyway: `&quot;' is left alone while `&amp;'
;; is decoded, and a tag is ended by the first `>' even when that `>' is
;; inside an attribute.

;;; Code:

(require 'ert)
(defconst emacs-anki-elisp-html-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory
                         (or load-file-name (buffer-file-name))))))
(dolist (dir '("lisp" "lisp/vendor" "test"))
  (add-to-list 'load-path (expand-file-name dir emacs-anki-elisp-html-test--root)))
(require 'emacs-anki-elisp-html)

(ert-deftest emacs-anki-elisp-html-test-strips-what-anki-strips ()
  "The measured table, entry by entry."
  (dolist (case '(("plain text" . "plain text")
                  ("<b>bold</b>" . "bold")
                  ("<div>one</div><div>two</div>" . "onetwo")
                  ("line<br>break" . "linebreak")
                  ("한글 <b>굵게</b>" . "한글 굵게")
                  ("  leading and trailing  " . "  leading and trailing  ")))
    (should (equal (emacs-anki-elisp-html-to-sort-text (car case)) (cdr case)))))

(ert-deftest emacs-anki-elisp-html-test-media-keeps-its-filename ()
  "An image or object leaves its file behind, surrounded by spaces.

That is how a note referencing a picture stays findable in the browser: the
filename is the only text such a field has."
  (dolist (case '(("<img src=\"x.png\">" . " x.png ")
                  ("<img src='y.jpg' alt='hi'>" . " y.jpg ")
                  ("<img src=\"sub dir/z.png\">" . " sub dir/z.png ")
                  ("<object data=\"w.swf\"></object>" . " w.swf ")))
    (should (equal (emacs-anki-elisp-html-to-sort-text (car case)) (cdr case)))))

(ert-deftest emacs-anki-elisp-html-test-a-sound-is-not-media-here ()
  "`[sound:...]' is left exactly as it is.

It is not a tag, and Anki does not touch it -- which means a note whose only
content is a sound sorts under the literal text `[sound:a.mp3]'."
  (should (equal (emacs-anki-elisp-html-to-sort-text "[sound:a.mp3]")
                 "[sound:a.mp3]")))

(ert-deftest emacs-anki-elisp-html-test-style-and-script-take-their-contents ()
  "A style or script block goes entirely, not just its tags."
  (should (equal (emacs-anki-elisp-html-to-sort-text "<style>.x{}</style>visible")
                 "visible"))
  (should (equal (emacs-anki-elisp-html-to-sort-text "<script>bad()</script>ok")
                 "ok"))
  (should (equal (emacs-anki-elisp-html-to-sort-text "<!-- comment -->x") "x")))

(ert-deftest emacs-anki-elisp-html-test-entities-are-decoded-the-way-anki-does ()
  "Named and numeric references, including the ones beyond ASCII."
  (should (equal (emacs-anki-elisp-html-to-sort-text
                  "a &amp; b &lt;c&gt; &nbsp; &#65;")
                 "a & b <c>   A"))
  ;; A non-breaking space decodes to an ordinary one, not to U+00A0.
  (should (equal (emacs-anki-elisp-html-to-sort-text "a&nbsp;b") "a b"))
  (should (equal (emacs-anki-elisp-html-to-sort-text "&#160;") " "))
  (should (equal (emacs-anki-elisp-html-to-sort-text "&#xA0;") " "))
  (should (equal (emacs-anki-elisp-html-to-sort-text "&#128512;") "😀"))
  (should (equal (emacs-anki-elisp-html-to-sort-text "&quot;") "\""))
  (should (equal (emacs-anki-elisp-html-to-sort-text "&copy;") "©")))

(ert-deftest emacs-anki-elisp-html-test-one-unknown-entity-stops-them-all ()
  "A name Anki does not know leaves every other entity in the field alone.

`&apos;\=' is that name -- it is XML\='s spelling and not one Anki decodes -- and
the effect is not local to it: `&amp;&apos;\=' comes back entirely untouched
while `&amp;&quot;\=' comes back entirely decoded.

Found by differential testing against Anki, after a first reading of a single
probe concluded that `&quot;\=' was simply never decoded.  It is; it had an
`&apos;\=' standing next to it."
  (should (equal (emacs-anki-elisp-html-to-sort-text "&apos;") "&apos;"))
  (should (equal (emacs-anki-elisp-html-to-sort-text "&quot;&apos;")
                 "&quot;&apos;"))
  (should (equal (emacs-anki-elisp-html-to-sort-text "&amp;&apos;")
                 "&amp;&apos;"))
  (should (equal (emacs-anki-elisp-html-to-sort-text "a&apos;b&amp;c")
                 "a&apos;b&amp;c"))
  (should (equal (emacs-anki-elisp-html-to-sort-text "&amp;&quot;") "&\""))
  (should (equal (emacs-anki-elisp-html-to-sort-text "&amp;&unknown;")
                 "&amp;&unknown;")))

(ert-deftest emacs-anki-elisp-html-test-a-tag-ends-at-the-first-angle-bracket ()
  "A `>' inside an attribute ends the tag, because it does for Anki.

Reproduced rather than improved on.  A stripper that parsed the attribute
properly would be more correct and would sort the note somewhere Anki does
not, which is the one thing this must not do."
  (should (equal (emacs-anki-elisp-html-to-sort-text "<b class='a>b'>t</b>")
                 "b'>t")))

(ert-deftest emacs-anki-elisp-html-test-nothing-is-nothing ()
  "An empty field strips to an empty string rather than erroring."
  (should (equal (emacs-anki-elisp-html-to-sort-text "") "")))

(ert-deftest emacs-anki-elisp-html-test-a-media-tag-without-a-file-strips-quickly ()
  "Attribute-heavy media tags with no file are stripped in linear time.

The first port of Anki's media expression backtracked exponentially here --
fifteen attributes took half a second and twenty never finished -- because a quote
could be read either as an ordinary character or as the start of a quoted
value.  Rust's engine is linear, so Anki never noticed, but a field like this
hung an edit or a sync."
  (let* ((tag (concat "<img" (mapconcat (lambda (i) (format " a%d=\"v\"" i))
                                        (number-sequence 1 16) "")
                      ">"))
         ;; Sized so the old expression still finishes, in seconds, rather
         ;; than hanging the suite if it ever comes back.
         (quotes (concat "<img " (apply #'concat (make-list 25 "\"ab ")) ">"))
         (start (float-time)))
    (should (equal (emacs-anki-elisp-html-to-sort-text tag) ""))
    (should (equal (emacs-anki-elisp-html-to-sort-text quotes) ""))
    (should (equal (emacs-anki-elisp-html-to-sort-text (make-string 20000 ?<))
                   (make-string 20000 ?<)))
    (should (< (- (float-time) start) 0.5))))

(ert-deftest emacs-anki-elisp-html-test-long-malformed-fields-strip-quickly ()
  "Forty kilobytes of each malformed shape strip in well under a second.

The fifth review timed `<img src=x' repeated a thousand times at 22 seconds
and four thousand times past a minute: from every tag start the file search
ran to the end of the field and rescanned it for every `src='.  Anki takes
under a millisecond.  Each shape here is sized so time growing with the
square of the length shows as seconds."
  (dolist (shape `(,(apply #'concat (make-list 4000 "<img src=x"))
                   ,(apply #'concat (make-list 8000 "<img "))
                   ,(concat (apply #'concat (make-list 6000 "<img x")) ">")
                   ,(concat (apply #'concat (make-list 4000 "<img src=x")) ">")
                   ,(concat (apply #'concat (make-list 3000 "<img \"a>b\" ")) ">")
                   ,(concat (apply #'concat (make-list 4000 "<img 'a' ")) ">")
                   ,(concat (apply #'concat (make-list 5000 "<style>x")) ">")
                   ,(concat (apply #'concat (make-list 8000 "<!--x")) ">")))
    (let ((start (float-time)))
      (emacs-anki-elisp-html-to-sort-text shape)
      (should (equal (list (substring shape 0 12) (< (- (float-time) start) 0.5))
                     (list (substring shape 0 12) t))))))

(defun emacs-anki-elisp-html-test--growth (head unit tail small)
  "Return how many times longer stripping HEAD, UNIT repeated 8 x SMALL
times and TAIL takes than with SMALL repetitions.

The fastest of three runs of each counts and garbage collection is held off
while timing, so a busy machine or a collection landing in one run slows
both sides instead of one: under load the ratio of a linear strip otherwise
reached 20, the limit."
  (let* ((gc-cons-threshold most-positive-fixnum)
         (time (lambda (n)
                 (let ((text (concat head (apply #'concat (make-list n unit)) tail))
                       (best nil))
                   (garbage-collect)
                   (dotimes (_ 3 best)
                     (let ((start (float-time)))
                       (emacs-anki-elisp-html-to-sort-text text)
                       (setq best (min (or best most-positive-fixnum)
                                       (- (float-time) start)))))))))
    (funcall time small)
    (/ (funcall time (* 8 small)) (max (funcall time small) 0.002))))

(ert-deftest emacs-anki-elisp-html-test-ordinary-tags-strip-in-linear-time ()
  "Stripping time grows with the field, not its square.

An eightfold field takes about eight times as long when linear and about
sixty-four times when quadratic, so the test asks for under twenty-four.
Each small side is sized to take tens of milliseconds, so timer noise does
not decide the ratio.  The shapes are the ones reviews found quadratic:
ordinary tags (sixth review, 928KB in 19.5s), a tag without a file followed
far on by a quote (seventh, 760KB in 20s), and a tag start with no `>'
after it followed by many `data=' or `src=' (eighth, 360KB in 9.3s)."
  (dolist (shape '(("" "<p>t</p><img alt=x src=a.png>" "" 2000)
                   ("" "<p>t</p><img alt=x>" "<p>don't</p>" 3000)
                   ("" "<video controls></video>" "<a href=\"x\">" 3000)
                   ("" "<img>" "'" 12000)
                   ("see <img here: " "x.data=1;" "" 16000)
                   ("<img" ",data=x" "" 16000)
                   ("<img" "\nsrc=" "" 20000)))
    (should (equal (cons (cadr shape)
                         (< (apply #'emacs-anki-elisp-html-test--growth shape) 24))
                   (cons (cadr shape) t)))))

(ert-deftest emacs-anki-elisp-html-test-media-tags-match-ignoring-case-anywhere ()
  "An upper-case media tag is found whatever the caller's `case-fold-search'.

The fifth review found the matcher binding it outside a temporary buffer:
with a buffer-local nil in the calling buffer and nil as the default, the
temporary buffer saw nil, `<IMG SRC=...>' was stripped as a plain tag, and
the sort field and checksum no longer matched Anki's."
  (let ((default (default-value 'case-fold-search)))
    (unwind-protect
        (progn
          (setq-default case-fold-search nil)
          (with-temp-buffer
            (setq-local case-fold-search nil)
            (should (equal (emacs-anki-elisp-html-to-sort-text "<IMG SRC=\"a.jpg\">x")
                           " a.jpg x"))))
      (setq-default case-fold-search default))))

(ert-deftest emacs-anki-elisp-html-test-a-quoted-angle-bracket-still-finds-the-file ()
  "A `>' inside a quoted attribute before the file does not end the search."
  (should (equal (emacs-anki-elisp-html-to-sort-text "<img alt=\"a>b\" src=\"c.png\">x")
                 " c.png x")))

(provide 'emacs-anki-elisp-html-test)
;;; emacs-anki-elisp-html-test.el ends here
