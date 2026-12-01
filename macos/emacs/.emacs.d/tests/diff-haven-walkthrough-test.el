;;; diff-haven-walkthrough-test.el --- Agent routes through a review -*- lexical-binding: t; -*-
(require 'ert)
(require 'diff-haven-walkthrough)

(defconst diff-haven-walk-test--spec
  '(("a.el" "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n" "1\n2\nTHREE\n4\n5\n6\n7\n8\n9\n10\nELEVEN\n12\n")
    ("b.el" "x\ny\n" "x\nY\n")))

(defun diff-haven-walk-test--source ()
  (make-diff-haven-source
   :name "fake" :title "Fake" :range-label "x -> y" :recipe '(:kind fake :id "walk")
   :files (lambda () (mapcar (lambda (s) (list :path (car s) :old-path (car s) :kind 'modified)) diff-haven-walk-test--spec))
   :text (lambda (file side cb)
           (let ((s (assoc (plist-get file :path) diff-haven-walk-test--spec)))
             (funcall cb (if (eq side 'old) (nth 1 s) (nth 2 s)))))
   :origin (lambda (file start _end) (list :label (format "%s:%d" (plist-get file :path) start)))))

(defmacro diff-haven-walk-test--with (var &rest body)
  (declare (indent 1))
  `(let ((diff-haven-store-directory (file-name-as-directory (make-temp-file "diff-haven-walk" t)))
         (diff-haven-store--memory (make-hash-table :test #'equal)))
     (save-window-excursion
       (let ((,var (diff-haven-session-start (diff-haven-walk-test--source))))
         (dotimes (i (length (diff-haven-session-files ,var)))
           (diff-haven-session-load ,var i #'ignore))
         (unwind-protect (progn ,@body)
           (when diff-haven-session--current (diff-haven-session-quit))
           (delete-directory diff-haven-store-directory t))))))

(defconst diff-haven-walk-test--steps
  '((:path "a.el" :line-start 3 :line-end 3 :title "Three" :body "Why three.")
    (:path "b.el" :line-start 2 :title "Y")
    (:path "a.el" :line-start 11 :title "Eleven" :question "Is eleven right?")))

(ert-deftest diff-haven-walkthrough-start-validates-and-goes-to-step-1 ()
  (diff-haven-walk-test--with s
    (should (equal (diff-haven-walkthrough-start diff-haven-walk-test--steps) "ok 3 of 3 steps"))
    (should (= (plist-get (diff-haven-session-walkthrough s) :index) 0))
    (should (equal (plist-get (diff-haven-session-file s) :path) "a.el"))
    (should (eq (plist-get (aref (plist-get (diff-haven-session-walkthrough s) :steps) 1) :side) 'new))))

(ert-deftest diff-haven-walkthrough-partial-route ()
  (diff-haven-walk-test--with s
    (let ((report (diff-haven-walkthrough-start
                   (append diff-haven-walk-test--steps
                           '((:path "a.el" :line-start 7 :title "Unchanged line")
                             (:path "zzz.el" :line-start 1 :title "Missing"))))))
      (should (string-prefix-p "ok 3 of 5 steps" report))
      (should (string-match-p "step 4: a.el:7-7 (new) is not in a hunk (nearest hunk 3-3)" report))
      (should (string-match-p "step 5: zzz.el is not in this review" report)))))

(ert-deftest diff-haven-walkthrough-rejects-empty-route ()
  (diff-haven-walk-test--with _s
    (should (string-prefix-p "error: no valid steps"
                             (diff-haven-walkthrough-start '((:path "a.el" :title "no line")))))))

(ert-deftest diff-haven-walkthrough-body-and-question-must-be-text ()
  ;; JSON can hand over a number or an array; the card needs strings.
  (diff-haven-walk-test--with _s
    (let ((report (diff-haven-walkthrough-start
                   '((:path "a.el" :line-start 3 :title "Three" :body 42)
                     (:path "b.el" :line-start 2 :title "Y" :question ("a" "b"))
                     (:path "a.el" :line-start 11 :title "Eleven" :body "Fine." :question nil)))))
      (should (string-prefix-p "ok 1 of 3 steps" report))
      (should (string-match-p "^step 1: body/question must be text$" report))
      (should (string-match-p "^step 2: body/question must be text$" report)))))

(ert-deftest diff-haven-walkthrough-navigation-crosses-files ()
  (diff-haven-walk-test--with s
    (diff-haven-walkthrough-start diff-haven-walk-test--steps)
    (diff-haven-walkthrough-next)
    (should (equal (plist-get (diff-haven-session-file s) :path) "b.el"))
    (diff-haven-walkthrough-next)
    (should (equal (plist-get (diff-haven-session-file s) :path) "a.el"))
    (should (= (diff-haven-session-hunk s) 1))
    (should-error (diff-haven-walkthrough-next) :type 'user-error)
    (diff-haven-walkthrough-goto 1)
    (should (= (plist-get (diff-haven-session-walkthrough s) :index) 0))
    (diff-haven-walkthrough-quit)
    (should-not (diff-haven-session-walkthrough s))))

(ert-deftest diff-haven-walkthrough-start-file-reads-json ()
  (diff-haven-walk-test--with s
    (let ((file (make-temp-file "walk" nil ".json"
                                "{\"steps\":[{\"path\":\"a.el\",\"side\":\"new\",\"line_start\":3,\"line_end\":3,\"title\":\"It's three\",\"body\":\"Apostrophes are fine.\"}]}")))
      (unwind-protect
          (progn
            (should (equal (diff-haven-walkthrough-start-file file) "ok 1 of 1 steps"))
            (should (equal (plist-get (aref (plist-get (diff-haven-session-walkthrough s) :steps) 0) :title)
                           "It's three")))
        (delete-file file)))))

(ert-deftest diff-haven-walkthrough-start-file-reports-bad-json ()
  (diff-haven-walk-test--with _s
    (let ((file (make-temp-file "walk" nil ".json" "{\"steps\": [")))
      (unwind-protect
          (should (string-prefix-p "error: invalid route file" (diff-haven-walkthrough-start-file file)))
        (delete-file file)))))

(ert-deftest diff-haven-walkthrough-survives-pause-and-resume ()
  (diff-haven-walk-test--with s
    (diff-haven-panel-open s)
    (diff-haven-walkthrough-start diff-haven-walk-test--steps)
    (diff-haven-walkthrough-next)
    (diff-haven-session-pause)
    (let ((r (diff-haven-session-resume)))
      (should (= (plist-get (diff-haven-session-walkthrough r) :index) 1))
      (should (equal (plist-get (diff-haven-session-file r) :path) "b.el")))))

(ert-deftest diff-haven-walkthrough-retry-while-loading ()
  (let ((diff-haven-store-directory (file-name-as-directory (make-temp-file "diff-haven-walk" t)))
        (diff-haven-store--memory (make-hash-table :test #'equal))
        pending)
    (save-window-excursion
      (let* ((src (diff-haven-walk-test--source)))
        (setf (diff-haven-source-text src)
              (let ((sync (diff-haven-source-text src)))
                (lambda (file side cb)
                  (if (equal (plist-get file :path) "b.el") (push (list file side cb) pending)
                    (funcall sync file side cb)))))
        (diff-haven-session-start src)
        (unwind-protect
            (should (string-prefix-p "retry: loading b.el"
                                     (diff-haven-walkthrough-start diff-haven-walk-test--steps)))
          (diff-haven-session-quit))))))

(defun diff-haven-walk-test--overlays (buffer kind)
  (with-current-buffer buffer
    (seq-filter (lambda (o) (eq (overlay-get o 'diff-haven-walk-kind) kind))
                (overlays-in (point-min) (point-max)))))

(ert-deftest diff-haven-walkthrough-card-draws-inline-code-without-backticks ()
  ;; Agents write `code' in step text; the card shows the code face, not
  ;; the backticks.  A lone backtick and other Markdown stay literal.
  (let ((s (diff-haven-walkthrough--mark-code "call `sync()` on ``a `b` c``, not **x** or a ` alone")))
    (should (equal (substring-no-properties s) "call sync() on a `b` c, not x or a ` alone"))
    (should (eq (get-text-property 5 'face s) 'diff-haven-walk-code))
    (should (eq (get-text-property 15 'face s) 'diff-haven-walk-code))
    (should-not (get-text-property 0 'face s)))
  ;; With a mode, the span carries syntax faces over the plain chip.
  (let* ((s (diff-haven-walkthrough--mark-code "see `(defun f ())`" 'emacs-lisp-mode))
         (at (lambda (ch) (get-text-property (string-match ch (substring-no-properties s)) 'face s))))
    (should (member 'font-lock-keyword-face (ensure-list (funcall at "defun"))))
    (should (member 'diff-haven-walk-code-plain (ensure-list (funcall at "defun"))))
    (should (equal (funcall at "see") nil)))
  ;; Bold, italic and links render; snake_case outside backticks does not.
  (let ((s (diff-haven-walkthrough--mark-code "**b** *i* _u_ [t](https://x) claim_discovery hands")))
    (should (equal (substring-no-properties s) "b i u t claim_discovery hands"))
    (should (eq (get-text-property 0 'face s) 'diff-haven-walk-bold))
    (should (eq (get-text-property 2 'face s) 'diff-haven-walk-italic))
    (should (eq (get-text-property 4 'face s) 'diff-haven-walk-italic))
    (should (eq (get-text-property 6 'face s) 'diff-haven-walk-link))
    (should (equal (get-text-property 6 'help-echo s) "https://x")))
  ;; Markup inside a code span is left alone.
  (should (equal (substring-no-properties (diff-haven-walkthrough--mark-code "`a **b** c`")) "a **b** c"))
  ;; A single name stays an orange chip even with a mode.
  (should (eq (get-text-property 0 'face (diff-haven-walkthrough--mark-code "`defun`" 'emacs-lisp-mode))
              'diff-haven-walk-code))
  (should (eq (diff-haven-walkthrough--mode-for "x/many-hunks.el") 'emacs-lisp-mode))
  (should (eq (diff-haven-walkthrough--mode-for-language "elisp") 'emacs-lisp-mode))
  (should-not (diff-haven-walkthrough--mode-for-language "no-such-language"))
  ;; Filled lines keep the span's face under the body face.
  (let* ((card (diff-haven-walkthrough--card '(:title "T" :body "a `b` c") 1 1 80))
         (pos (string-match "b" card)))
    (should (equal (get-text-property pos 'face card) '(diff-haven-walk-code diff-haven-walk-body diff-haven-walk-card)))))

(ert-deftest diff-haven-walkthrough-card-keeps-lists-and-fences ()
  ;; A fill used to collapse list items and fenced code into one paragraph.
  (let* ((styled #'diff-haven-walkthrough--mark-code)
         (lines (diff-haven-walkthrough--body-lines
                 "Two things:\n- claim with `claim` and some more words to wrap past the width\n- save\n\n```python\ndef f():\n    pass\n```\nthen prose."
                 30 styled))
         (plain (mapcar #'substring-no-properties lines)))
    (should (equal (seq-take plain 4)
                   '("Two things:" "- claim with claim and some" "  more words to wrap past the" "  width")))
    (should (equal (nth 4 plain) "- save"))
    (should (string-prefix-p "  python" (nth 5 plain)))
    (should (string-prefix-p "  def f():" (nth 6 plain)))
    (should (string-prefix-p "      pass" (nth 7 plain)))
    (should (member 'diff-haven-walk-code-block (ensure-list (get-text-property 3 'face (nth 6 lines)))))
    (should (member 'font-lock-keyword-face (ensure-list (get-text-property 3 'face (nth 6 lines)))))
    (should (equal (car (last plain)) "then prose."))))

(ert-deftest diff-haven-walkthrough-card-lays-long-code-spans-out-as-blocks ()
  ;; A whole expression in backticks is a block, pretty-printed in a Lisp,
  ;; with the prose around it on its own lines.
  (let* ((lines (diff-haven-walkthrough--body-lines
                 "Only `(defun fixture-fn-40 (x) \"Return X scaled by 40.\" (let ((factor 40)) (* x factor)))` changed, nothing else."
                 60 #'diff-haven-walkthrough--mark-code 'emacs-lisp-mode))
         (plain (mapcar (lambda (l) (string-trim-right (substring-no-properties l))) lines)))
    (should (equal (car plain) "Only"))
    (should (equal (nth 1 plain) "  (defun fixture-fn-40 (x)"))
    (should (member 'diff-haven-walk-code-block (ensure-list (get-text-property 3 'face (nth 1 lines)))))
    (should (equal (car (last plain)) "changed, nothing else."))
    ;; Short spans stay inline.
    (should (= 1 (length (diff-haven-walkthrough--body-lines "a `(* x factor)` b" 60
                                                         #'diff-haven-walkthrough--mark-code 'emacs-lisp-mode))))))

(defun diff-haven-walk-test--cards (buffer)
  "How many walkthrough cards BUFFER's text holds."
  (with-current-buffer buffer
    (let ((text (buffer-string)) (n 0) (at 0))
      (while (setq at (string-search "AGENT WALKTHROUGH" text at))
        (cl-incf n) (cl-incf at))
      n)))

(defun diff-haven-walk-test--card-at (buffer row)
  "Non-nil when the card starts ROW's block in BUFFER."
  (with-current-buffer buffer
    (save-excursion (goto-char (diff-haven-session--row-position buffer row))
                    ;; The card opens with a padding row, then its header.
                    (looking-at-p ".*\n.*AGENT WALKTHROUGH"))))

(defun diff-haven-walk-test--lines (buffer)
  (with-current-buffer buffer (count-lines (point-min) (point-max))))

(ert-deftest diff-haven-walkthrough-card-is-text-with-filler-marks-and-dim ()
  (diff-haven-walk-test--with s
    (diff-haven-walkthrough-start diff-haven-walk-test--steps)
    (let* ((new (diff-haven-session-new-buffer s)) (old (diff-haven-session-old-buffer s))
           ;; Step 1 is a.el line 3: row 2.
           (card (diff-haven-session--row-position new 2))
           (source (diff-haven-session--source-position new 2)))
      ;; Real text in the pane, not an overlay's before-string.
      (should (= (diff-haven-walk-test--cards new) 1))
      (should (= (diff-haven-walk-test--cards old) 0))
      (should (diff-haven-walk-test--card-at new 2))
      (with-current-buffer new
        (should (string-match-p "1/3  Three" (buffer-string)))
        (should (string-match-p "Why three\\." (buffer-string)))
        (should (get-text-property card 'diff-haven-extra)))
      (should-not (diff-haven-walk-test--overlays new 'card))
      (should-not (diff-haven-walk-test--overlays old 'filler))
      ;; The old pane holds as many filler lines, so the step stays level.
      (with-current-buffer old
        (should (get-text-property (diff-haven-session--row-position old 2) 'diff-haven-extra)))
      (should (= (with-current-buffer new (line-number-at-pos source))
                 (with-current-buffer old (line-number-at-pos (diff-haven-session--source-position old 2)))))
      (should (= (diff-haven-walk-test--lines new) (diff-haven-walk-test--lines old)))
      ;; Marks and dimming still draw, and neither touches the card.
      (should (diff-haven-walk-test--overlays new 'mark))
      (should (diff-haven-walk-test--overlays new 'dim))
      (dolist (o (append (diff-haven-walk-test--overlays new 'dim) (diff-haven-walk-test--overlays new 'mark)))
        (should (or (<= (overlay-end o) card) (>= (overlay-start o) source)))))))

(ert-deftest diff-haven-walkthrough-card-text-can-be-selected ()
  (diff-haven-walk-test--with s
    (diff-haven-walkthrough-start diff-haven-walk-test--steps)
    (let* ((new (diff-haven-session-new-buffer s))
           (card (diff-haven-session--row-position new 2))
           (source (diff-haven-session--source-position new 2)))
      (with-selected-window (get-buffer-window new t)
        ;; Point can sit on the card, which belongs to the step's row.
        (goto-char card)
        (search-forward "Why")
        (should (eq (diff-haven-session--row-at (point)) 2))
        ;; Part of it, as `v' selects it for Quick Ask: its text, no diff.
        (let ((selection (diff-haven-session-pane-selection (match-beginning 0) (line-end-position))))
          (should (equal (plist-get selection :text) "Why three."))
          (should-not (plist-get selection :diff))
          (should (= (plist-get selection :start) 3)))
        ;; The whole card, without its rail.
        (should (string-prefix-p "◆ AGENT WALKTHROUGH\n1/3  Three\nWhy three."
                                 (plist-get (diff-haven-session-pane-selection card (1- source)) :text)))))))

(ert-deftest diff-haven-walkthrough-navigation-puts-point-on-the-step-below-its-card ()
  (diff-haven-walk-test--with s
    (diff-haven-walkthrough-start diff-haven-walk-test--steps)
    (let* ((new (diff-haven-session-new-buffer s)) (w (get-buffer-window new t)))
      (should (= (with-current-buffer new
                   (save-excursion (goto-char (window-point w)) (line-beginning-position)))
                 (diff-haven-session--source-position new 2)))
      (should (<= (window-start w) (diff-haven-session--row-position new 2))))))

(ert-deftest diff-haven-walkthrough-card-follows-the-step-and-goes-on-quit ()
  (diff-haven-walk-test--with s
    (diff-haven-walkthrough-start diff-haven-walk-test--steps)
    (diff-haven-walkthrough-next)
    ;; Step 2 is b.el line 2: row 1.
    (let ((new (diff-haven-session-new-buffer s)))
      (should (= (diff-haven-walk-test--cards new) 1))
      (should (diff-haven-walk-test--card-at new 1))
      (with-current-buffer new
        (should (string-match-p "2/3  Y" (buffer-string)))
        (should-not (string-match-p "1/3" (buffer-string)))))
    (diff-haven-walkthrough-next)
    ;; Step 3 is a.el line 11: row 10.
    (should (diff-haven-walk-test--card-at (diff-haven-session-new-buffer s) 10))
    ;; Another step in the same file moves the one card.
    (diff-haven-walkthrough-goto 1)
    (let ((new (diff-haven-session-new-buffer s)))
      (should (= (diff-haven-walk-test--cards new) 1))
      (should (diff-haven-walk-test--card-at new 2))
      (should-not (diff-haven-walk-test--card-at new 10)))
    (diff-haven-walkthrough-quit)
    (dolist (b (list (diff-haven-session-new-buffer s) (diff-haven-session-old-buffer s)))
      (should (= (diff-haven-walk-test--cards b) 0))
      (with-current-buffer b
        (should-not (text-property-any (point-min) (point-max) 'diff-haven-extra t))))
    (should (= (diff-haven-walk-test--lines (diff-haven-session-new-buffer s))
               (diff-haven-walk-test--lines (diff-haven-session-old-buffer s))))))

(ert-deftest diff-haven-walkthrough-render-survives-relayout ()
  (diff-haven-walk-test--with s
    (diff-haven-walkthrough-start diff-haven-walk-test--steps)
    (dolist (b (list (diff-haven-session-new-buffer s) (diff-haven-session-old-buffer s)))
      (with-current-buffer b (setq diff-haven-pane--layout nil)))
    (diff-haven-session--ensure-layout s)
    (should (= (diff-haven-walk-test--cards (diff-haven-session-new-buffer s)) 1))
    (should (diff-haven-walk-test--card-at (diff-haven-session-new-buffer s) 2))
    (should (= (diff-haven-walk-test--lines (diff-haven-session-new-buffer s))
               (diff-haven-walk-test--lines (diff-haven-session-old-buffer s))))))

(ert-deftest diff-haven-walkthrough-dim-applies-on-the-next-render ()
  (diff-haven-walk-test--with s
    (diff-haven-walkthrough-start diff-haven-walk-test--steps)
    (should (diff-haven-walk-test--overlays (diff-haven-session-new-buffer s) 'dim))
    (let ((diff-haven-walkthrough-dim nil))
      (funcall diff-haven-walkthrough-render-function s)
      (should-not (diff-haven-walk-test--overlays (diff-haven-session-new-buffer s) 'dim))
      (should (= (diff-haven-walk-test--cards (diff-haven-session-new-buffer s)) 1)))))

(defun diff-haven-walk-test--top (buffer)
  "The row at the top of BUFFER's window."
  (with-current-buffer buffer (diff-haven-session--row-at (window-start (get-buffer-window buffer t)))))

(defun diff-haven-walk-test--scroll (buffer row)
  (let ((w (get-buffer-window buffer t)))
    (set-window-start w (diff-haven-session--row-position buffer row))
    (set-window-point w (diff-haven-session--row-position buffer row))))

(ert-deftest diff-haven-walkthrough-relayout-does-not-scroll ()
  ;; Every relayout (a resize, zw, zh/zl in scroll mode) redraws the step;
  ;; it must not snap the panes back to it.
  (diff-haven-walk-test--with s
    (diff-haven-walkthrough-start diff-haven-walk-test--steps)
    (let ((new (diff-haven-session-new-buffer s)) (old (diff-haven-session-old-buffer s)))
      (diff-haven-walk-test--scroll new 8)
      (diff-haven-walk-test--scroll old 8)
      (dolist (b (list new old)) (with-current-buffer b (setq diff-haven-pane--layout '(stale 0 0))))
      (diff-haven-session--ensure-layout s)
      (should (= (diff-haven-walk-test--top new) 8))
      (should (= (diff-haven-walk-test--cards new) 1))
      ;; Explicit navigation still scrolls to the step.
      (diff-haven-walkthrough-goto 3)
      (should (= (diff-haven-walk-test--top (diff-haven-session-new-buffer s)) 8))
      (diff-haven-walkthrough-goto 1)
      (should (= (diff-haven-walk-test--top (diff-haven-session-new-buffer s)) 0)))))

(ert-deftest diff-haven-walkthrough-resume-keeps-saved-file ()
  ;; Paused on another file than the step's: resume shows the saved file
  ;; and keeps the walkthrough where it was.
  (diff-haven-walk-test--with s
    (diff-haven-panel-open s)
    (diff-haven-walkthrough-start diff-haven-walk-test--steps)
    (diff-haven-session-show 1)
    (diff-haven-session-pause)
    (let ((r (diff-haven-session-resume)))
      (should (equal (plist-get (diff-haven-session-file r) :path) "b.el"))
      (should (= (plist-get (diff-haven-session-walkthrough r) :index) 0)))))

(ert-deftest diff-haven-walkthrough-resume-keeps-saved-scroll ()
  (diff-haven-walk-test--with s
    (diff-haven-panel-open s)
    (diff-haven-walkthrough-start diff-haven-walk-test--steps)
    (diff-haven-walk-test--scroll (diff-haven-session-new-buffer s) 8)
    (diff-haven-walk-test--scroll (diff-haven-session-old-buffer s) 8)
    (diff-haven-session-pause)
    (let* ((r (diff-haven-session-resume)) (new (diff-haven-session-new-buffer r)))
      (should (= (diff-haven-walk-test--top new) 8))
      (should (= (diff-haven-walk-test--cards new) 1)))))

(ert-deftest diff-haven-walkthrough-quit-clears-overlays ()
  (diff-haven-walk-test--with s
    (diff-haven-walkthrough-start diff-haven-walk-test--steps)
    (diff-haven-walkthrough-quit)
    (dolist (b (list (diff-haven-session-new-buffer s) (diff-haven-session-old-buffer s)))
      (with-current-buffer b
        (should-not (seq-find (lambda (o) (overlay-get o 'diff-haven-walk)) (overlays-in (point-min) (point-max))))))))

(ert-deftest diff-haven-walkthrough-question-and-no-dim-option ()
  (diff-haven-walk-test--with s
    (let ((diff-haven-walkthrough-dim nil))
      (diff-haven-walkthrough-start diff-haven-walk-test--steps)
      (diff-haven-walkthrough-goto 3)
      (with-current-buffer (diff-haven-session-new-buffer s)
        (should (string-match-p "\\? Is eleven right\\?" (buffer-string))))
      (should-not (diff-haven-walk-test--overlays (diff-haven-session-new-buffer s) 'dim)))))

(ert-deftest diff-haven-walkthrough-panel-section-lists-steps ()
  (diff-haven-walk-test--with s
    (diff-haven-panel-open s)
    (diff-haven-walkthrough-start diff-haven-walk-test--steps)
    (diff-haven-walkthrough-next)
    (with-current-buffer (diff-haven-session-panel s)
      (let ((text (buffer-string)))
        (should (string-match-p "◆ WALKTHROUGH" text))
        (should (string-match-p "2 of 3" text))
        (should (string-match-p "● *1 *Three" text))
        (should (string-match-p "❯ *2 *Y" text))
        (should (string-match-p "○ *3 *Eleven" text)))
      (goto-char (text-property-any (point-min) (point-max) 'diff-haven-walk-step 2))
      (diff-haven-panel-visit)
      (should (= (plist-get (diff-haven-session-walkthrough s) :index) 2)))))

(ert-deftest diff-haven-walkthrough-panel-shows-planning-status ()
  (diff-haven-walk-test--with s
    (diff-haven-panel-open s)
    (setf (diff-haven-session-walkthrough s) '(:status planning))
    (diff-haven-session--notify s)
    (with-current-buffer (diff-haven-session-panel s)
      (should (string-match-p "Planning route" (buffer-string))))))

(ert-deftest diff-haven-walkthrough-bar-shows-position ()
  (diff-haven-walk-test--with s
    (diff-haven-walkthrough-start diff-haven-walk-test--steps)
    (should (string-match-p "WALK 1/3" (diff-haven-panel--bar-text s 200)))))

(ert-deftest diff-haven-walkthrough-card-has-half-height-padding ()
  ;; The card breathes: a half-height blank row above the header and
  ;; below the last line, both card-coloured and chrome.
  (let* ((card (diff-haven-walkthrough--card '(:title "T" :body "B" :question "Q") 1 2 80))
         (lines (split-string card "\n")))
    ;; The padding row is a half-height rail cell and a short line.
    (should (equal (get-text-property 0 'display card) '(space :width 1 :height 0.5)))
    (should (equal (get-text-property (length (car lines)) 'diff-haven-extra-height card) 0.5))
    (should (string-match-p "AGENT WALKTHROUGH" (nth 1 lines)))
    (should (equal (get-text-property (1- (length card)) 'diff-haven-extra-height card) 0.5))
    (should (memq 'diff-haven-walk-card (ensure-list (get-text-property 0 'face card))))
    (should (string-match-p "? Q" (nth (- (length lines) 3) lines)))))

(provide 'diff-haven-walkthrough-test)
