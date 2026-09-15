;;; emacs-anki-elisp-html.el --- Turning a field into the text it sorts by -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-14-note-editing.allium
;; Spec:     docs/research/2026-09-14-editing-a-note.md
;; Source:   Anki's rslib/src/text.rs and template.rs, read 2026-09-15
;;
;; A note's fields hold HTML; the text it is sorted and de-duplicated by is
;; that HTML with the markup taken out and the media references kept.  This
;; file does only that, and whether a field counts as empty.
;;
;; The regular expressions are Anki's own, translated from Rust, and every
;; rule is pinned by what Anki 26.08.1 stored: `test/data/anki-sort-fields.json'
;; and `test/data/anki-field-empty.json'.  Two consequences look like
;; mistakes and are not:
;;
;;   * a tag ends at the first `>', even one inside an attribute;
;;   * one entity Anki cannot decode leaves every entity in the field alone.
;;
;; Being right about HTML is not the job -- agreeing about sort order is.

;;; Code:

(defconst emacs-anki-elisp-html--media-start
  "<\\b\\(?:img\\|audio\\|video\\|object\\|source\\)\\b"
  "Where a media tag can begin.")

(defconst emacs-anki-elisp-html--media-attribute "\\b\\(?:src\\|data\\)\\b="
  "The attribute whose value a media tag's filename is.")

(defconst emacs-anki-elisp-html--empty
  "\\`\\(?:[\t\n\v\f\r ]\\|</?\\(?:br\\|div\\) ?/?>\\)*\\'"
  "Anki's field_is_empty: ASCII whitespace and bare `br' or `div' tags.
Rust's `[[:space:]]' is the ASCII class, so a no-break space is content.")

