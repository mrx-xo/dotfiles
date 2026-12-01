;;; diff-haven-panel.el --- The files panel beside a review session -*- lexical-binding: t; -*-
;;; Commentary:
;; Drawn from Figma file FCZk2pGQidWPYfSWzu4qUk, page "PR review (Emacs)":
;; "Files panel / expanded (default)" and "Files strip / collapsed".
;; Design pixels are scaled to the frame font (Iosevka at 12 px is 6 px
;; wide), so spacing keeps the design's proportions at any font size.
;; The panel re-renders from the session on `diff-haven-session-update-hook'
;; and never holds state the session has.
;;; Code:
(require 'cl-lib)
(require 'subr-x)
(require 'svg)
(require 'diff-haven-session)

(defcustom diff-haven-panel-width 70
  "Columns for the expanded panel: the design's 420 px at 6 px per character."
  :type 'integer :group 'diff-haven)
(defcustom diff-haven-panel-strip-width 7 "Columns for the collapsed strip." :type 'integer :group 'diff-haven)
(defcustom diff-haven-panel-pop-out t
  "Open new reviews' file panels in their own graphical frames.
When nil, attach the panel to the compare frame's left side.
Independent of `diff-haven-session-pop-out'; terminals always use a side window."
  :type 'boolean :group 'diff-haven)

(defcustom diff-haven-panel-palette
  '((bg-hard . "#1d2021") (bg-0 . "#282828") (bg-1 . "#3c3836") (bg-2 . "#504945")
    (fg . "#ebdbb2") (dim . "#a89984") (mute . "#928374")
    (orange . "#fe8019") (yellow . "#fabd2f") (green . "#b8bb26") (red . "#fb4934")
    (purple . "#d3869b"))
  "Gruvbox tokens of the panel's Figma design."
  :type '(alist :key-type symbol :value-type color) :group 'diff-haven)

