;;; diff-haven-session.el --- One file at a time, old left, new right -*- lexical-binding: t; -*-
;;; Commentary:
;; The session owns which file and hunk you are on and which files you have
;; marked viewed.  It builds two read-only pane buffers per file from the
;; aligned rows of diff-haven-diff.el.  Syntax colours come from fontifying the
;; real text once in a scratch buffer and copying the faces onto the pane
;; lines, so placeholder rows never confuse a major mode.
;;; Code:
(require 'cl-lib)
(require 'subr-x)
(require 'diff-haven-diff)
(require 'diff-haven-source)

(autoload 'syzygy-park "syzygy-park" nil t)

(defgroup review nil "Side-by-side review sessions." :group 'tools)
(require 'diff-haven-frame)
(autoload 'hydra-diff-haven/body "diff-haven-hydra" nil t)

(defcustom diff-haven-session-pop-out t
  "Open new reviews' side-by-side panes in a separate graphical frame.
When nil, use the invoking frame and restore its layout on quit.
Terminal sessions always use the invoking frame."
  :type 'boolean :group 'diff-haven)

(defcustom diff-haven-session-pulse t
  "Flash the current hunk in both panes after every jump."
  :type 'boolean :group 'diff-haven)

(defcustom diff-haven-session-long-lines 'wrap
  "How the panes show a line wider than its pane.
`wrap': wrap it, padding the other pane with blank rows so both stay
level.  Past `diff-haven-session-wrap-max-rows' rows the line is cut, and a
count says how much is hidden.
`scroll': cut it at the pane edge.  \\`zh' and \\`zl' scroll both panes
together; ‹ and › mark text past an edge, in red or green when it hides
a change.
\\`zw' switches between the two."
  :type '(choice (const :tag "Wrap and pad" wrap) (const :tag "Scroll both panes" scroll))
  :group 'diff-haven)

(defcustom diff-haven-session-wrap-max-rows 4
  "Most rows one wrapped line takes before the rest is cut."
  :type 'natnum :group 'diff-haven)

(defcustom diff-haven-session-scroll-step 8
  "Columns \\`zh' and \\`zl' scroll both panes in scroll mode."
  :type 'natnum :group 'diff-haven)

(defface diff-haven-eol '((t :inherit shadow)) "Carriage-return marker in a pane.")
(defface diff-haven-gutter '((t :inherit shadow)) "Line numbers in a pane.")
(defface diff-haven-del '((t :background "#372523" :extend t)) "Removed row.")
(defface diff-haven-add '((t :background "#303322" :extend t)) "Added row.")
(defface diff-haven-blank '((t :background "#1d2021" :extend t))
  "Placeholder row: the pane background, as in the design.")
(defface diff-haven-rail '((t :background "#fe8019")) "Current hunk rail.")
(defface diff-haven-mark-del '((t :foreground "#fb4934" :weight bold)) "Minus mark.")
(defface diff-haven-del-word '((t :background "#5c2e28")) "Changed words in a removed row.")
(defface diff-haven-add-word '((t :background "#4a4d22")) "Changed words in an added row.")
(defface diff-haven-flash '((t :background "#7a4a1f" :extend t))
  "Start colour of the highlight after a jump: the design's orange, muted.")
(defface diff-haven-mark-add '((t :foreground "#b8bb26" :weight bold)) "Plus mark.")
(defface diff-haven-edge '((t :inherit shadow))
  "‹, › or a hidden count where a line goes past a pane edge.")
(defface diff-haven-extra-filler '((t :background "#232627" :extend t))
  "Blank lines facing extra lines in the other pane.")

(cl-defstruct diff-haven-session
  source files current hunk viewed layout frame panel
  old-buffer new-buffer old-window new-window request directory
  own-frame panel-frame (hscroll 0)
  walkthrough notice return-state comments extensions)

(defvar diff-haven-session--current nil "The live session, or nil.")
(defvar diff-haven-session-update-hook nil "Run with the session after every change.")
(defvar diff-haven-session-display-hook nil
  "Run with the session after its panes are laid out.
The panel subscribes here to put itself back in its side window.")
(defvar diff-haven-session-layout-hook nil
  "Run with the session after its pane text is redrawn to fit.
Redrawing drops overlays anchored in the text; the panel puts its hunk
bands back here.")
(defvar diff-haven-session-layout-extras-functions nil
  "Functions of SESSION and file INDEX returning extra lines for its panes.
Each returns a list of (ROW SIDE STRING).  STRING's lines go into SIDE's
pane (old or new) before ROW's lines, read-only, with as many blank
filler lines in the other pane, so rows stay level.  Extra lines carry
`diff-haven-row' ROW and `diff-haven-extra'; they are not source lines.
Characters with a non-nil `diff-haven-extra-chrome' property are decoration
left out of a selection's text.  The panes are laid out again whenever
the returned text changes, so a function that returns new text should
be followed by `diff-haven-session--ensure-layout'.")

(defvar diff-haven-session-quit-functions nil
  "Called with the session as it quits, before its buffers and frames go.")
(defvar diff-haven-session-quit-query-functions nil
  "Called with the session before an interactive quit.
A function returning nil keeps the review, as `kill-buffer-query-functions' does.")
(defvar diff-haven-session--pausing nil
  "Non-nil while a pause tears the session down, so quit hooks keep its record.")
(defvar diff-haven-session--replacing nil
  "Non-nil while starting a review quits the live one, so quit hooks save it.")

(defcustom diff-haven-session-visit-style 'in-frame
  "Where \\[diff-haven-session-visit] opens the real file.
`in-frame': replace the panes in the review frame; \\[diff-haven-session-return] brings them back.
`main-frame': open the file in another frame and leave the review up.
`pause': pause the review, closing its frames, and open the file in the main frame."
  :type '(choice (const in-frame) (const main-frame) (const pause)) :group 'diff-haven)

(defvar diff-haven-session-visit-functions nil
  "Called with SESSION FILE SIDE LINE to open a source location.
The first function to return non-nil wins; otherwise a `file:' origin link is opened.")

(defvar-local diff-haven-pane--session nil)
(defvar-local diff-haven-pane--side nil)
(defvar-local diff-haven-pane--file-index nil)
(defvar-local diff-haven-pane--diff nil "Non-nil when the pane shows rows, not a notice.")
(defvar-local diff-haven-pane--starts nil
  "The line each row's block starts on, extra lines included.")
(defvar-local diff-haven-pane--source-starts nil
  "The line each row's source lines start on, after its extra lines.")
(defvar-local diff-haven-pane--extras nil "The extra lines of the last layout.")
(defvar-local diff-haven-pane--layout nil "(MODE WIDTH HSCROLL) of the last layout.")

(defun diff-haven-session--notify (session)
  (run-hook-with-args 'diff-haven-session-update-hook session))

(defun diff-haven-session-progress (session)
  "Return (VIEWED . TOTAL) for SESSION."
  (cons (length (diff-haven-session-viewed session)) (length (diff-haven-session-files session))))

(defun diff-haven-session-comment-count (session &optional path)
  "How many draft comments SESSION holds, or how many on file PATH."
  (let ((drafts (diff-haven-session-comments session)))
    (if path
        (cl-count path drafts :key (lambda (d) (plist-get d :path)) :test #'equal)
      (length drafts))))

(defun diff-haven-session-file (session &optional index)
  "Return file plist INDEX (default current) of SESSION."
  (aref (diff-haven-session-files session) (or index (diff-haven-session-current session))))

(defun diff-haven-session-load (session index callback)
  "Load file INDEX of SESSION once, then invoke CALLBACK while still live.
CALLBACK receives an optional error string if an asynchronous fetch fails.
Concurrent consumers share one load; stale completions cannot alter its cache."
  (let* ((files (diff-haven-session-files session))
         (file (aref files index))
         (source (diff-haven-session-source session))
         (pending (plist-get file :loading)))
    (cond
     ((or (plist-get file :loaded) (plist-get file :binary) (plist-get file :unchanged))
      (when (eq session diff-haven-session--current) (funcall callback)))
     (pending (setcdr pending (append (cdr pending) (list callback))))
     (t
      (setq pending (list (make-symbol "diff-haven-load") callback))
      (aset files index (setq file (plist-put file :loading pending)))
      (let (old-done)
        (cl-labels
            ((active ()
               (and (eq session diff-haven-session--current)
                    (eq pending (plist-get (aref files index) :loading))))
             (finish (&optional error)
               (when (active)
                 (setq file (plist-put file :loading nil)
                       file (plist-put file :error error))
                 (aset files index file)
                 (dolist (consumer (cdr pending))
                   (if error (funcall consumer error) (funcall consumer)))))
             (new-ready (old new error)
               (when (active)
                 (if error (finish error)
                   (let (failure)
                     (condition-case err
                         (let* ((rows (diff-haven-diff-rows (diff-haven-diff-ops old new)))
                                (hunks (diff-haven-diff-hunks rows)))
                           (dolist (pair (list (cons :old-text old) (cons :new-text new)
                                               (cons :rows rows) (cons :hunks hunks)
                                               (cons :loaded t)))
                             (setq file (plist-put file (car pair) (cdr pair)))))
                       (error (setq failure (error-message-string err))))
                     (finish failure)))))
             (old-ready (old &optional error)
               (when (and (active) (not old-done))
                 (setq old-done t)
                 (if error (finish error)
                   (condition-case err
                       (funcall (diff-haven-source-text source) file 'new
                                (lambda (new &optional failure)
                                  (new-ready old new failure)))
                     (error (finish (error-message-string err))))))))
          (condition-case err
              (funcall (diff-haven-source-text source) file 'old #'old-ready)
            (error
             (when (active)
               (aset files index (plist-put file :loading nil)))
             (signal (car err) (cdr err))))))))))

;;;; Pane text

(defvar diff-haven-session-fontify-hook nil
  "Run in the buffer that fontifies code for the panes and cards, after its
major mode is set and before font-lock runs.  Mode hooks are delayed
there, so a minor mode normally hooked on `prog-mode' (rainbow
delimiters, say) goes here instead.")

(defun diff-haven-session--fontified-lines (text path)
  "Return TEXT's lines with faces from the major mode PATH selects."
  (with-temp-buffer
    (insert text)
    (let ((buffer-file-name path) (enable-local-variables nil) (enable-local-eval nil))
      (delay-mode-hooks
        (if (string-match-p "\\.\\(?:md\\|markdown\\)\\'" path)
            (progn (require 'markdown-mode) (markdown-mode))
          (set-auto-mode))))
    (run-hooks 'diff-haven-session-fontify-hook)
    (font-lock-mode 1)
    (font-lock-ensure (point-min) (point-max))
    ;; The `face' property travels with the substrings; pane buffers never
    ;; enable font-lock, so it renders as is.
    (diff-haven-diff--lines (buffer-string))))

(defun diff-haven-session--mark-cr (line)
  "Show LINE's trailing carriage return as a muted \u240d instead of ^M.
Without it a CRLF-to-LF change shows as rows that look identical."
  (if (and line (string-suffix-p "\r" line))
      (concat (substring line 0 -1)
              (propertize "\r" 'display "\u240d" 'face 'diff-haven-eol))
    line))

(defun diff-haven-session--changed-span (old new)
  "Return (START OLD-END NEW-END), the differing middle of OLD and NEW.
Widened to whole words so a highlight never splits one."
  (let ((lo (length old)) (ln (length new)) (p 0) (s 0))
    (while (and (< p lo) (< p ln) (eq (aref old p) (aref new p))) (cl-incf p))
    (while (and (< s (- lo p)) (< s (- ln p))
                (eq (aref old (- lo 1 s)) (aref new (- ln 1 s))))
      (cl-incf s))
    (cl-flet ((word (str i) (and (<= 0 i) (< i (length str))
                                 (string-match-p "[[:alnum:]_]" (string (aref str i))))))
      (while (and (> p 0) (word old (1- p)) (or (word old p) (word new p))) (cl-decf p))
      (while (and (> s 0) (word old (- lo s))
                  (or (word old (- lo s 1)) (word new (- ln s 1))))
        (cl-decf s)))
    (list p (- lo s) (- ln s))))

(defun diff-haven-session--gutter-width (text)
  "Digits in the line-number gutter for TEXT."
  (max 3 (length (number-to-string (max 1 (length (diff-haven-diff--lines text)))))))

(cl-defstruct (diff-haven-cell (:constructor diff-haven-cell--make) (:copier nil))
  "One row of one pane: line number, mark, fontified body.
SPAN is the changed words as (START . END) in BODY; COLS holds the
display column before each of BODY's chars, then its width."
  no mark body face span cols)

(cl-defstruct (diff-haven-render (:constructor diff-haven-render--make) (:copier nil))
  "One side of a file, rendered once: gutter digits and a cell per row."
  gutter cells widest)

(defun diff-haven-session--columns (body)
  "Display columns before each char of BODY, then its width, as a vector.
Invisible text, such as hidden Markdown markup, takes none."
  (let* ((len (length body)) (cols (make-vector (1+ len) 0)) (col 0))
    (dotimes (i len)
      (unless (get-text-property i 'invisible body)
        (let ((c (aref body i)))
          (cl-incf col (if (eq c ?\r) 1 (char-width c)))))
      (aset cols (1+ i) col))
    cols))

(defun diff-haven-session-pane-render (rows side text &optional path)
  "Render ROWS for SIDE (old or new) of TEXT: a `diff-haven-render'.
Fontifying is the slow part and happens once; the panes then lay the
cells out to fit their width."
  (let* ((path (or path "file.txt"))
         (lines (vconcat (unless (string-empty-p text)
                           (diff-haven-session--fontified-lines text path))))
         (no-key (if (eq side 'old) :old-no :new-no))
         (text-key (if (eq side 'old) :old :new))
         (changed (if (eq side 'old) '(del both) '(add both)))
         (cells (make-vector (length rows) nil))
         (i 0))
    (dolist (row rows)
      (let* ((no (plist-get row no-key))
             (kind (plist-get row :kind))
             (present (plist-get row text-key))
             ;; A copy: faces go on below, and the fontified lines are shared.
             (body (copy-sequence
                    (or (diff-haven-session--mark-cr
                         (and no (or (and (<= no (length lines)) (aref lines (1- no))) present "")))
                        "")))
             span)
        ;; A modified row: mark just the words that changed.
        (when (and (eq kind 'both) no (stringp (plist-get row :old)) (stringp (plist-get row :new)))
          (pcase-let* ((`(,from ,old-end ,new-end)
                        (diff-haven-session--changed-span (plist-get row :old) (plist-get row :new)))
                       (end (min (length body) (if (eq side 'old) old-end new-end))))
            (when (and (< from end) (or (> from 0) (< end (length body))))
              (setq span (cons from end))
              (add-face-text-property from end (if (eq side 'old) 'diff-haven-del-word 'diff-haven-add-word)
                                      nil body))))
        (aset cells i (diff-haven-cell--make
                       :no no :body body :span span :cols (diff-haven-session--columns body)
                       :face (cond ((null no) 'diff-haven-blank)
                                   ((memq kind changed) (if (eq side 'old) 'diff-haven-del 'diff-haven-add)))
                       :mark (cond ((or (null no) (not (memq kind changed))) " ")
                                   ((eq side 'old) (propertize "-" 'face 'diff-haven-mark-del))
                                   (t (propertize "+" 'face 'diff-haven-mark-add)))))
        (cl-incf i)))
    (diff-haven-render--make :gutter (diff-haven-session--gutter-width text) :cells cells)))

(defun diff-haven-session--widest (render)
  "Columns of RENDER's widest line."
  (or (diff-haven-render-widest render)
      (setf (diff-haven-render-widest render)
            (cl-loop for cell across (diff-haven-render-cells render)
                     maximize (let ((cols (diff-haven-cell-cols cell))) (aref cols (1- (length cols))))
                     into widest finally return (or widest 0)))))

;;;; Layout: wrap and pad, or cut at a shared column

(defun diff-haven-session--gutter (digits &optional no)
  (propertize (format (format "%%%ds " digits) (or no "")) 'face 'diff-haven-gutter))

(defun diff-haven-session--edge (changed side)
  "Face for a mark at a pane edge: SIDE's colour when it hides a change."
  (if changed (if (eq side 'old) 'diff-haven-mark-del 'diff-haven-mark-add) 'diff-haven-edge))

(defun diff-haven-session--col-index (cols column &optional from)
  "The last index I from FROM whose (aref COLS I) is at most COLUMN."
  (let ((i (or from 0)) (last (1- (length cols))))
    (while (and (< i last) (<= (aref cols (1+ i)) column)) (cl-incf i))
    i))

(defun diff-haven-session--scroll-line (cell digits side width hscroll)
  "CELL cut to WIDTH columns from column HSCROLL, on one line.
‹ and › stand where the line goes on past an edge, in SIDE's colour when
the hidden text holds a change.  A nil WIDTH has no right edge."
  (let* ((body (diff-haven-cell-body cell)) (cols (diff-haven-cell-cols cell))
         (len (length body)) (span (diff-haven-cell-span cell))
         (start (if (<= hscroll 0) 0
                  (let ((i (diff-haven-session--col-index cols hscroll)))
                    (if (and (< (aref cols i) hscroll) (< i len)) (1+ i) i))))
         (end (if width (diff-haven-session--col-index cols (+ hscroll width) start) len)))
    (concat (diff-haven-session--gutter digits (diff-haven-cell-no cell))
            (diff-haven-cell-mark cell)
            (if (and (> hscroll 0) (> len 0))
                (propertize "‹" 'face (diff-haven-session--edge (and span (< (car span) start)) side))
              " ")
            (substring body start end)
            (when (and width (> (aref cols len) (aref cols end)))
              (concat (make-string (max 0 (- width (- (aref cols end) (aref cols start)))) ?\s)
                      (propertize "›" 'face (diff-haven-session--edge (and span (> (cdr span) end)) side)))))))

(defconst diff-haven-session--indent-regexp
  "\\`[ \t]*\\(?:\\(?:[-*+>]\\|[0-9]+[.)]\\|;+\\|//+\\|#+\\|--\\)[ \t]+\\)?"
  "What wrapped rows indent past: indentation, then a bullet or comment start.")

(defun diff-haven-session--wrap-ranges (cell width)
  "Split CELL's body into rows no wider than WIDTH, and pick the ones shown.
A row breaks after the last space that fits.  Continuation rows indent
past the line's own indentation and bullet, so they are that much
narrower.  A line longer than `diff-haven-session-wrap-max-rows' rows shows
its first rows; when its change starts further on, its first row and
then the rows of the change, so the change is always on screen.
Return (ROWS INDENT).  Each row is (START END SKIPPED CHANGED): SKIPPED
counts the chars left out after it, or is nil; CHANGED says whether
they hold part of the change."
  (let* ((body (diff-haven-cell-body cell)) (cols (diff-haven-cell-cols cell))
         (len (length body)) (span (diff-haven-cell-span cell))
         (indent (min (/ width 2)
                      (if (string-match diff-haven-session--indent-regexp body)
                          (aref cols (match-end 0))
                        0)))
         (max-rows (max 1 diff-haven-session-wrap-max-rows))
         (room (lambda (row) (if (= row 0) width (- width indent))))
         (start 0) ranges)
    (while (< start len)
      (let* ((end (max (1+ start) (diff-haven-session--col-index
                                   cols (+ (aref cols start) (funcall room (length ranges))) start)))
             (space (and (< end len)
                         (cl-position ?\s body :from-end t :start (1+ start) :end (1+ end)))))
        (push (cons start (or space end)) ranges)
        (setq start (or space end))
        (while (and (< start len) (eq (aref body start) ?\s)) (cl-incf start))))
    (let* ((ranges (vconcat (nreverse (or ranges (list (cons 0 0))))))
           (n (length ranges))
           (row-of (lambda (i) (or (cl-position-if (lambda (r) (<= (car r) i)) ranges :from-end t) 0)))
           (first-change (and span (funcall row-of (car span))))
           (shown
            (cond
             ((<= n max-rows) (number-sequence 0 (1- n)))
             ((or (null first-change) (< first-change max-rows) (< max-rows 2))
              (number-sequence 0 (1- max-rows)))
             ;; The change is past the first rows: the first row for
             ;; context, then the change's rows, one row before it when
             ;; that still fits.
             (t (let* ((last-change (funcall row-of (max (car span) (1- (cdr span)))))
                       (from (if (and (> first-change 1)
                                      (<= (- last-change first-change) (- max-rows 3)))
                                 (1- first-change)
                               first-change)))
                  (cons 0 (number-sequence from (min (1- n) (+ from max-rows -2))))))))
           (reserve (string-width (format " … +%d" len))))
      (list
       (cl-loop
        for (row next) on shown
        for (s . e) = (aref ranges row)
        for resume = (if next (car (aref ranges next)) len)
        collect
        (if (or (eq next (1+ row)) (and (null next) (= row (1- n))))
            (list s e nil nil)
          ;; Rows are left out after this one: shorten it for the count,
          ;; ending on a word when one fits.
          (let* ((e (if (<= (+ (- (aref cols e) (aref cols s)) reserve) (funcall room row)) e
                      (let* ((fit (diff-haven-session--col-index
                                   cols (- (+ (aref cols s) (funcall room row)) reserve) s))
                             (space (and (> fit (1+ s))
                                         (cl-position ?\s body :from-end t :start (1+ s) :end (1+ fit)))))
                        (or space fit)))))
            (list s e (- resume e) (and span (< (car span) resume) (> (cdr span) e) t)))))
       indent))))

(defun diff-haven-session--cell-lines (cell render side mode width hscroll)
  "CELL's lines in MODE: one line cut at the edges, or its wrapped rows."
  (let ((digits (diff-haven-render-gutter render)))
    (if (or (eq mode 'scroll) (null width))
        (list (diff-haven-session--scroll-line cell digits side width (if (eq mode 'scroll) hscroll 0)))
      (pcase-let* ((`(,rows ,indent) (diff-haven-session--wrap-ranges cell width))
                   (body (diff-haven-cell-body cell))
                   (lead (concat (diff-haven-session--gutter digits "↪") "  " (make-string indent ?\s)))
                   (first t))
        (mapcar (pcase-lambda (`(,s ,e ,skipped ,changed))
                  (prog1 (concat (if first
                                     (concat (diff-haven-session--gutter digits (diff-haven-cell-no cell))
                                             (diff-haven-cell-mark cell) " ")
                                   lead)
                                 (substring body s e)
                                 (when skipped
                                   (propertize (format " … +%d" skipped)
                                               'face (diff-haven-session--edge changed side))))
                    (setq first nil)))
                rows)))))

(defun diff-haven-session--finish-row (lines count digits face row)
  "LINES padded to COUNT with blank rows, in FACE, tagged with ROW, as one string."
  (dolist (line lines)
    (when face (add-face-text-property 0 (length line) face t line)))
  (propertize (string-join
               (append lines (make-list (- count (length lines))
                                        (propertize (make-string (+ digits 3) ?\s) 'face 'diff-haven-blank)))
               "\n")
              'diff-haven-row row))

(defun diff-haven-session--extra-lines (string row)
  "STRING's lines as extra lines before ROW, each ending in a newline.
Every line carries `diff-haven-row' ROW and `diff-haven-extra'.  A last line
without a newline gets one with its last character's properties, so a
background reaching the window edge still does."
  (let ((len (length string)) (start 0) lines)
    (while (< start len)
      (let* ((nl (string-search "\n" string start))
             (line (if nl (substring string start (1+ nl))
                     (let ((part (substring string start)))
                       (concat part (apply #'propertize "\n" (text-properties-at (1- (length part)) part)))))))
        (add-text-properties 0 (length line) (list 'diff-haven-row row 'diff-haven-extra t) line)
        (push line lines)
        (setq start (if nl (1+ nl) len))))
    (nreverse lines)))

(defun diff-haven-session--extras-by-row (extras count)
  "EXTRAS, a list of (ROW SIDE STRING), as a hash table.
It maps ROW to (OLD-LINES . NEW-LINES).  Entries naming a row above
COUNT, or no side, are left out; ROW equal to COUNT means after the
last row."
  (let ((table (make-hash-table)))
    (pcase-dolist (`(,row ,side ,string) extras)
      (when (and (natnump row) (<= row count) (memq side '(old new)) (stringp string))
        (let ((cell (or (gethash row table) (puthash row (cons nil nil) table)))
              (lines (diff-haven-session--extra-lines string row)))
          (if (eq side 'old) (setcar cell (append (car cell) lines))
            (setcdr cell (append (cdr cell) lines))))))
    table))

(defun diff-haven-session-short-line (ratio &optional lead)
  "An extra line RATIO of a text line tall, LEAD (a string) then its newline.
The row's height comes from a space glyph, since a newline alone brings
the default font's height whatever face it wears; `line-height' t keeps
the newline out of the sum.  The newline records RATIO in
`diff-haven-extra-height', so a filler facing this line can match it."
  (concat (or lead "")
          (propertize " " 'display (list 'space :width 0 :height ratio) 'diff-haven-extra-chrome t)
          (propertize "\n" 'line-height t 'diff-haven-extra-height ratio 'diff-haven-extra-chrome t)))

(defun diff-haven-session--pad-extras (lines count row &optional facing)
  "Extra LINES of ROW padded to COUNT with blank filler lines, as one string.
A filler facing a short line on the other side (`diff-haven-session-short-line')
is as short, so the panes do not drift apart by a part of a line."
  (apply #'concat
         (append lines
                 (mapcar (lambda (i)
                           (let* ((other (nth i facing))
                                  (ratio (and other (get-text-property (1- (length other)) 'diff-haven-extra-height other))))
                             (propertize (if ratio (diff-haven-session-short-line ratio) "\n")
                                         'face 'diff-haven-extra-filler 'diff-haven-row row 'diff-haven-extra t)))
                         (number-sequence (length lines) (1- count))))))

(defun diff-haven-session-pane-layout (old new &optional mode old-width new-width hscroll extras)
  "Lay out renders OLD and NEW side by side.
Return (OLD-TEXT NEW-TEXT STARTS SOURCE-STARTS).
MODE `wrap' wraps bodies to OLD-WIDTH and NEW-WIDTH columns and pads the
shorter side, so every row starts on the same line in both texts.
`scroll' cuts every body to its width from column HSCROLL.
EXTRAS is a list of (ROW SIDE STRING): STRING's lines go before ROW's
lines on SIDE, with as many blank filler lines on the other side (see
`diff-haven-session-layout-extras-functions').  STARTS holds the line each
row's block starts on, extra lines included; SOURCE-STARTS the line its
source lines start on.  A ROW equal to the row count puts its lines after
the last row; STARTS and SOURCE-STARTS then have one more element, for
that virtual row."
  (let* ((old-cells (diff-haven-render-cells old)) (new-cells (diff-haven-render-cells new))
         (count (length old-cells)) (starts (make-vector count 0))
         (source-starts (make-vector count 0))
         (by-row (and extras (diff-haven-session--extras-by-row extras count)))
         (line 0) olds news)
    (dotimes (i count)
      (let* ((a (diff-haven-session--cell-lines (aref old-cells i) old 'old mode old-width (or hscroll 0)))
             (b (diff-haven-session--cell-lines (aref new-cells i) new 'new mode new-width (or hscroll 0)))
             (n (max (length a) (length b)))
             (extra (and by-row (gethash i by-row)))
             (x (max (length (car extra)) (length (cdr extra)))))
        (aset starts i line)
        (aset source-starts i (+ line x))
        (push (concat (if extra (diff-haven-session--pad-extras (car extra) x i (cdr extra)) "")
                      (diff-haven-session--finish-row a n (diff-haven-render-gutter old)
                                                  (diff-haven-cell-face (aref old-cells i)) i))
              olds)
        (push (concat (if extra (diff-haven-session--pad-extras (cdr extra) x i (car extra)) "")
                      (diff-haven-session--finish-row b n (diff-haven-render-gutter new)
                                                  (diff-haven-cell-face (aref new-cells i)) i))
              news)
        (cl-incf line (+ x n))))
    (let ((tail (and by-row (gethash count by-row)))
          (old-text (string-join (nreverse olds) "\n"))
          (new-text (string-join (nreverse news) "\n")))
      (if (null tail)
          (list old-text new-text starts source-starts)
        (let ((x (max (length (car tail)) (length (cdr tail)))))
          (list (concat old-text "\n" (diff-haven-session--pad-extras (car tail) x count (cdr tail)))
                (concat new-text "\n" (diff-haven-session--pad-extras (cdr tail) x count (car tail)))
                (vconcat starts (vector line))
                (vconcat source-starts (vector (+ line x)))))))))

(defun diff-haven-session-pane-text (rows side text &optional path)
  "Render ROWS for SIDE (old or new) of TEXT as one string, gutter included.
Lines are not cut or wrapped.  Every line carries a `diff-haven-row' property
with its row index."
  (let ((render (diff-haven-session-pane-render rows side text path)) (i -1))
    (mapconcat (lambda (cell)
                 (cl-incf i)
                 (diff-haven-session--finish-row (diff-haven-session--cell-lines cell render side 'scroll nil 0)
                                             1 (diff-haven-render-gutter render) (diff-haven-cell-face cell) i))
               (diff-haven-render-cells render) "\n")))

;;;; Pane buffers

(defconst diff-haven-session-keys
  '(("C-j" . diff-haven-session-next-hunk) ("C-k" . diff-haven-session-prev-hunk)
    ("C-n" . diff-haven-walkthrough-next) ("C-p" . diff-haven-walkthrough-prev)
    ("J" . diff-haven-session-next-file) ("K" . diff-haven-session-prev-file)
    ("x" . diff-haven-session-toggle-viewed) ("u" . syzygy-park)
    ("P" . diff-haven-session-pause)
    ("q" . diff-haven-session-quit))
  "Keys shared by the panes, the files panel and `hydra-diff-haven'.
Hunk keys match Magit and diff-mode; `v' stays Evil visual selection.")

(defun diff-haven-session-key (command)
  "The key `diff-haven-session-keys' gives COMMAND."
  (car (rassq command diff-haven-session-keys)))

(defun diff-haven-session-bind-keys (map &optional extra)
  "Bind `diff-haven-session-keys', then EXTRA, in MAP and its Evil normal state."
  (let ((keys (append diff-haven-session-keys extra)))
    (dolist (k keys) (define-key map (kbd (car k)) (cdr k)))
    (with-eval-after-load 'evil
      (dolist (k keys) (evil-define-key* 'normal map (kbd (car k)) (cdr k)))))
  map)

(defconst diff-haven-session-long-line-keys
  '(("zh" . diff-haven-session-scroll-left) ("zl" . diff-haven-session-scroll-right)
    ("zH" . diff-haven-session-scroll-left-half) ("zL" . diff-haven-session-scroll-right-half)
    ("zw" . diff-haven-session-toggle-long-lines)
    ("<wheel-left>" . diff-haven-session-scroll-wheel) ("<wheel-right>" . diff-haven-session-scroll-wheel))
  "Pane keys for long lines.  Evil's sideways-scroll keys move both panes.")

(defun diff-haven-session--line-scroll (command count)
  "Scroll with COMMAND by COUNT lines, one more at a time until the start moves.
A hunk band is overlay text before a line, and a window cannot start
inside it: one line of scroll there lands on the same start and nothing
moves.  Three extra lines clear any band."
  (let ((start (window-start)) (n count))
    (funcall command n)
    (while (and (= start (window-start)) (< n (+ count 3)))
      (setq n (1+ n))
      (funcall command n))))

(defun diff-haven-session-scroll-line-down (&optional count)
  "Scroll the pane COUNT lines down, stepping past hunk bands."
  (interactive "p")
  (diff-haven-session--line-scroll (if (fboundp 'evil-scroll-line-down) #'evil-scroll-line-down #'scroll-up)
                               (or count 1)))

(defun diff-haven-session-scroll-line-up (&optional count)
  "Scroll the pane COUNT lines up, stepping past hunk bands."
  (interactive "p")
  (diff-haven-session--line-scroll (if (fboundp 'evil-scroll-line-up) #'evil-scroll-line-up #'scroll-down)
                               (or count 1)))

(defvar diff-haven-pane-mode-map
  (diff-haven-session-bind-keys (make-sparse-keymap)
                            (append diff-haven-session-long-line-keys
                                    '(("RET" . diff-haven-session-visit)
                                      ("gr" . diff-haven-session-refresh)
                                      ("C-e" . diff-haven-session-scroll-line-down)
                                      ("C-y" . diff-haven-session-scroll-line-up))))
  "Keys in a review pane.")

(define-derived-mode diff-haven-pane-mode special-mode "Review"
  "Read-only pane of a review session."
  (setq truncate-lines t)
  (setq-local popper-popup-status 'raised)
  (setq-local scroll-margin 0))

(defun diff-haven-session--pane-render (session index side)
  "Return file INDEX's rendered SIDE of SESSION, rendering it only once.
Loaded texts never change during a session, so neither do their cells;
fontifying a large file is the slow part of every file switch."
  (let* ((files (diff-haven-session-files session))
         (file (aref files index))
         (key (if (eq side 'old) :old-render :new-render)))
    (or (plist-get file key)
        (let ((render (diff-haven-session-pane-render
                       (plist-get file :rows) side
                       (plist-get file (if (eq side 'old) :old-text :new-text))
                       (plist-get file (if (eq side 'old) :old-path :path)))))
          (aset files index (plist-put file key render))
          render))))

(defvar diff-haven-session--prerender-timer nil)

(defun diff-haven-session--prerender (session)
  "Render the files on either side of SESSION's current one.
Best effort: any user input abandons the work."
  (when (eq session diff-haven-session--current)
    (let ((i (diff-haven-session-current session)))
      (dolist (index (list (1+ i) (1- i)))
        (when (and (< -1 index (length (diff-haven-session-files session)))
                   (not (plist-get (diff-haven-session-file session index) :binary))
                   (not (plist-get (diff-haven-session-file session index) :unchanged)))
          (ignore-errors
            (diff-haven-session-load
             session index
             (lambda (&optional error)
               (unless error
                 (while-no-input
                   (dolist (side '(old new))
                     (diff-haven-session--pane-render session index side))))))))))))

(defun diff-haven-session--schedule-prerender (session)
  (when (timerp diff-haven-session--prerender-timer)
    (cancel-timer diff-haven-session--prerender-timer))
  (setq diff-haven-session--prerender-timer
        (run-with-idle-timer 0.3 nil #'diff-haven-session--prerender session)))

(defun diff-haven-session--pane-buffer (session index side)
  "Create the pane buffer for file INDEX, SIDE of SESSION."
  (let* ((file (diff-haven-session-file session index))
         (name (format "*review %s: %s*" side (plist-get file :path)))
         (buffer (generate-new-buffer name)))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (cond
         ((plist-get file :binary)
          (insert (propertize "binary file, nothing to compare" 'face 'shadow)))
         ((plist-get file :unchanged)
          (insert (propertize (if-let ((mode (plist-get file :mode)))
                                  (format "mode %s -> %s, content unchanged" (car mode) (cdr mode))
                                "renamed, content unchanged")
                              'face 'shadow)))))
      (diff-haven-pane-mode)
      ;; The text itself waits for a window: its width decides the layout.
      (setq diff-haven-pane--diff (not (or (plist-get file :binary) (plist-get file :unchanged))))
      (add-hook 'window-size-change-functions #'diff-haven-session--pane-resized nil t)
      (setq diff-haven-pane--text-column
            (+ 3 (diff-haven-session--gutter-width
                  (or (plist-get file (if (eq side 'old) :old-text :new-text)) ""))))
      (setq default-directory (diff-haven-session-directory session))
      (setq diff-haven-pane--session session diff-haven-pane--side side diff-haven-pane--file-index index)
      (setq header-line-format
            (format " %s  %s  %s"
                    (upcase (symbol-name side))
                    (pcase (list side (plist-get file :kind))
                      ('(old added) "(new file)")
                      ('(new deleted) "(deleted)")
                      (_ (plist-get file (if (eq side 'old) :old-path :path))))
                    (diff-haven-source-range-label (diff-haven-session-source session))))
      (set-buffer-modified-p nil)
      (goto-char (point-min)))
    buffer))

(defun diff-haven-session--kill-panes (session)
  (dolist (b (list (diff-haven-session-old-buffer session) (diff-haven-session-new-buffer session)))
    (when (buffer-live-p b) (kill-buffer b))))

(defvar-local diff-haven-pane--rail nil "Overlay marking the current hunk.")
(defvar-local diff-haven-pane--text-column 0 "Column where a pane's text starts, after the gutter.")

(defun diff-haven-session--text-column (buffer)
  (buffer-local-value 'diff-haven-pane--text-column buffer))

(defun diff-haven-session--flash (start end)
  "Pulse START..END in the current buffer: hold, then fade out.
Emacs's pulse keeps one global overlay, so a second pane would cancel the
first; each pane gets its own overlay here."
  (let* ((o (make-overlay start end))
         (from (or (face-background 'diff-haven-flash nil t) "#7a4a1f"))
         (to "#1d2021") (hold 0.2) (step 0.05) (steps 8)
         (rgb (lambda (hex) (mapcar (lambda (i) (string-to-number (substring hex i (+ i 2)) 16))
                                    '(1 3 5)))))
    (overlay-put o 'diff-haven-flash t)
    (overlay-put o 'priority 100)
    (overlay-put o 'face `(:background ,from :extend t))
    (when (and (string-prefix-p "#" from) (= (length from) 7))
      (dotimes (i steps)
        (let* ((a (/ (float (1+ i)) steps))
               (color (apply #'format "#%02x%02x%02x"
                             (cl-mapcar (lambda (f b) (round (+ (* (- 1 a) f) (* a b))))
                                        (funcall rgb from) (funcall rgb to)))))
          (run-at-time (+ hold (* i step)) nil
                       (lambda () (when (overlay-buffer o)
                                    (overlay-put o 'face `(:background ,color :extend t))))))))
    (run-at-time (+ hold (* steps step) step) nil #'delete-overlay o)))

(defun diff-haven-session--hunk-column (session hunk)
  "Display column of the first change in HUNK, 0 when a row changes whole."
  (let* ((rows (plist-get (diff-haven-session-file session) :rows))
         (cells (diff-haven-render-cells
                 (diff-haven-session--pane-render session (diff-haven-session-current session) 'new)))
         (row (plist-get hunk :start)))
    (apply #'min
           (mapcar (lambda (r)
                     (prog1 (if (and (eq (plist-get r :kind) 'both)
                                     (stringp (plist-get r :old)) (stringp (plist-get r :new)))
                                (let ((cols (diff-haven-cell-cols (aref cells row))))
                                  (aref cols (min (car (diff-haven-session--changed-span
                                                        (plist-get r :old) (plist-get r :new)))
                                                  (1- (length cols)))))
                              0)
                       (cl-incf row)))
                   (cl-subseq rows (plist-get hunk :start)
                              (min (length rows) (1+ (plist-get hunk :end))))))))

(defun diff-haven-session--row-position (buffer row)
  "Return the buffer position of the first line of ROW's block in BUFFER.
That is its first extra line when it has any, as the hunk bands and the
walkthrough dimming want; `diff-haven-session--source-position' skips them."
  (with-current-buffer buffer
    (save-excursion
      (goto-char (point-min))
      (let ((starts diff-haven-pane--starts))
        (if (and starts (>= row (length starts)))
            (goto-char (point-max))
          (forward-line (if starts (aref starts row) row))))
      (point))))

(defun diff-haven-session--source-position (buffer row)
  "Return the buffer position of ROW's first source line in BUFFER.
That is past any extra lines before it."
  (with-current-buffer buffer
    (let ((sources diff-haven-pane--source-starts))
      (if (and sources (< row (length sources)))
          (save-excursion (goto-char (point-min)) (forward-line (aref sources row)) (point))
        (diff-haven-session--row-position buffer row)))))

(defun diff-haven-session--row-at (pos)
  "The row of the line at POS in this pane.  Wrapped rows share it, and so
do the extra lines before it."
  (save-excursion (goto-char pos) (get-text-property (line-beginning-position) 'diff-haven-row)))

(defun diff-haven-session--extra-at (pos)
  "Non-nil when the line at POS in this pane is an extra line, not a source line."
  (save-excursion (goto-char pos) (get-text-property (line-beginning-position) 'diff-haven-extra)))

(defun diff-haven-session--anchor-at (pos)
  "Where the line at POS is in this pane, as (ROW . EXTRA), or nil.
EXTRA is the line's index among ROW's extra lines, or nil on a source line."
  (when-let ((row (diff-haven-session--row-at pos)))
    (cons row (and (diff-haven-session--extra-at pos)
                   (save-excursion
                     (goto-char pos)
                     (count-lines (diff-haven-session--row-position (current-buffer) row)
                                  (line-beginning-position)))))))

(defun diff-haven-session--anchor-position (buffer anchor)
  "The position ANCHOR, from `diff-haven-session--anchor-at', has in BUFFER now.
A source line is its row's first source line.  An extra line stays among
its row's extra lines, or falls to the row's source when they are gone."
  (let* ((row (car anchor)) (extra (cdr anchor))
         (source (diff-haven-session--source-position buffer row)))
    (if (null extra) source
      (let ((start (diff-haven-session--row-position buffer row)))
        (if (>= start source) source
          (with-current-buffer buffer
            (save-excursion
              (goto-char start)
              (forward-line extra)
              (min (point) (progn (goto-char source) (line-beginning-position 0))))))))))

(defun diff-haven-session--pane-width (buffer)
  "Columns BUFFER's window leaves for line text: less the gutter, the
hunk rail, the edge mark and the column Emacs keeps for its own."
  (let ((window (get-buffer-window buffer t)))
    (max 10 (- (if window (window-body-width window) (/ (frame-width) 2))
               (diff-haven-session--text-column buffer) 3))))

(defun diff-haven-session--fill-pane (buffer text starts layout &optional source-starts extras)
  "Replace BUFFER's text, keeping the line at its window's top and point's line.
Both are kept by row: a source line comes back to its row's source, a
line among a row's extra lines to that line of them.  STARTS,
SOURCE-STARTS and EXTRAS are the new layout's, LAYOUT its cache key."
  (with-current-buffer buffer
    (let* ((window (get-buffer-window buffer t))
           (pos (if window (window-point window) (point)))
           (here (and diff-haven-pane--layout (diff-haven-session--anchor-at pos)))
           (column (and here (save-excursion (goto-char pos) (current-column))))
           (top (and here window (diff-haven-session--anchor-at (window-start window))))
           (inhibit-read-only t))
      (remove-overlays (point-min) (point-max) 'diff-haven-flash t)
      (erase-buffer)
      (insert text)
      (setq diff-haven-pane--starts starts diff-haven-pane--source-starts source-starts
            diff-haven-pane--layout layout diff-haven-pane--extras extras)
      (set-buffer-modified-p nil)
      (goto-char (if here (diff-haven-session--anchor-position buffer here) (point-min)))
      (when column (move-to-column column))
      (when window
        (set-window-point window (point))
        (set-window-start window (if top (diff-haven-session--anchor-position buffer top) (point-min)))
        (set-window-hscroll window 0)))))

(defun diff-haven-session--place-rail (session)
  "Mark SESSION's current hunk with the rail in both panes."
  (when-let ((hunk (nth (diff-haven-session-hunk session)
                        (plist-get (diff-haven-session-file session) :hunks))))
    (dolist (buffer (list (diff-haven-session-old-buffer session) (diff-haven-session-new-buffer session)))
      (when (and (buffer-live-p buffer) (buffer-local-value 'diff-haven-pane--diff buffer))
        (with-current-buffer buffer
          ;; From the first source line: extra lines above the hunk sit
          ;; between its band and its rail.
          (let ((start (diff-haven-session--source-position buffer (plist-get hunk :start)))
                (end (diff-haven-session--row-position buffer (1+ (plist-get hunk :end)))))
            (unless (overlayp diff-haven-pane--rail)
              (setq diff-haven-pane--rail (make-overlay start end)))
            (move-overlay diff-haven-pane--rail start end)
            (overlay-put diff-haven-pane--rail 'line-prefix (propertize " " 'face 'diff-haven-rail))))))))

(defun diff-haven-session--layout-extras (session index)
  "The extra lines for file INDEX of SESSION.
They come from `diff-haven-session-layout-extras-functions'.  A function
that fails is reported and skipped: a layout runs on every resize, and
must not stop there."
  (let (extras)
    (run-hook-wrapped 'diff-haven-session-layout-extras-functions
                      (lambda (fn)
                        (with-demoted-errors "Review extra lines: %S"
                          (setq extras (append extras (funcall fn session index))))
                        nil))
    extras))

(defun diff-haven-session--ensure-layout (session)
  "Lay SESSION's panes out again unless they already fit their windows.
Both panes are laid out together: wrapping pads each against the other.
Changed extra lines count as not fitting.  Return non-nil when it laid
the panes out."
  (let ((old (diff-haven-session-old-buffer session)) (new (diff-haven-session-new-buffer session)))
    (when (and (buffer-live-p old) (buffer-live-p new)
               (buffer-local-value 'diff-haven-pane--diff new))
      (let* ((mode diff-haven-session-long-lines)
             (hscroll (if (eq mode 'scroll) (diff-haven-session-hscroll session) 0))
             (old-width (diff-haven-session--pane-width old))
             (new-width (diff-haven-session--pane-width new))
             (want-old (list mode old-width hscroll))
             (want-new (list mode new-width hscroll))
             (index (buffer-local-value 'diff-haven-pane--file-index new))
             (extras (diff-haven-session--layout-extras session index)))
        (unless (and (equal want-old (buffer-local-value 'diff-haven-pane--layout old))
                     (equal want-new (buffer-local-value 'diff-haven-pane--layout new))
                     (equal extras (buffer-local-value 'diff-haven-pane--extras old))
                     (equal extras (buffer-local-value 'diff-haven-pane--extras new)))
          (pcase-let ((`(,old-text ,new-text ,starts ,sources)
                       (diff-haven-session-pane-layout (diff-haven-session--pane-render session index 'old)
                                                   (diff-haven-session--pane-render session index 'new)
                                                   mode old-width new-width hscroll extras)))
            (diff-haven-session--fill-pane old old-text starts want-old sources extras)
            (diff-haven-session--fill-pane new new-text starts want-new sources extras))
          (diff-haven-session--place-rail session)
          (run-hook-with-args 'diff-haven-session-layout-hook session)
          t)))))

(defun diff-haven-session--pane-resized (window)
  "Fit the panes again after WINDOW, showing one of them, changes size."
  (with-current-buffer (window-buffer window)
    (when (and diff-haven-pane--session (eq diff-haven-pane--session diff-haven-session--current))
      (diff-haven-session--ensure-layout diff-haven-pane--session))))

(defun diff-haven-session--paint-hunk (session)
  "Move the rail and both windows to the current hunk of SESSION.
In scroll mode both panes also cut from a column that shows its first
change; they redraw instead of scrolling the window, so the gutter stays."
  (let* ((file (diff-haven-session-file session))
         (hunk (nth (diff-haven-session-hunk session) (plist-get file :hunks)))
         (old (diff-haven-session-old-buffer session)) (new (diff-haven-session-new-buffer session)))
    (when (and hunk (buffer-live-p old) (buffer-live-p new)
               (buffer-local-value 'diff-haven-pane--diff new))
      (let ((column (diff-haven-session--hunk-column session hunk)))
        (when (eq diff-haven-session-long-lines 'scroll)
          (let ((width (min (diff-haven-session--pane-width old) (diff-haven-session--pane-width new))))
            (setf (diff-haven-session-hscroll session)
                  (min (diff-haven-session--hscroll-limit session)
                       (if (< (+ column 8) width) 0 (max 0 (- column (/ width 3))))))))
        (diff-haven-session--ensure-layout session)
        (diff-haven-session--place-rail session)
        (dolist (buffer (list old new))
          (with-current-buffer buffer
            ;; The hunk's source lines, below any extra lines before it.
            (let ((start (diff-haven-session--source-position buffer (plist-get hunk :start)))
                  (end (diff-haven-session--row-position buffer (1+ (plist-get hunk :end)))))
              (when diff-haven-session-pulse (diff-haven-session--flash start end))
              (goto-char start)
              ;; Point on the change, as far as the layout shows it.
              (move-to-column (+ diff-haven-pane--text-column
                                 (if (eq diff-haven-session-long-lines 'scroll)
                                     (max 0 (- column (diff-haven-session-hscroll session)))
                                   0)))
              ;; Commands also run from the files frame; search every frame.
              (when-let ((w (get-buffer-window buffer t)))
                (set-window-start w (diff-haven-session--row-position
                                     buffer (max 0 (- (plist-get hunk :start) 3))))
                (set-window-point w (point))))))))))

(defun diff-haven-session--other-pane-window (window)
  "The window showing the pane that faces WINDOW's, or nil."
  (with-current-buffer (window-buffer window)
    (when-let* ((s diff-haven-pane--session)
                (other (if (eq diff-haven-pane--side 'old) (diff-haven-session-new-buffer s)
                         (diff-haven-session-old-buffer s))))
      (and (buffer-live-p other) (get-buffer-window other t)))))

(defun diff-haven-session--viewport (window)
  "WINDOW's start and pixel offset within its top line, as a cons."
  (cons (window-start window) (window-vscroll window t)))

(defun diff-haven-session--level (source target)
  "Put TARGET at SOURCE's line and pixel offset, and mark both windows seen.
Every row takes the same number of lines in both panes, so line N of one
is level with line N of the other.  The forced start brings TARGET's
point into view; the offset is set with PRESERVE, so that redisplay keeps
it instead of cancelling it as a forced start otherwise does."
  (let* ((line (with-current-buffer (window-buffer source)
                 (save-excursion (goto-char (window-start source)) (1- (line-number-at-pos)))))
         (pixels (window-vscroll source t))
         (pos (with-current-buffer (window-buffer target)
                (save-excursion (goto-char (point-min)) (forward-line line) (point)))))
    (set-window-start target pos nil)
    (set-window-vscroll target pixels t t)
    (diff-haven-session--keep-point-in-view target line pixels
                                        (with-current-buffer (window-buffer source)
                                          (1- (line-number-at-pos (window-point source)))))
    (set-window-parameter source 'diff-haven-pane-seen (diff-haven-session--viewport source))
    (set-window-parameter target 'diff-haven-pane-seen (diff-haven-session--viewport target))))

(defun diff-haven-session--keep-point-in-view (window start pixels line)
  "Move WINDOW's point to LINE unless it is in view from START with PIXELS clipped.
Redisplay scrolls a window back to a point it cannot show, and a forced
start does not reliably move the point first; so the follower's point
goes to the driver's line, which the driver is showing in full.  In view
means on a line fully shown: not the first when PIXELS clips it, and
short of the last two, which may be partial."
  (let* ((at (with-current-buffer (window-buffer window)
               (1- (line-number-at-pos (window-point window)))))
         (first (if (> pixels 0) (1+ start) start))
         (last (+ start (window-body-height window) -3)))
    (unless (<= first at last)
      (set-window-point window (with-current-buffer (window-buffer window)
                                 (save-excursion (goto-char (point-min)) (forward-line line) (point)))))))

(defun diff-haven-session--follow (window)
  "Level the other pane with WINDOW when WINDOW moved since it was last seen.
On `pre-redisplay-functions' in both panes.  The pane that moved drives
and the other follows, wherever the move came from: a trackpad glide
sets a new start and offset without ever running `window-scroll-functions'.
A pane just leveled has nothing new to report, so nothing reflects back."
  (let ((now (diff-haven-session--viewport window)))
    (unless (equal now (window-parameter window 'diff-haven-pane-seen))
      (let ((other (diff-haven-session--other-pane-window window)))
        (if other (diff-haven-session--level window other)
          (set-window-parameter window 'diff-haven-pane-seen now))))))

(defun diff-haven-session--sync-scroll (window _start)
  "Level the other pane after redisplay itself scrolled WINDOW to show point.
That scroll comes after `pre-redisplay-functions' ran, so this catches it."
  (diff-haven-session--follow window))

(defun diff-haven-session--display (session)
  "Show both panes of SESSION side by side in its frame.
The two pane windows are made once; later files reuse them, so side
windows (the panel) are left alone and nothing flickers."
  (with-selected-frame (diff-haven-session-frame session)
    (let ((old (diff-haven-session-old-buffer session)) (new (diff-haven-session-new-buffer session))
          (lw (diff-haven-session-old-window session)) (rw (diff-haven-session-new-window session)))
      (unless (and (window-live-p lw) (window-live-p rw))
        ;; Never split from a side window: `delete-other-windows' would
        ;; leave the survivor tagged as a side window.
        (select-window
         (or (seq-find (lambda (w) (not (window-parameter w 'window-side)))
                       (window-list (diff-haven-session-frame session) 'nomini))
             (selected-window)))
        (let ((ignore-window-parameters t)) (delete-other-windows))
        (setq lw (selected-window) rw (split-window-right))
        (setf (diff-haven-session-old-window session) lw
              (diff-haven-session-new-window session) rw))
      (set-window-buffer lw old)
      (set-window-buffer rw new)
      (dolist (b (list old new))
        (with-current-buffer b
          (add-hook 'pre-redisplay-functions #'diff-haven-session--follow nil t)
          (add-hook 'window-scroll-functions #'diff-haven-session--sync-scroll nil t)))
      (select-window rw)
      (run-hook-with-args 'diff-haven-session-display-hook session))))

(defun diff-haven-session-show (index &optional hunk viewed)
  "Show file INDEX, selecting HUNK after it loads.
HUNK -1 selects its last hunk.  Mark VIEWED only after navigation succeeds."
  (let* ((session (diff-haven-session--require))
         (request (make-symbol "diff-haven-request")))
    (unless (and (integerp index) (<= 0 index)
                 (< index (length (diff-haven-session-files session))))
      (user-error "No such review file"))
    (setf (diff-haven-session-request session) request)
    (diff-haven-session-load
     session index
     (lambda (&optional error)
       (when (and (eq session diff-haven-session--current)
                  (eq request (diff-haven-session-request session))
                  (frame-live-p (diff-haven-session-frame session)))
         (if error
             (progn (diff-haven-session--notify session) (message "Review: %s" error))
           (let ((old (diff-haven-session-old-buffer session))
		 (new (diff-haven-session-new-buffer session))
		 (next-old (diff-haven-session--pane-buffer session index 'old))
		 next-new)
             (condition-case err
		 (setq next-new (diff-haven-session--pane-buffer session index 'new))
               (error (kill-buffer next-old) (signal (car err) (cdr err))))
             (setf (diff-haven-session-current session) index
                   (diff-haven-session-hscroll session) 0
                   (diff-haven-session-hunk session)
                   (max 0 (min (or hunk 0)
                               (1- (length (plist-get (diff-haven-session-file session index) :hunks)))))
                   (diff-haven-session-old-buffer session) next-old
                   (diff-haven-session-new-buffer session) next-new)
             (when (eq hunk -1)
               (setf (diff-haven-session-hunk session)
                     (max 0 (1- (length (plist-get (diff-haven-session-file session) :hunks))))))
             (diff-haven-session--display session)
             (dolist (buffer (list old new))
               (when (buffer-live-p buffer) (kill-buffer buffer)))
             (when viewed (diff-haven-session--mark-viewed session viewed))
             (diff-haven-session--ensure-layout session)
             (diff-haven-session--paint-hunk session)
             (diff-haven-session--notify session)
             (diff-haven-session--schedule-prerender session))))))))

;;;; Commands

(defun diff-haven-session--require ()
  (or diff-haven-session--current (user-error "No review session is running")))

(defun diff-haven-session--mark-viewed (session index)
  (cl-pushnew index (diff-haven-session-viewed session)))

(defun diff-haven-session-next-file ()
  "Mark the current file viewed and show the next one."
  (interactive)
  (let* ((s (diff-haven-session--require)) (i (diff-haven-session-current s)))
    (when (>= (1+ i) (length (diff-haven-session-files s)))
      (user-error "Last file of the review"))
    (diff-haven-session-show (1+ i) nil i)))

(defun diff-haven-session-prev-file ()
  "Show the previous file without changing viewed marks."
  (interactive)
  (let* ((s (diff-haven-session--require)) (i (diff-haven-session-current s)))
    (when (zerop i) (user-error "First file of the review"))
    (diff-haven-session-show (1- i))))

(defun diff-haven-session-next-hunk ()
  "Move to the next hunk of this file.  Only file keys change files."
  (interactive)
  (let* ((s (diff-haven-session--require))
         (hunks (plist-get (diff-haven-session-file s) :hunks)))
    (unless (< (1+ (diff-haven-session-hunk s)) (length hunks))
      (user-error "Last hunk in this file"))
    (cl-incf (diff-haven-session-hunk s))
    (diff-haven-session--paint-hunk s)
    (diff-haven-session--notify s)))

(defun diff-haven-session-prev-hunk ()
  "Move to the previous hunk of this file.  Only file keys change files."
  (interactive)
  (let ((s (diff-haven-session--require)))
    (unless (> (diff-haven-session-hunk s) 0)
      (user-error "First hunk in this file"))
    (cl-decf (diff-haven-session-hunk s))
    (diff-haven-session--paint-hunk s)
    (diff-haven-session--notify s)))

(defun diff-haven-session-toggle-long-lines ()
  "Switch the panes between wrapping long lines and scrolling both sideways.
Both panes go back to the current hunk, scrolled to its first change."
  (interactive)
  (setq diff-haven-session-long-lines (if (eq diff-haven-session-long-lines 'scroll) 'wrap 'scroll))
  (when-let ((s diff-haven-session--current))
    (setf (diff-haven-session-hscroll s) 0)
    (diff-haven-session--ensure-layout s)
    (diff-haven-session--paint-hunk s)
    (diff-haven-session--notify s))
  (message "Review: long lines %s"
           (if (eq diff-haven-session-long-lines 'scroll) "scroll, zh/zl move both panes" "wrap")))

(defun diff-haven-session--hscroll-limit (session)
  "The furthest column SESSION's panes scroll to: the widest line's end at the edge."
  (let* ((old (diff-haven-session-old-buffer session)) (new (diff-haven-session-new-buffer session))
         (index (buffer-local-value 'diff-haven-pane--file-index new)))
    (max 0
         (- (diff-haven-session--widest (diff-haven-session--pane-render session index 'old))
            (diff-haven-session--pane-width old))
         (- (diff-haven-session--widest (diff-haven-session--pane-render session index 'new))
            (diff-haven-session--pane-width new)))))

(defun diff-haven-session--scroll-by (delta)
  "Scroll both panes DELTA columns sideways, no further than the widest line."
  (let* ((s (diff-haven-session--require))
         (old (diff-haven-session-old-buffer s)) (new (diff-haven-session-new-buffer s)))
    (unless (eq diff-haven-session-long-lines 'scroll)
      (user-error "Long lines wrap in this view; zw scrolls them instead"))
    (when (and (buffer-live-p old) (buffer-live-p new) (buffer-local-value 'diff-haven-pane--diff new))
      (setf (diff-haven-session-hscroll s)
            (max 0 (min (diff-haven-session--hscroll-limit s) (+ (diff-haven-session-hscroll s) delta))))
      (diff-haven-session--ensure-layout s)
      (force-mode-line-update t))))

(defun diff-haven-session-scroll-right (&optional count)
  "Scroll both panes right by COUNT times `diff-haven-session-scroll-step' columns."
  (interactive "p")
  (diff-haven-session--scroll-by (* (or count 1) diff-haven-session-scroll-step)))

(defun diff-haven-session-scroll-left (&optional count)
  "Scroll both panes left by COUNT times `diff-haven-session-scroll-step' columns."
  (interactive "p")
  (diff-haven-session--scroll-by (- (* (or count 1) diff-haven-session-scroll-step))))

(defun diff-haven-session-scroll-right-half ()
  "Scroll both panes right by half their width."
  (interactive)
  (diff-haven-session--scroll-by
   (/ (diff-haven-session--pane-width (diff-haven-session-new-buffer (diff-haven-session--require))) 2)))

(defun diff-haven-session-scroll-left-half ()
  "Scroll both panes left by half their width."
  (interactive)
  (diff-haven-session--scroll-by
   (- (/ (diff-haven-session--pane-width (diff-haven-session-new-buffer (diff-haven-session--require))) 2))))

(defun diff-haven-session-scroll-wheel (event)
  "Scroll both panes sideways for a sideways trackpad swipe or a tilted wheel.
Wrapped panes have nothing to scroll, so there it does nothing."
  (interactive "e")
  (when (eq diff-haven-session-long-lines 'scroll)
    (let ((right (eq (event-basic-type event) 'wheel-right)))
      (when (bound-and-true-p mouse-wheel-flip-direction) (setq right (not right)))
      (diff-haven-session--scroll-by (if right 2 -2)))))

(defun diff-haven-session-toggle-viewed ()
  "Toggle the viewed mark on the current file."
  (interactive)
  (let* ((s (diff-haven-session--require)) (i (diff-haven-session-current s)))
    (if (memq i (diff-haven-session-viewed s))
        (setf (diff-haven-session-viewed s) (delq i (diff-haven-session-viewed s)))
      (diff-haven-session--mark-viewed s i))
    (diff-haven-session--notify s)))

(defun diff-haven-session-quit (&optional ask)
  "Close review buffers and owned frames, restoring an in-place layout.
With ASK, as when called interactively, a function on
`diff-haven-session-quit-query-functions' can keep the review."
  (interactive (list t))
  (when-let ((s diff-haven-session--current))
    (when (and ask (not (run-hook-with-args-until-failure 'diff-haven-session-quit-query-functions s)))
      (user-error "Review kept"))
    (run-hook-with-args 'diff-haven-session-quit-functions s)
    (setq diff-haven-session--current nil)
    (diff-haven-session--kill-panes s)
    (when (buffer-live-p (diff-haven-session-panel s)) (kill-buffer (diff-haven-session-panel s)))
    (when (frame-live-p (diff-haven-session-panel-frame s))
      (delete-frame (diff-haven-session-panel-frame s)))
    (if (diff-haven-session-own-frame s)
        (when (frame-live-p (diff-haven-session-frame s))
          (delete-frame (diff-haven-session-frame s)))
      (when (and (frame-live-p (diff-haven-session-frame s)) (diff-haven-session-layout s))
        (set-window-configuration (diff-haven-session-layout s))))
    (run-hook-with-args 'diff-haven-session-update-hook nil)))

(defun diff-haven-session--frame-deleted (frame)
  "Clean up a review when either of its frames is closed manually."
  (when-let ((s diff-haven-session--current))
    (when (memq frame (list (diff-haven-session-frame s) (diff-haven-session-panel-frame s)))
      ;; The caller is already deleting FRAME; do not delete it recursively
      ;; or restore a layout into it.
      (if (eq frame (diff-haven-session-frame s))
          (setf (diff-haven-session-frame s) nil)
        (setf (diff-haven-session-panel-frame s) nil))
      (diff-haven-session-quit))))

(add-hook 'delete-frame-functions #'diff-haven-session--frame-deleted)

;;;; Pane state, visiting and returning

(defun diff-haven-session-pane-state (session)
  "The row at point and at the top of each of SESSION's pane windows.
On an extra line, :row-extra or :top-extra says which of the row's."
  (cl-flet ((one (buffer)
              (when (and (buffer-live-p buffer) (buffer-local-value 'diff-haven-pane--diff buffer))
                (with-current-buffer buffer
                  (let* ((w (get-buffer-window buffer t))
                         (here (diff-haven-session--anchor-at (if w (window-point w) (point))))
                         (top (and w (diff-haven-session--anchor-at (window-start w)))))
                    (append (list :row (car here) :top (car top))
                            (and (cdr here) (list :row-extra (cdr here)))
                            (and (cdr top) (list :top-extra (cdr top)))))))))
    (list :old (one (diff-haven-session-old-buffer session))
          :new (one (diff-haven-session-new-buffer session)))))

(defun diff-haven-session-restore-pane-state (session state)
  "Put SESSION's pane windows back at the rows STATE recorded."
  (dolist (side '(old new))
    (let ((one (plist-get state (if (eq side 'old) :old :new)))
          (buffer (if (eq side 'old) (diff-haven-session-old-buffer session)
                    (diff-haven-session-new-buffer session))))
      (when-let* ((row (plist-get one :row))
                  (_ (buffer-live-p buffer))
                  (w (get-buffer-window buffer t)))
        (let ((pos (diff-haven-session--anchor-position buffer (cons row (plist-get one :row-extra)))))
          (with-current-buffer buffer (goto-char pos))
          (set-window-point w pos))
        (when-let ((top (plist-get one :top)))
          (set-window-start w (diff-haven-session--anchor-position
                               buffer (cons top (plist-get one :top-extra)))))))))

(defun diff-haven-session--file-link (session file side line)
  "The real file SESSION's origin names for FILE's SIDE at LINE, or nil."
  (let* ((origin-file (plist-put (plist-put (copy-sequence file) :side side)
                                 :origin-path (if (eq side 'old)
                                                  (or (plist-get file :old-path) (plist-get file :path))
                                                (plist-get file :path))))
         (link (plist-get (funcall (diff-haven-source-origin (diff-haven-session-source session))
                                   origin-file line line)
                          :link)))
    (and (stringp link) (string-match "\\`file:\\(.*\\)::[0-9]+\\'" link)
         (expand-file-name (match-string 1 link)))))

(defun diff-haven-session--open-location (session file side line &optional path)
  "Open FILE's SIDE at LINE in the selected window.
`diff-haven-session-visit-functions' go first; then the file SESSION's origin
links to, or PATH when the caller has already resolved it."
  (or (run-hook-with-args-until-success 'diff-haven-session-visit-functions session file side line)
      (let ((path (or path (diff-haven-session--file-link session file side line)
                      (user-error "This review cannot open %s" (plist-get file :path)))))
        (switch-to-buffer (find-file-noselect path))
        (goto-char (point-min))
        (forward-line (1- line))
        (when (eq side 'old)
          (message "Line %d is from the old side; the file on disk may differ" line))
        t)))

(defun diff-haven-session--other-frame (session)
  "A visible frame that is not one of SESSION's review frames."
  (seq-find (lambda (f) (not (memq f (list (diff-haven-session-frame session)
                                           (diff-haven-session-panel-frame session)))))
            (visible-frame-list)))

(autoload 'diff-haven-session-pause "diff-haven-store" nil t)
(autoload 'diff-haven-session-resume "diff-haven-store" nil t)
(autoload 'diff-haven-session-refresh "diff-haven-store" nil t)
(autoload 'diff-haven-walkthrough-next "diff-haven-walkthrough" nil t)
(autoload 'diff-haven-walkthrough-prev "diff-haven-walkthrough" nil t)

(defun diff-haven-session--visit-with-style (session open)
  "Arrange windows as `diff-haven-session-visit-style' says, then call OPEN there.
OPEN shows a buffer in the selected window.  Returns that window."
  (pcase diff-haven-session-visit-style
    ('in-frame
     (setf (diff-haven-session-return-state session) (diff-haven-session-pane-state session))
     (select-window (diff-haven-session-new-window session))
     (funcall open)
     (let ((ignore-window-parameters t)) (delete-other-windows)))
    ('main-frame
     (setf (diff-haven-session-return-state session) (diff-haven-session-pane-state session))
     (let ((frame (or (diff-haven-session--other-frame session) (make-frame))))
       (select-frame-set-input-focus frame)
       (funcall open)))
    (_
     ;; A failure after the pause resumes the review before the error goes on.
     (diff-haven-session-pause)
     (condition-case err (funcall open)
       (error (diff-haven-session-resume) (signal (car err) (cdr err))))))
  (selected-window))

(defun diff-haven-session-open-path (session path)
  "Open the file PATH from SESSION, as `diff-haven-session-visit-style' says.
For callers that already know the file, such as a file link in a Quick
Ask answer.  Returns the window showing it."
  (diff-haven-session--visit-with-style
   session (lambda () (switch-to-buffer (find-file-noselect path)))))

(defun diff-haven-session-visit ()
  "Open the real file at the line under point, as `diff-haven-session-visit-style' says.
On extra lines, such as the walkthrough card, open the line they stand above."
  (interactive)
  (let* ((s (diff-haven-session--require))
         (selection (diff-haven-session-pane-selection (point) (point)))
         (file (diff-haven-session-file s diff-haven-pane--file-index))
         (side diff-haven-pane--side)
         (line (plist-get selection :start))
         ;; Pause only once opening can proceed: visit functions can only
         ;; be asked by running them, so resolve the path up front.
         (path (unless (memq diff-haven-session-visit-style '(in-frame main-frame))
                 (let ((path (diff-haven-session--file-link s file side line)))
                   (unless (or path diff-haven-session-visit-functions)
                     (user-error "This review cannot open %s" (plist-get file :path)))
                   path))))
    (diff-haven-session--visit-with-style
     s (lambda () (diff-haven-session--open-location s file side line path)))))

(defun diff-haven-session-return ()
  "Bring the live review's panes back after `diff-haven-session-visit'."
  (interactive)
  (let ((s (diff-haven-session--require)))
    (when (frame-live-p (diff-haven-session-frame s))
      (select-frame-set-input-focus (diff-haven-session-frame s)))
    (diff-haven-session--display s)
    (diff-haven-session--ensure-layout s)
    (when-let ((state (diff-haven-session-return-state s)))
      (diff-haven-session-restore-pane-state s state)
      (setf (diff-haven-session-return-state s) nil))))

(defun diff-haven-session-start (source)
  "Start reviewing SOURCE and return the session."
  (let ((files (vconcat (copy-tree (funcall (diff-haven-source-files source))))))
    (when (zerop (length files)) (user-error "Nothing to review: no changed files"))
    (when diff-haven-session--current
      (let ((diff-haven-session--replacing t)) (diff-haven-session-quit)))
    (let* ((pop-out (and diff-haven-session-pop-out (diff-haven-frame-graphic-p)))
           (layout (unless pop-out (current-window-configuration)))
           (frame (if pop-out
                      (save-selected-window
                        (diff-haven-frame-create (diff-haven-frame-parameters
                                     '((name . "Review diff") (title . "Review diff") (width . 160)
                                       (height . 45) (no-focus-on-map . t)))))
                    (selected-frame)))
           (session (make-diff-haven-session
                    :source source :files files :current 0 :hunk 0 :viewed nil
                    :directory (or (diff-haven-source-directory source) default-directory)
                    :layout layout :frame frame :own-frame pop-out)))
      (setq diff-haven-session--current session)
      (condition-case err
          (progn
            (diff-haven-session-show 0)
            (when pop-out (diff-haven-frame-place frame diff-haven-session-display))
            (when pop-out (select-frame-set-input-focus frame)))
        (error (diff-haven-session-quit) (signal (car err) (cdr err))))
      session)))


(defvar diff-haven-panel--session)

(defun diff-haven-session--extra-text (begin end)
  "The text of extra lines from BEGIN to END, without their chrome.
Characters with a non-nil `diff-haven-extra-chrome' property (a card's rail
and indent) are left out, and so are trailing blanks."
  (let ((pos begin) parts)
    (while (< pos end)
      (let ((next (next-single-property-change pos 'diff-haven-extra-chrome nil end)))
        (unless (get-text-property pos 'diff-haven-extra-chrome)
          (push (buffer-substring-no-properties pos next) parts))
        (setq pos next)))
    (string-trim (mapconcat #'string-trim-right
                            (split-string (apply #'concat (nreverse parts)) "\n") "\n")
                 "\n+" "\n+")))

(defun diff-haven-session--row-line (rows row key)
  "The source line under KEY that ROW of ROWS stands for.
Its own, else the next row's that has one, else the last one before it."
  (or (cl-loop for i from row below (length rows) thereis (plist-get (aref rows i) key))
      (cl-loop for i downfrom (1- (min row (length rows))) to 0 thereis (plist-get (aref rows i) key))))

(defun diff-haven-session-pane-selection (&optional begin end)
  "Map BEGIN..END in this pane to real source lines and text.
Alignment padding, extra lines and the rendered gutters are excluded.
With no bounds use the active region, or the source line at point.
A selection entirely inside one row's extra lines (the walkthrough
card) returns their text instead, with :extra t, no :diff, and the
line they stand above as :start and :end; point alone on one returns
that line's text."
  (unless (and (derived-mode-p 'diff-haven-pane-mode) diff-haven-pane--session)
    (user-error "Not in a review pane"))
  (let* ((file (diff-haven-session-file diff-haven-pane--session diff-haven-pane--file-index))
         (rows (vconcat (plist-get file :rows)))
         (begin (or begin (if (use-region-p) (region-beginning) (point))))
         (end (or end (if (use-region-p) (region-end) begin)))
         (last-pos (if (> end begin) (1- end) end))
         ;; Rows, not lines: a wrapped row spans several.
         (first (or (diff-haven-session--row-at begin) 0))
         (last-row (diff-haven-session--row-at last-pos))
         ;; Extra lines stand before their row's source lines, so a
         ;; selection ending among them stops at the row before.
         (last (cond ((null last-row) -1)
                     ((diff-haven-session--extra-at last-pos) (1- last-row))
                     (t last-row)))
         (number-key (if (eq diff-haven-pane--side 'old) :old-no :new-no))
         (text-key (if (eq diff-haven-pane--side 'old) :old :new))
         numbers text)
    (cl-loop for i from first to (min last (1- (length rows)))
             for row = (aref rows i)
             when (plist-get row number-key)
             do (push (plist-get row number-key) numbers)
             and do (push (plist-get row text-key) text))
    (cond
     (numbers
      (list :start (car (last numbers)) :end (car numbers)
            :text (string-join (nreverse text) "\n")
            :diff (diff-haven-session--selection-diff
                   diff-haven-pane--session
                   (cl-loop for i from first to (min last (1- (length rows)))
                            collect (aref rows i)))))
     ((and (diff-haven-session--extra-at begin) (diff-haven-session--extra-at last-pos) (eql first last-row))
      (let ((text (if (> end begin) (diff-haven-session--extra-text begin end)
                    (save-excursion
                      (goto-char begin)
                      (diff-haven-session--extra-text (line-beginning-position) (line-end-position)))))
            (line (diff-haven-session--row-line rows first number-key)))
        (when (or (null line) (and (> end begin) (string-empty-p text)))
          (user-error "Selection contains no source lines"))
        (list :start line :end line :text text :diff nil :extra t)))
     (t (user-error "Selection contains no source lines")))))

(defun diff-haven-session--selection-diff (session rows)
  "ROWS as a small unified diff with SESSION's side labels, or nil if unchanged.
Quick Ask sends it, so a question about a change sees both sides."
  (when (seq-find (lambda (row) (not (eq (plist-get row :kind) 'ctx))) rows)
    (let ((source (diff-haven-session-source session)))
      (string-join
       (append
        (list (concat "--- " (or (diff-haven-source-old-label source) "old"))
              (concat "+++ " (or (diff-haven-source-new-label source) "new")))
        (mapcan (lambda (row)
                  (pcase (plist-get row :kind)
                    ('ctx (list (concat "  " (plist-get row :new))))
                    ('del (list (concat "- " (plist-get row :old))))
                    ('add (list (concat "+ " (plist-get row :new))))
                    ('both (list (concat "- " (plist-get row :old))
                                 (concat "+ " (plist-get row :new))))))
                rows))
       "\n"))))

(defun diff-haven-session-origin (&optional begin end)
  "Return the source origin at point, including the side and real line range."
  (let* ((pane (derived-mode-p 'diff-haven-pane-mode))
         (session (if pane diff-haven-pane--session
                    (and (derived-mode-p 'diff-haven-panel-mode) diff-haven-panel--session))))
    (when session
      (let* ((index (if pane diff-haven-pane--file-index
                      (or (get-text-property (point) 'diff-haven-file)
                          (diff-haven-session-current session))))
             (file (copy-sequence (diff-haven-session-file session index)))
             (hunk (unless pane
                     (nth (or (get-text-property (point) 'diff-haven-hunk) 0)
                          (plist-get file :hunks))))
             (side (if pane diff-haven-pane--side
                     (if (or (eq (plist-get file :kind) 'deleted)
                             (and hunk (zerop (plist-get hunk :new-count))))
                         'old 'new)))
             (selection (if pane (diff-haven-session-pane-selection begin end)
                          (let* ((start (or (plist-get hunk (if (eq side 'old) :old-start :new-start)) 1))
                                 (count (plist-get hunk (if (eq side 'old) :old-count :new-count))))
                            (list :start start
                                  :end (+ start (max 0 (1- (or count 1)))))))))
        (setq file (plist-put file :origin-path
                              (or (and (eq side 'old)
                                       (plist-get file :old-path))
                                  (plist-get file :path))))
        (setq file (plist-put file :side side))
        (funcall (diff-haven-source-origin (diff-haven-session-source session))
                 file (plist-get selection :start) (plist-get selection :end))))))

(provide 'diff-haven-session)
;;; diff-haven-session.el ends here