(defconst emacs-anki-elisp-html--word-syntax
  (let ((table (make-syntax-table)))
    (modify-syntax-entry ?_ "w" table)
    table)
  "Syntax where `\\b' agrees with Rust's on ASCII: `_' is a word character.

Not beyond it.  Emacs puts a word boundary where the script changes and
counts digits and marks by its own tables, Rust by Unicode's word property,
and Rust's `(?i)' also folds `ſ' to `s': the seventh review measured `<img가
src=a.png>' and `<img ²src=a.png>' stripped differently.  Such tags are rare
enough in notes that matching Rust's tables is left undone.")

(defconst emacs-anki-elisp-html--entities
  (let ((table (make-hash-table :test #'equal)))
    (dolist (entry
             '(
             ("AElig" . #xC6) ("Aacute" . #xC1) ("Acirc" . #xC2) ("Agrave" . #xC0)
             ("Alpha" . #x391) ("Aring" . #xC5) ("Atilde" . #xC3) ("Auml" . #xC4)
             ("Beta" . #x392) ("Ccedil" . #xC7) ("Chi" . #x3A7) ("Dagger" . #x2021)
             ("Delta" . #x394) ("ETH" . #xD0) ("Eacute" . #xC9) ("Ecirc" . #xCA)
             ("Egrave" . #xC8) ("Epsilon" . #x395) ("Eta" . #x397) ("Euml" . #xCB)
             ("Gamma" . #x393) ("Iacute" . #xCD) ("Icirc" . #xCE) ("Igrave" . #xCC)
             ("Iota" . #x399) ("Iuml" . #xCF) ("Kappa" . #x39A) ("Lambda" . #x39B)
             ("Mu" . #x39C) ("Ntilde" . #xD1) ("Nu" . #x39D) ("OElig" . #x152)
             ("Oacute" . #xD3) ("Ocirc" . #xD4) ("Ograve" . #xD2) ("Omega" . #x3A9)
             ("Omicron" . #x39F) ("Oslash" . #xD8) ("Otilde" . #xD5) ("Ouml" . #xD6)
             ("Phi" . #x3A6) ("Pi" . #x3A0) ("Prime" . #x2033) ("Psi" . #x3A8)
             ("Rho" . #x3A1) ("Scaron" . #x160) ("Sigma" . #x3A3) ("THORN" . #xDE)
             ("Tau" . #x3A4) ("Theta" . #x398) ("Uacute" . #xDA) ("Ucirc" . #xDB)
             ("Ugrave" . #xD9) ("Upsilon" . #x3A5) ("Uuml" . #xDC) ("Xi" . #x39E)
             ("Yacute" . #xDD) ("Yuml" . #x178) ("Zeta" . #x396) ("aacute" . #xE1)
             ("acirc" . #xE2) ("acute" . #xB4) ("aelig" . #xE6) ("agrave" . #xE0)
             ("alefsym" . #x2135) ("alpha" . #x3B1) ("amp" . #x26) ("and" . #x2227)
             ("ang" . #x2220) ("aring" . #xE5) ("asymp" . #x2248) ("atilde" . #xE3)
             ("auml" . #xE4) ("bdquo" . #x201E) ("beta" . #x3B2) ("brvbar" . #xA6)
             ("bull" . #x2022) ("cap" . #x2229) ("ccedil" . #xE7) ("cedil" . #xB8)
             ("cent" . #xA2) ("chi" . #x3C7) ("circ" . #x2C6) ("clubs" . #x2663)
             ("cong" . #x2245) ("copy" . #xA9) ("crarr" . #x21B5) ("cup" . #x222A)
             ("curren" . #xA4) ("dArr" . #x21D3) ("dagger" . #x2020) ("darr" . #x2193)
             ("deg" . #xB0) ("delta" . #x3B4) ("diams" . #x2666) ("divide" . #xF7)
             ("eacute" . #xE9) ("ecirc" . #xEA) ("egrave" . #xE8) ("empty" . #x2205)
             ("emsp" . #x2003) ("ensp" . #x2002) ("epsilon" . #x3B5) ("equiv" . #x2261)
             ("eta" . #x3B7) ("eth" . #xF0) ("euml" . #xEB) ("euro" . #x20AC)
             ("exist" . #x2203) ("fnof" . #x192) ("forall" . #x2200) ("frac12" . #xBD)
             ("frac14" . #xBC) ("frac34" . #xBE) ("frasl" . #x2044) ("gamma" . #x3B3)
             ("ge" . #x2265) ("gt" . #x3E) ("hArr" . #x21D4) ("harr" . #x2194)
             ("hearts" . #x2665) ("hellip" . #x2026) ("iacute" . #xED) ("icirc" . #xEE)
             ("iexcl" . #xA1) ("igrave" . #xEC) ("image" . #x2111) ("infin" . #x221E)
             ("int" . #x222B) ("iota" . #x3B9) ("iquest" . #xBF) ("isin" . #x2208)
             ("iuml" . #xEF) ("kappa" . #x3BA) ("lArr" . #x21D0) ("lambda" . #x3BB)
             ("lang" . #x2329) ("laquo" . #xAB) ("larr" . #x2190) ("lceil" . #x2308)
             ("ldquo" . #x201C) ("le" . #x2264) ("lfloor" . #x230A) ("lowast" . #x2217)
             ("loz" . #x25CA) ("lrm" . #x200E) ("lsaquo" . #x2039) ("lsquo" . #x2018)
             ("lt" . #x3C) ("macr" . #xAF) ("mdash" . #x2014) ("micro" . #xB5)
             ("middot" . #xB7) ("minus" . #x2212) ("mu" . #x3BC) ("nabla" . #x2207)
             ("nbsp" . #xA0) ("ndash" . #x2013) ("ne" . #x2260) ("ni" . #x220B)
             ("not" . #xAC) ("notin" . #x2209) ("nsub" . #x2284) ("ntilde" . #xF1)
             ("nu" . #x3BD) ("oacute" . #xF3) ("ocirc" . #xF4) ("oelig" . #x153)
             ("ograve" . #xF2) ("oline" . #x203E) ("omega" . #x3C9) ("omicron" . #x3BF)
             ("oplus" . #x2295) ("or" . #x2228) ("ordf" . #xAA) ("ordm" . #xBA)
             ("oslash" . #xF8) ("otilde" . #xF5) ("otimes" . #x2297) ("ouml" . #xF6)
             ("para" . #xB6) ("part" . #x2202) ("permil" . #x2030) ("perp" . #x22A5)
             ("phi" . #x3C6) ("pi" . #x3C0) ("piv" . #x3D6) ("plusmn" . #xB1)
             ("pound" . #xA3) ("prime" . #x2032) ("prod" . #x220F) ("prop" . #x221D)
             ("psi" . #x3C8) ("quot" . #x22) ("rArr" . #x21D2) ("radic" . #x221A)
             ("rang" . #x232A) ("raquo" . #xBB) ("rarr" . #x2192) ("rceil" . #x2309)
             ("rdquo" . #x201D) ("real" . #x211C) ("reg" . #xAE) ("rfloor" . #x230B)
             ("rho" . #x3C1) ("rlm" . #x200F) ("rsaquo" . #x203A) ("rsquo" . #x2019)
             ("sbquo" . #x201A) ("scaron" . #x161) ("sdot" . #x22C5) ("sect" . #xA7)
             ("shy" . #xAD) ("sigma" . #x3C3) ("sigmaf" . #x3C2) ("sim" . #x223C)
             ("spades" . #x2660) ("sub" . #x2282) ("sube" . #x2286) ("sum" . #x2211)
             ("sup" . #x2283) ("sup1" . #xB9) ("sup2" . #xB2) ("sup3" . #xB3)
             ("supe" . #x2287) ("szlig" . #xDF) ("tau" . #x3C4) ("there4" . #x2234)
             ("theta" . #x3B8) ("thetasym" . #x3D1) ("thinsp" . #x2009) ("thorn" . #xFE)
             ("tilde" . #x2DC) ("times" . #xD7) ("trade" . #x2122) ("uArr" . #x21D1)
             ("uacute" . #xFA) ("uarr" . #x2191) ("ucirc" . #xFB) ("ugrave" . #xF9)
             ("uml" . #xA8) ("upsih" . #x3D2) ("upsilon" . #x3C5) ("uuml" . #xFC)
             ("weierp" . #x2118) ("xi" . #x3BE) ("yacute" . #xFD) ("yen" . #xA5)
             ("yuml" . #xFF) ("zeta" . #x3B6) ("zwj" . #x200D) ("zwnj" . #x200C)
               ))
      (puthash (car entry) (cdr entry) table))
    table)
  "The 252 named entities Anki decodes: exactly the HTML 4 set.

Measured by adding every HTML 4 and HTML 5 name to a note: all 252 HTML 4
names decode, and not one name HTML 5 added does.  Names are case-sensitive
-- `&AMP;' is not `&amp;' -- and `&apos;' is not among them.")

(defconst emacs-anki-elisp-html--reference
  "&\\(?:#\\([0-9]+\\);\\|#x\\([0-9a-fA-F]+\\);\\|\\([A-Za-z0-9]+\\);\\)"
  "One character reference as Anki's decoder accepts it.
Only a lower-case `x' introduces hexadecimal: `&#X41;' is refused.")

(defun emacs-anki-elisp-html--scalar (code)
  "Return CODE as a string when it names a Unicode scalar value, else nil.
Surrogates and anything past U+10FFFF are refused, and so the field is left
undecoded -- writing one would put invalid UTF-8 in the collection."
  (and (<= code #x10FFFF)
       (not (<= #xD800 code #xDFFF))
       (string code)))

(defun emacs-anki-elisp-html--decode (text)
  "Return TEXT with its character references decoded, or TEXT unchanged.

All or nothing, as Anki's decoder is: an `&' that does not begin a reference
it accepts -- a bare ampersand, a missing semicolon, an unknown name, a code
point that is not a character -- leaves the whole field as it was.  When
decoding succeeds every no-break space in the result becomes a space,
including one that was written literally; a field without `&' is not touched."
  (if (not (string-search "&" text))
      text
    (catch 'undecodable
      (let ((case-fold-search nil)
            (parts nil)
            (start 0))
        (while (string-search "&" text start)
          (let ((at (string-search "&" text start)))
            (push (substring text start at) parts)
            (unless (eq (string-match emacs-anki-elisp-html--reference text at) at)
              (throw 'undecodable text))
            (push (cond
                   ((match-string 1 text)
                    (emacs-anki-elisp-html--scalar
                     (string-to-number (match-string 1 text))))
                   ((match-string 2 text)
                    (emacs-anki-elisp-html--scalar
                     (string-to-number (match-string 2 text) 16)))
                   (t
                    (let ((code (gethash (match-string 3 text)
                                         emacs-anki-elisp-html--entities)))
                      (and code (string code)))))
                  parts)
            (unless (car parts)
              (throw 'undecodable text))
            (setq start (match-end 0))))
        (push (substring text start) parts)
        (string-replace "\u00a0" " " (apply #'concat (nreverse parts)))))))

(defun emacs-anki-elisp-html-to-sort-text (field)
  "Return FIELD as the text a note is sorted and de-duplicated by.

Anki's strip_html_preserving_media_filenames: every media tag becomes its
filename between spaces, then comments, style and script blocks and tags are
removed, then entities are decoded.  Whitespace is left as it is."
  (with-syntax-table emacs-anki-elisp-html--word-syntax
    (let ((case-fold-search t))
      (emacs-anki-elisp-html--decode
       (emacs-anki-elisp-html--strip-markup
        (emacs-anki-elisp-html--media-to-filenames (or field "")))))))

(defun emacs-anki-elisp-html--next (cache text regexp from)
  "Return the next match of REGEXP in TEXT at or after FROM, as (START . END).

CACHE is a one-element vector remembering the last search as
\(FROM START END): a later query at or after that FROM and not past START has
the same answer, so a scan that asks from ever later positions searches the
text once in all rather than once per question.  Nil when there is none."
  (let ((last (aref cache 0)))
    (if (and last (<= (nth 0 last) from)
             (or (null (nth 1 last)) (<= from (nth 1 last))))
        (and (nth 1 last) (cons (nth 1 last) (nth 2 last)))
      (let ((start (string-match regexp text from)))
        (aset cache 0 (list from start (and start (match-end 0))))
        (and start (cons start (match-end 0)))))))

(defun emacs-anki-elisp-html--strip-markup (text)
  "Return TEXT without comments, style and script blocks, and tags.

The same as removing every match of Anki's HTML expression,
`(?si)(<!--.*?-->)|(<style.*?>.*?</style>)|(<script.*?>.*?</script>)|(<.*?>)',
but scanned rather than matched: from each `<' the alternatives are tried in
Anki's order -- comment, style block, script block, tag -- and once no `>' is
left, no later `<' can start any of them.  The next `>', `-->' and closing
tag are each looked up through a cache, so a field full of openings that never
close is still read once rather than once per opening."
  (let ((case-fold-search t)
        (gt (vector nil)) (comment (vector nil))
        (style (vector nil)) (script (vector nil))
        (parts nil)
        (pos 0)
        (done nil))
    (while (and (not done) (string-search "<" text pos))
      (let* ((at (string-search "<" text pos))
             (close (car (emacs-anki-elisp-html--next gt text ">" at)))
             (end
              (cond
               ((null close) nil)
               ((and (string-prefix-p "<!--" (substring text at (min (length text) (+ at 4))))
                     (cdr (emacs-anki-elisp-html--next comment text "-->" (+ at 4)))))
               ((and (string-prefix-p "<style" (substring text at (min (length text) (+ at 6))) t)
                     (cdr (emacs-anki-elisp-html--next style text "</style>" (1+ close)))))
               ((and (string-prefix-p "<script" (substring text at (min (length text) (+ at 7))) t)
                     (cdr (emacs-anki-elisp-html--next script text "</script>" (1+ close)))))
               (t (1+ close)))))
        (if (null end)
            (setq done t)
          (push (substring text pos at) parts)
          (setq pos end))))
    (apply #'concat (nreverse (cons (substring text pos) parts)))))

(defun emacs-anki-elisp-html--media-value (text at)
  "Return (END . FILENAME) for the media file value starting at AT in TEXT.

Anki's three quotings, tried in its order: a double-quoted and a
single-quoted name, each needing a `>' somewhere after its closing quote,
then an unquoted one.  The unquoted name runs to the first space or `>',
and may start with a space: Anki's expression is in `(?x)' mode, where the
space in `[^ >]' is ignored, so the class is really `[^>]' -- measured,
`<img src= x.png>' stores `  x.png '.  Nil when none of them matches."
  (let* ((len (length text))
         (char (and (< at len) (aref text at))))
    (or (and (memq char '(?\" ?'))
             (let ((closing (string-search (string char) text (1+ at))))
               (and closing (> closing (1+ at))
                    (let ((gt (string-search ">" text closing)))
                      (and gt (cons (1+ gt) (substring text (1+ at) closing)))))))
        (and char (/= char ?>)
             (let ((stop (string-match "[ >]" text (1+ at))))
               (and stop
                    (let ((gt (if (eq (aref text stop) ?>)
                                  stop
                                (string-search ">" text stop))))
                      (and gt (cons (1+ gt) (substring text at stop))))))))))

(defun emacs-anki-elisp-html--mark-read (vector from to)
  "Set VECTOR's elements from FROM through TO, clamped to its length, to t."
  (let ((end (min to (1- (length vector)))))
    (while (<= from end)
      (aset vector from t)
      (setq from (1+ from)))))

(defun emacs-anki-elisp-html--media-match (text name-end attribute failed)
  "Return (END . FILENAME) for the media tag whose name ends at NAME-END, or nil.

ATTRIBUTE is the search cache for `src=' and `data='; FAILED is a bool-vector
over TEXT's positions marking those the prefix has been read from without a
file.  What a reading from a position finds depends on nothing but that
position, so a mark made for one tag start holds for every later one, and no
position is read twice.

Anki's prefix `(?:[^>]|\"[^\"]+?\"|'[^']+?')+?' is matched by Rust in
backtracking priority order, and this follows that order: from a position,
the laziness tries the file attribute at it and at every position after it
up to the next `>' -- each an ordinary character further -- before any
quoted value, and it tries the quoted values of that stretch deepest first,
following each to the end before the one before it."
  (let ((len (length text))
        (stack nil)
        (found nil)
        (start name-end))
    (unless (aref failed start)
      (let ((pending (list start)))
        (while (and pending (not found))
          (let ((p (car pending)))
            (setq pending (cdr pending))
            (unless (aref failed p)
              ;; A new stretch: try the attribute at each position of it.
              (let* ((gt (or (string-search ">" text p) len))
                     (from p) (quotes nil))
                ;; Every reading of the file value ends at a `>'; with none
                ;; left, no attribute here can give one.
                (while (and (not found) (< gt len) (< from gt))
                  (let ((candidate (emacs-anki-elisp-html--next
                                    attribute text emacs-anki-elisp-html--media-attribute from)))
                    (if (and candidate (< (car candidate) gt))
                        (setq found (emacs-anki-elisp-html--media-value text (cdr candidate))
                              from (1+ (car candidate)))
                      (setq from gt))))
                (unless found
                  ;; Only this stretch: a search for the next quote would run
                  ;; to the end of the field from every tag start.
                  (let ((q p))
                    (while (< q gt)
                      (when (memq (aref text q) '(?\" ?'))
                        (push q quotes))
                      (setq q (1+ q))))
                  (push (list p gt quotes) stack))))
            ;; Nothing left to try in the stretch on top: follow its deepest
            ;; untried quoted value, or mark it read and go back out.
            (while (and (not found) (not pending) stack)
              (let* ((frame (car stack))
                     (q (car (nth 2 frame))))
                (if (null q)
                    (progn
                      (emacs-anki-elisp-html--mark-read failed (nth 0 frame) (nth 1 frame))
                      (setq stack (cdr stack)))
                  (setf (nth 2 frame) (cdr (nth 2 frame)))
                  (let ((closing (string-search (string (aref text q)) text (1+ q))))
                    ;; A value ending inside this stretch lands where the
                    ;; ordinary reading already went.
                    (when (and closing (> closing (1+ q)) (>= (1+ closing) (nth 1 frame))
                               (< (1+ closing) len))
                      (setq pending (list (1+ closing))))))))))))
    found))

(defun emacs-anki-elisp-html--media-to-filenames (text)
  "Return TEXT with every media tag replaced by its filename between spaces.

Anki's HTML_MEDIA_TAGS, in `(?xsi)' mode:

  <\\b(?:img|audio|video|object|source)\\b
  (?:[^>]|\"[^\"]+?\"|'[^']+?')+?
  \\b(?:src|data)\\b=
  (?:\"([^\"]+?)\"[^>]*>|'([^']+?)'[^>]*>|([^ >]+?)(?:\\x20[^>]*>|>))

Rust finds its leftmost match without backtracking; Emacs's matcher
backtracks on it, exponentially at first and cubically after, so it is read
here directly, one tag start after another -- see
`emacs-anki-elisp-html--media-match'.

Must run with `case-fold-search' t and the word syntax Rust uses."
  (let ((attribute (vector nil))
        (failed (make-bool-vector (1+ (length text)) nil))
        (parts nil) (copied 0) (pos 0))
    (while (string-match emacs-anki-elisp-html--media-start text pos)
      (let* ((start (match-beginning 0))
             (match (emacs-anki-elisp-html--media-match
                     text (match-end 0) attribute failed)))
        (if match
            (progn
              (push (substring text copied start) parts)
              (push (concat " " (cdr match) " ") parts)
              (setq copied (car match)
                    pos (car match)))
          (setq pos (1+ start)))))
    (apply #'concat (nreverse (cons (substring text copied) parts)))))

(defun emacs-anki-elisp-html-blank-p (field)
  "Return non-nil when FIELD is what Anki counts as empty.

Only ASCII whitespace and bare `<br>' or `<div>' tags, open or closed.  An
image alone, `<b></b>', `&nbsp;' and a no-break space all count as content --
measured, each earns the card that depends on the field."
  (let ((case-fold-search t))
    (and (string-match-p emacs-anki-elisp-html--empty (or field "")) t)))

(provide 'emacs-anki-elisp-html)
;;; emacs-anki-elisp-html.el ends here