(defvar-local diff-haven-panel--session nil)
(defvar-local diff-haven-panel--toggled nil
  "Files whose hunk list is flipped: the current file shows its hunks
unless toggled; any other file shows them only when toggled.")
(defvar-local diff-haven-panel--collapsed nil "Non-nil when shown as the strip.")
(defvar-local diff-haven-panel--render-width nil "Width used by the last render.")
(defvar diff-haven-panel--refreshing nil)
(defvar diff-haven-panel--scale 1.0 "Screen pixels per design pixel during a render.")

(defvar diff-haven-panel-section-functions nil
  "Functions of SESSION and WIDTH returning text shown above the file list, or nil.")
(defvar diff-haven-panel-bar-functions nil
  "Functions of SESSION returning a string for the top bar's right side, or nil.")

;;;; Design primitives

(defun diff-haven-panel--hex (token &optional faded)
  "Palette TOKEN's colour; FADED blends it like the design's 62% opacity."
  (let ((hex (alist-get token diff-haven-panel-palette)))
    (if (not faded) hex
      (let ((bg (alist-get 'bg-hard diff-haven-panel-palette)))
        (apply #'format "#%02x%02x%02x"
               (cl-loop for i in '(1 3 5)
                        collect (round (+ (* 0.62 (string-to-number (substring hex i (+ i 2)) 16))
                                          (* 0.38 (string-to-number (substring bg i (+ i 2)) 16))))))))))

(cl-defun diff-haven-panel--txt (text token &key faded weight height)
  "TEXT in palette TOKEN's colour."
  (propertize text 'face `(:foreground ,(diff-haven-panel--hex token faded)
                           ,@(and weight `(:weight ,weight))
                           ,@(and height `(:height ,height)))))

(defun diff-haven-panel--px (design)
  "Screen pixels for DESIGN pixels."
  (max 1 (round (* design diff-haven-panel--scale))))

(defun diff-haven-panel--gap (design)
  "Horizontal space of DESIGN pixels."
  (propertize " " 'display `(space :width (,(diff-haven-panel--px design)))))

(defun diff-haven-panel--pixels (string)
  "Estimated pixel width of STRING: pixel spaces plus scaled characters.
Computed rather than measured, so batch tests and frames agree."
  (let ((cw (frame-char-width)) (px 0.0))
    (dotimes (i (length string))
      (let* ((display (get-text-property i 'display string))
             (width (pcase (car-safe display)
                      ('space (plist-get (cdr display) :width))
                      ('image (list (car (image-size display t))))))
             (face (get-text-property i 'face string))
             (height (or (and (consp face) (keywordp (car face))
                              (numberp (plist-get face :height)) (plist-get face :height))
                         1.0)))
        (setq px (+ px (if (consp width) (car width)
                         (* cw height (char-width (aref string i))))))))
    (round px)))

(defun diff-haven-panel--flush (left right &optional width pad)
  "LEFT, then RIGHT ending PAD design pixels (default 16) from the edge.
When both do not fit in WIDTH columns, RIGHT is dropped rather than
drawn over LEFT."
  (let ((edge (+ (diff-haven-panel--px (or pad 16)) (diff-haven-panel--pixels right))))
    (if (and width (> (+ (diff-haven-panel--pixels left) edge (diff-haven-panel--px 10))
                      (* width (frame-char-width))))
        left
      (concat left (propertize " " 'display `(space :align-to (- right (,edge)))) right))))

(defun diff-haven-panel--center (text)
  "TEXT centred in the window."
  (concat (propertize " " 'display
                      `(space :align-to (- center (,(/ (diff-haven-panel--pixels text) 2)))))
          text))

(cl-defun diff-haven-panel--row (content &key bg pad (factor 1.0) props)
  "CONTENT as one line.  BG fills to the edge; PAD is (TOP BOTTOM) design px.
FACTOR is the tallest text height on the line, relative to the frame font."
  (let ((line (concat content "\n")))
    (when bg
      (add-face-text-property 0 (length line)
                              `(:background ,(diff-haven-panel--hex bg) :extend t) t line))
    (when pad
      (let ((text (round (* factor (frame-char-height))))
            (top (diff-haven-panel--px (car pad))))
        (put-text-property (1- (length line)) (length line) 'line-height
                           (list (+ text top) (+ text top (diff-haven-panel--px (cadr pad))))
                           line)))
    (when props (add-text-properties 0 (length line) props line))
    line))

(defun diff-haven-panel--spacer (design &optional bg)
  "An empty line DESIGN pixels tall, filled with palette token BG if given."
  (propertize " \n" 'face (if bg `(:height 0.1 :background ,(diff-haven-panel--hex bg) :extend t)
                            '(:height 0.1))
              'line-height (diff-haven-panel--px design)))

(defun diff-haven-panel--divider ()
  "A hairline across the panel, like the design's 1 px divider."
  (propertize " \n" 'face `(:background ,(diff-haven-panel--hex 'bg-1) :height 0.1 :extend t)))

(defun diff-haven-panel--status (state &optional height)
  "The design's icon for STATE: viewed, current or pending."
  (pcase state
    ('viewed (diff-haven-panel--txt "●" 'green :faded t :height height))
    ('current (diff-haven-panel--txt "❯" 'orange :height height))
    (_ (diff-haven-panel--txt "○" 'mute :height height))))

(defun diff-haven-panel--mode-label (mode)
  "Short label for a content-unchanged file with MODE (OLD . NEW)."
  (if (not mode) "no changes"
    (let ((old (logand #o111 (string-to-number (car mode) 8)))
          (new (logand #o111 (string-to-number (cdr mode) 8))))
      (cond ((and (zerop old) (not (zerop new))) "mode +x")
            ((and (not (zerop old)) (zerop new)) "mode -x")
            (t "mode")))))

(defun diff-haven-panel--kind (file faded)
  (pcase-let ((`(,letter . ,token) (pcase (plist-get file :kind)
                                     ('added '("A" . green)) ('deleted '("D" . red))
                                     ('renamed '("R" . orange)) (_ '("M" . yellow)))))
    (diff-haven-panel--txt letter token :faded faded :weight 'bold :height 0.92)))

(defun diff-haven-panel--tally (rows)
  "(ADDED . DELETED) among ROWS."
  (cons (cl-count-if (lambda (r) (memq (plist-get r :kind) '(add both))) rows)
        (cl-count-if (lambda (r) (memq (plist-get r :kind) '(del both))) rows)))

(defun diff-haven-panel--counts (counts faded height)
  "COUNTS as green +N and red -N, omitting zeros."
  (string-join
   (delq nil (list (and (> (car counts) 0)
                        (diff-haven-panel--txt (format "+%d" (car counts)) 'green :faded faded :height height))
                   (and (> (cdr counts) 0)
                        (diff-haven-panel--txt (format "-%d" (cdr counts)) 'red :faded faded :height height))))
   (diff-haven-panel--gap 6)))

(defun diff-haven-panel--room (width used-px height)
  "Columns of HEIGHT-scaled text left in WIDTH columns after USED-PX pixels."
  (let ((cw (frame-char-width)))
    (max 0 (floor (/ (- (* width cw) used-px) (* cw height))))))

(defun diff-haven-panel--fit-path (path room)
  "Split PATH into (DIR . NAME) fitting ROOM columns.
The file name wins: whole folders are dropped from the left behind
\"…/\", and the name itself is cut at its end only when no folder fits."
  (let* ((dir (or (file-name-directory path) ""))
         (name (file-name-nondirectory path))
         (dir-room (- room (string-width name))))
    (cond
     ((<= (string-width dir) dir-room) (cons dir name))
     ((< dir-room 2) (cons "" (truncate-string-to-width name room nil nil "…")))
     (t (let ((kept "") (full t))
          (dolist (part (reverse (split-string dir "/" t)))
            (let ((next (concat part "/" kept)))
              (if (and full (<= (+ 2 (string-width next)) dir-room))
                  (setq kept next)
                (setq full nil))))
          (cons (concat "…/" kept) name))))))

;;;; Sections

(defun diff-haven-panel--header (session width)
  (let* ((source (diff-haven-session-source session))
         (number (diff-haven-source-number source))
         (lead (concat (diff-haven-panel--gap 16)
                       (if number
                           (concat (diff-haven-panel--txt (format "#%d" number) 'orange
                                                      :weight 'bold :height 1.08)
                                   (diff-haven-panel--gap 8))
                         "")))
         (room (diff-haven-panel--room width (+ (diff-haven-panel--pixels lead) (diff-haven-panel--px 16)) 1.17))
         (title (truncate-string-to-width (or (diff-haven-source-title source) "") room nil nil "…"))
         (subtitle (or (diff-haven-source-subtitle source) (diff-haven-source-range-label source))))
    (concat
     (diff-haven-panel--row (concat lead (diff-haven-panel--txt title 'fg :weight 'bold :height 1.17))
                        :bg 'bg-0 :pad '(14 2) :factor 1.17 :props '(diff-haven-header t))
     (diff-haven-panel--row (concat (diff-haven-panel--gap 16)
                                (diff-haven-panel--txt (truncate-string-to-width
                                                    subtitle (diff-haven-panel--room width (diff-haven-panel--px 32) 0.92)
                                                    nil nil "…")
                                                   'dim :height 0.92))
                        :bg 'bg-0 :pad '(2 12) :props '(diff-haven-header t)))))

(defun diff-haven-panel--bar (viewed total width)
  "The design's 3 px progress bar: yellow fill on a dark track."
  (let* ((track (max 0 (- (* width (frame-char-width)) (* 2 (diff-haven-panel--px 16)))))
         (fill (if (zerop total) 0 (round (* track (/ (float viewed) total))))))
    (concat (propertize " " 'display `(space :width (,(diff-haven-panel--px 16))) 'face '(:height 0.2))
            (propertize " " 'display `(space :width (,fill))
                        'face `(:background ,(diff-haven-panel--hex 'yellow) :height 0.2))
            (propertize " " 'display `(space :align-to (- right (,(diff-haven-panel--px 16))))
                        'face `(:background ,(diff-haven-panel--hex 'bg-1) :height 0.2))
            (propertize "\n" 'face '(:height 0.2) 'diff-haven-header t))))

(defun diff-haven-panel--progress (session width expanded)
  "Viewed count, totals, the hunk position when EXPANDED, and the bar."
  (let* ((files (append (diff-haven-session-files session) nil))
         (index (diff-haven-session-current session))
         (progress (diff-haven-session-progress session))
         (totals (cl-reduce (lambda (acc file)
                              (if-let ((rows (plist-get file :rows)))
                                  (let ((c (diff-haven-panel--tally rows)))
                                    (cons (+ (car acc) (car c)) (+ (cdr acc) (cdr c))))
                                acc))
                            files :initial-value '(0 . 0)))
         (hunks (plist-get (nth index files) :hunks))
         (hunk (diff-haven-session-hunk session))
         (all (apply #'+ (mapcar (lambda (f) (length (plist-get f :hunks))) files)))
         (before (apply #'+ (mapcar (lambda (f) (length (plist-get f :hunks)))
                                    (cl-subseq files 0 index))))
         (lead (diff-haven-panel--gap 16)))
    (concat
     (diff-haven-panel--row
      (diff-haven-panel--flush
       (concat lead (diff-haven-panel--txt (format "%d of %d viewed" (car progress) (cdr progress))
                                       'fg :weight 'medium))
       (diff-haven-panel--txt (format "+%d  -%d" (car totals) (cdr totals)) 'dim)
       width)
      :pad '(10 3) :props '(diff-haven-header t))
     (if (and expanded hunks)
         (diff-haven-panel--row
          (diff-haven-panel--flush
           (concat lead (diff-haven-panel--txt (format "hunk %d of %d in this file" (1+ hunk) (length hunks))
                                           'dim :height 0.92))
           (diff-haven-panel--txt (format "%d of %d hunks total" (+ before hunk 1) all) 'mute :height 0.92)
           width)
          :pad '(3 3) :props '(diff-haven-header t))
       "")
     (diff-haven-panel--spacer 6)
     (diff-haven-panel--bar (car progress) (cdr progress) width)
     (diff-haven-panel--spacer 10))))

(defun diff-haven-panel--drafts (session &optional path)
  "\"N draft(s)\" in yellow for SESSION, or for its file PATH; \"\" when none."
  (let ((n (diff-haven-session-comment-count session path)))
    (if (zerop n) ""
      (diff-haven-panel--txt (format "%d draft%s" n (if (= n 1) "" "s")) 'yellow :height 0.92 :weight 'medium))))

(defun diff-haven-panel--file-row (session i width)
  (let* ((file (diff-haven-session-file session i))
         (current (= i (diff-haven-session-current session)))
         (viewed (and (not current) (memq i (diff-haven-session-viewed session)) t))
         (hunks (plist-get file :hunks))
         (tally (and (plist-get file :rows) (diff-haven-panel--tally (plist-get file :rows))))
         (status (cond ((plist-get file :error) (diff-haven-panel--txt "failed" 'red :height 0.92))
                       ((plist-get file :binary) (diff-haven-panel--txt "binary" 'mute :faded viewed :height 0.92))
                       ((plist-get file :unchanged)
                        (diff-haven-panel--txt (diff-haven-panel--mode-label (plist-get file :mode))
                                           'mute :faded viewed :height 0.92))
                       ((not (plist-get file :loaded)) (diff-haven-panel--txt "loading" 'mute :height 0.92))
                       ((and current hunks)
                        (diff-haven-panel--txt (format "hunk %d/%d" (1+ (diff-haven-session-hunk session)) (length hunks))
                                           'dim :height 0.92))
                       (hunks (diff-haven-panel--txt (format "%d hunk%s" (length hunks) (if (cdr hunks) "s" ""))
                                                 'mute :faded viewed :height 0.92))
                       (t "")))
         (counts (if tally (diff-haven-panel--counts tally viewed 0.92) ""))
         (drafts (diff-haven-panel--drafts session (plist-get file :path)))
         (right (concat drafts (if (> (length drafts) 0) (diff-haven-panel--gap 10) "")
                        status (if (and (> (length status) 0) (> (length counts) 0)) (diff-haven-panel--gap 10) "")
                        counts))
         (lead (concat (diff-haven-panel--gap 12)
                       (if current
                           (propertize " " 'display `(space :width (,(diff-haven-panel--px 3)))
                                       'face `(:background ,(diff-haven-panel--hex 'orange)))
                         (diff-haven-panel--gap 3))
                       (diff-haven-panel--gap 10) (diff-haven-panel--status (cond (current 'current) (viewed 'viewed)))
                       (diff-haven-panel--gap 10) (diff-haven-panel--kind file viewed) (diff-haven-panel--gap 10)))
         (room (diff-haven-panel--room width (+ (diff-haven-panel--pixels lead) (diff-haven-panel--pixels right)
                                            (diff-haven-panel--px 26))
                                   1.0))
         (fit (diff-haven-panel--fit-path (plist-get file :path) room))
         (text (concat (diff-haven-panel--txt (car fit) 'mute :faded viewed)
                       (diff-haven-panel--txt (cdr fit) (if viewed 'dim 'fg)
                                          :faded viewed :weight (and current 'medium)))))
    (diff-haven-panel--row (diff-haven-panel--flush (concat lead text) right)
                       :bg (and current 'bg-1) :pad '(7 7) :props `(diff-haven-file ,i))))

(defun diff-haven-panel--hunk-rows (session i width)
  "Hunk rows of file I: done, current, or pending, as in the design."
  (let* ((file (diff-haven-session-file session i))
         (rows (plist-get file :rows))
         (current (= i (diff-haven-session-current session)))
         (viewed (memq i (diff-haven-session-viewed session)))
         (h -1))
    (mapconcat
     (lambda (hunk)
       (cl-incf h)
       (let* ((state (cond ((not current) (if viewed 'done 'pending))
                           ((< h (diff-haven-session-hunk session)) 'done)
                           ((= h (diff-haven-session-hunk session)) 'current)
                           (t 'pending)))
              (faded (eq state 'done))
              (right (diff-haven-panel--counts
                      (diff-haven-panel--tally (cl-subseq rows (plist-get hunk :start)
                                                      (min (length rows) (1+ (plist-get hunk :end)))))
                      faded 0.83))
              (lead (concat (diff-haven-panel--gap 44)
                            (diff-haven-panel--status (pcase state ('done 'viewed) ('current 'current)) 0.83)
                            (diff-haven-panel--gap 10)
                            (diff-haven-panel--txt (format "@@ -%d,%d +%d,%d @@"
                                                       (plist-get hunk :old-start) (plist-get hunk :old-count)
                                                       (plist-get hunk :new-start) (plist-get hunk :new-count))
                                               'mute :faded faded :height 0.92)
                            (diff-haven-panel--gap 10)))
              (room (diff-haven-panel--room width (+ (diff-haven-panel--pixels lead) (diff-haven-panel--pixels right)
                                                 (diff-haven-panel--px 26))
                                        0.92))
              (label (truncate-string-to-width (or (plist-get hunk :label) "") room nil nil "…")))
         (diff-haven-panel--row
          (diff-haven-panel--flush
           (concat lead (diff-haven-panel--txt label (if faded 'dim 'fg) :faded faded
                                           :weight (and (eq state 'current) 'medium) :height 0.92))
           right)
          :bg (and (eq state 'current) 'bg-0) :pad '(5 5) :props `(diff-haven-file ,i diff-haven-hunk ,h))))
     (plist-get file :hunks) "")))

(defun diff-haven-panel--strip (session)
  "The collapsed strip: PR number, viewed count, a vertical bar, one icon per file."
  (let* ((source (diff-haven-session-source session))
         (number (diff-haven-source-number source))
         (progress (diff-haven-session-progress session))
         (current (diff-haven-session-current session))
         (viewed (diff-haven-session-viewed session))
         (filled (if (zerop (cdr progress)) 0 (round (* 6 (/ (float (car progress)) (cdr progress)))))))
    (concat
     (diff-haven-panel--row (diff-haven-panel--center
                         (diff-haven-panel--txt (if number (format "#%d" number)
                                              (truncate-string-to-width (diff-haven-source-name source) 5))
                                            'orange :weight 'bold :height 0.92))
                        :bg 'bg-0 :pad '(14 12) :props '(diff-haven-header t))
     (diff-haven-panel--row (diff-haven-panel--center
                         (diff-haven-panel--txt (number-to-string (car progress)) 'fg :weight 'bold :height 1.08))
                        :pad '(10 0) :factor 1.08 :props '(diff-haven-header t))
     (diff-haven-panel--row (diff-haven-panel--center (diff-haven-panel--txt "of" 'mute :height 0.75))
                        :props '(diff-haven-header t))
     (diff-haven-panel--row (diff-haven-panel--center
                         (diff-haven-panel--txt (number-to-string (cdr progress)) 'dim :height 1.08))
                        :pad '(0 8) :factor 1.08 :props '(diff-haven-header t))
     (mapconcat (lambda (k)
                  (concat (diff-haven-panel--center
                           (propertize " " 'display `(space :width (,(diff-haven-panel--px 3))
                                                            :height (,(diff-haven-panel--px 10)))
                                       'face `(:background ,(diff-haven-panel--hex (if (< k filled) 'yellow 'bg-1))
                                                           :height 0.1)))
                          (propertize "\n" 'face '(:height 0.1))))
                (number-sequence 0 5) "")
     (diff-haven-panel--spacer 10)
     (diff-haven-panel--divider)
     (diff-haven-panel--spacer 6)
     (mapconcat (lambda (i)
                  (diff-haven-panel--row
                   (concat (if (= i current)
                               (propertize " " 'display `(space :width (,(diff-haven-panel--px 3)))
                                           'face `(:background ,(diff-haven-panel--hex 'orange)))
                             "")
                           (diff-haven-panel--center
                            (diff-haven-panel--status (cond ((= i current) 'current)
                                                        ((memq i viewed) 'viewed))
                                                  0.92)))
                   :bg (and (= i current) 'bg-1) :pad '(6 6) :props `(diff-haven-file ,i)))
                (number-sequence 0 (1- (length (diff-haven-session-files session)))) ""))))

(defun diff-haven-panel-render (session toggled collapsed &optional width)
  "Render SESSION as panel text in WIDTH columns.
TOGGLED flips files' hunk lists (see `diff-haven-panel--toggled'); COLLAPSED
renders the strip."
  (let ((diff-haven-panel--scale (/ (frame-char-width) 6.0))
        (width (or width (if collapsed diff-haven-panel-strip-width diff-haven-panel-width))))
    (if collapsed
        (diff-haven-panel--strip session)
      (let* ((current (diff-haven-session-current session))
             (expanded (lambda (i) (if (memq i toggled) (/= i current) (= i current)))))
        (concat (diff-haven-panel--header session width)
                (diff-haven-panel--progress session width (funcall expanded current))
                (diff-haven-panel--divider)
                (mapconcat #'identity
                           (delq nil (mapcar (lambda (f) (funcall f session width))
                                             diff-haven-panel-section-functions))
                           "")
                (diff-haven-panel--spacer 4)
                (mapconcat (lambda (i)
                             (concat (diff-haven-panel--file-row session i width)
                                     (if (funcall expanded i) (diff-haven-panel--hunk-rows session i width) "")))
                           (number-sequence 0 (1- (length (diff-haven-session-files session)))) ""))))))

(defun diff-haven-panel--footer (collapsed)
  "Key hints for the mode line, as the design's footer; COLLAPSED shows TAB only."
  (let ((diff-haven-panel--scale (/ (frame-char-width) 6.0))
        (cap (lambda (key)
               (propertize (concat " " key " ")
                           'face `(:background ,(diff-haven-panel--hex 'bg-2) :foreground ,(diff-haven-panel--hex 'fg)
                                               :weight bold :height 0.75))))
        (label (lambda (text) (diff-haven-panel--txt text 'dim :height 0.75))))
    (if collapsed
        (list (diff-haven-panel--center (funcall cap "TAB")))
      (list (diff-haven-panel--gap 16)
            (mapconcat (lambda (hint) (concat (funcall cap (car hint)) (diff-haven-panel--gap 4)
                                              (funcall label (cdr hint))))
                       (diff-haven-panel--key-hints)
                       (diff-haven-panel--gap 10))))))

;;;; Buffer

(defun diff-haven-panel--key-hints ()
  "Footer hints, read from `diff-haven-session-keys' so they cannot drift."
  (let ((pair (lambda (next prev)
                (let ((a (diff-haven-session-key next)) (b (diff-haven-session-key prev)))
                  (concat a "/" (substring b (1- (length b))))))))
    `((,(funcall pair 'diff-haven-session-next-hunk 'diff-haven-session-prev-hunk) . "hunk")
      (,(funcall pair 'diff-haven-session-next-file 'diff-haven-session-prev-file) . "file")
      (,(funcall pair 'diff-haven-walkthrough-next 'diff-haven-walkthrough-prev) . "step")
      ("TAB" . "fold") ("RET" . "open")
      (,(diff-haven-session-key 'diff-haven-session-toggle-viewed) . "viewed")
      (,(diff-haven-session-key 'syzygy-park) . "park"))))

(defvar diff-haven-panel-mode-map
  (diff-haven-session-bind-keys
   (make-sparse-keymap)
   '(("TAB" . diff-haven-panel-fold) ("<tab>" . diff-haven-panel-fold)
     ("RET" . diff-haven-panel-visit)))
  "Keys in the files panel: the session's keys plus fold and open.")

(define-derived-mode diff-haven-panel-mode special-mode "ReviewFiles"
  "Files panel of a review session."
  (setq truncate-lines t cursor-type nil)
  (setq-local cursor-in-non-selected-windows nil)
  (setq-local popper-popup-status 'raised)
  ;; The design's surfaces: a hard background, and a footer bar that holds
  ;; the key hints above a 1 px divider.
  (let ((pad (max 1 (round (* 10 (/ (frame-char-width) 6.0))))))
    (face-remap-add-relative 'default :background (diff-haven-panel--hex 'bg-hard))
    (face-remap-add-relative 'fringe :background (diff-haven-panel--hex 'bg-hard))
    (dolist (face '(mode-line mode-line-active mode-line-inactive))
      (face-remap-add-relative
       face `(:background ,(diff-haven-panel--hex 'bg-0) :foreground ,(diff-haven-panel--hex 'dim)
              :box (:line-width (0 . ,pad) :color ,(diff-haven-panel--hex 'bg-0))
              :overline ,(diff-haven-panel--hex 'bg-1) :underline nil)))))

(defun diff-haven-panel--refresh (&optional session)
  "Re-render SESSION's panel, preserving its selected file or hunk."
  (let ((s (or session diff-haven-session--current))
        (diff-haven-panel--refreshing t))
    (when (and s (buffer-live-p (diff-haven-session-panel s)))
      (diff-haven-panel--display s)
      (with-current-buffer (diff-haven-session-panel s)
        (let* ((inhibit-read-only t)
               (file (get-text-property (point) 'diff-haven-file))
               (hunk (get-text-property (point) 'diff-haven-hunk))
               (window (get-buffer-window (current-buffer) t))
               ;; Erasing the buffer sends the window back to its top.
               (start-line (and window (count-lines (point-min) (window-start window))))
               (render (lambda ()
                         ;; Measure in the panel's own frame and font.
                         (cons (diff-haven-panel-render s diff-haven-panel--toggled diff-haven-panel--collapsed
                                                    diff-haven-panel--render-width)
                               (diff-haven-panel--footer diff-haven-panel--collapsed)))))
          (setq diff-haven-panel--render-width
                (if window (window-body-width window) diff-haven-panel-width))
          (pcase-let ((`(,text . ,footer)
                       (if window (with-selected-window window (funcall render)) (funcall render))))
            (erase-buffer)
            (insert text)
            (setq mode-line-format footer))
          (goto-char (point-min))
          (when file
            (let ((pos (text-property-any (point-min) (point-max) 'diff-haven-file file)))
              (when pos
                (goto-char pos)
                (when (and hunk (not diff-haven-panel--collapsed))
                  (while (and (< (point) (point-max))
                              (eq (get-text-property (point) 'diff-haven-file) file)
                              (not (eq (get-text-property (point) 'diff-haven-hunk) hunk)))
                    (forward-line))))))
          (when window (diff-haven-panel--keep-scroll s window start-line)))))))

(defvar-local diff-haven-panel--followed nil
  "The session's current file when the panel last followed it.")

(defun diff-haven-panel--keep-scroll (session window start-line)
  "Put WINDOW back at START-LINE after a re-render, with its file in view.
When SESSION moves to another file from the panes, the panel's point
follows it, and the list scrolls only when that row has left the window.
With the panel selected, or the file unchanged, point stays on the row
it was on."
  (let ((current (diff-haven-session-current session)))
    (unless (or (eq window (selected-window)) (eql current diff-haven-panel--followed))
      (when-let ((pos (text-property-any (point-min) (point-max) 'diff-haven-file current)))
        (goto-char pos)))
    (setq diff-haven-panel--followed current))
  (let* ((line (count-lines (point-min) (line-beginning-position)))
         (height (window-body-height window))
         (start (cond ((< line start-line) (max 0 (- line 2)))
                      ((>= line (+ start-line height -2)) (max 0 (- line (/ height 2))))
                      (t start-line))))
    (set-window-start window (save-excursion (goto-char (point-min)) (forward-line start) (point)) t)
    (set-window-point window (point))))

(defun diff-haven-panel--resized (frame)
  "Reflow the panel when its window in FRAME changes width."
  (when-let* ((s diff-haven-session--current)
              (buffer (diff-haven-session-panel s))
              (_ (buffer-live-p buffer))
              (window (get-buffer-window buffer frame)))
    (unless (or diff-haven-panel--refreshing
                (equal (window-body-width window)
                       (buffer-local-value 'diff-haven-panel--render-width buffer)))
      (diff-haven-panel--refresh s))))

(add-hook 'window-size-change-functions #'diff-haven-panel--resized)

(defun diff-haven-panel--source-updated (source)
  "Re-render when the live session's SOURCE learns its title late."
  (when-let ((s diff-haven-session--current))
    (when (eq source (diff-haven-session-source s)) (diff-haven-panel--refresh s))))

(defun diff-haven-panel--on-update (session)
  (if session
      (progn (diff-haven-panel--refresh session)
             (diff-haven-panel--show-bar session)
             (diff-haven-panel--show-hints session))
    (dolist (name (list diff-haven-panel--bar-name diff-haven-panel--hints-name))
      (when-let ((strip (get-buffer name))) (kill-buffer strip)))))

;;;; Compare frame chrome
;; Figma frame "Compare / side by side": a top bar across both panes, a
;; header per pane, a band above each hunk, the hard background, and no
;; mode lines.

(defconst diff-haven-panel--bar-name "*review bar*")
(defconst diff-haven-panel--hints-name "*review hints*")
(defvar-local diff-haven-panel--pane-styled nil "Face remaps are in place.")

(defun diff-haven-panel--pane-header (session side)
  "OLD in red or NEW in green, then the side's branch and commit."
  (let* ((source (diff-haven-session-source session))
         (kind (plist-get (diff-haven-session-file session) :kind))
         (label (cond ((and (eq side 'old) (eq kind 'added)) "(new file)")
                      ((and (eq side 'new) (eq kind 'deleted)) "(deleted)")
                      ((if (eq side 'old) (diff-haven-source-old-label source)
                         (diff-haven-source-new-label source)))
                      (t (diff-haven-source-range-label source)))))
    (concat (diff-haven-panel--gap 16)
            (diff-haven-panel--txt (if (eq side 'old) "OLD" "NEW") (if (eq side 'old) 'red 'green)
                               :weight 'bold :height 0.83)
            (diff-haven-panel--gap 8)
            ;; Header lines read %-constructs.
            (diff-haven-panel--txt (string-replace "%" "%%" label) 'mute :height 0.83))))

(defun diff-haven-panel--band (hunk index total column)
  "The band shown above HUNK: its range and position, on the raised surface."
  (let ((band (concat (make-string column ?\s)
                      (diff-haven-panel--txt (format "@@ -%d,%d +%d,%d @@  hunk %d of %d"
                                                 (plist-get hunk :old-start) (plist-get hunk :old-count)
                                                 (plist-get hunk :new-start) (plist-get hunk :new-count)
                                                 index total)
                                         'dim :height 0.92)
                      "\n")))
    (add-face-text-property 0 (length band)
                            `(:background ,(diff-haven-panel--hex 'bg-0) :extend t) t band)
    band))

(defun diff-haven-panel--track-runs (session render hscroll width widest px)
  "RENDER's WIDEST columns drawn PX pixels long, as runs of (STATE . PIXELS).
STATE is `thumb' where the pane shows HSCROLL onward for WIDTH columns,
`change' where SESSION's current hunk has a change past an edge, else
`rail'."
  (let* ((at (lambda (column) (min px (round (* px (/ (float column) widest))))))
         (cells (diff-haven-render-cells render))
         (hunk (nth (diff-haven-session-hunk session)
                    (plist-get (diff-haven-session-file session diff-haven-pane--file-index) :hunks)))
         (pixels (make-vector px 'rail)))
    (cl-loop for p from (funcall at hscroll) below (funcall at (+ hscroll width))
             do (aset pixels p 'thumb))
    (when hunk
      (cl-loop for row from (plist-get hunk :start) to (min (plist-get hunk :end) (1- (length cells)))
               for cell = (aref cells row)
               for span = (diff-haven-cell-span cell)
               when span
               do (let ((from (aref (diff-haven-cell-cols cell) (car span)))
                        (to (aref (diff-haven-cell-cols cell) (cdr span))))
                    (dolist (hidden (list (cons from (min to hscroll))
                                          (cons (max from (+ hscroll width)) to)))
                      ;; Every hidden change gets at least a pixel, even at the far end.
                      (when (< (car hidden) (cdr hidden))
                        (let ((p0 (min (1- px) (funcall at (car hidden)))))
                          (cl-loop for p from p0 below (max (1+ p0) (funcall at (cdr hidden)))
                                   do (aset pixels p 'change))))))))
    (let ((runs nil) (start 0))
      (dotimes (p (1+ px))
        (when (and (> p start) (or (= p px) (not (eq (aref pixels p) (aref pixels start)))))
          (push (cons (aref pixels start) (- p start)) runs)
          (setq start p)))
      (nreverse runs))))

(defvar-local diff-haven-panel--track-cache nil "(KEY . STRING) of the last track drawn.")

(defun diff-haven-panel--track (session render hscroll width widest)
  "A thin bar for the pane's position across its widest line.
Lit where the pane is; red or green outside that for a change in the
current hunk that is past an edge.  An SVG image where images work; the
runs ride along as the `diff-haven-track' property."
  (let* ((px (diff-haven-panel--px 96)) (height (diff-haven-panel--px 4))
         (runs (diff-haven-panel--track-runs session render hscroll width widest px))
         (key (list runs height diff-haven-pane--side)))
    (if (equal key (car diff-haven-panel--track-cache)) (cdr diff-haven-panel--track-cache)
      (let* ((color (lambda (state)
                      (pcase state
                        ('rail (diff-haven-panel--hex 'bg-1))
                        ('thumb (diff-haven-panel--hex 'mute t))
                        (_ (diff-haven-panel--hex (if (eq diff-haven-pane--side 'old) 'red 'green))))))
             (svg (and (display-images-p) (image-type-available-p 'svg) (svg-create px height)))
             (x 0)
             (track (propertize
                     " " 'diff-haven-track runs
                     'display (if (not svg) `(space :width (,px))
                                (svg-rectangle svg 0 0 px height :fill (funcall color 'rail)
                                               :rx (/ height 2.0))
                                (dolist (run runs)
                                  (unless (eq (car run) 'rail)
                                    (svg-rectangle svg x 0 (cdr run) height :fill (funcall color (car run))))
                                  (cl-incf x (cdr run)))
                                (svg-image svg :ascent 'center)))))
        (setq diff-haven-panel--track-cache (cons key track))
        track))))

(defun diff-haven-panel--pane-extent ()
  "The right of a pane header: `wrap', or where a scrolled pane is cut."
  (when-let* ((s diff-haven-pane--session) (_ diff-haven-pane--diff) (layout diff-haven-pane--layout))
    (let* ((diff-haven-panel--scale (/ (frame-char-width) 6.0))
           (text (if (not (eq (car layout) 'scroll))
                     (diff-haven-panel--txt "wrap" 'mute :height 0.83)
                   (pcase-let* ((`(,_ ,width ,hscroll) layout)
                                (render (diff-haven-session--pane-render s diff-haven-pane--file-index diff-haven-pane--side))
                                (widest (diff-haven-session--widest render)))
                     (if (<= widest width) ""
                       (concat (diff-haven-panel--track s render hscroll width widest)
                               (diff-haven-panel--gap 8)
                               (diff-haven-panel--txt (format "col %d–%d of %d" (1+ hscroll)
                                                          (min widest (+ hscroll width)) widest)
                                                  'mute :height 0.83)))))))
      (if (string-empty-p text) ""
        (concat (propertize " " 'display `(space :align-to (- right (,(+ (diff-haven-panel--pixels text)
                                                                          (diff-haven-panel--px 16))))))
                text)))))

(defun diff-haven-panel--place-bands (session buffer)
  "Put the raised band above every hunk in pane BUFFER of SESSION."
  (with-current-buffer buffer
    (remove-overlays (point-min) (point-max) 'diff-haven-band t)
    (let* ((hunks (plist-get (diff-haven-session-file session diff-haven-pane--file-index) :hunks))
           (total (length hunks)) (index 0))
      (dolist (hunk hunks)
        (cl-incf index)
        (let* ((at (diff-haven-session--row-position buffer (plist-get hunk :start)))
               (o (make-overlay at at)))
          (overlay-put o 'diff-haven-band t)
          (overlay-put o 'before-string
                       (diff-haven-panel--band hunk index total diff-haven-pane--text-column)))))))

(defun diff-haven-panel--relaid (session)
  "Put the hunk bands back after SESSION's panes are redrawn to fit."
  (dolist (buffer (list (diff-haven-session-old-buffer session) (diff-haven-session-new-buffer session)))
    (when (buffer-live-p buffer)
      (diff-haven-panel--place-bands session buffer))))

(defun diff-haven-panel--style-pane (session buffer side)
  "Give pane BUFFER the design's surface, header and hunk bands."
  (with-current-buffer buffer
    (setq mode-line-format nil
          header-line-format (list (diff-haven-panel--pane-header session side)
                                   '(:eval (diff-haven-panel--pane-extent))))
    ;; The design's rows are 20 px for 17 px of text.
    (setq-local line-spacing 0.17)
    (unless diff-haven-panel--pane-styled
      (setq diff-haven-panel--pane-styled t)
      (let ((pad (max 1 (round (* 6 diff-haven-panel--scale)))))
        (face-remap-add-relative 'default :background (diff-haven-panel--hex 'bg-hard))
        (face-remap-add-relative 'fringe :background (diff-haven-panel--hex 'bg-hard))
        (dolist (face '(header-line header-line-active header-line-inactive))
          (when (facep face)
            (face-remap-add-relative
             face `(:background ,(diff-haven-panel--hex 'bg-hard) :foreground ,(diff-haven-panel--hex 'mute)
                    :box (:line-width (0 . ,pad) :color ,(diff-haven-panel--hex 'bg-hard))
                    :underline nil :overline nil :inherit nil))))))
    (diff-haven-panel--place-bands session buffer)))

(defun diff-haven-panel--bar-text (session width)
  "The top bar: kind and path on the left; file, hunk and counts on the right."
  (let* ((file (diff-haven-session-file session))
         (path (plist-get file :path))
         (hunks (plist-get file :hunks))
         (tally (and (plist-get file :rows) (diff-haven-panel--tally (plist-get file :rows))))
         (left (concat (diff-haven-panel--gap 16) (diff-haven-panel--kind file nil) (diff-haven-panel--gap 12)
                       (diff-haven-panel--txt (or (file-name-directory path) "") 'mute :height 1.08)
                       (diff-haven-panel--txt (file-name-nondirectory path) 'fg :weight 'medium :height 1.08)
                       (if-let ((notice (diff-haven-session-notice session)))
                           (concat (diff-haven-panel--gap 16)
                                   (diff-haven-panel--txt (concat notice "  gr refresh") 'yellow :height 0.92))
                         "")))
         (drafts (diff-haven-panel--drafts session))
         (right (concat drafts (if (> (length drafts) 0) (diff-haven-panel--gap 12) "")
                        (mapconcat (lambda (s) (concat s (diff-haven-panel--gap 12)))
                                   (delq nil (mapcar (lambda (f) (funcall f session))
                                                     diff-haven-panel-bar-functions))
                                   "")
                        (diff-haven-panel--txt (format "file %d of %d" (1+ (diff-haven-session-current session))
                                                   (length (diff-haven-session-files session)))
                                           'dim :height 0.92)
                        (if hunks
                            (concat (diff-haven-panel--gap 12)
                                    (diff-haven-panel--txt (format "hunk %d of %d" (1+ (diff-haven-session-hunk session))
                                                               (length hunks))
                                                       'fg :weight 'medium :height 0.92))
                          "")
                        (if tally
                            (concat (diff-haven-panel--gap 12) (diff-haven-panel--counts tally nil 0.92))
                          ""))))
    (diff-haven-panel--row (diff-haven-panel--flush left right width) :bg 'bg-0 :pad '(10 10) :factor 1.08)))

(defun diff-haven-panel--show-strip (session name side text)
  "Show buffer NAME as a one-line strip on SIDE of SESSION's compare frame.
TEXT is called with the strip's width in columns and returns its line."
  (let ((frame (diff-haven-session-frame session)))
    (when (frame-live-p frame)
      (with-selected-frame frame
        (let* ((diff-haven-panel--scale (/ (frame-char-width) 6.0))
               (buffer (get-buffer-create name))
               (window (or (get-buffer-window buffer frame)
                           (display-buffer-in-side-window
                            buffer `((side . ,side) (slot . 0) (window-height . 1)
                                     (window-parameters (no-other-window . t)
                                                        (no-delete-other-windows . t)))))))
          (when (window-live-p window)
            (set-window-dedicated-p window t)
            (with-current-buffer buffer
              (unless (derived-mode-p 'special-mode) (special-mode))
              (setq mode-line-format nil header-line-format nil cursor-type nil truncate-lines t)
              (setq-local cursor-in-non-selected-windows nil)
              ;; Opening other windows (Quick Ask's input) resized it; the
              ;; height is fixed, and restored whenever the layout changes.
              (setq-local window-size-fixed 'height)
              (add-hook 'window-configuration-change-hook #'diff-haven-panel--fit-bar nil t)
              (face-remap-set-base 'default :background (diff-haven-panel--hex 'bg-0))
              (let ((inhibit-read-only t)
                    (line (funcall text (window-body-width window))))
                (erase-buffer)
                (insert line)
                (goto-char (point-min))
                (diff-haven-panel--fit-bar window)))))))))

(defun diff-haven-panel--show-bar (session)
  "Show or refresh the top bar across SESSION's compare frame."
  (diff-haven-panel--show-strip session diff-haven-panel--bar-name 'top
                            (lambda (width) (diff-haven-panel--bar-text session width))))

(defun diff-haven-panel--pane-hints ()
  "The panes' keys, from `diff-haven-session-keys', then long lines, asking and
the hydra.  Scrolling panes trade parking and asking for their sideways keys."
  (let ((pick (lambda (labels)
                (seq-filter (lambda (hint) (member (cdr hint) labels)) (diff-haven-panel--key-hints)))))
    (if (eq diff-haven-session-long-lines 'scroll)
        (append (funcall pick '("hunk"))
                '(("zh/zl" . "scroll both") ("zH/zL" . "half width"))
                (funcall pick '("file" "viewed"))
                '(("zw" . "wrap") ("SPC ," . "more")))
      (append (funcall pick (if (and diff-haven-session--current
                                     (plist-get (diff-haven-session-walkthrough diff-haven-session--current) :steps))
                                '("step" "hunk" "file" "viewed")
                              '("hunk" "file" "viewed" "park")))
              '(("zw" . "scroll") ("SPC q" . "ask") ("SPC ," . "more"))))))

(defun diff-haven-panel--hints-text (_width)
  "The bottom strip: the panes' keys, or what a hidden Quick Ask has to say."
  (let* ((cap (lambda (key)
                (propertize (concat " " key " ")
                            'face `(:background ,(diff-haven-panel--hex 'bg-2) :foreground ,(diff-haven-panel--hex 'fg)
                                                :weight bold :height 0.75))))
         (label (lambda (text) (diff-haven-panel--txt text 'dim :height 0.75)))
         (note (bound-and-true-p mr-x/quick-ask-notification))
         (ask (lambda (status token)
                (concat (diff-haven-panel--txt "ASK" 'yellow :weight 'bold :height 0.75)
                        (diff-haven-panel--gap 8) (diff-haven-panel--txt status token :height 0.83)
                        (diff-haven-panel--gap 12) (funcall cap "SPC Q") (diff-haven-panel--gap 4)
                        (funcall label "show")))))
    (diff-haven-panel--row
     (concat (diff-haven-panel--gap 16)
             (pcase note
               ('ready (funcall ask "answer ready" 'fg))
               ('thinking (funcall ask "thinking\u2026" 'dim))
               (_ (mapconcat (lambda (hint) (concat (funcall cap (car hint)) (diff-haven-panel--gap 4)
                                                    (funcall label (cdr hint))))
                             (diff-haven-panel--pane-hints) (diff-haven-panel--gap 10)))))
     ;; No row padding: extra line height stretches every keycap's background.
     :bg 'bg-0)))

(defun diff-haven-panel--show-hints (session)
  "Show or refresh the bottom strip of SESSION's compare frame."
  (diff-haven-panel--show-strip session diff-haven-panel--hints-name 'bottom #'diff-haven-panel--hints-text))

(defun diff-haven-panel--on-notify (_note)
  "Redraw the bottom strip when hidden Quick Ask has news."
  (when-let ((s diff-haven-session--current))
    (diff-haven-panel--show-hints s)))

(defun diff-haven-panel--fit-bar (&optional window)
  "Size a strip's WINDOW to exactly its one line, padded or not."
  (let ((window (or window (get-buffer-window (current-buffer) t))))
    (when (and (window-live-p window) (display-graphic-p (window-frame window)))
      (with-current-buffer (window-buffer window)
        (let ((height (and (> (buffer-size) 0)
                           (cdr (window-text-pixel-size window nil nil))))
              (window-resize-pixelwise t)
              (window-size-fixed nil))
          (when (and (integerp height) (/= height (window-body-height window t)))
            (ignore-errors
              (window-resize window (- height (window-body-height window t)) nil t t))))))))

(defun diff-haven-panel--style-compare (session)
  "Dress SESSION's compare frame in the design: panes, bands and top bar."
  (dolist (side '(old new))
    (let ((buffer (if (eq side 'old) (diff-haven-session-old-buffer session)
                    (diff-haven-session-new-buffer session))))
      (when (buffer-live-p buffer)
        (let ((window (get-buffer-window buffer t)))
          (if window
              (with-selected-window window
                (let ((diff-haven-panel--scale (/ (frame-char-width) 6.0)))
                  (diff-haven-panel--style-pane session buffer side)))
            (diff-haven-panel--style-pane session buffer side))))))
  ;; Only our own frame gets a recoloured divider between the panes.
  (when (and (diff-haven-session-own-frame session) (frame-live-p (diff-haven-session-frame session)))
    (set-face-attribute 'vertical-border (diff-haven-session-frame session)
                        :foreground (diff-haven-panel--hex 'bg-1)))
  (diff-haven-panel--show-bar session)
  (diff-haven-panel--show-hints session))

(defun diff-haven-panel--display (session)
  "Display SESSION's panel in its own frame or beside the compare panes."
  (when (and (frame-live-p (diff-haven-session-frame session))
             (buffer-live-p (diff-haven-session-panel session)))
    (with-selected-frame (or (diff-haven-session-panel-frame session)
                             (diff-haven-session-frame session))
      (let* ((buffer (diff-haven-session-panel session))
             (width (with-current-buffer buffer
                      (if diff-haven-panel--collapsed diff-haven-panel-strip-width
                        (if (diff-haven-session-panel-frame session) diff-haven-panel-width
                          (min diff-haven-panel-width
                               (max 12 (/ (frame-width) 3))))))))
        (if (diff-haven-session-panel-frame session)
            (let ((window (or (get-buffer-window buffer (selected-frame))
                              (frame-selected-window))))
              ;; A fresh frame can inherit *scratch*'s popup window.  This
              ;; frame belongs to the panel: give it one ordinary window.
              (select-window window)
              (set-window-dedicated-p window nil)
              (dolist (parameter '(window-side window-slot no-other-window
                                   no-delete-other-windows quit-restore))
                (set-window-parameter window parameter nil))
              (let ((ignore-window-parameters t)) (delete-other-windows window))
              (set-window-buffer window buffer)
              ;; The strip is a narrow column: shrink its own frame to fit,
              ;; and widen it again on expand.  Only on a toggle, so a
              ;; width the user chose is otherwise left alone.
              (let ((frame (selected-frame))
                    (collapsed (buffer-local-value 'diff-haven-panel--collapsed buffer)))
                (unless (eq collapsed (frame-parameter frame 'diff-haven-collapsed))
                  (set-frame-parameter frame 'diff-haven-collapsed collapsed)
                  ;; Float while a strip, or a tiling space stretches it back.
                  ;; Collapse: float, then shrink.  Expand: widen while still
                  ;; floating, then tile; resizing a freshly tiled window let
                  ;; yabai move it to another display, so place it again.
                  (if collapsed
                      (diff-haven-frame-set-floating
                       frame t (lambda ()
                                 (when (frame-live-p frame)
                                   (set-frame-width frame diff-haven-panel-strip-width))))
                    (set-frame-width frame diff-haven-panel-width)
                    (diff-haven-frame-set-floating
                     frame nil (lambda ()
                                 (when (frame-live-p frame)
                                   (diff-haven-frame-place frame diff-haven-panel-display))))))))
          (let ((window (display-buffer-in-side-window
                         buffer `((side . left) (slot . 0) (window-width . ,width)))))
            (when (/= width (window-total-width window))
              (window-resize window (- width (window-total-width window)) t t))))))))

(defun diff-haven-panel--make-frame ()
  "Create a frame for review files without taking input focus."
  (save-selected-window
    (diff-haven-frame-create (diff-haven-frame-parameters
                 `((name . "Review files") (title . "Review files")
                   (width . ,diff-haven-panel-width)
                   (height . 45) (min-width . ,diff-haven-panel-strip-width)
                   (no-focus-on-map . t))))))

(defun diff-haven-panel--preload (session index)
  "Fill SESSION's hunk map incrementally, starting at INDEX."
  (when (and (eq session diff-haven-session--current)
             (buffer-live-p (diff-haven-session-panel session))
             (< index (length (diff-haven-session-files session))))
    (let ((next (lambda (&optional _error)
                  (diff-haven-panel--refresh session)
                  (run-at-time 0 nil #'diff-haven-panel--preload session (1+ index)))))
      (condition-case err
          (diff-haven-session-load session index next)
        (error
         (let ((file (diff-haven-session-file session index)))
           (aset (diff-haven-session-files session) index
                 (plist-put file :error (error-message-string err))))
         (funcall next))))))

(defun diff-haven-panel-open (session)
  "Create SESSION's files panel and begin loading its hunk map."
  (let ((buffer (generate-new-buffer
                 (format "*review files: %s*"
                         (diff-haven-source-range-label (diff-haven-session-source session))))))
    (with-current-buffer buffer
      (diff-haven-panel-mode)
      (setq diff-haven-panel--session session
            default-directory (diff-haven-session-directory session)))
    (setf (diff-haven-session-panel session) buffer)
    (add-hook 'diff-haven-session-update-hook #'diff-haven-panel--on-update)
    (add-hook 'diff-haven-session-display-hook #'diff-haven-panel--display)
    (add-hook 'diff-haven-session-display-hook #'diff-haven-panel--style-compare)
    (add-hook 'diff-haven-session-layout-hook #'diff-haven-panel--relaid)
    (add-hook 'diff-haven-source-updated-functions #'diff-haven-panel--source-updated)
    (add-hook 'mr-x/quick-ask-notify-functions #'diff-haven-panel--on-notify)
    (condition-case err
        (progn
          (when (and diff-haven-panel-pop-out
                     (display-graphic-p (diff-haven-session-frame session)))
            (setf (diff-haven-session-panel-frame session) (diff-haven-panel--make-frame))
            (diff-haven-frame-place (diff-haven-session-panel-frame session) diff-haven-panel-display))
          (diff-haven-panel--refresh session)
          ;; The first file was displayed before these hooks existed.
          (diff-haven-panel--style-compare session))
      (error (diff-haven-session-quit) (signal (car err) (cdr err))))
    (run-at-time 0 nil #'diff-haven-panel--preload session 0)
    buffer))

(defun diff-haven-panel-fold ()
  "Toggle the hunks of the file at point; on the header, toggle the strip."
  (interactive)
  (let ((i (get-text-property (point) 'diff-haven-file)))
    (cond
     ((get-text-property (point) 'diff-haven-header)
      (setq diff-haven-panel--collapsed (not diff-haven-panel--collapsed)))
     (i (setq diff-haven-panel--toggled (if (memq i diff-haven-panel--toggled)
                                        (delq i diff-haven-panel--toggled)
                                      (cons i diff-haven-panel--toggled))))
     (t (user-error "Put point on a file or the header")))
    (diff-haven-panel--refresh diff-haven-panel--session)))

(defun diff-haven-panel-visit ()
  "Run the row's action, or show the file and hunk at point after it loads."
  (interactive)
  (if-let ((action (get-text-property (point) 'diff-haven-action)))
      (funcall action)
    (let ((i (get-text-property (point) 'diff-haven-file))
          (h (get-text-property (point) 'diff-haven-hunk)))
      (unless i (user-error "Put point on a file"))
      (diff-haven-session-show i h))))

;;;; Quick Ask card
;; Figma "Compare / quick ask", card 13:386: a dark context row with a
;; yellow ASK tag, the question, the answer in readable paragraphs, and a dark
;; row of exits.  Quick Ask draws every answer with it, in reviews or not.

(defun diff-haven-panel--ask-exits (&optional exits)
  "The keycap row for EXITS, a list of (KEY LABEL TOKEN); the answer's by default."
  (let ((cap (lambda (key)
               (propertize (concat " " key " ")
                           'face `(:background ,(diff-haven-panel--hex 'bg-2) :foreground ,(diff-haven-panel--hex 'fg)
                                               :weight bold :height 0.83)))))
    (concat (diff-haven-panel--gap 12)
            (mapconcat (lambda (exit)
                         (concat (funcall cap (nth 0 exit)) (diff-haven-panel--gap 5)
                                 (diff-haven-panel--txt (nth 1 exit) (nth 2 exit) :height 0.83)))
                       (or exits
                           '(("q" "dismiss" dim) ("c" "continue in chat" fg) ("u" "park it" yellow)
                             ("y" "copy" dim) ("r" "again" dim)))
                       (diff-haven-panel--gap 14)))))

(defun diff-haven-panel--dark-wrap ()
  "The wrap prefix for a dark row: the card's indent, in the row's colour.
The box's own `wrap-prefix' is bare spaces, painted in the body colour;
on a dark row that wraps, they show as a light notch at the left."
  (propertize (diff-haven-panel--gap 12) 'face `(:background ,(diff-haven-panel--hex 'bg-hard))))

(defun diff-haven-panel-ask-context (origin)
  "The card's dark context row: a yellow ASK tag, then ORIGIN.
A long origin, like a walkthrough step, wraps in the row's own colour."
  (let ((diff-haven-panel--scale (/ (frame-char-width) 6.0)))
    (diff-haven-panel--row
     (concat (diff-haven-panel--gap 12) (diff-haven-panel--txt "ASK" 'yellow :weight 'bold :height 0.75)
             (diff-haven-panel--gap 8) (diff-haven-panel--txt (or origin "") 'dim :height 0.83))
     :bg 'bg-hard :pad '(8 8) :props (list 'wrap-prefix (diff-haven-panel--dark-wrap)))))

(defun diff-haven-panel-ask-footer (exits)
  "The card's dark footer: keycaps for EXITS, each (KEY LABEL TOKEN).
The keycap row carries `diff-haven-ask-footer', so the box can put its
evil state tag at the row's left edge."
  (let ((diff-haven-panel--scale (/ (frame-char-width) 6.0)))
    (concat (diff-haven-panel--divider)
            (diff-haven-panel--spacer 8 'bg-hard)
            (diff-haven-panel--row (diff-haven-panel--ask-exits exits) :bg 'bg-hard
                               :props (list 'diff-haven-ask-footer t
                                            'wrap-prefix (diff-haven-panel--dark-wrap)))
            (diff-haven-panel--spacer 8 'bg-hard))))

(defun diff-haven-panel-ask-indent ()
  "The card's 12 px text indent, for line and wrap prefixes."
  (let ((diff-haven-panel--scale (/ (frame-char-width) 6.0)))
    (diff-haven-panel--gap 12)))

(defun diff-haven-panel-ask-waiting (origin question)
  "Insert the card shown while an answer is on its way.
The status line's first character carries `diff-haven-ask-anim', for a spinner."
  (let ((diff-haven-panel--scale (/ (frame-char-width) 6.0)))
    (face-remap-set-base 'default :background (diff-haven-panel--hex 'bg-0))
    (insert (diff-haven-panel-ask-context origin))
    (let ((start (point)))
      (insert (diff-haven-panel--row (diff-haven-panel--txt question 'fg :weight 'medium) :pad '(10 10)))
      (put-text-property start (point) 'line-prefix (diff-haven-panel--gap 12))
      (put-text-property start (point) 'wrap-prefix (diff-haven-panel--gap 12)))
    (insert (diff-haven-panel--divider) (diff-haven-panel--spacer 10))
    (insert (diff-haven-panel--row
             (concat (diff-haven-panel--gap 12)
                     (propertize "*" 'diff-haven-ask-anim t 'face `(:foreground ,(diff-haven-panel--hex 'orange)))
                     (diff-haven-panel--gap 8)
                     (diff-haven-panel--txt "thinking" 'dim))))
    (insert (diff-haven-panel--spacer 12))
    (insert (diff-haven-panel-ask-footer '(("q" "abort" dim) ("C-c C-q" "hide" dim)
                                       ("C-c C-t" "dock" dim))))))

(defun diff-haven-panel-ask-permission (title detail &optional queued keys)
  "Insert the Quick Ask box's permission question for a tool call.
TITLE names the call and DETAIL is its command or file, or nil.  QUEUED,
when positive, is how many more requests wait behind this one.  KEYS are
the keycaps, (KEY LABEL TOKEN) each; the default names 1, 2 and 3."
  (let ((diff-haven-panel--scale (/ (frame-char-width) 6.0)))
    (insert (diff-haven-panel--spacer 10))
    (insert (diff-haven-panel--row
             (concat (diff-haven-panel--gap 12)
                     (diff-haven-panel--txt "◆" 'yellow)
                     (diff-haven-panel--gap 8)
                     (diff-haven-panel--txt "Allow tool?" 'yellow :weight 'bold)
                     (diff-haven-panel--gap 8)
                     (diff-haven-panel--txt title 'fg))))
    (when detail
      (let ((start (point)))
        (insert (diff-haven-panel--txt detail 'dim) "\n")
        (put-text-property start (point) 'line-prefix (diff-haven-panel--gap 32))
        (put-text-property start (point) 'wrap-prefix (diff-haven-panel--gap 32))))
    (insert (diff-haven-panel--spacer 6))
    (insert (diff-haven-panel--row
             (concat (diff-haven-panel--ask-exits (or keys '(("1" "allow" fg) ("2" "deny" dim) ("3" "always" dim))))
                     (if (and queued (> queued 0))
                         (concat (diff-haven-panel--gap 14)
                                 (diff-haven-panel--txt (format "%d more waiting" queued) 'dim :height 0.83))
                       ""))))))

(defun diff-haven-panel-ask-style (start end)
  "Give START..END the card's padded answer look: normal text, 12 px indent."
  (let ((diff-haven-panel--scale (/ (frame-char-width) 6.0)))
    (face-remap-set-base 'default :background (diff-haven-panel--hex 'bg-0))
    (add-face-text-property start end `(:foreground ,(diff-haven-panel--hex 'fg)) t)
    (put-text-property start end 'line-prefix (diff-haven-panel--gap 12))
    (put-text-property start end 'wrap-prefix (diff-haven-panel--gap 12))))

(defun diff-haven-panel-ask-card (origin question answer &optional style-answer)
  "Insert the Quick Ask card at point: ORIGIN, QUESTION, ANSWER and the exits.
STYLE-ANSWER, when non-nil, is called with the buffer narrowed to the
answer, so markdown styling never touches the question.
Everything but the answer carries `display-line-numbers-disable', so a
buffer showing line numbers counts only the answer's lines."
  (let ((diff-haven-panel--scale (/ (frame-char-width) 6.0))
        (indent (lambda () (diff-haven-panel--gap 12)))
        (card-start (point)))
    (face-remap-set-base 'default :background (diff-haven-panel--hex 'bg-0))
    (insert (diff-haven-panel-ask-context origin))
    (let ((start (point)))
      (insert (diff-haven-panel--row (diff-haven-panel--txt question 'fg :weight 'medium) :pad '(10 10)))
      (put-text-property start (point) 'line-prefix (funcall indent))
      (put-text-property start (point) 'wrap-prefix (funcall indent)))
    (insert (diff-haven-panel--divider) (diff-haven-panel--spacer 10))
    (let ((start (point)) footer)
      (insert answer "\n")
      (save-restriction
        (narrow-to-region start (point))
        (when style-answer (save-excursion (funcall style-answer)))
        (add-face-text-property (point-min) (point-max)
                                `(:foreground ,(diff-haven-panel--hex 'fg)) t)
        (put-text-property (point-min) (point-max) 'line-prefix (funcall indent))
        (put-text-property (point-min) (point-max) 'wrap-prefix (funcall indent))
        (goto-char (point-max)))
      (put-text-property card-start start 'display-line-numbers-disable t)
      (setq footer (point))
      (insert (diff-haven-panel--spacer 12) (diff-haven-panel--divider))
      ;; Padding comes from spacer lines: extra line height on the row itself
      ;; would stretch every keycap's background to the full row.
      (insert (diff-haven-panel--spacer 8 'bg-hard)
              (diff-haven-panel--row (diff-haven-panel--ask-exits) :bg 'bg-hard
                                 :props (list 'wrap-prefix (diff-haven-panel--dark-wrap)))
              (diff-haven-panel--spacer 8 'bg-hard))
      (put-text-property footer (point) 'display-line-numbers-disable t))))

(provide 'diff-haven-panel)
;;; diff-haven-panel.el ends here
