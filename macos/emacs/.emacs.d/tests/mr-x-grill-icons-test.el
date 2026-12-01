;;; mr-x-grill-icons-test.el --- Tests for mr-x-grill-icons -*- lexical-binding: t; -*-

;; No existing test covers the agent-shell cue prefixes or any marker
;; rendering (the cue table in emacs.org has none), so there is no closest
;; case to extend; these are the first.

(require 'ert)
(require 'cl-lib)
(add-to-list 'load-path (expand-file-name "../lisp" (file-name-directory
                                                     (or load-file-name
                                                         buffer-file-name))))
(require 'mr-x-grill-icons)

(defconst mr-x-grill-icons-test--round
  "Q1 · Where should the skill live?\n  Put it in ~/skills?\n  Rec: ~/skills\n")

(defmacro mr-x-grill-icons-test--with (text displayable &rest body)
  "Run BODY in a buffer holding TEXT, fontified once.
DISPLAYABLE is what `char-displayable-p' reports for every glyph."
  (declare (indent 2))
  `(with-temp-buffer
     (insert ,text)
     (cl-letf (((symbol-function 'char-displayable-p)
                (lambda (&rest _) ,displayable)))
       (mr-x/grill-icons-fontify (point-min) (point-max))
       ,@body)))

(defun mr-x-grill-icons-test--overlays ()
  "This buffer's grill overlays, in buffer order."
  (sort (seq-filter (lambda (ov) (overlay-get ov 'mr-x/grill-icon))
                    (overlays-in (point-min) (point-max)))
        (lambda (a b) (< (overlay-start a) (overlay-start b)))))

(ert-deftest mr-x-grill-icons-test-draws-both-markers ()
  "Q<n> keeps its text and gains an icon before it; Rec: is drawn as an icon."
  (mr-x-grill-icons-test--with mr-x-grill-icons-test--round t
    (pcase-let ((`(,question ,rec) (mr-x-grill-icons-test--overlays)))
      (should (equal (buffer-substring (overlay-start question) (overlay-end question))
                     "Q1"))
      (should (string-prefix-p (string #xF0625) (overlay-get question 'before-string)))
      (should-not (overlay-get question 'display))
      (should (equal (buffer-substring (overlay-start rec) (overlay-end rec))
                     "Rec:"))
      (should (equal (substring-no-properties (overlay-get rec 'display))
                     (string #xF060D))))
    ;; The buffer text itself is untouched: that is the fallback.
    (should (equal (buffer-string) mr-x-grill-icons-test--round))))

(ert-deftest mr-x-grill-icons-test-plain-when-glyph-missing ()
  "Without a displayable glyph the markers stay plain text."
  (mr-x-grill-icons-test--with mr-x-grill-icons-test--round nil
    (should-not (mr-x-grill-icons-test--overlays))))

(ert-deftest mr-x-grill-icons-test-ignores-lookalikes ()
  "Only line-start markers in the exact skill format are decorated."
  (dolist (text '("Q4 revenue was flat\n"          ; no middle dot
                  "In Q1 · we shipped\n"           ; not at line start
                  "See Rec: above\n"               ; not at line start
                  "Rec:ommended reading\n"))       ; no space after colon
    (mr-x-grill-icons-test--with text t
      (should-not (mr-x-grill-icons-test--overlays)))))

(ert-deftest mr-x-grill-icons-test-refontify-does-not-stack ()
  "Fontifying the same region twice leaves one overlay per marker."
  (mr-x-grill-icons-test--with mr-x-grill-icons-test--round t
    (mr-x/grill-icons-fontify (point-min) (point-max))
    (should (= (length (mr-x-grill-icons-test--overlays)) 2))))

(ert-deftest mr-x-grill-icons-test-mode-off-clears ()
  "Turning the mode off removes every icon."
  (with-temp-buffer
    (insert mr-x-grill-icons-test--round)
    (cl-letf (((symbol-function 'char-displayable-p) (lambda (&rest _) t)))
      (mr-x/grill-icons-mode 1)
      (mr-x/grill-icons-fontify (point-min) (point-max))
      (should (mr-x-grill-icons-test--overlays))
      (mr-x/grill-icons-mode -1)
      (should-not (mr-x-grill-icons-test--overlays)))))

(ert-deftest mr-x-grill-icons-test-after-markdown-draws-narrowed-body ()
  "The post-render hook draws icons in the narrowed body, and only there.
Closest case is `draws-both-markers'; this one covers the trigger that
streamed replies depend on, which a direct fontify call does not."
  (with-temp-buffer
    (insert "Q1 · outside the body\n")
    (let ((body-start (point)))
      (insert mr-x-grill-icons-test--round)
      (cl-letf (((symbol-function 'char-displayable-p) (lambda (&rest _) t)))
        (save-restriction
          (narrow-to-region body-start (point-max))
          ;; Mode off: the hook does nothing.
          (mr-x/grill-icons--after-markdown)
          (should-not (mr-x-grill-icons-test--overlays))
          (setq-local mr-x/grill-icons-mode t)
          (mr-x/grill-icons--after-markdown :complete t))
        (let ((ovs (mr-x-grill-icons-test--overlays)))
          (should (= (length ovs) 2))
          (should (>= (overlay-start (car ovs)) body-start)))))))

(provide 'mr-x-grill-icons-test)
;;; mr-x-grill-icons-test.el ends here
