;;; emacs-anki-io-builtin-test.el --- Built-in Image Occlusion contract -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: AGPL-3.0-or-later

;;; Commentary:
;; Contract: docs/requirements/2026-09-13-verified-defect-repairs.allium (D1, D2)
;;
;; Anki's built-in Image Occlusion stores mask geometry normalised to 0..1 and
;; signals "hide all but the asked mask" with the key `oi=1', omitting the key
;; entirely for "hide only the asked mask".  These tests pin both conventions
;; against Anki's own encoder (ts/routes/image-occlusion/shapes/to-cloze.ts and
;; the bundled reviewer.js helpers Xt/$t/Kt/Jt).

;;; Code:

(require 'ert)
(let ((root (file-name-directory (directory-file-name
                                  (file-name-directory
                                   (or load-file-name (buffer-file-name)))))))
  (when (and root (file-directory-p (expand-file-name "lisp" root)))
    (add-to-list 'load-path (expand-file-name "lisp" root))))
(require 'emacs-anki)
(require 'emacs-anki-image-occlusion)

;;; D1 — coordinate space

(ert-deftest emacs-anki-io-builtin-test-denormalises-with-dimensions ()
  "Normalised coordinates become absolute pixels when dimensions are known."
  (let* ((cloze (concat "{{c1::image-occlusion:rect:left=0.25:top=0.5"
                        ":width=0.5:height=0.25:oi=1}}"))
         (result (emacs-anki-io--parse-builtin-cloze cloze 800 600))
         (mask (car (plist-get result :masks))))
    (should (eq (plist-get result :coords) 'pixels))
    (should (= (plist-get mask :x) 200))
    (should (= (plist-get mask :y) 300))
    (should (= (plist-get mask :width) 400))
    (should (= (plist-get mask :height) 150))))

(ert-deftest emacs-anki-io-builtin-test-declares-normalised-without-dimensions ()
  "Without dimensions the parser says so rather than passing values off as pixels."
  (let* ((cloze "{{c1::image-occlusion:rect:left=0.25:top=0.5:width=0.5:height=0.25:oi=1}}")
         (result (emacs-anki-io--parse-builtin-cloze cloze)))
    (should (eq (plist-get result :coords) 'normalized))))

(ert-deftest emacs-anki-io-builtin-test-geometry-round-trips ()
  "Generate then parse with the same dimensions recovers the original geometry."
  (let* ((w 1024) (h 768)
         (masks (list (list :type 'rect :ordinal 1 :x 100 :y 200 :width 300 :height 120)
                      (list :type 'rect :ordinal 2 :x 512 :y 64 :width 200 :height 400)))
         (cloze (emacs-anki-io--generate-builtin-cloze masks "ao" w h))
         (back (plist-get (emacs-anki-io--parse-builtin-cloze cloze w h) :masks)))
    (should (= (length back) 2))
    (cl-loop for orig in masks
             for got in back
             do (dolist (key '(:x :y :width :height))
                  (should (<= (abs (- (plist-get orig key) (plist-get got key))) 1))))))

(ert-deftest emacs-anki-io-builtin-test-ellipse-denormalises ()
  "Ellipse bounding boxes are denormalised before centre/radius conversion."
  (let* ((cloze "{{c1::image-occlusion:ellipse:left=0.25:top=0.25:width=0.5:height=0.5:oi=1}}")
         (mask (car (plist-get (emacs-anki-io--parse-builtin-cloze cloze 800 600) :masks))))
    (should (eq (plist-get mask :type) 'ellipse))
    (should (= (plist-get mask :cx) 400.0))
    (should (= (plist-get mask :cy) 300.0))
    (should (= (plist-get mask :rx) 200.0))
    (should (= (plist-get mask :ry) 150.0))))

;;; D2 — mode encoding

(ert-deftest emacs-anki-io-builtin-test-hide-all-carries-oi ()
  "Hide-all (ao) marks every shape with oi=1, as Anki's encoder does."
  (let* ((masks (list (list :type 'rect :ordinal 1 :x 10 :y 10 :width 50 :height 50)
                      (list :type 'rect :ordinal 2 :x 70 :y 10 :width 50 :height 50)))
         (cloze (emacs-anki-io--generate-builtin-cloze masks "ao" 800 600)))
    (should (= 2 (cl-count "oi=1" (split-string cloze "}}" t)
                           :test (lambda (needle s) (string-match-p needle s)))))))

(ert-deftest emacs-anki-io-builtin-test-hide-one-omits-oi ()
  "Hide-one (oa) omits the oi key entirely; Anki never writes oi=0."
  (let* ((masks (list (list :type 'rect :ordinal 1 :x 10 :y 10 :width 50 :height 50)))
         (cloze (emacs-anki-io--generate-builtin-cloze masks "oa" 800 600)))
    (should-not (string-match-p "oi=" cloze))))

(ert-deftest emacs-anki-io-builtin-test-emits-no-unknown-keys ()
  "`hideinactive' is not a key Anki defines and must never be emitted."
  (let* ((masks (list (list :type 'rect :ordinal 1 :x 10 :y 10 :width 50 :height 50))))
    (dolist (mode '("ao" "oa"))
      (should-not (string-match-p
                   "hideinactive"
                   (emacs-anki-io--generate-builtin-cloze masks mode 800 600))))))

(ert-deftest emacs-anki-io-builtin-test-mode-round-trips ()
  "A generated note parses back to the mode it was generated in."
  (let ((masks (list (list :type 'rect :ordinal 1 :x 10 :y 10 :width 50 :height 50))))
    (dolist (mode '("ao" "oa"))
      (let ((cloze (emacs-anki-io--generate-builtin-cloze masks mode 800 600)))
        (should (equal mode
                       (plist-get (emacs-anki-io--parse-builtin-cloze cloze 800 600)
                                  :mode)))))))

(ert-deftest emacs-anki-io-builtin-test-reads-legacy-emacs-anki-mode ()
  "Notes written by earlier emacs-anki are still read as the mode they meant.
Earlier versions emitted `oi=1' unconditionally and marked hide-one with
`hideinactive=0', a key Anki itself never writes.  Going by `oi' alone would
silently turn every such note into hide-all."
  (should (equal "oa"
                 (plist-get (emacs-anki-io--parse-builtin-cloze
                             (concat "{{c1::image-occlusion:rect:left=.1:top=.1"
                                     ":width=.2:height=.2:oi=1:hideinactive=0}}"))
                            :mode)))
  (should (equal "ao"
                 (plist-get (emacs-anki-io--parse-builtin-cloze
                             (concat "{{c1::image-occlusion:rect:left=.1:top=.1"
                                     ":width=.2:height=.2:oi=1}}"))
                            :mode))))

(ert-deftest emacs-anki-io-builtin-test-reads-anki-authored-mode ()
  "Anki-authored notes: oi=1 means hide-all, a missing oi key means hide-one."
  (should (equal "ao"
                 (plist-get (emacs-anki-io--parse-builtin-cloze
                             "{{c1::image-occlusion:rect:left=.1:top=.1:width=.2:height=.2:oi=1}}")
                            :mode)))
  (should (equal "oa"
                 (plist-get (emacs-anki-io--parse-builtin-cloze
                             "{{c1::image-occlusion:rect:left=.1:top=.1:width=.2:height=.2}}")
                            :mode))))

(provide 'emacs-anki-io-builtin-test)
;;; emacs-anki-io-builtin-test.el ends here
