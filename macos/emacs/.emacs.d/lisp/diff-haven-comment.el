;;; diff-haven-comment.el --- Draft line comments in a review -*- lexical-binding: t; -*-

;;; Commentary:
;; Write comments on lines while reviewing.  A draft is a plist kept in
;; the session's `comments' slot:
;;   :id :path :side (old or new) :line :start-line (nil for one line)
;;   :text (the source text of :line, to find it again) :body
;; and, when set, :outdated (it has no postable place) and :pending (it
;; came from an earlier load of the review and waits to be placed again).
;; Drafts show as cards under their lines, are saved with the review,
;; and are posted together as one review by `diff-haven-comment-submit'.
;; This file knows no provider: `diff-haven-comment-submit-function' posts.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'diff-haven-session)
(require 'diff-haven-store)
(require 'diff-haven-panel)

(defconst diff-haven-comment-context 3
  "Rows of context around a hunk that can take a comment.
Providers accept comments only on lines of their own diff, which shows
three lines of context.")

(defvar diff-haven-comment--carried (make-hash-table :test #'equal)
  "Drafts of reviews that closed with them unsent, by review key.")

(defvar diff-haven-comment-compose-styles
  '((window diff-haven-comment--show-window diff-haven-comment--hide-window))
  "Ways to show the compose buffer, as (STYLE SHOW HIDE).
SHOW is called with the buffer, the pane window the comment started in
\(or nil) and the position of the commented line in it (or nil for a
review summary).  HIDE is called with the buffer.")

(defcustom diff-haven-comment-compose-style 'window
  "How the compose buffer is shown: a STYLE of `diff-haven-comment-compose-styles'."
  :type 'symbol :group 'diff-haven)

;;;; The model

(defun diff-haven-comment--rows (file side start end)
  "Row indexes of FILE whose SIDE line number lies in START..END."
  (let ((key (if (eq side 'old) :old-no :new-no)) (i -1) out)
    (dolist (row (plist-get file :rows))
      (cl-incf i)
      (let ((no (plist-get row key)))
        (when (and no (<= start no end)) (push i out))))
    (nreverse out)))

(defun diff-haven-comment--commentable-p (file rows)
  "Non-nil when ROWS all lie in one hunk of FILE, context rows included."
  (and rows
       (seq-some (lambda (hunk)
                   (let ((low (- (plist-get hunk :start) diff-haven-comment-context))
                         (high (+ (plist-get hunk :end) diff-haven-comment-context)))
                     (seq-every-p (lambda (row) (<= low row high)) rows)))
                 (plist-get file :hunks))))

(defun diff-haven-comment--line-text (file side line)
  "The source text of SIDE's LINE in FILE, or nil."
  (when-let ((row (car (diff-haven-comment--rows file side line line))))
    (substring-no-properties
     (plist-get (nth row (plist-get file :rows)) (if (eq side 'old) :old :new)))))

(defun diff-haven-comment--where (draft)
  "\"line N\" or \"lines A-B\" for DRAFT."
  (if (plist-get draft :start-line)
      (format "lines %d-%d" (plist-get draft :start-line) (plist-get draft :line))
    (format "line %d" (plist-get draft :line))))

(defun diff-haven-comment--label (draft)
  "\"PATH:LINE (SIDE)\" for DRAFT, with a range as A-B."
  (format "%s:%s (%s)" (plist-get draft :path)
          (if (plist-get draft :start-line)
              (format "%d-%d" (plist-get draft :start-line) (plist-get draft :line))
            (plist-get draft :line))
          (plist-get draft :side)))

(defun diff-haven-comment--without (draft &rest keys)
  "DRAFT without KEYS."
  (cl-loop for (k v) on draft by #'cddr unless (memq k keys) append (list k v)))

(defun diff-haven-comment--reanchor (draft file)
  "DRAFT placed on FILE's rows as they are now.
It goes to the line of its side whose text equals the draft's, nearest
its old line; a range keeps its length.  With no such line, or one that
cannot take a comment, the draft is marked :outdated and keeps its line."
  (let* ((side (plist-get draft :side))
         (number-key (if (eq side 'old) :old-no :new-no))
         (text-key (if (eq side 'old) :old :new))
         (line (plist-get draft :line)) (text (plist-get draft :text))
         (span (and (plist-get draft :start-line) (- line (plist-get draft :start-line))))
         (draft (diff-haven-comment--without draft :pending :outdated))
         best)
    (dolist (row (plist-get file :rows))
      (let ((no (plist-get row number-key)))
        (when (and no (equal (plist-get row text-key) text)
                   (or (null best) (< (abs (- no line)) (abs (- best line)))))
          (setq best no))))
    (let ((start (and best span (- best span))))
      (if (and best (or (null start) (>= start 1))
               (diff-haven-comment--commentable-p
                file (diff-haven-comment--rows file side (or start best) best)))
          (plist-put (plist-put draft :line best) :start-line start)
        (plist-put draft :outdated t)))))

;;;; Cards

(defface diff-haven-comment-rail '((t :background "#fabd2f")) "Draft card rail.")
(defface diff-haven-comment-card '((t :background "#32302a" :extend t)) "Draft card background.")
(defface diff-haven-comment-tag '((t :foreground "#fabd2f" :weight bold)) "The DRAFT tag.")
(defface diff-haven-comment-body '((t :foreground "#ebdbb2")) "Draft text.")
(defface diff-haven-comment-dim '((t :foreground "#7c6f64")) "Line range, and all of an outdated card.")

(defun diff-haven-comment--wrap (text width)
  (with-temp-buffer
    (insert text)
    (let ((fill-column width)) (fill-region (point-min) (point-max)))
    (split-string (buffer-string) "\n")))

(defun diff-haven-comment--card (draft width)
  "The card for DRAFT, WIDTH columns wide, as pane lines.
Its rail and indent are chrome, left out of a selection's text.  Every
character carries `diff-haven-comment-id', so a key on the card finds it."
  (let* ((width (max 30 (- (or width 80) 8)))
         (outdated (plist-get draft :outdated))
         (rail (concat (propertize " " 'face 'diff-haven-comment-rail 'diff-haven-extra-chrome t)
                       (propertize "   " 'diff-haven-extra-chrome t)))
         (head (concat (propertize (if outdated "OUTDATED" "DRAFT")
                                   'face (if outdated 'diff-haven-comment-dim 'diff-haven-comment-tag))
                       (propertize (concat "  " (diff-haven-comment--where draft)) 'face 'diff-haven-comment-dim)))
         (body (mapcar (lambda (line)
                         (propertize line 'face (if outdated 'diff-haven-comment-dim 'diff-haven-comment-body)))
                       (diff-haven-comment--wrap (plist-get draft :body) width)))
         (pad (lambda ()
                (diff-haven-session-short-line
                 0.5 (propertize " " 'face 'diff-haven-comment-rail 'diff-haven-extra-chrome t
                                 'display '(space :width 1 :height 0.5)))))
         (card (concat (funcall pad)
                       (mapconcat (lambda (line) (concat rail line "\n")) (cons head body) "")
                       (funcall pad))))
    (add-face-text-property 0 (length card) 'diff-haven-comment-card t card)
    (put-text-property 0 (length card) 'diff-haven-comment-id (plist-get draft :id) card)
    card))

(defun diff-haven-comment--anchor-row (file draft)
  "The row of FILE that DRAFT's card stands under, or nil without rows.
The last row at or before the draft's line on its side, so a draft whose
line is gone still has a place."
  (let ((key (if (eq (plist-get draft :side) 'old) :old-no :new-no))
        (line (plist-get draft :line)) (i -1) best)
    (dolist (row (plist-get file :rows))
      (cl-incf i)
      (let ((no (plist-get row key)))
        (when (and no (<= no line)) (setq best i))))
    (or best (and (plist-get file :rows) 0))))

(defun diff-haven-comment--extras (session index)
  "The cards of SESSION's drafts in file INDEX, each under its line.
For `diff-haven-session-layout-extras-functions'."
  (let* ((file (diff-haven-session-file session index))
         (path (plist-get file :path)))
    (diff-haven-comment--settle session index)
    (delq nil
          (mapcar
           (lambda (draft)
             (when (equal (plist-get draft :path) path)
               (when-let ((row (diff-haven-comment--anchor-row file draft)))
                 (let* ((side (plist-get draft :side))
                        (buffer (if (eq side 'old) (diff-haven-session-old-buffer session)
                                  (diff-haven-session-new-buffer session)))
                        (window (and (buffer-live-p buffer) (get-buffer-window buffer t))))
                   ;; Extra lines go before a row: under ROW is before ROW + 1.
                   (list (1+ row) side
                         (diff-haven-comment--card draft (and window (window-body-width window))))))))
           (diff-haven-session-comments session)))))

(add-hook 'diff-haven-session-layout-extras-functions #'diff-haven-comment--extras)

;;;; Drafts in the session

(defun diff-haven-comment--require-pr (session)
  (when (eq (plist-get (diff-haven-source-recipe (diff-haven-session-source session)) :kind) 'git-range)
    (user-error "This review is a git range, not a PR")))

(defun diff-haven-comment--before-p (a b)
  "Non-nil when draft A sorts before draft B: by path, then line, then id."
  (let ((pa (plist-get a :path)) (pb (plist-get b :path)))
    (cond ((string< pa pb) t)
          ((string< pb pa) nil)
          ((/= (plist-get a :line) (plist-get b :line)) (< (plist-get a :line) (plist-get b :line)))
          (t (< (plist-get a :id) (plist-get b :id))))))

(defun diff-haven-comment--changed (session)
  "Show and save SESSION's drafts after a change to them."
  (when (eq session diff-haven-session--current)
    (diff-haven-session--ensure-layout session)
    (diff-haven-session--notify session)
    (when (diff-haven-source-recipe (diff-haven-session-source session))
      (condition-case err (diff-haven-store-save session)
        (error (message "Review: could not save the drafts: %s" (error-message-string err)))))))

(defun diff-haven-comment--add (session draft)
  "Give DRAFT an id and keep it in SESSION."
  (let ((id (1+ (apply #'max 0 (mapcar (lambda (d) (plist-get d :id))
                                       (diff-haven-session-comments session))))))
    (setf (diff-haven-session-comments session)
          (sort (cons (append (list :id id) draft) (copy-sequence (diff-haven-session-comments session)))
                #'diff-haven-comment--before-p))
    (diff-haven-comment--changed session)))

(defun diff-haven-comment--update (session id body)
  "Give SESSION's draft ID the text BODY."
  (setf (diff-haven-session-comments session)
        (mapcar (lambda (d) (if (eql (plist-get d :id) id) (plist-put (copy-sequence d) :body body) d))
                (diff-haven-session-comments session)))
  (diff-haven-comment--changed session))

(defun diff-haven-comment--remove (session id)
  (setf (diff-haven-session-comments session)
        (seq-remove (lambda (d) (eql (plist-get d :id) id)) (diff-haven-session-comments session)))
  (diff-haven-comment--changed session))

(defun diff-haven-comment--draft-at (session pos)
  "SESSION's draft whose card the line at POS in this pane belongs to, or nil."
  (when-let ((id (save-excursion
                   (goto-char pos)
                   (get-text-property (line-beginning-position) 'diff-haven-comment-id))))
    (seq-find (lambda (d) (eql (plist-get d :id) id)) (diff-haven-session-comments session))))

(defun diff-haven-comment--target (session)
  "A new draft, without :id and :body, for the line or region in this pane.
Signals a `user-error' where a comment cannot be posted."
  (diff-haven-comment--require-pr session)
  (let* ((file (diff-haven-session-file session diff-haven-pane--file-index))
         (side diff-haven-pane--side)
         (selection (diff-haven-session-pane-selection)))
    (when (plist-get selection :extra) (user-error "Put point on a source line"))
    (let ((start (plist-get selection :start)) (end (plist-get selection :end)))
      (unless (diff-haven-comment--commentable-p file (diff-haven-comment--rows file side start end))
        (user-error "Comment on a changed line or its context"))
      (list :path (plist-get file :path) :side side :line end
            :start-line (and (< start end) start)
            :text (diff-haven-comment--line-text file side end)))))

;;;; Compose

(defconst diff-haven-comment--compose-name "*review-comment*")

(defcustom diff-haven-comment-compose-height 8
  "Lines of the compose window in the `window' style."
  :type 'integer :group 'diff-haven)

(defvar-local diff-haven-comment--compose nil
  "The open compose, a plist: :session :window :position :style :finish
:allow-empty :posting.")

(defvar diff-haven-comment-compose-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'diff-haven-comment-compose-finish)
    (define-key map (kbd "C-c C-k") #'diff-haven-comment-compose-cancel)
    (define-key map (kbd "C-c C-t") #'diff-haven-comment-compose-toggle-style)
    map)
  "Keys in the review comment compose buffer.")

(define-derived-mode diff-haven-comment-compose-mode text-mode "Review-Comment"
  "Write a review comment.
\\<review-comment-compose-mode-map>\\[diff-haven-comment-compose-finish] saves, \
\\[diff-haven-comment-compose-cancel] cancels, \\[diff-haven-comment-compose-toggle-style] switches the style.")

(defun diff-haven-comment--style (name)
  "The (STYLE SHOW HIDE) entry for NAME, or the first installed one."
  (or (assq name diff-haven-comment-compose-styles) (car diff-haven-comment-compose-styles)))

(defun diff-haven-comment--show-window (buffer window _position)
  "Show BUFFER in a short window split under WINDOW, or at the frame's bottom."
  (let ((new (or (and (window-live-p window)
                      (ignore-errors
                        (split-window window (- diff-haven-comment-compose-height) 'below)))
                 (display-buffer buffer `((display-buffer-at-bottom)
                                          (window-height . ,diff-haven-comment-compose-height))))))
    (when (window-live-p new)
      (set-window-buffer new buffer)
      (select-window new))))

(defun diff-haven-comment--hide-window (buffer)
  (dolist (window (get-buffer-window-list buffer nil t))
    (ignore-errors (delete-window window))))

(defun diff-haven-comment--compose-show (buffer)
  (let ((c (buffer-local-value 'diff-haven-comment--compose buffer)))
    (funcall (nth 1 (diff-haven-comment--style (plist-get c :style)))
             buffer (plist-get c :window) (plist-get c :position))))

(defun diff-haven-comment--compose (session title window position finish &optional initial allow-empty)
  "Open the compose buffer for SESSION under TITLE and return it.
WINDOW is the pane window it belongs to and POSITION the commented
line's position there, or nil for a review summary.  FINISH is called
with the trimmed text on save; when it returns `wait' the buffer stays
open until `diff-haven-comment--compose-close'.  INITIAL is text to start
from.  An empty text cancels unless ALLOW-EMPTY."
  (when (get-buffer diff-haven-comment--compose-name)
    (user-error "Finish the open comment first (C-c C-c saves, C-c C-k cancels)"))
  (let ((buffer (get-buffer-create diff-haven-comment--compose-name)))
    (with-current-buffer buffer
      (diff-haven-comment-compose-mode)
      (when initial (insert initial))
      (setq header-line-format (concat " " title "   C-c C-c save   C-c C-k cancel")
            diff-haven-comment--compose
            (list :session session :window window :position position
                  :style (car (diff-haven-comment--style diff-haven-comment-compose-style))
                  :finish finish :allow-empty allow-empty)))
    (diff-haven-comment--compose-show buffer)
    buffer))

(defun diff-haven-comment--leave (buffer window)
  "Select WINDOW, or another live window, if BUFFER's own window is selected.
A floating compose is a child frame with the keyboard focus; deleting
or hiding it while it is selected aborts half way and leaves the buffer
behind.  Its child frames go here too, before the hide, for that reason."
  (when (eq (window-buffer (selected-window)) buffer)
    (let ((target (if (window-live-p window) window
                    (seq-find (lambda (w) (and (not (eq (window-buffer w) buffer))
                                               (not (frame-parent (window-frame w)))))
                              (window-list-1 nil 'nomini t)))))
      (when (window-live-p target)
        (unless (eq (window-frame target) (selected-frame))
          (select-frame-set-input-focus (window-frame target)))
        (select-window target))))
  (dolist (w (get-buffer-window-list buffer nil t))
    (when (frame-parent (window-frame w))
      (ignore-errors (delete-frame (window-frame w) t)))))

(defun diff-haven-comment--compose-close ()
  "Hide and kill the compose buffer, and go back to the pane it came from."
  (when-let ((buffer (get-buffer diff-haven-comment--compose-name)))
    (let* ((c (buffer-local-value 'diff-haven-comment--compose buffer))
           (window (plist-get c :window)))
      (diff-haven-comment--leave buffer window)
      (ignore-errors (funcall (nth 2 (diff-haven-comment--style (plist-get c :style))) buffer))
      ;; The buffer is this package's own and never worth a question:
      ;; perspective's query refuses a kill from another frame, and a
      ;; surviving compose would refuse every later comment.
      (let ((kill-buffer-query-functions nil)) (kill-buffer buffer))
      (when (window-live-p window)
        (unless (eq (window-frame window) (selected-frame))
          (select-frame-set-input-focus (window-frame window)))
        (select-window window)))))

(defun diff-haven-comment-compose-finish ()
  "Save the comment being written."
  (interactive)
  (let ((c (or diff-haven-comment--compose (user-error "Not writing a review comment")))
        (body (string-trim (buffer-substring-no-properties (point-min) (point-max)))))
    (when (plist-get c :posting) (user-error "The review is being posted"))
    (if (and (string-empty-p body) (not (plist-get c :allow-empty)))
        (diff-haven-comment--compose-close)
      (unless (eq (funcall (plist-get c :finish) body) 'wait)
        (diff-haven-comment--compose-close)))))

(defun diff-haven-comment-compose-cancel ()
  "Drop the comment being written."
  (interactive)
  (unless diff-haven-comment--compose (user-error "Not writing a review comment"))
  (when (plist-get diff-haven-comment--compose :posting) (user-error "The review is being posted"))
  (diff-haven-comment--compose-close))

(defun diff-haven-comment-compose-toggle-style ()
  "Show the compose buffer in the next installed style, keeping its text."
  (interactive)
  (let* ((c (or diff-haven-comment--compose (user-error "Not writing a review comment")))
         (names (mapcar #'car diff-haven-comment-compose-styles))
         (current (plist-get c :style))
         (next (or (cadr (memq current names)) (car names)))
         (buffer (current-buffer)))
    (if (eq next current)
        (message "Only the %s style is installed" current)
      (ignore-errors (funcall (nth 2 (diff-haven-comment--style current)) buffer))
      (with-current-buffer buffer
        (setq diff-haven-comment--compose (plist-put c :style next)))
      (setq diff-haven-comment-compose-style next)
      (diff-haven-comment--compose-show buffer))))

;;;; Commands

(defun diff-haven-comment-dwim ()
  "Write a comment on this line or selection, or edit the draft at point."
  (interactive)
  (unless (and (derived-mode-p 'diff-haven-pane-mode) diff-haven-pane--session)
    (user-error "Not in a review pane"))
  (let* ((session diff-haven-pane--session)
         (window (selected-window))
         (existing (diff-haven-comment--draft-at session (point)))
         (open (get-buffer diff-haven-comment--compose-name)))
    (cond
     ;; A compose whose box vanished: show it again rather than refuse.
     ((and open (not (get-buffer-window open t)))
      (with-current-buffer open
        (setq diff-haven-comment--compose (plist-put diff-haven-comment--compose :window window)))
      (diff-haven-comment--compose-show open)
      (message "Back to the comment being written"))
     (existing
      (let ((id (plist-get existing :id)))
        (diff-haven-comment--compose session (concat "Edit comment on " (diff-haven-comment--label existing))
                                 window (point)
                                 (lambda (body) (diff-haven-comment--update session id body))
                                 (plist-get existing :body))))
     (t
      (let ((target (diff-haven-comment--target session))
            (position (point)))
        ;; Leaving the selection also takes Evil out of its visual state.
        (deactivate-mark)
        (diff-haven-comment--compose session (concat "Comment on " (diff-haven-comment--label target))
                                 window position
                                 (lambda (body)
                                   (diff-haven-comment--add session (append target (list :body body))))))))))

(defun diff-haven-comment-delete ()
  "Delete the draft comment at point, after asking."
  (interactive)
  (unless (and (derived-mode-p 'diff-haven-pane-mode) diff-haven-pane--session)
    (user-error "Not in a review pane"))
  (let* ((session diff-haven-pane--session)
         (draft (or (diff-haven-comment--draft-at session (point))
                    (user-error "No draft comment here"))))
    (when (y-or-n-p (format "Delete the draft on %s? " (diff-haven-comment--label draft)))
      (diff-haven-comment--remove session (plist-get draft :id)))))

(defconst diff-haven-comment-keys
  '(("c" . diff-haven-comment-dwim) ("D" . diff-haven-comment-delete))
  "Pane keys for draft comments.")

(diff-haven-session-bind-keys diff-haven-pane-mode-map diff-haven-comment-keys)
;; `diff-haven-session-bind-keys' covers Evil's normal state; a selection is
;; in its visual state.
(with-eval-after-load 'evil
  (dolist (k diff-haven-comment-keys)
    (evil-define-key* 'visual diff-haven-pane-mode-map (kbd (car k)) (cdr k))))

;;;; Quitting with drafts

(defun diff-haven-comment--quit-query (session)
  "Ask before an interactive quit drops SESSION's drafts; nil keeps the review."
  (let ((n (length (diff-haven-session-comments session))))
    (or (zerop n)
        (when (y-or-n-p (format "%d unsent comment%s. Quit and discard %s? "
                                n (if (= n 1) "" "s") (if (= n 1) "it" "them")))
          (setf (diff-haven-session-comments session) nil)
          t))))

(defun diff-haven-comment--key (session)
  (when-let ((recipe (diff-haven-source-recipe (diff-haven-session-source session))))
    (diff-haven-source-key recipe)))

(defun diff-haven-comment--on-quit (session)
  "Close a compose left open, and keep SESSION's unsent drafts for its next start.
An interactive quit has already asked and emptied them."
  (when-let ((buffer (get-buffer diff-haven-comment--compose-name)))
    (with-current-buffer buffer
      (setq diff-haven-comment--compose (plist-put diff-haven-comment--compose :window nil)))
    (diff-haven-comment--compose-close))
  (when-let ((drafts (diff-haven-session-comments session))
             (key (diff-haven-comment--key session)))
    (puthash key (mapcar (lambda (d) (plist-put (copy-sequence d) :pending t)) drafts)
             diff-haven-comment--carried)))

(defun diff-haven-comment--on-display (session)
  "Hand SESSION the drafts its review closed with, to be placed again.
A resumed review sets its own drafts from its record right after."
  (when-let* ((key (diff-haven-comment--key session))
              (drafts (gethash key diff-haven-comment--carried)))
    (remhash key diff-haven-comment--carried)
    (unless (diff-haven-session-comments session)
      (setf (diff-haven-session-comments session) drafts)
      ;; The panes were laid out before the drafts arrived: draw the cards
      ;; and the counts now.
      (diff-haven-session--ensure-layout session)
      (diff-haven-session--notify session))))

(add-hook 'diff-haven-session-display-hook #'diff-haven-comment--on-display)

(defun diff-haven-comment--settle (session index)
  "Place the pending drafts of file INDEX of SESSION on its rows as they are now."
  (let* ((file (diff-haven-session-file session index))
         (path (plist-get file :path)))
    (when (plist-get file :rows)
      (setf (diff-haven-session-comments session)
            (mapcar (lambda (d)
                      (if (and (plist-get d :pending) (equal (plist-get d :path) path))
                          (diff-haven-comment--reanchor d file)
                        d))
                    (diff-haven-session-comments session))))))

(defun diff-haven-comment--settle-all (session callback)
  "Place every pending draft of SESSION, loading files as needed, then call CALLBACK.
A draft whose file is gone or cannot be loaded as text becomes outdated."
  (let* ((files (diff-haven-session-files session))
         (indexes (delete-dups
                   (delq nil
                         (mapcar (lambda (d)
                                   (and (plist-get d :pending)
                                        (cl-position (plist-get d :path) files
                                                     :key (lambda (f) (plist-get f :path)) :test #'equal)))
                                 (diff-haven-session-comments session)))))
         (left (length indexes))
         (done (lambda ()
                 (setf (diff-haven-session-comments session)
                       (mapcar (lambda (d)
                                 (if (plist-get d :pending)
                                     (plist-put (diff-haven-comment--without d :pending) :outdated t)
                                   d))
                               (diff-haven-session-comments session)))
                 (funcall callback))))
    (if (zerop left)
        (funcall done)
      (dolist (index indexes)
        (diff-haven-session-load session index
                             (lambda (&optional _error)
                               (diff-haven-comment--settle session index)
                               (when (zerop (cl-decf left)) (funcall done))))))))

(add-hook 'diff-haven-session-quit-query-functions #'diff-haven-comment--quit-query)
(add-hook 'diff-haven-session-quit-functions #'diff-haven-comment--on-quit)

;;;; Posting the review

(defvar diff-haven-comment-submit-function nil
  "Function that posts a review, or nil when no provider is set up.
Called with SESSION, VERDICT (`comment', `approve' or `request-changes'),
SUMMARY (a string, maybe empty), DRAFTS (the drafts to post on their
lines), SUCCESS and FAILURE.  It calls SUCCESS with no argument once the
review is posted, or FAILURE with a message.")

(defun diff-haven-comment--summary (body outdated)
  "BODY followed by the OUTDATED drafts, each quoted with its place."
  (string-join
   (delq nil
         (cons (and (not (string-empty-p body)) body)
               (mapcar (lambda (d)
                         (format "`%s` (outdated)\n> %s\n\n%s"
                                 (diff-haven-comment--label d) (plist-get d :text) (plist-get d :body)))
                       outdated)))
   "\n\n"))

(defun diff-haven-comment--posting (on)
  "Mark the compose buffer as posting, read-only, when ON; else writable again."
  (when-let ((buffer (get-buffer diff-haven-comment--compose-name)))
    (with-current-buffer buffer
      (setq buffer-read-only on
            diff-haven-comment--compose (plist-put diff-haven-comment--compose :posting on)))))

(defun diff-haven-comment--posted (session key)
  "Forget the drafts of SESSION, whose review has key KEY, now that they are posted.
The review may have closed or been replaced while the post was in
flight: its carried drafts, a live review of the same PR and its saved
record are cleared too, so nothing posted can be sent twice."
  (setf (diff-haven-session-comments session) nil)
  (when key
    (remhash key diff-haven-comment--carried)
    (let ((live diff-haven-session--current))
      (cond
       ((eq live session) nil)
       ((and live (equal (diff-haven-comment--key live) key))
        (setf (diff-haven-session-comments live) nil)
        (diff-haven-comment--changed live))
       (t (when-let ((record (diff-haven-store-load key)))
            (when (plist-get record :comments)
              (let ((record (plist-put record :comments nil)))
                (puthash key record diff-haven-store--memory)
                (diff-haven-store--write record)))))))))

(defun diff-haven-comment--post (session verdict body)
  "Post SESSION's drafts as one review with VERDICT and summary BODY."
  (let* ((drafts (diff-haven-session-comments session))
         (outdated (seq-filter (lambda (d) (plist-get d :outdated)) drafts))
         (live (seq-remove (lambda (d) (plist-get d :outdated)) drafts))
         (n (length live))
         (key (diff-haven-comment--key session))
         (failure (lambda (message)
                    (diff-haven-comment--posting nil)
                    (message "Review not posted: %s" message))))
    (diff-haven-comment--posting t)
    (message "Posting the review...")
    ;; A provider that signals before it can call back is a failed post.
    (condition-case err
        (funcall diff-haven-comment-submit-function session verdict
                 (diff-haven-comment--summary body outdated) live
                 (lambda ()
                   (diff-haven-comment--posted session key)
                   (diff-haven-comment--posting nil)
                   (diff-haven-comment--compose-close)
                   (diff-haven-comment--changed session)
                   (message "Review posted with %d line comment%s" n (if (= n 1) "" "s")))
                 failure)
      (error (funcall failure (error-message-string err))))))

(defun diff-haven-comment-submit (session verdict)
  "Write a summary, then post SESSION's drafts as one review with VERDICT.
VERDICT is `comment', `approve' or `request-changes'."
  (diff-haven-comment--require-pr session)
  (unless diff-haven-comment-submit-function (user-error "No provider can post this review"))
  (unless (diff-haven-session-comments session) (user-error "This review has no draft comments"))
  (let ((window (if (derived-mode-p 'diff-haven-pane-mode) (selected-window)
                  (diff-haven-session-new-window session))))
    (diff-haven-comment--settle-all
     session
     (lambda ()
       (let ((n (cl-count-if-not (lambda (d) (plist-get d :outdated))
                                 (diff-haven-session-comments session))))
         (diff-haven-comment--compose
          session
          (format "%s with %d line comment%s"
                  (pcase verdict ('approve "Approve") ('request-changes "Request changes") (_ "Comment"))
                  n (if (= n 1) "" "s"))
          window nil
          (lambda (body)
            (when (and (eq verdict 'request-changes) (string-empty-p body))
              (user-error "Request changes needs a summary"))
            (diff-haven-comment--post session verdict body)
            'wait)
          nil t))))))

(provide 'diff-haven-comment)
;;; diff-haven-comment.el ends here
