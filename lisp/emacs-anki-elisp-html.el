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

(defconst emacs-anki-elisp-html--media-file
  (concat "\\b\\(?:src\\|data\\)\\b="
          "\\(?:\"\\([^\"]+?\\)\"[^>]*>"
          "\\|'\\([^']+?\\)'[^>]*>"
          "\\|\\([^ >]+?\\)\\(?: [^>]*>\\|>\\)\\)")
  "The file attribute ending a media tag, in Anki's three quotings.")

(defconst emacs-anki-elisp-html--media-plain
  (concat emacs-anki-elisp-html--media-start "[^>]+?" emacs-anki-elisp-html--media-file)
  "Anki's HTML_MEDIA_TAGS when no quoted value holds a `>' before the file.")

(defconst emacs-anki-elisp-html--media-quoted
  (concat emacs-anki-elisp-html--media-start
          "\\(?:[^>\"']\\|\"[^\"]*\"\\|'[^']*'\\)+?"
          emacs-anki-elisp-html--media-file)
  "Anki's HTML_MEDIA_TAGS where a quoted value may hold a `>'.

Anki's own expression lets a quote be either an ordinary character or the
start of a quoted value.  Rust matches that in linear time; Emacs's matcher
backtracks exponentially on it, and a tag with many attributes and no file
hung an edit or a sync.  Two unambiguous expressions give the same answer:
Rust's lazy, leftmost-first search reaches every match that reads quotes as
ordinary characters before any that reads them as quoted values, so the
plain form is tried first and this one only when it finds nothing.  They
differ from Anki only on an unbalanced quote followed by a `>'.")

(defconst emacs-anki-elisp-html--empty
  "\\`\\(?:[\t\n\v\f\r ]\\|</?\\(?:br\\|div\\) ?/?>\\)*\\'"
  "Anki's field_is_empty: ASCII whitespace and bare `br' or `div' tags.
Rust's `[[:space:]]' is the ASCII class, so a no-break space is content.")

(defconst emacs-anki-elisp-html--word-syntax
  (let ((table (make-syntax-table)))
    (modify-syntax-entry ?_ "w" table)
    table)
  "Syntax under which `\\b' agrees with Rust's: `_' is a word character.")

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

(defun emacs-anki-elisp-html--strip-markup (text)
  "Return TEXT without comments, style and script blocks, and tags.

The same as removing every match of Anki's HTML expression,
`(?si)(<!--.*?-->)|(<style.*?>.*?</style>)|(<script.*?>.*?</script>)|(<.*?>)',
but scanned rather than matched: from each `<'
the alternatives are tried in Anki's order -- comment, style block, script
block, tag -- and once no `>' is left, no later `<' can start any of them.
Matching the expression directly rescanned the rest of the field from every
`<', which took seconds on a field of them."
  (let ((case-fold-search t)
        (parts nil)
        (pos 0)
        (done nil))
    (while (and (not done) (string-search "<" text pos))
      (let* ((at (string-search "<" text pos))
             (close (string-search ">" text at))
             (end
              (cond
               ((null close) nil)
               ((and (string-prefix-p "<!--" (substring text at (min (length text) (+ at 4))))
                     (string-search "-->" text (+ at 4)))
                (+ (string-search "-->" text (+ at 4)) 3))
               ((emacs-anki-elisp-html--block-end text at "style"))
               ((emacs-anki-elisp-html--block-end text at "script"))
               (t (1+ close)))))
        (if (null end)
            (setq done t)
          (push (substring text pos at) parts)
          (setq pos end))))
    (apply #'concat (nreverse (cons (substring text pos) parts)))))

(defun emacs-anki-elisp-html--block-end (text at name)
  "Return where the NAME block opening at AT in TEXT ends, or nil.
Anki's `<NAME.*?>.*?</NAME>': the opening runs to the first `>', and the
block to the first closing tag after it."
  (let ((case-fold-search t))
    (when (eq (string-match (concat "<" name) text at) at)
      (let* ((open-end (string-search ">" text at))
             (closing (and open-end
                           (string-match (concat "</" name ">") text (1+ open-end)))))
        (and closing (match-end 0))))))

(defun emacs-anki-elisp-html--media-to-filenames (text)
  "Return TEXT with every media tag replaced by its filename between spaces.
Must run with `case-fold-search' t and the word syntax Rust uses."
  (let ((syntax (syntax-table)))
    (with-temp-buffer
      (set-syntax-table syntax)
      (insert text)
      (goto-char (point-min))
      (while (re-search-forward emacs-anki-elisp-html--media-start nil t)
        (let ((start (match-beginning 0)))
          (goto-char start)
          (if (or (looking-at emacs-anki-elisp-html--media-plain)
                  (looking-at emacs-anki-elisp-html--media-quoted))
              (replace-match (concat " " (or (match-string 1) "")
                                     (or (match-string 2) "")
                                     (or (match-string 3) "")
                                     " ")
                             t t)
            (goto-char (1+ start)))))
      (buffer-string))))

(defun emacs-anki-elisp-html-blank-p (field)
  "Return non-nil when FIELD is what Anki counts as empty.

Only ASCII whitespace and bare `<br>' or `<div>' tags, open or closed.  An
image alone, `<b></b>', `&nbsp;' and a no-break space all count as content --
measured, each earns the card that depends on the field."
  (let ((case-fold-search t))
    (and (string-match-p emacs-anki-elisp-html--empty (or field "")) t)))

(provide 'emacs-anki-elisp-html)
;;; emacs-anki-elisp-html.el ends here
