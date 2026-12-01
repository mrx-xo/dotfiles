;;; diff-haven-walkthrough.el --- A guided route through a review -*- lexical-binding: t; -*-
;;; Commentary:
;; An agent sends an ordered route of steps, each pointing at lines of the
;; diff.  The session keeps the route, so pausing keeps your place in it.
;; Validation errors go back to the caller as text, never silently.
;;; Code:
(require 'cl-lib)
(require 'subr-x)
(require 'seq)
(require 'json)
(require 'diff-haven-session)
(require 'diff-haven-store)
(require 'diff-haven-panel)

(defvar diff-haven-walkthrough-render-function #'ignore
  "Called with the session to draw the current step.  Set by the renderer.
It lays the panes out again when the step's card changed, and draws; it
never scrolls, so redrawing keeps the panes where the user left them.
Navigation scrolls to the step itself.")

(defvar diff-haven-walkthrough-open-functions nil
  "Alist of (KIND . FUNCTION) that open a review for a TARGET recipe.
FUNCTION returns the session, or nil when the review opens asynchronously.")

(defun diff-haven-walkthrough--file-index (session path)
  (cl-position path (diff-haven-session-files session) :key (lambda (f) (plist-get f :path)) :test #'equal))

(defun diff-haven-walkthrough--rows (file side start end)
  "Rows of FILE whose SIDE line number lies in START..END."
  (let ((key (if (eq side 'old) :old-no :new-no)) (i -1) out)
    (dolist (row (plist-get file :rows))
      (cl-incf i)
      (let ((no (plist-get row key)))
        (when (and no (<= start no end)) (push i out))))
    (nreverse out)))

(defun diff-haven-walkthrough--hunk-of (file rows)
  "Index of the first hunk of FILE containing one of ROWS, or nil."
  (cl-position-if (lambda (h) (seq-some (lambda (r) (<= (plist-get h :start) r (plist-get h :end))) rows))
                  (plist-get file :hunks)))

(defun diff-haven-walkthrough--nearest (file side line)
  "\" (nearest hunk A-B)\" for the SIDE hunk closest to LINE, or \"\"."
  (let* ((start (if (eq side 'old) :old-start :new-start))
         (count (if (eq side 'old) :old-count :new-count))
         (best (car (sort (copy-sequence (plist-get file :hunks))
                          (lambda (a b) (< (abs (- (plist-get a start) line))
                                           (abs (- (plist-get b start) line))))))))
    (if best
        (format " (nearest hunk %d-%d)" (plist-get best start)
                (+ (plist-get best start) (max 0 (1- (plist-get best count)))))
      "")))

(defun diff-haven-walkthrough--normalize (step)
  (let ((start (plist-get step :line-start)))
    (list :path (plist-get step :path)
          :side (or (plist-get step :side) 'new)
          :line-start start
          :line-end (or (plist-get step :line-end) start)
          :title (plist-get step :title)
          :body (plist-get step :body)
          :question (plist-get step :question)
          :children nil)))

(defun diff-haven-walkthrough--check (session step n)
  "Nil when STEP, number N, is valid in SESSION; :loading; or an error string."
  (let* ((step (diff-haven-walkthrough--normalize step))
         (path (plist-get step :path)) (side (plist-get step :side))
         (start (plist-get step :line-start)) (end (plist-get step :line-end)))
    (cond
     ((not (and (stringp path) (integerp start) (integerp end) (stringp (plist-get step :title))))
      (format "step %d: needs :path, :line-start and :title" n))
     ((not (memq side '(old new))) (format "step %d: :side must be old or new" n))
     ((not (and (string-or-null-p (plist-get step :body)) (string-or-null-p (plist-get step :question))))
      (format "step %d: body/question must be text" n))
     ((< end start) (format "step %d: :line-end is before :line-start" n))
     (t
      (let ((index (diff-haven-walkthrough--file-index session path)))
        (if (not index) (format "step %d: %s is not in this review" n path)
          (let ((file (diff-haven-session-file session index)))
            (cond
             ((or (plist-get file :binary) (plist-get file :unchanged))
              (format "step %d: %s has no text diff" n path))
             ((not (plist-get file :loaded)) :loading)
             ((not (diff-haven-walkthrough--hunk-of file (diff-haven-walkthrough--rows file side start end)))
              (format "step %d: %s:%d-%d (%s) is not in a hunk%s" n path start end side
                      (diff-haven-walkthrough--nearest file side start)))))))))))

(defun diff-haven-walkthrough--session (target)
  "The session for TARGET, opening or resuming it if needed, or a report string."
  (let* ((current diff-haven-session--current)
         (current-key (and current (diff-haven-source-recipe (diff-haven-session-source current))
                           (diff-haven-source-key (diff-haven-source-recipe (diff-haven-session-source current))))))
    (cond
     ((null target) (or current "error: no review is open; pass a TARGET"))
     ((equal current-key (diff-haven-source-key target)) current)
     (t
      (when current (diff-haven-session-pause))
      (let ((saved (diff-haven-store-load (diff-haven-source-key target))))
        (cond
         (saved (diff-haven-store-restore saved))
         ((eq (plist-get target :kind) 'git-range)
          (diff-haven-store-open (diff-haven-source-git-range (plist-get target :directory)
                                                      (plist-get target :range))))
         ((alist-get (plist-get target :kind) diff-haven-walkthrough-open-functions)
          (or (funcall (alist-get (plist-get target :kind) diff-haven-walkthrough-open-functions) target)
              "retry: opening the review; run the same command again in a few seconds"))
         (t (format "error: cannot open a %s review" (plist-get target :kind)))))))))

(defvar diff-haven-walkthrough-started-functions nil
  "Called with SESSION after a new route is installed, before rendering.")

(defvar diff-haven-walkthrough-card-actions-functions nil
  "Functions returning additional action lines for a walkthrough card.")

(defun diff-haven-walkthrough-start (steps &optional target)
  "Show STEPS as a walkthrough of TARGET's review (a recipe), or the current one.
Return a report for the calling agent: `ok N of M steps' and one line per
rejected step, `retry: ...', or `error: ...'."
  (let ((session (diff-haven-walkthrough--session target)))
    (if (stringp session) session
      (let ((n 0) errors loading valid)
        (dolist (step (append steps nil))
          (cl-incf n)
          (pcase (diff-haven-walkthrough--check session step n)
            ('nil (push (diff-haven-walkthrough--normalize step) valid))
            (:loading (cl-pushnew (plist-get step :path) loading :test #'equal))
            (err (push err errors))))
        (cond
         (loading
          (dolist (path loading)
            (diff-haven-session-load session (diff-haven-walkthrough--file-index session path) #'ignore))
          (format "retry: loading %s; run the same command again in a few seconds"
                  (string-join (nreverse loading) ", ")))
         ((null valid)
          (string-join (cons "error: no valid steps" (nreverse errors)) "\n"))
         (t
          ;; Capture the count before `nreverse' below destructively
          ;; relinks `valid': afterward the variable no longer holds
          ;; the whole list, only whatever cons `nreverse' left at its
          ;; head.
          (let ((count (length valid)))
            (setf (diff-haven-session-walkthrough session) (list :steps (vconcat (nreverse valid)) :index 0))
            (run-hook-with-args 'diff-haven-walkthrough-started-functions session)
            (diff-haven-walkthrough--go session 0)
            (string-join (cons (format "ok %d of %d steps" count n) (nreverse errors)) "\n"))))))))

(defun diff-haven-walkthrough--from-json (object)
  (let ((keys '((:path . :path) (:side . :side) (:line_start . :line-start) (:line_end . :line-end)
                (:title . :title) (:body . :body) (:question . :question)))
        out)
    (dolist (pair keys)
      (let ((v (plist-get object (car pair))))
        (when v (setq out (plist-put out (cdr pair) (if (eq (car pair) :side) (intern v) v))))))
    out))

(defun diff-haven-walkthrough-start-file (file)
  "Start the walkthrough in JSON FILE: {\"target\": {...}, \"steps\": [...]}.
Step keys: path, side, line_start, line_end, title, body, question.
Target keys: kind, directory, range, host, owner, repo, name, number.
FILE that cannot be read or parsed, or whose target has no kind, reports
`error: invalid route file: ...' instead of signalling: an agent's
malformed reply must land on the caller's error/correction path, not
escape it and leave a walkthrough request stalled forever.  Only that
reading and parsing is guarded; once FILE is decoded, `diff-haven-walkthrough-start'
runs unprotected, so a real bug in validation, navigation, or rendering
signals normally instead of being relabelled as a bad route."
  (let ((parsed
         (condition-case err
             (let* ((data (with-temp-buffer
                            (let ((coding-system-for-read 'utf-8)) (insert-file-contents file))
                            (json-parse-buffer :object-type 'plist :array-type 'list :null-object nil)))
                    (target (when-let ((tg (plist-get data :target)))
                              (plist-put (copy-sequence tg) :kind (intern (plist-get tg :kind))))))
               (list :steps (mapcar #'diff-haven-walkthrough--from-json (plist-get data :steps)) :target target))
           (error (format "error: invalid route file: %s" (error-message-string err))))))
    (if (stringp parsed) parsed
      (diff-haven-walkthrough-start (plist-get parsed :steps) (plist-get parsed :target)))))

(defun diff-haven-walkthrough--step (session)
  (let ((w (diff-haven-session-walkthrough session)))
    (and (plist-get w :steps) (aref (plist-get w :steps) (plist-get w :index)))))

(defun diff-haven-walkthrough--go (session index)
  "Make step INDEX current in SESSION: show its file and hunk, draw, scroll there."
  (let* ((w (diff-haven-session-walkthrough session))
         (steps (plist-get w :steps))
         (index (max 0 (min index (1- (length steps)))))
         (step (aref steps index))
         (file-index (diff-haven-walkthrough--file-index session (plist-get step :path)))
         (file (diff-haven-session-file session file-index))
         (hunk (or (diff-haven-walkthrough--hunk-of
                    file (diff-haven-walkthrough--rows file (plist-get step :side)
                                                   (plist-get step :line-start) (plist-get step :line-end)))
                   0)))
    (setf (diff-haven-session-walkthrough session) (plist-put (copy-sequence w) :index index))
    (if (eq file-index (diff-haven-session-current session))
        (progn (setf (diff-haven-session-hunk session) hunk)
               (diff-haven-session--paint-hunk session))
      (diff-haven-session-show file-index hunk))
    (funcall diff-haven-walkthrough-render-function session)
    (diff-haven-walkthrough--scroll-to-step session)
    (diff-haven-session--notify session)))

(defun diff-haven-walkthrough--require ()
  (let ((s (diff-haven-session--require)))
    (unless (plist-get (diff-haven-session-walkthrough s) :steps)
      (user-error "No walkthrough in this review"))
    s))

(defun diff-haven-walkthrough-next ()
  "Go to the next step of the walkthrough."
  (interactive)
  (let* ((s (diff-haven-walkthrough--require)) (w (diff-haven-session-walkthrough s)))
    (when (>= (1+ (plist-get w :index)) (length (plist-get w :steps)))
      (user-error "Last step of the walkthrough"))
    (diff-haven-walkthrough--go s (1+ (plist-get w :index)))))

(defun diff-haven-walkthrough-prev ()
  "Go to the previous step of the walkthrough."
  (interactive)
  (let* ((s (diff-haven-walkthrough--require)) (w (diff-haven-session-walkthrough s)))
    (when (zerop (plist-get w :index)) (user-error "First step of the walkthrough"))
    (diff-haven-walkthrough--go s (1- (plist-get w :index)))))

(defun diff-haven-walkthrough-goto (n)
  "Go to step N (1-based) of the walkthrough."
  (interactive "nStep: ")
  (diff-haven-walkthrough--go (diff-haven-walkthrough--require) (1- n)))

(defun diff-haven-walkthrough-quit ()
  "End the walkthrough; the review stays open."
  (interactive)
  (let ((s (diff-haven-session--require)))
    (setf (diff-haven-session-walkthrough s) nil)
    (funcall diff-haven-walkthrough-render-function s)
    (diff-haven-session--notify s)))

(defun diff-haven-walkthrough--restored (session _record)
  "Draw a resumed walkthrough where SESSION was left.
No navigation: the saved file, hunk and scroll win over the step's."
  (when (plist-get (diff-haven-session-walkthrough session) :steps)
    (funcall diff-haven-walkthrough-render-function session)
    (diff-haven-session--notify session)))

(add-hook 'diff-haven-store-restored-functions #'diff-haven-walkthrough--restored)

;;;; Rendering
;; Figma "Walkthrough / compare" (37:2): a purple-railed card above the
;; step's lines, a filler of the same height in the other pane so rows stay
;; level, purple line numbers on the step, everything else dimmed.
;; The card and its filler are real read-only lines the layout puts in
;; (`diff-haven-session-layout-extras-functions'), so point can move into the
;; card and `v' can select from it; the marks and dimming are overlays.

(defcustom diff-haven-walkthrough-dim t
  "Dim every line outside the current walkthrough step."
  :type 'boolean :group 'diff-haven)

(defface diff-haven-walk-accent '((t :foreground "#d3869b" :weight bold)) "Walkthrough purple.")
(defface diff-haven-walk-card '((t :background "#322830" :extend t)) "Card background.")
(defface diff-haven-walk-rail '((t :background "#d3869b")) "Card rail.")
(defface diff-haven-walk-title '((t :foreground "#ebdbb2" :weight bold)) "Step title.")
(defface diff-haven-walk-body '((t :foreground "#d5c4a1")) "Step explanation.")
(defface diff-haven-walk-question '((t :foreground "#fabd2f")) "Review question.")
(defface diff-haven-walk-step-number '((t :foreground "#d3869b" :weight bold)) "Line numbers of the step.")
(defface diff-haven-walk-dim '((t :foreground "#5a524c")) "Text outside the step.")
(defface diff-haven-walk-dim-added '((t :foreground "#5a524c" :background "#23241b" :extend t))
  "Added rows outside the step.  Faces cannot be translucent, so this is a muted copy.")
(defface diff-haven-walk-dim-removed '((t :foreground "#5a524c" :background "#281f1e" :extend t))
  "Removed rows outside the step.")

;; The chip agent-shell draws for inline code (org-code orange on a ground
;; just above the pane), lifted the same amount above the purple card.
(defface diff-haven-walk-code '((t :foreground "#fe8019" :background "#3e3340" :extend nil))
  "Inline code in a step.")

(defface diff-haven-walk-code-plain '((t :foreground "#ebdbb2" :background "#3e3340" :extend nil))
  "Inline code in a step under syntax colours: the ground, and the text
with no syntax face of its own.")

(defun diff-haven-walkthrough--mode-for (path)
  "The major mode PATH's name picks, or nil."
  (when (stringp path)
    (let ((mode (assoc-default path auto-mode-alist #'string-match-p)))
      (and (symbolp mode) (fboundp mode) mode))))

(defun diff-haven-walkthrough--mode-for-language (language)
  "The major mode for a fence's LANGUAGE label, or nil."
  (when (and (stringp language) (not (string-empty-p language)))
    (let* ((alias (or (and (boundp 'org-src-lang-modes)
                           (cdr (assoc language org-src-lang-modes)))
                      (cdr (assoc language '(("elisp" . "emacs-lisp") ("el" . "emacs-lisp")
                                             ("bash" . "sh") ("zsh" . "sh") ("shell" . "sh")
                                             ("py" . "python") ("js" . "javascript") ("ts" . "typescript")
                                             ("yml" . "yaml") ("md" . "markdown"))))))
           (name (if alias (format "%s" alias) language))
           (mode (intern (concat name "-mode"))))
      (and (fboundp mode) mode))))

(defun diff-haven-walkthrough--fontify (text mode)
  "TEXT with MODE's syntax faces, or TEXT itself when MODE cannot run."
  (condition-case nil
      (with-temp-buffer
        (insert text)
        (delay-mode-hooks (funcall mode))
        (run-hooks 'diff-haven-session-fontify-hook)
        (font-lock-ensure)
        ;; Some modes leave faces in `font-lock-face'; the card reads `face'.
        (let ((pos (point-min)))
          (while (< pos (point-max))
            (let ((next (next-single-property-change pos 'font-lock-face nil (point-max)))
                  (f (get-text-property pos 'font-lock-face)))
              (when f (put-text-property pos next 'face f))
              (setq pos next))))
        (buffer-string))
    (error text)))

(defface diff-haven-walk-bold '((t :weight bold)) "Bold Markdown in a step.")
(defface diff-haven-walk-italic '((t :slant italic)) "Italic Markdown in a step.")
(defface diff-haven-walk-link '((t :underline t)) "A Markdown link's text in a step.")

(defconst diff-haven-walkthrough--markup
  (concat "``\\(.+?\\)``"                                   ; 1 code, double
          "\\|`\\([^`\n]+\\)`"                               ; 2 code
          "\\|\\*\\*\\([^*\n]+\\)\\*\\*"                     ; 3 bold
          "\\|\\[\\([^]\n]+\\)\\](\\([^)\n]+\\))"            ; 4 link text, 5 url
          "\\|\\*\\([^*\n]+\\)\\*"                           ; 6 italic
          "\\|\\(?:\\`\\|[ (]\\)_\\([^_\n]+\\)_\\(?:\\'\\|[] .,;:)!?]\\)") ; 7 italic, word-bounded
  "The inline Markdown a step renders, in one pass so markup inside a
code span is left alone.  Underscore italics must stand as a word, so
`snake_case_names' outside backticks keep their underscores.")

(defun diff-haven-walkthrough--code-span-p (code)
  "Non-nil when CODE is code rather than one name: it has spaces or brackets."
  (string-match-p "[][ (){}]" code))

(defun diff-haven-walkthrough--mark-code (text &optional mode)
  "TEXT with its inline Markdown rendered and the markup gone.
A `code' span that is one name is an orange chip; one that is code gets
MODE's syntax colours over the plain chip, so it reads like the pane.
Bold, italic and a link's text get their faces.  A lone backtick or star
is left as it is."
  (let ((out (copy-sequence text))
        (start 0))
    ;; One left-to-right pass, so a span already drawn is not scanned again.
    (while (string-match diff-haven-walkthrough--markup out start)
      ;; Fontifying runs font-lock, which clobbers the match data: take
      ;; everything first.
      (let* ((beg (match-beginning 0)) (end (match-end 0))
             (code (or (match-string 1 out) (match-string 2 out)))
             (span (cond
                    (code
                     (if (and mode (diff-haven-walkthrough--code-span-p code))
                         (let ((s (diff-haven-walkthrough--fontify code mode)))
                           (add-face-text-property 0 (length s) 'diff-haven-walk-code-plain t s)
                           s)
                       (propertize code 'face 'diff-haven-walk-code)))
                    ((match-string 3 out) (propertize (match-string 3 out) 'face 'diff-haven-walk-bold))
                    ((match-string 4 out) (propertize (match-string 4 out) 'face 'diff-haven-walk-link
                                                      'help-echo (match-string 5 out)))
                    ((match-string 6 out) (propertize (match-string 6 out) 'face 'diff-haven-walk-italic))
                    (t
                     ;; The word-bounding characters around an _italic_ stay.
                     (let ((inner (match-string 7 out)))
                       (setq beg (- (match-beginning 7) 1) end (+ (match-end 7) 1))
                       (propertize inner 'face 'diff-haven-walk-italic))))))
        (setq out (concat (substring out 0 beg) span (substring out end))
              start (+ beg (length span)))))
    out))

(defface diff-haven-walk-code-block '((t :background "#271f29" :extend t))
  "A fenced code block in a step: a darker panel inside the card.")
(defface diff-haven-walk-code-language '((t :foreground "#8a7f8a" :slant italic))
  "The language label of a fenced block.")

(defun diff-haven-walkthrough--wrap (text width)
  "TEXT filled to WIDTH columns, as lines; text properties survive the fill."
  (with-temp-buffer
    (insert text)
    ;; No adaptive prefix: `diff-haven-walkthrough--prose' hangs list items itself.
    (let ((fill-column width) (adaptive-fill-mode nil)) (fill-region (point-min) (point-max)))
    (split-string (buffer-string) "\n")))

(defcustom diff-haven-walkthrough-code-block-columns 40
  "A `code' span in prose at least this long is laid out as a block of its own."
  :type 'natnum :group 'diff-haven)

(defun diff-haven-walkthrough--pretty (code mode)
  "CODE laid out over lines when MODE is a Lisp and CODE reads as one form."
  (if (and mode (provided-mode-derived-p mode 'lisp-data-mode 'lisp-mode))
      (condition-case nil
          (let ((read (read-from-string code)))
            (if (= (cdr read) (length (string-trim-right code)))
                (string-trim-right (pp-to-string (car read)))
              code))
        (error code))
    code))

(defun diff-haven-walkthrough--code-rows (code mode width &optional language)
  "CODE as block rows, WIDTH wide, with MODE's colours, under a LANGUAGE label."
  (let* ((pad (lambda (s) (let ((s (concat "  " s)))
                            (concat s (make-string (max 0 (- width (string-width s))) ?\s)))))
         (rows (mapcar (lambda (l)
                         (let ((row (funcall pad l)))
                           (add-face-text-property 0 (length row) 'diff-haven-walk-code-block t row)
                           row))
                       (split-string (if mode (diff-haven-walkthrough--fontify code mode) code) "\n"))))
    (append (when language
              (list (propertize (funcall pad language)
                                'face '(diff-haven-walk-code-language diff-haven-walk-code-block))))
            rows)))

(defun diff-haven-walkthrough--item-lines (item width styled mode)
  "One paragraph or list ITEM as lines, its long code spans as blocks.
A `code' span of `diff-haven-walkthrough-code-block-columns' or more that is
code, not a name, breaks the paragraph: prose before it, the code on its
own rows (pretty-printed in a Lisp), prose after."
  (if (and (string-match "`\\([^`\n]+\\)`" item)
           (diff-haven-walkthrough--code-span-p (match-string 1 item))
           (>= (length (match-string 1 item)) diff-haven-walkthrough-code-block-columns))
      (let ((before (string-trim (substring item 0 (match-beginning 0))))
            (code (match-string 1 item))
            (after (string-trim (substring item (match-end 0)))))
        (append (unless (string-empty-p before)
                  (diff-haven-walkthrough--wrap (funcall styled before) width))
                (diff-haven-walkthrough--code-rows (diff-haven-walkthrough--pretty code mode) mode width)
                (unless (string-empty-p after)
                  (diff-haven-walkthrough--item-lines after width styled mode))))
    (let* ((indent (if (string-match "\\`\\(?:[-*+]\\|[0-9]+[.)]\\)[ \t]+" item)
                       (make-string (match-end 0) ?\s)
                     ""))
           (wrapped (diff-haven-walkthrough--wrap (funcall styled item) (- width (length indent)))))
      (cons (car wrapped) (mapcar (lambda (l) (concat indent l)) (cdr wrapped))))))

(defun diff-haven-walkthrough--prose (text width styled &optional mode)
  "TEXT's paragraphs and list items filled to WIDTH, as lines.
STYLED gives a string its faces; MODE colours code.  A list item wraps
hanging under its own first word, so a dash or number keeps its column.
A `# heading' line is bold."
  (let (lines)
    (dolist (para (split-string text "\n[ \t]*\n" t))
      (let (item)
        (dolist (line (split-string para "\n"))
          (if (and item (not (string-match-p "\\`[ \t]*\\(?:[-*+]\\|[0-9]+[.)]\\)[ \t]" line)))
              (setq item (concat item " " (string-trim line)))
            (when item (push item lines))
            (setq item (string-trim-right line))))
        (push item lines)))
    (setq lines (nreverse lines))
    (apply #'append
           (mapcar (lambda (item)
                     (if (string-match "\\`#+[ \t]+" item)
                         (let ((s (funcall styled (substring item (match-end 0)))))
                           (add-face-text-property 0 (length s) 'diff-haven-walk-bold nil s)
                           (diff-haven-walkthrough--wrap s width))
                       (diff-haven-walkthrough--item-lines item width styled mode)))
                   lines))))

(defun diff-haven-walkthrough--body-lines (text width styled &optional mode)
  "TEXT as card lines: prose through `diff-haven-walkthrough--prose', fenced
blocks verbatim on their own darker panel, WIDTH columns wide.  MODE
colours prose code; a fence's label picks its own."
  (let ((parts (split-string text "^```" nil))
        (code nil) lines)
    (dolist (part parts)
      (if (not code)
          (when (string-match-p "[^ \t\n]" part)
            (setq lines (append lines (diff-haven-walkthrough--prose (string-trim part) width styled mode))))
        (let* ((body (split-string (string-trim-right part "\n") "\n"))
               (language (string-trim (car body))))
          (setq lines (append lines
                              (diff-haven-walkthrough--code-rows
                               (string-join (cdr body) "\n")
                               (diff-haven-walkthrough--mode-for-language language) width language)))))
      (setq code (not code)))
    lines))

(defun diff-haven-walkthrough--card (step n total width &optional author)
  "The card for STEP, number N of TOTAL, WIDTH columns wide, as pane lines.
AUTHOR non-nil labels the route as the change author's own.
Its rail and indent are chrome, left out of a selection's text."
  (let* ((width (max 30 (- (or width 80) 8)))
         (rail (concat (propertize " " 'face 'diff-haven-walk-rail 'diff-haven-extra-chrome t)
                       (propertize "   " 'diff-haven-extra-chrome t)))
         ;; Spans read as the step's file's language.
         (mode (diff-haven-walkthrough--mode-for (plist-get step :path)))
         ;; The base face goes under the code spans, not over them.
         (styled (lambda (text face)
                   (let ((s (diff-haven-walkthrough--mark-code text mode)))
                     (add-face-text-property 0 (length s) face t s)
                     s)))
         (wrap (lambda (text face)
                 (diff-haven-walkthrough--wrap (funcall styled text face) width)))
         (lines (append
                 (list nil
                       (propertize (if author "◆ AUTHOR WALKTHROUGH" "◆ AGENT WALKTHROUGH") 'face 'diff-haven-walk-accent)
                       (concat (propertize (format "%d/%d" n total) 'face 'diff-haven-walk-accent) "  "
                               (funcall styled (plist-get step :title) 'diff-haven-walk-title)))
                 (when (plist-get step :body)
                   (diff-haven-walkthrough--body-lines
                    (plist-get step :body) width
                    (lambda (text) (funcall styled text 'diff-haven-walk-body))
                    mode))
                 ;; The question stands apart: a half row of air above it, a
                 ;; bold "?" marker, and its wrapped lines hanging under the text.
                 (when (plist-get step :question)
                   (let ((mark (propertize "?" 'face '(diff-haven-walk-accent diff-haven-walk-question)))
                         (text (diff-haven-walkthrough--wrap
                                (funcall styled (plist-get step :question) 'diff-haven-walk-question)
                                (- width 2))))
                     (cons nil
                           (cons (concat mark " " (car text))
                                 (mapcar (lambda (l) (concat "  " l)) (cdr text))))))
                 (mapcan #'funcall diff-haven-walkthrough-card-actions-functions)
                 (list nil)))
         ;; A nil line is a padding row, half a line tall; the layout's
         ;; filler on the other side is as short.
         (card (mapconcat (lambda (line)
                           (if line (concat rail line "\n")
                             (diff-haven-session-short-line
                              0.5 (propertize " " 'face 'diff-haven-walk-rail 'diff-haven-extra-chrome t
                                              'display '(space :width 1 :height 0.5)))))
                         lines "")))
    (add-face-text-property 0 (length card) 'diff-haven-walk-card t card)
    card))

(defun diff-haven-walkthrough--overlay (buffer kind start-row &optional end-row)
  "A `diff-haven-walk' overlay of KIND in BUFFER from START-ROW's block to END-ROW's."
  (let* ((start (diff-haven-session--row-position buffer start-row))
         (end (if end-row (diff-haven-session--row-position buffer end-row) start))
         (o (make-overlay start end buffer)))
    (overlay-put o 'diff-haven-walk t)
    (overlay-put o 'diff-haven-walk-kind kind)
    (overlay-put o 'priority 90)
    o))

(defun diff-haven-walkthrough--mark (buffer first last)
  "Purple line numbers on every source line of rows FIRST..LAST in BUFFER.
The card above FIRST, and any other extra lines, have no line number."
  (with-current-buffer buffer
    (let ((digits (max 0 (- diff-haven-pane--text-column 3))))
      (save-excursion
        (goto-char (diff-haven-session--source-position buffer first))
        (let ((end (diff-haven-session--row-position buffer (1+ last))))
          (while (< (point) end)
            (unless (get-text-property (point) 'diff-haven-extra)
              (let ((o (make-overlay (point) (min (line-end-position) (+ (point) digits)))))
                (overlay-put o 'diff-haven-walk t)
                (overlay-put o 'diff-haven-walk-kind 'mark)
                (overlay-put o 'priority 95)
                (overlay-put o 'face 'diff-haven-walk-step-number)))
            (forward-line 1)))))))

(defun diff-haven-walkthrough--dim (session buffer first last)
  "Dim every row of BUFFER outside FIRST..LAST, keeping a muted diff colour."
  (with-current-buffer buffer
    (let* ((side diff-haven-pane--side)
           (rows (vconcat (plist-get (diff-haven-session-file session diff-haven-pane--file-index) :rows)))
           (face-of (lambda (row)
                      (let ((kind (plist-get row :kind)))
                        (cond ((and (eq side 'old) (memq kind '(del both)) (plist-get row :old-no))
                               'diff-haven-walk-dim-removed)
                              ((and (eq side 'new) (memq kind '(add both)) (plist-get row :new-no))
                               'diff-haven-walk-dim-added)
                              (t 'diff-haven-walk-dim)))))
           (count (length rows)) (i 0))
      (while (< i count)
        (if (<= first i last) (setq i (1+ last))
          (let ((face (funcall face-of (aref rows i))) (j i))
            (while (and (< (1+ j) count) (not (<= first (1+ j) last))
                        (eq face (funcall face-of (aref rows (1+ j)))))
              (cl-incf j))
            (overlay-put (diff-haven-walkthrough--overlay buffer 'dim i (1+ j)) 'face face)
            (setq i (1+ j))))))))

(defun diff-haven-walkthrough--step-rows (session)
  "The current step of SESSION and its rows, when its file is in the panes."
  (let ((old (diff-haven-session-old-buffer session)) (new (diff-haven-session-new-buffer session)))
    (when-let* ((step (diff-haven-walkthrough--step session))
                (_ (equal (plist-get step :path) (plist-get (diff-haven-session-file session) :path)))
                (_ (and (buffer-live-p old) (buffer-live-p new) (buffer-local-value 'diff-haven-pane--diff new)))
                (rows (diff-haven-walkthrough--rows (diff-haven-session-file session) (plist-get step :side)
                                                (plist-get step :line-start) (plist-get step :line-end))))
      (cons step rows))))

(defun diff-haven-walkthrough--extras (session index)
  "The current step's card, before its first row, when the step is in file INDEX.
For `diff-haven-session-layout-extras-functions': the card goes in as real
read-only lines on the step's side, and the layout fills the other pane."
  (when-let* ((w (diff-haven-session-walkthrough session))
              (step (diff-haven-walkthrough--step session))
              (file (diff-haven-session-file session index))
              (_ (equal (plist-get step :path) (plist-get file :path)))
              (side (plist-get step :side))
              (rows (diff-haven-walkthrough--rows file side (plist-get step :line-start)
                                              (plist-get step :line-end))))
    (let* ((buffer (if (eq side 'old) (diff-haven-session-old-buffer session)
                     (diff-haven-session-new-buffer session)))
           (window (and (buffer-live-p buffer) (get-buffer-window buffer t))))
      (list (list (car rows) side
                  (diff-haven-walkthrough--card step (1+ (plist-get w :index)) (length (plist-get w :steps))
                                            (and window (window-body-width window))
                                            (plist-get w :author)))))))

(defun diff-haven-walkthrough--draw (session)
  "Draw SESSION's current step in its panes, replacing any earlier drawing.
Overlays only, for the step's line numbers and the dimming; the card is
text the layout puts in (`diff-haven-walkthrough--extras').  The windows stay
put, so a relayout (resize, zw, zh/zl) or a resume redraws the step
without snapping the panes back to it."
  (let ((old (diff-haven-session-old-buffer session)) (new (diff-haven-session-new-buffer session)))
    (dolist (b (list old new))
      (when (buffer-live-p b)
        (with-current-buffer b (remove-overlays (point-min) (point-max) 'diff-haven-walk t))))
    (when-let ((step-rows (diff-haven-walkthrough--step-rows session)))
      (let* ((step (car step-rows)) (rows (cdr step-rows))
             (first (car rows)) (last (car (last rows)))
             (here (if (eq (plist-get step :side) 'old) old new)))
        (diff-haven-walkthrough--mark here first last)
        (when diff-haven-walkthrough-dim
          (diff-haven-walkthrough--dim session old first last)
          (diff-haven-walkthrough--dim session new first last))))))

(defun diff-haven-walkthrough--refresh (session)
  "Show SESSION's current step: lay the panes out for its card, then draw.
A layout draws through `diff-haven-session-layout-hook'; when the card has
not changed, draw here, so a changed `diff-haven-walkthrough-dim' shows."
  (unless (diff-haven-session--ensure-layout session)
    (diff-haven-walkthrough--draw session)))

(defun diff-haven-walkthrough--scroll-to-step (session)
  "Scroll SESSION's panes so the current step's card and lines show.
Point goes on the step's first source line, below the card."
  (when-let ((step-rows (diff-haven-walkthrough--step-rows session)))
    (let ((first (cadr step-rows)))
      (dolist (b (list (diff-haven-session-old-buffer session) (diff-haven-session-new-buffer session)))
        (when-let ((win (get-buffer-window b t)))
          (set-window-start win (diff-haven-session--row-position b (max 0 (- first 2))))
          (set-window-point win (diff-haven-session--source-position b first)))))))

(setq diff-haven-walkthrough-render-function #'diff-haven-walkthrough--refresh)
;; The draw-and-scroll renderer of earlier versions sat on this hook; drop
;; it so reloading this file in a live Emacs cannot leave it scrolling.
(remove-hook 'diff-haven-session-layout-hook 'diff-haven-walkthrough--render)
(add-hook 'diff-haven-session-layout-hook #'diff-haven-walkthrough--draw)
(add-hook 'diff-haven-session-layout-extras-functions #'diff-haven-walkthrough--extras)

;;;; Panel and bar
;; Figma "Files panel / walkthrough" (37:407).

(defun diff-haven-walkthrough--panel-row (content bg)
  (diff-haven-panel--row content :bg bg :pad '(4 4)))

(defun diff-haven-walkthrough--panel-section (session _width)
  (when-let ((w (diff-haven-session-walkthrough session)))
    (let ((steps (plist-get w :steps)) (index (plist-get w :index))
          (head (lambda (right)
                  (diff-haven-panel--row (concat (diff-haven-panel--gap 16)
                                             (diff-haven-panel--txt "◆ WALKTHROUGH" 'purple :weight 'bold :height 0.92)
                                             (diff-haven-panel--gap 10) right)
                                     :bg 'bg-0 :pad '(12 6)))))
      (concat
       (cond
        ((eq (plist-get w :status) 'planning)
         (funcall head (diff-haven-panel--txt "Planning route…" 'dim :height 0.92)))
        ((eq (plist-get w :status) 'no-route)
         (funcall head (diff-haven-panel--txt "no route returned · W shows the answer" 'yellow :height 0.92)))
        (t
         (concat
          (funcall head (diff-haven-panel--txt (format "%d of %d" (1+ index) (length steps)) 'dim :height 0.92))
          (mapconcat
           (lambda (i)
             (let* ((step (aref steps i))
                    (state (cond ((< i index) 'done) ((= i index) 'current) (t 'pending)))
                    (bg (if (eq state 'current) 'bg-1 'bg-0))
                    (text (concat
                           (diff-haven-walkthrough--panel-row
                            (concat (diff-haven-panel--gap 25)
                                    (diff-haven-panel--txt (pcase state ('done "●") ('current "❯") (_ "○"))
                                                       (if (eq state 'pending) 'dim 'purple))
                                    (diff-haven-panel--gap 10)
                                    (diff-haven-panel--txt (number-to-string (1+ i)) 'dim :height 0.92)
                                    (diff-haven-panel--gap 10)
                                    (diff-haven-panel--txt (plist-get step :title) (if (eq state 'done) 'dim 'fg)
                                                       :weight (and (eq state 'current) 'medium)))
                            bg)
                           (diff-haven-walkthrough--panel-row
                            (concat (diff-haven-panel--gap 60)
                                    (diff-haven-panel--txt (format "%s:%d" (plist-get step :path) (plist-get step :line-start))
                                                       'mute :height 0.83))
                            bg))))
               (propertize text 'diff-haven-walk-step i
                           'diff-haven-action (lambda () (diff-haven-walkthrough--go session i)))))
           (number-sequence 0 (1- (length steps))) ""))))
       (diff-haven-panel--divider)))))

(defun diff-haven-walkthrough--bar (session)
  (when-let* ((w (diff-haven-session-walkthrough session)) (steps (plist-get w :steps)))
    (diff-haven-panel--txt (format "WALK %d/%d" (1+ (plist-get w :index)) (length steps))
                       'purple :weight 'bold :height 0.92)))

(add-hook 'diff-haven-panel-section-functions #'diff-haven-walkthrough--panel-section)
(add-hook 'diff-haven-panel-bar-functions #'diff-haven-walkthrough--bar)

(provide 'diff-haven-walkthrough)
;;; diff-haven-walkthrough.el ends here
