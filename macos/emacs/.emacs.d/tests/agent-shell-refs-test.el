;;; agent-shell-refs-test.el --- Tests for agent-shell reference rendering -*- lexical-binding: t; -*-

(require 'comint)
(require 'ert)
(require 'seq)
(require 'subr-x)
(require 'agent-shell-refs)

(ert-deftest agent-shell-refs-single-sent-marker-stays-visible ()
  "One sent ref keeps its `[ref 1]:' marker visible below the pill row."
  (with-temp-buffer
    (insert (concat "<referenced-context>\n"
                    "Ref 1:\n"
                    "> What it does not do\n"
                    "</referenced-context>\n\n"
                    "\n[ref 1]:\n\n"
                    "how big would this be?"))
    (let ((raw-prompt (buffer-string))
          marker-beg)
      (goto-char (point-min))
      (search-forward "[ref 1]")
      (setq marker-beg (match-beginning 0))
      (should (agent-shell-refs--pillify-block-at (point-min)))
      ;; Overlay-only rendering must not alter what shell-maker sends.
      (should (equal raw-prompt (buffer-string)))
      ;; The pill row ends the tag line and nothing more: no hanging indent.
      (let ((tag-overlay
             (seq-find (lambda (overlay) (overlay-get overlay 'display))
                       (overlays-at (point-min)))))
        (should tag-overlay)
        (should (string-suffix-p "\n" (overlay-get tag-overlay 'display)))
        (should-not (string-suffix-p "\n   " (overlay-get tag-overlay 'display))))
      ;; The marker is not hidden by any of our overlays.
      (should-not
       (seq-some (lambda (overlay) (overlay-get overlay 'invisible))
                 (overlays-at marker-beg))))))

(ert-deftest agent-shell-refs-single-pending-marker-stays-visible ()
  "One queued ref shows the bar above the prompt and leaves its marker in place."
  (with-temp-buffer
    (let ((comint-prompt-regexp "^> ")
          (agent-shell-refs--list
           '((:type quote :text "What it does not do"))))
      (insert "> \n[ref 1]:\n\nhow big would this be?")
      (let ((raw-prompt (buffer-string)))
        (agent-shell-refs--update-input-preview)
        (should (equal raw-prompt (buffer-string)))
        (should (overlayp agent-shell-refs--preview-overlay))
        ;; A zero-width overlay at the prompt line start carrying the bar.
        (should (= 1 (overlay-start agent-shell-refs--preview-overlay)))
        (should (= 1 (overlay-end agent-shell-refs--preview-overlay)))
        (should-not (overlay-get agent-shell-refs--preview-overlay 'display))
        (should (string-suffix-p
                 "\n"
                 (overlay-get agent-shell-refs--preview-overlay 'before-string)))))))

(ert-deftest agent-shell-refs-insert-marker-refreshes-preview ()
  "Inserting the first marker refreshes the bar without swallowing the marker."
  (with-temp-buffer
    (let ((buf (current-buffer))
          (comint-prompt-regexp "^> ")
          (agent-shell-refs--list
           '((:type quote :text "What it does not do"))))
      (insert "> ")
      (cl-letf (((symbol-function 'agent-shell-refs--find-shell-buffer)
                 (lambda () buf)))
        (save-window-excursion
          (switch-to-buffer buf)
          (agent-shell-refs-insert-marker 1)
          (should (equal "> \n[ref 1]:\n\n" (buffer-string)))
          (should (overlayp agent-shell-refs--preview-overlay))
          (should (= 1 (overlay-start agent-shell-refs--preview-overlay)))
          (should (= 1 (overlay-end agent-shell-refs--preview-overlay))))))))

(defun agent-shell-refs-test--clear (prompt)
  "Run `agent-shell-refs-clear' on a buffer holding PROMPT, return its text."
  (with-temp-buffer
    (let ((buf (current-buffer))
          (comint-prompt-regexp "^> ")
          (agent-shell-refs--list
           '((:type quote :text "one") (:type quote :text "two"))))
      (insert prompt)
      (cl-letf (((symbol-function 'agent-shell-refs--find-shell-buffer)
                 (lambda () buf)))
        (agent-shell-refs-clear))
      (should-not agent-shell-refs--list)
      (buffer-string))))

(ert-deftest agent-shell-refs-clear-drops-markers-keeps-text ()
  "Clearing refs removes `[ref N]:' markers from the input, not the reply text."
  (should (equal "> reply one\n\nreply two"
                 (agent-shell-refs-test--clear
                  "> \n[ref 1]:\n\nreply one\n[ref 2]:\n\nreply two")))
  (should (equal "> intro\n\nreply"
                 (agent-shell-refs-test--clear "> intro\n[ref 1]:\n\nreply")))
  (should (equal "> see this"
                 (agent-shell-refs-test--clear "> see [ref 1] this")))
  (should (equal "> "
                 (agent-shell-refs-test--clear "> \n[ref 1]:\n\n"))))

(ert-deftest agent-shell-refs-clear-leaves-earlier-turns-alone ()
  "Markers in already-sent turns above the live prompt survive a clear."
  (should (equal "> old\n[ref 1]:\n\nsent\n> now"
                 (agent-shell-refs-test--clear
                  "> old\n[ref 1]:\n\nsent\n> now\n[ref 1]:\n\n"))))

(ert-deftest agent-shell-refs-remove-drops-its-marker-and-renumbers ()
  "Removing ref 2 of 3 deletes `[ref 2]' and turns `[ref 3]' into `[ref 2]'."
  (with-temp-buffer
    (let ((buf (current-buffer))
          (comint-prompt-regexp "^> ")
          ;; newest first, so queue order is a, b, c
          (agent-shell-refs--list
           (list '(:type quote :text "c") '(:type quote :text "b")
                 '(:type quote :text "a"))))
      (insert "> \n[ref 1]:\n\nra\n[ref 2]:\n\nrb\n[ref 3]:\n\nrc")
      (cl-letf (((symbol-function 'agent-shell-refs--find-shell-buffer)
                 (lambda () buf))
                ((symbol-function 'completing-read)
                 (lambda (_p cands &rest _)
                   (car (seq-find (lambda (c) (string-prefix-p "2:" (car c)))
                                  cands)))))
        (agent-shell-refs-remove))
      (should (equal '("c" "a")
                     (mapcar #'agent-shell-refs--ref-text agent-shell-refs--list)))
      (should (equal "> \n[ref 1]:\n\nra\n\nrb\n[ref 2]:\n\nrc"
                     (buffer-string))))))

;;; --- Hue per ref ---

(defun agent-shell-refs-test--fg (s)
  "Foreground the `face' property of string S resolves to at its first char."
  (let ((face (get-text-property 0 'face s)))
    (cond ((and (listp face) (plist-member face :foreground))
           (plist-get face :foreground))
          ((listp face)
           (seq-some (lambda (f) (and (listp f) (plist-get f :foreground))) face))
          (t (face-foreground face nil t)))))

(ert-deftest agent-shell-refs-hue-cycles-by-index ()
  "Ref N takes hue N in capture order and wraps past the palette."
  (let ((agent-shell-refs-hues '("#111111" "#222222")))
    (should (equal "#111111" (agent-shell-refs--hue 1)))
    (should (equal "#222222" (agent-shell-refs--hue 2)))
    (should (equal "#111111" (agent-shell-refs--hue 3)))))

(ert-deftest agent-shell-refs-marker-display-is-hued-icon-without-number ()
  "A reply marker shows only an icon in its ref's hue, no digit."
  (let ((agent-shell-refs-hues '("#abcdef" "#123456")))
    (with-temp-buffer
      (setq agent-shell-refs--list '("second" "first"))
      (let ((d1 (agent-shell-refs--marker-display 1))
            (d2 (agent-shell-refs--marker-display 2)))
        (should-not (string-match-p "[0-9]" d1))
        (should (string-match-p "\\` .* \\'" d1))
        (should (equal "#abcdef" (agent-shell-refs-test--fg d1)))
        (should (equal "#123456" (agent-shell-refs-test--fg d2)))))))

(ert-deftest agent-shell-refs-preview-chip-keeps-number-and-takes-hue ()
  "A queued chip keeps its `N ·' prefix but is coloured by index."
  (let ((agent-shell-refs-hues '("#abcdef" "#123456")))
    (let ((c2 (agent-shell-refs--preview-chip "hello" 2)))
      (should (string-match-p "2 · hello" c2))
      (should (equal "#123456" (agent-shell-refs-test--fg c2))))))

(ert-deftest agent-shell-refs-sent-pill-takes-hue-from-its-number ()
  "A folded sent pill parses its `N ·' prefix and colours itself by N."
  (let ((agent-shell-refs-hues '("#abcdef" "#123456")))
    (with-temp-buffer
      (insert "x")
      (let* ((ov (make-overlay 1 2))
             (p (agent-shell-refs--pill "2 · hello" ov)))
        (should (equal "#123456" (agent-shell-refs-test--fg p)))))))

(ert-deftest agent-shell-refs-selection-survives-local-nil-transient-mark-mode ()
  "An evil visual selection is still a selection when `transient-mark-mode'
is buffer-locally nil, the state a stray `(only . nil)' leaves behind."
  (with-temp-buffer
    (insert "intro\n\nRebased, pushed, and refreshed PR #82, cuh.\n\nnext\n")
    (evil-local-mode 1)
    (goto-char (point-min)) (search-forward "Rebased") (beginning-of-line)
    (let ((bol (point)) (nbol (line-beginning-position 2)))
      (evil-visual-line)
      (setq-local transient-mark-mode nil)
      (should-not (use-region-p))
      (should (equal (cons bol nbol) (agent-shell-refs--selection))))))

(ert-deftest agent-shell-refs-capture-queues-on-the-given-shell-buffer ()
  "A SHELL-BUF argument wins over the conversation the source refers to,
and an earlier SEL is used when the region is no longer active."
  (let ((picked (generate-new-buffer " *refs-picked*"))
        (default (generate-new-buffer " *refs-default*")))
    (unwind-protect
        (with-temp-buffer
          (insert "alpha\nbravo\ncharlie\n")
          (cl-letf (((symbol-function 'agent-shell-refs--find-shell-buffer)
                     (lambda () default))
                    ((symbol-function 'agent-shell-refs--update-input-preview)
                     #'ignore))
            (should-not (use-region-p))
            (agent-shell-refs-capture picked (cons 7 12)))
          (let ((refs (buffer-local-value 'agent-shell-refs--list picked)))
            (should (= 1 (length refs)))
            (should (equal "bravo" (plist-get (car refs) :text)))
            (should (= 2 (plist-get (car refs) :line))))
          (should-not (buffer-local-value 'agent-shell-refs--list default)))
      (kill-buffer picked)
      (kill-buffer default))))

(ert-deftest agent-shell-refs-capture-target-hook-takes-the-selection-first ()
  "A hook function that takes the selection stops the capture and sees GO.
An explicit SHELL-BUF or SEL means the caller already chose, so the hook is
not asked."
  (let ((picked (generate-new-buffer " *refs-picked*"))
        (asked nil))
    (unwind-protect
        (with-temp-buffer
          (insert "alpha\nbravo\n")
          (cl-letf (((symbol-function 'agent-shell-refs--find-shell-buffer)
                     (lambda () (error "Must not look for a conversation")))
                    ((symbol-function 'agent-shell-refs--update-input-preview)
                     #'ignore))
            (let ((agent-shell-refs-capture-target-functions
                   (list (lambda (go) (push go asked) t))))
              (agent-shell-refs-capture)
              (should (equal '(nil) asked))
              (should (agent-shell-refs--target-taken-p t))
              (should (equal '(t nil) asked))
              (setq asked nil)
              (agent-shell-refs-capture picked (cons 1 6))
              (should-not asked)
              (should (= 1 (length (buffer-local-value 'agent-shell-refs--list picked)))))))
      (kill-buffer picked))))

(ert-deftest agent-shell-refs-insert-marker-targets-the-given-shell-buffer ()
  "A SHELL-BUF argument puts the marker in that conversation's prompt."
  (let ((picked (generate-new-buffer " *refs-picked*")))
    (unwind-protect
        (with-temp-buffer
          (with-current-buffer picked
            (setq-local comint-prompt-regexp "^> ")
            (setq-local agent-shell-refs--list
                        '((:type quote :text "What it does not do")))
            (insert "> "))
          (cl-letf (((symbol-function 'agent-shell-refs--find-shell-buffer)
                     (lambda () (current-buffer))))
            (save-window-excursion
              (agent-shell-refs-insert-marker 1 picked)))
          (should (equal "" (buffer-string)))
          (should (equal "> \n[ref 1]:\n\n"
                         (with-current-buffer picked (buffer-string)))))
      (kill-buffer picked))))

(ert-deftest agent-shell-refs-detect-type-tells-code-output-file-text-apart ()
  "Code is `prog-mode', output is a terminal-ish mode, file is the rest
of what visits a file, text is everything else."
  (with-temp-buffer
    (should (eq 'text (agent-shell-refs--detect-type)))
    (setq buffer-file-name "/tmp/refs-test-notes.txt")
    (should (eq 'file (agent-shell-refs--detect-type)))
    (setq major-mode 'emacs-lisp-mode)
    (should (eq 'code (agent-shell-refs--detect-type)))
    (should (equal "emacs-lisp" (agent-shell-refs--buffer-lang)))
    (setq major-mode 'compilation-mode)
    (should (eq 'output (agent-shell-refs--detect-type)))
    (setq buffer-file-name nil)
    (set-buffer-modified-p nil)))

(ert-deftest agent-shell-refs-code-and-output-send-fenced ()
  "Code sends in a fence tagged with its language and path:line; output
in a bare fence; a backtick run in the text lengthens the fence."
  (should (equal (concat "Ref 1 — code from ~/a.el:12:\n"
                         "```emacs-lisp\n(foo)\n\n(bar)\n```")
                 (agent-shell-refs--format-one
                  '(:type code :text "(foo)\n\n(bar)\n" :source "~/a.el"
                    :line 12 :lang "emacs-lisp")
                  1)))
  (should (equal "Ref 2 — output from *vterm*:\n```\n$ ls\n```"
                 (agent-shell-refs--format-one
                  '(:type output :text "$ ls" :source "*vterm*" :line 3) 2)))
  (should (equal "Ref 3 — text from *scratch*:\n> hi"
                 (agent-shell-refs--format-one
                  '(:type text :text "hi" :source "*scratch*") 3)))
  (should (string-prefix-p
           "````\n"
           (agent-shell-refs--fence-block "a\n```\nb"))))

(ert-deftest agent-shell-refs-sent-block-keeps-blank-lines-inside-a-ref ()
  "A blank line inside fenced code does not split the ref into two pills,
and each pill takes its icon from the ref's type."
  (with-temp-buffer
    (insert (agent-shell-refs--format-for-send
             ;; newest first, as `agent-shell-refs--list' holds them
             '((:type quote :text "said so")
               (:type code :text "(foo)\n\n(bar)" :source "~/a.el"
                :line 1 :lang "emacs-lisp")))
            "why?")
    (let ((raw (buffer-string)))
      (should (agent-shell-refs--pillify-block-at (point-min)))
      (should (equal raw (buffer-string)))
      (let* ((row (overlay-get
                   (seq-find (lambda (ov) (overlay-get ov 'display))
                             (overlays-at (point-min)))
                   'display))
             (pills 0) (pos 0))
        (while (setq pos (text-property-any pos (length row)
                                            'agent-shell-refs-pill t row))
          (setq pills (1+ pills)
                pos (or (next-single-property-change
                         pos 'agent-shell-refs-pill row)
                        (length row))))
        (should (= 2 pills))
        (should (string-match-p "1 · (foo) (bar) ▸" row))
        (should-not (string-match-p "```" row))
        (should (string-match-p
                 (regexp-quote (substring-no-properties
                                (agent-shell-refs--type-icon 'code)))
                 row))))))

(ert-deftest agent-shell-refs-sent-type-reads-the-header ()
  (should (eq 'code (agent-shell-refs--sent-type "Ref 1 — code from a.el:1:\n```")))
  (should (eq 'output (agent-shell-refs--sent-type "Ref 1 — output from *vterm*:\n```")))
  (should (eq 'file (agent-shell-refs--sent-type "Ref 1 — from ~/n.org:4:\n> x")))
  (should (eq 'text (agent-shell-refs--sent-type "Ref 1 — text from *scratch*:\n> x")))
  (should (eq 'image (agent-shell-refs--sent-type "Ref 1 — attached image: /a.png")))
  (should (eq 'quote (agent-shell-refs--sent-type "Ref 1:\n> x"))))

(provide 'agent-shell-refs-test)
;;; agent-shell-refs-test.el ends here
