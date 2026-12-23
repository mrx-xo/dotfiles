;;; quick-ask-review-test.el --- Quick ask from review panes -*- lexical-binding: t; -*-
(require 'ert)
(require 'ert-x)
(require 'diff-haven-session-test)
(require 'diff-haven-file-pane-test)
(require 'syzygy-park)
(require 'posframe)
(require 'display-line-numbers)
(require 'evil)
(require 'markdown-mode)
(require 'mr-x-image-lightbox)
(require 'agent-shell-ui)
(require 'agent-shell-markdown)
(require 'agent-shell)
(require 'agent-shell-refs)
(require 'diff-haven-walkthrough-test)
(require 'diff-haven-thread-agent)
(require 'diff-haven-thread-test)
(require 'diff-haven-thread-view)

;; Focused batch runs load just the existing Quick Ask block.  Full-config
;; smoke runs already have it from init.el, and skip this extraction.
(unless (fboundp 'mr-x/quick-ask)
  (with-temp-buffer
    ;; As init.el does: closures such as the turn-complete handler need it.
    (setq-local lexical-binding t)
    (insert-file-contents
     (expand-file-name "../emacs.org" (file-name-directory (or load-file-name buffer-file-name))))
    (goto-char (point-min))
    (search-forward ";;; Quick Ask -")
    (beginning-of-line)
    (let ((start (point)))
      (search-forward "#+end_src")
      (beginning-of-line)
      (eval-region start (point)))))

(ert-deftest quick-ask-box-has-no-completion-popup ()
  ;; A question is prose; corfu's auto popup stays off in the box.
  (with-temp-buffer
    (mr-x/quick-ask-mode)
    (should (local-variable-p 'corfu-auto))
    (should-not corfu-auto)))

(ert-deftest quick-ask-box-shows-the-evil-state-in-its-footer ()
  (with-temp-buffer
    (mr-x/quick-ask-mode)
    (evil-local-mode 1)
    (insert "question\n" (diff-haven-panel-ask-footer '(("RET" "ask" fg))))
    (cl-letf (((symbol-function 'mr-x/quick-ask--state-tag)
               (lambda () (format "<%s>" evil-state))))
      (evil-insert-state)
      (mr-x/quick-ask--show-state)
      (let* ((row (text-property-any (point-min) (point-max) 'diff-haven-ask-footer t))
             (ov mr-x/quick-ask--state-overlay))
        (should row)
        (should (= (overlay-start ov) row))
        (should (equal (overlay-get ov 'before-string) "<insert>"))
        (evil-normal-state)
        (mr-x/quick-ask--show-state)
        (should (equal (overlay-get ov 'before-string) "<normal>"))
        ;; A redraw without a footer takes the tag away.
        (let ((inhibit-read-only t)) (erase-buffer))
        (mr-x/quick-ask--show-state)
        (should-not (overlay-buffer ov))))
    ;; An answer can arrive while the hidden box is already in normal
    ;; state. Its field has a local map of its own at point.
    (cl-letf (((symbol-function 'mr-x/quick-ask--display-response) #'ignore)
              ((symbol-function 'mr-x/quick-ask--start-thinking-animation) #'ignore))
      (mr-x/quick-ask--draw-waiting "why?")
      (should (eq (key-binding (kbd "C-g")) #'mr-x/quick-ask--abort))
      (mr-x/quick-ask--show-response "why?" "because")
      (should (eq (key-binding (kbd "c")) #'mr-x/quick-ask--surface-session))
      (evil-insert-state)
      (should (eq (key-binding (kbd "q")) #'self-insert-command))
      (evil-normal-state)
      (goto-char (point-min))
      (should (eq (key-binding (kbd "c")) #'mr-x/quick-ask--surface-session))
      (mr-x/quick-ask--draw-waiting "again?")
      (should-not (eq (key-binding (kbd "c")) #'mr-x/quick-ask--surface-session)))))

(ert-deftest quick-ask-waiting-animates-the-prompt-without-moving-the-draft ()
  (with-temp-buffer
    (mr-x/quick-ask-mode)
    (mr-x/quick-ask--draw-waiting "why?")
    (should (= (point) mr-x/quick-ask--input-start))
    (should-not (string-match-p "thinking" (buffer-string)))
    (should (text-property-any (point-min) (point) 'diff-haven-ask-anim t))
    (should (eq display-line-numbers 'visual))
    (insert "draft")
    (mr-x/quick-ask--stream-answer "first")
    (mr-x/quick-ask--stream-answer "first chunk")
    (should (text-property-any (point-min) (point-max) 'diff-haven-ask-rule 'busy))
    (let* ((heartbeat mr-x/quick-ask--heartbeat)
           (step (timer--function (map-elt heartbeat :heartbeat-timer)))
           (tick (buffer-chars-modified-tick))
           (cursor (point))
           (agent-shell-prompt-busy-frames ["A" "B"]))
      (cl-flet ((prefix () (overlay-get mr-x/quick-ask--field-overlay 'line-prefix)))
        (dotimes (_ 2)
          (funcall step)
          (let* ((frame (aref agent-shell-prompt-busy-frames (mod (map-elt heartbeat :value) 2)))
                 (pos (string-search frame (prefix))))
            (should pos)
            (should (eq (get-text-property pos 'face (prefix)) 'agent-shell-secondary))
            (should (string-suffix-p (concat frame diff-haven-thread-view-prompt " ") (prefix)))))
        (let ((agent-shell-show-busy-indicator nil))
          (funcall step)
          (should (equal (prefix) (car (diff-haven-panel-ask-prefixes t))))))
      (should (= (point) cursor))
      (should (= tick (buffer-chars-modified-tick))))
    (should (equal (mr-x/quick-ask--input-text) "draft"))
    (should (= 1 (how-many "first" (point-min) (point-max))))
    (goto-char (point-min))
    (search-forward "first chunk")
    (should-not (get-char-property (line-beginning-position) 'display-line-numbers-disable))
    (should-error (insert "edit") :type 'text-read-only)))

(ert-deftest quick-ask-response-map-keeps-the-answer-actions ()
  ;; The answer is read in normal state, where the answer actions live; the
  ;; follow-up is typed in the input line, whose own map asks with the key
  ;; that asks the first question.
  (let ((normal (evil-get-auxiliary-keymap mr-x/quick-ask-response-map 'normal)))
    (dolist (map (list normal mr-x/quick-ask-response-map mr-x/quick-ask-waiting-map))
      (dolist (key '("q" "<escape>"))
        (should-not (memq (lookup-key map (kbd key))
                          '(mr-x/quick-ask--dismiss mr-x/quick-ask--abort)))))
    (should (eq (lookup-key mr-x/quick-ask-waiting-map (kbd "C-g")) #'mr-x/quick-ask--abort))
    (dolist (map (list normal mr-x/quick-ask-response-map
                       (evil-get-auxiliary-keymap mr-x/quick-ask-follow-up-map 'normal)))
      (dolist (key '("y" "r"))
        (should-not (memq (lookup-key map (kbd key))
                          '(mr-x/quick-ask--copy mr-x/quick-ask--restart)))))
    (dolist (binding '(("c" . mr-x/quick-ask--surface-session)
                       ("u" . mr-x/quick-ask--park)
                       ("R" . mr-x/quick-ask--reset-and-restart)))
      (should (eq (lookup-key normal (kbd (car binding))) (cdr binding)))
      (should (eq (lookup-key mr-x/quick-ask-response-map (kbd (car binding))) (cdr binding)))))
  (with-temp-buffer
    (mr-x/quick-ask-mode)
    (evil-local-mode 1)
    (evil-normal-state)
    (let ((find-char (key-binding "f")))
      (cl-letf (((symbol-function 'mr-x/quick-ask--display-response) #'ignore))
        (mr-x/quick-ask--show-response "why?" "because"))
      (dolist (pos (list mr-x/quick-ask--input-start (point-min)))
        (goto-char pos)
        (should (eq (key-binding "f") find-char))
        (should (eq (key-binding (kbd "C-c C-f")) #'mr-x/quick-ask-fix-from-answer))))
    (goto-char mr-x/quick-ask--input-start)
    (evil-insert-state)
    (should (eq (key-binding (kbd "C-c C-f")) #'mr-x/quick-ask-fix-from-answer))
    (should (eq (lookup-key (overlay-get mr-x/quick-ask--field-overlay 'local-map) (kbd "RET"))
                #'mr-x/quick-ask--submit))
    (should (eq (lookup-key mr-x/quick-ask-input-map (kbd "RET")) #'mr-x/quick-ask--submit))))

(defmacro quick-ask-review-test--single (session &rest body)
  "BODY with SESSION a review whose files panel is a side window of its frame."
  (declare (indent 1))
  `(let ((diff-haven-session-pop-out nil) (diff-haven-panel-pop-out nil)
         (diff-haven-session-pulse nil))
     (diff-haven-walk-test--with ,session ,@body)))

;; The three `quick-ask-continue-*' cases that stood here asserted the old
;; bottom conversation window (its place, its header, its repair and
;; removal), which is gone.  These replace them: the "c" exit opens the
;; chat area in a review and keeps its own behaviour outside one.

(ert-deftest quick-ask-continue-in-a-review-rotates-the-chat-into-the-panel-slot ()
  (quick-ask-review-test--single s
    (diff-haven-panel-open s)
    (let* ((shell (generate-new-buffer " *quick-ask agent*"))
           (mr-x/quick-ask--shell-buffer shell)
           (mr-x/quick-ask--sessions (make-hash-table :test #'equal))
           (old (diff-haven-session-old-window s))
           (new (diff-haven-session-new-window s))
           (slot (get-buffer-window (diff-haven-session-panel s)))
           (edges (list (window-edges old) (window-edges new))))
      (unwind-protect
          (progn
            (puthash "project" shell mr-x/quick-ask--sessions)
            (with-temp-buffer
              (setq-local mr-x/quick-ask--source-buffer (diff-haven-session-new-buffer s))
              (cl-letf (((symbol-function 'mr-x/quick-ask--dismiss) (lambda () (select-window old)))
                        ((symbol-function 'pop-to-buffer)
                         (lambda (&rest _) (ert-fail "The chat must not use generic buffer placement"))))
                (call-interactively (lookup-key mr-x/quick-ask-response-map (kbd "c")))))
            ;; The chat took the panel's slot; the panes were not touched.
            (should (eq (window-buffer slot) (diff-haven-thread-view--buffer-for s)))
            (should (eq (window-buffer old) (diff-haven-session-old-buffer s)))
            (should (eq (window-buffer new) (diff-haven-session-new-buffer s)))
            (should (equal edges (list (window-edges old) (window-edges new))))
            ;; The review's chat is the thread, not the box's hidden shell.
            (should (eq mr-x/quick-ask--shell-buffer shell))
            (should (= 1 (hash-table-count mr-x/quick-ask--sessions)))
            ;; Toggling gives the slot back to the files panel.
            (diff-haven-thread-view-toggle)
            (should (eq (window-buffer slot) (diff-haven-session-panel s))))
        (kill-buffer shell)))))

(ert-deftest quick-ask-continue-from-the-panel-in-a-review-opens-the-chat ()
  (quick-ask-review-test--single s
    (diff-haven-panel-open s)
    (let (shown dismissed)
      (with-temp-buffer
        (setq-local mr-x/quick-ask--source-buffer (diff-haven-session-panel s))
        (cl-letf (((symbol-function 'mr-x/quick-ask--dismiss) (lambda () (setq dismissed t)))
                  ((symbol-function 'diff-haven-thread-view-show)
                   (lambda (session) (should dismissed) (setq shown session))))
          (mr-x/quick-ask--surface-session)
          (should (eq shown s)))))))

(ert-deftest quick-ask-continue-outside-review-keeps-normal-placement ()
  (let* ((shell (generate-new-buffer " *quick-ask agent*"))
         (mr-x/quick-ask--shell-buffer shell)
         (mr-x/quick-ask--sessions (make-hash-table :test #'equal)) shown)
    (unwind-protect
        (with-temp-buffer
          (setq-local mr-x/quick-ask--source-buffer (current-buffer))
          (puthash "project" shell mr-x/quick-ask--sessions)
          (cl-letf (((symbol-function 'mr-x/quick-ask--dismiss) #'ignore)
                    ((symbol-function 'diff-haven-thread-view-show)
                     (lambda (&rest _) (ert-fail "No review: no chat area")))
                    ((symbol-function 'pop-to-buffer) (lambda (buffer &rest _) (setq shown buffer))))
            (mr-x/quick-ask--surface-session)
            (should (eq shown shell))
            ;; It is a normal chat now; the next question starts afresh.
            (should-not mr-x/quick-ask--shell-buffer)
            (should (= 0 (hash-table-count mr-x/quick-ask--sessions)))))
      (kill-buffer shell))))

(ert-deftest quick-ask-park-keeps-review-origin-and-clean-context ()
  (diff-haven-session-test--with s
    (let ((transient-mark-mode t)
          (syzygy-park-file (make-temp-file "diff-haven-park"))
          (syzygy-park--project-items (make-hash-table :test #'equal))
          popup)
      (unwind-protect
          (progn
            (select-window (diff-haven-session-new-window s))
            (goto-char (point-min)) (forward-line 1)
            (push-mark (point) t t) (goto-char (point-max))
            (mr-x/quick-ask)
            (setq popup (get-buffer "*quick-ask*"))
            (with-current-buffer popup
              (setq mr-x/quick-ask--question "why?"
                    mr-x/quick-ask--response "because.")
              (mr-x/quick-ask--park))
            (let* ((scope (with-current-buffer (diff-haven-session-new-buffer s)
                            (syzygy-park--scope-here)))
                   (items (syzygy-park--items scope))
                   (item (car items)))
              (should (= (length items) 1))
              (should (equal (plist-get item :question) "why?"))
              (should (equal (plist-get item :context) "  2)"))
              (should (equal (plist-get (plist-get item :origin) :label) "a.el:2-2"))))
        (when (buffer-live-p popup) (kill-buffer popup))
        (delete-file syzygy-park-file)))))

(ert-deftest quick-ask-posframe-is-anchored-in-the-source-window ()
  (diff-haven-session-test--with s
    (let ((buf (get-buffer-create "*quick-ask*")) shown)
      (unwind-protect
          (progn
            (with-current-buffer buf
              (setq-local mr-x/quick-ask--source-buffer (diff-haven-session-new-buffer s))
              (setq-local mr-x/quick-ask--source-region (cons 1 5)))
            (select-window (diff-haven-session-old-window s))
            (switch-to-buffer (get-buffer-create " *quick-ask-other*"))
            (cl-letf (((symbol-function 'posframe-show)
                       (lambda (_buf &rest args)
                         (setq shown (list (current-buffer) args)) nil))
                      ((symbol-function 'posframe-workable-p) (lambda () t)))
              (mr-x/quick-ask--display-response buf))
            (should (eq (car shown) (diff-haven-session-new-buffer s)))
            (should (integer-or-marker-p (plist-get (cadr shown) :position)))
            ;; The border carries the accent colour.
            (should (equal (plist-get (cadr shown) :border-color)
                           (face-background 'mr-x/quick-ask-accent nil t))))
        (when (buffer-live-p buf) (kill-buffer buf))
        (kill-buffer " *quick-ask-other*")))))

(ert-deftest quick-ask-copy-copies-only-the-response-and-dismisses ()
  (let ((buf (get-buffer-create "*quick-ask*")) (kill-ring nil))
    (with-current-buffer buf
      (setq-local mr-x/quick-ask--response "The answer.")
      (mr-x/quick-ask--copy))
    (should (equal (car kill-ring) "The answer."))
    (should-not (buffer-live-p buf))))

(ert-deftest quick-ask-dismiss-hides-child-frame-without-losing-panes ()
  (diff-haven-session-test--with s
    (select-window (diff-haven-session-new-window s))
    (let* ((key (kbd "C-c C-k"))
           (before (key-binding key))
           (source (current-buffer))
           (mr-x/quick-ask-notification nil)
           hidden)
      (cl-letf (((symbol-function 'mr-x/quick-ask--show)
                 (lambda (buf) (with-current-buffer buf (setq mr-x/quick-ask--posframe t))))
                ((symbol-function 'posframe-hide) (lambda (b) (setq hidden b))))
        (unwind-protect
            (progn
              (mr-x/quick-ask)
              (with-current-buffer "*quick-ask*"
                (should (eq (key-binding key) #'mr-x/quick-ask--dismiss))
                (should (string-match-p "C-c C-k +dismiss" (buffer-string))))
              (should (eq (key-binding key) #'mr-x/quick-ask--dismiss))
              (mr-x/quick-ask-hide)
              (setq hidden nil mr-x/quick-ask-notification 'ready)
              (with-current-buffer source
                (should (eq (key-binding key) #'mr-x/quick-ask--dismiss))
                (call-interactively (key-binding key)))
              (should hidden)
              (should-not mr-x/quick-ask-notification)
              (should-not (get-buffer "*quick-ask*"))
              (should (window-live-p (diff-haven-session-new-window s)))
              (should (eq (key-binding key) before))
              (mr-x/quick-ask)
              (kill-buffer "*quick-ask*")
              (should (eq (key-binding key) before)))
          (when (get-buffer "*quick-ask*") (kill-buffer "*quick-ask*")))))))

(ert-deftest quick-ask-park-survives-source-navigation ()
  (diff-haven-session-test--with s
    (let ((transient-mark-mode t)
          (syzygy-park-file (make-temp-file "diff-haven-park"))
          (syzygy-park--project-items (make-hash-table :test #'equal)))
      (unwind-protect
          (progn
            (select-window (diff-haven-session-new-window s))
            (goto-char (point-min)) (forward-line 1)
            (push-mark (point) t t) (goto-char (point-max))
            (mr-x/quick-ask)
            (diff-haven-session-next-file)
            (with-current-buffer "*quick-ask*"
              (setq mr-x/quick-ask--question "Still about a.el")
              (mr-x/quick-ask--park))
            (with-current-buffer (diff-haven-session-new-buffer s)
              (let ((item (car (syzygy-park--items (syzygy-park--scope-here)))))
                (should (equal (plist-get item :context) "  2)"))
                (should (equal (plist-get (plist-get item :origin) :label) "a.el:2-2")))))
        (when (get-buffer "*quick-ask*") (kill-buffer "*quick-ask*"))
        (delete-file syzygy-park-file)))))

(defun quick-ask-review-test--chip (label)
  "Rendered attachment over plain LABEL, or nil for an unstyled label."
  (save-excursion
    (goto-char (point-min))
    (search-forward label)
    (when-let* ((chip (get-text-property (match-beginning 0) 'display)))
      (subst-char-in-string ?\u00a0 ?\s chip))))

(ert-deftest quick-ask-response-is-the-design-card ()
  (let ((buf (get-buffer-create "*quick-ask*")))
    (unwind-protect
        (cl-letf (((symbol-function 'mr-x/quick-ask--display-response) #'ignore))
          (with-current-buffer buf
            (mr-x/quick-ask-mode)
            (setq-local mr-x/quick-ask--thread-session t
                        mr-x/quick-ask--source-origin '(:label "a.el 3-4"))
            (setq mr-x/quick-ask--context-items
                  '((:type region :label "a.el 3-4" :content "source")
                    (:type file :label "guide.md" :content "guide")))
            (mr-x/quick-ask--show-response "why?" "Because **cur**.")
            (should (string-match-p "1 · guide.md" (quick-ask-review-test--chip "guide.md")))
            (should (string-match-p "2 · a.el 3-4" (quick-ask-review-test--chip "a.el 3-4")))
            (should (= 1 (how-many "a.el 3-4" (point-min) (point-max))))
            (should-not header-line-format)
            (should (string-match-p "ASK.*a\\.el 3-4" (buffer-string)))
            (should (string-match-p "Because cur\\." (buffer-string)))
            (should (string-match-p "continue in chat" (buffer-string)))
            (should (equal mr-x/quick-ask--response "Because **cur**."))
            ;; A second answer lands under the first, with the input line last.
            (mr-x/quick-ask--show-response "and then?" "Then more.")
            (let ((text (buffer-string)))
              (should (< (string-match "why\\?" text) (string-match "Because" text)
                         (string-match "and then" text) (string-match "Then more" text))))
            (should (equal mr-x/quick-ask--response "Then more."))
            (goto-char (point-min))
            (search-forward "Then more.")
            (should (< (point) mr-x/quick-ask--input-start))
            (search-forward "dismiss")
            (should (> (point) mr-x/quick-ask--input-end))
            ;; Only the input line takes text; the card cannot be edited.
            (should-error (delete-region (match-beginning 0) (match-end 0)) :type 'text-read-only)
            (should-not buffer-read-only)
            (goto-char mr-x/quick-ask--input-start)
            (insert "next?")
            (should (equal (string-trim (buffer-substring-no-properties
                                         mr-x/quick-ask--input-start mr-x/quick-ask--input-end))
                           "next?"))))
      (kill-buffer buf))))

(defvar agent-shell-preferred-agent-config nil)

(ert-deftest quick-ask-runs-one-session-per-project-root ()
  (let* ((repo (file-name-as-directory (make-temp-file "qa-repo" t)))
         (sub (expand-file-name "lisp/deep/" repo))
         (other (file-name-as-directory (make-temp-file "qa-other" t)))
         (mr-x/quick-ask--sessions (make-hash-table :test #'equal))
         (mr-x/quick-ask--shell-buffer nil)
         started)
    (unwind-protect
        (progn
          (make-directory sub t)
          (let ((default-directory repo)) (call-process "git" nil nil nil "init" "-q"))
          (cl-letf (((symbol-function 'agent-shell--start)
                     (lambda (&rest _)
                       (push default-directory started)
                       (let ((buf (generate-new-buffer " *qa-fake-shell*")))
                         (with-current-buffer buf
                           (setq-local major-mode 'agent-shell-mode
                                       agent-shell--state `((:buffer . ,buf)
                                                            (:event-subscriptions . nil))))
                         buf)))
                    ((symbol-function 'major-pane-exclude-buffer) #'ignore)
                    ((symbol-function 'mr-x/quick-ask--session-healthy-p) #'buffer-live-p))
            (let ((a (mr-x/quick-ask--ensure-session sub))
                  (b (mr-x/quick-ask--ensure-session repo))
                  (c (mr-x/quick-ask--ensure-session other)))
              ;; The agent runs at the project root, once per project.
              (should (equal started (list (file-truename other) (file-truename repo))))
              (should (eq a b))
              (should-not (eq a c))
              (should (eq mr-x/quick-ask--shell-buffer c)))))
      (maphash (lambda (_ b) (when (buffer-live-p b) (kill-buffer b))) mr-x/quick-ask--sessions)
      (delete-directory repo t) (delete-directory other t))))

;; Placement over a review.  Closest existing cases:
;; `quick-ask-posframe-is-anchored-in-the-source-window' and
;; `quick-ask-popup-grows-to-its-content' (extended above/unchanged) assert only
;; a frame position and cannot show what was weighed, so the scoring has its own
;; cases on hand-built row facts.
(defun quick-ask-test--facts (rows &rest overrides)
  "A vector of ROWS facts, all (filler . 0), with OVERRIDES: (FROM TO CLASS COLUMNS) ..."
  (let ((v (make-vector rows (cons 'filler 0))))
    (dolist (o overrides)
      (cl-loop for i from (nth 0 o) to (nth 1 o)
               do (aset v i (cons (nth 2 o) (nth 3 o)))))
    v))

(defun quick-ask-test--covers (place width height pane-left pane-top rows)
  "Non-nil when a WIDTH by HEIGHT box at PLACE covers a pane's ROWS (FROM . TO) columns of PANE-LEFT's 40."
  (and (< (car place) (+ pane-left 40)) (> (+ (car place) width) pane-left)
       (<= (- (cdr place) pane-top) (cdr rows))
       (>= (+ (- (cdr place) pane-top) height -1) (car rows))))

(ert-deftest quick-ask-cell-cost-weighs-context-and-changed-text ()
  (let ((facts (vector '(context . 10) '(changed . 10) '(filler . 0) '(past-end . 0))))
    (should (= (mr-x/quick-ask--cell-cost facts 0 2 5) 4))
    (should (= (mr-x/quick-ask--cell-cost facts 1 2 5) 16))
    ;; Only the columns that hold text count.
    (should (= (mr-x/quick-ask--cell-cost facts 0 8 20) 2))
    (should (= (mr-x/quick-ask--cell-cost facts 1 10 20) 0))
    (should (= (mr-x/quick-ask--cell-cost facts 2 0 20) 0))
    (should (= (mr-x/quick-ask--cell-cost facts 3 0 20) 0))
    (should (= (mr-x/quick-ask--cell-cost facts 9 0 20) 0))))

(ert-deftest quick-ask-best-place-never-covers-the-selection ()
  ;; Every cell is free, so only the rule keeps the box off the selection.
  (let ((panes (list (list 0 0 (quick-ask-test--facts 20) 40) (list 40 0 (quick-ask-test--facts 20) 40))))
    (dolist (top '(0 3 8 12 15))
      (dolist (anchor '(0 10 30 45))
        (let* ((bottom (+ top 3))
               (place (mr-x/quick-ask--best-place panes 20 5 (list 0 top bottom) anchor)))
          (when place
            (should-not (quick-ask-test--covers place 20 5 0 0 (cons top bottom)))))))))

(ert-deftest quick-ask-best-place-prefers-filler-beside-the-selection-to-changed-rows-below ()
  (let* ((left (quick-ask-test--facts 20 '(0 5 context 30) '(6 19 changed 38)))
         (right (quick-ask-test--facts 20 '(0 9 filler 0) '(10 19 changed 38)))
         (place (mr-x/quick-ask--best-place (list (list 0 0 left 40) (list 40 0 right 40))
                                            20 5 (list 0 2 3) 0)))
    (should (>= (car place) 40))
    (should (<= (+ (cdr place) 5) 10))))

(ert-deftest quick-ask-best-place-takes-the-opposite-pane-of-an-added-file ()
  (let* ((old (quick-ask-test--facts 20))
         (new (quick-ask-test--facts 20 '(0 19 changed 38)))
         (place (mr-x/quick-ask--best-place (list (list 0 0 old 40) (list 40 0 new 40))
                                            20 5 (list 1 4 5) 45)))
    (should (<= (+ (car place) 20) 40))))

;; quick-ask-best-place-takes-the-opposite-pane-of-an-added-file supplies
;; facts directly.  Exercise real file windows through sizing and growth.
(ert-deftest quick-ask-file-panes-use-the-empty-side-for-a-growing-answer ()
  (dolist (kind '(added deleted))
    (let* ((text (apply #'concat (make-list 60 "line of code\n")))
           (added (eq kind 'added))
           (rows (diff-haven-file-pane-test--rows (if added "" text) (if added text ""))))
      (diff-haven-file-pane-test--with-files
          (session (list (list :path "code.txt" :kind kind :rows rows)))
        (diff-haven-file-pane-test--write dir "code.txt" text)
        (save-window-excursion
          (delete-other-windows)
          (let* ((left (selected-window)) (right (split-window-right))
                 (old (diff-haven-file-pane-buffer session 0 'old))
                 (new (diff-haven-file-pane-buffer session 0 'new))
                 (empty (if added left right)))
            (unwind-protect
                (progn
                  (setf (diff-haven-session-old-buffer session) old
                        (diff-haven-session-new-buffer session) new)
                  (set-window-buffer left old)
                  (set-window-buffer right new)
                  (setf (diff-haven-session-old-window session) left
                        (diff-haven-session-new-window session) right)
                  (should (eq empty (diff-haven-session-empty-pane (if added right left))))
                  (with-temp-buffer
                    (setq-local mr-x/quick-ask--source-buffer (if added new old)
                                mr-x/quick-ask--source-region (cons 66 131))
                    (let* ((geometry (mr-x/quick-ask--review-geometry (current-buffer)))
                           (edges (window-body-pixel-edges empty))
                           (line (frame-char-height))
                           (width (* 24 (frame-char-width)))
                           (anchor (if added (car (window-body-pixel-edges right)) 0)))
                      (should (equal (plist-get geometry :selection) (list (if added 1 0) 5 9)))
                      (setq-local mr-x/quick-ask--place
                                  (mr-x/quick-ask--review-place (current-buffer) width (* line 3) anchor))
                      (let ((place (mr-x/quick-ask--review-place (current-buffer) width (* line 60) anchor)))
                        (should (equal (seq-take place 2) (seq-take edges 2)))
                        ;; Batch Emacs has no child frames.  Supply just the
                        ;; popup's measured width and the source pixel rows.
                        (setq-local mr-x/quick-ask--source-rows (cons (* 5 line) (* 11 line)))
                        (cl-letf (((symbol-function 'mr-x/quick-ask--posframe-frame)
                                   (lambda (_) (selected-frame)))
                                  ((symbol-function 'frame-pixel-width) (lambda (&rest _) width)))
                          (should (= (mr-x/quick-ask--popup-cap (current-buffer) (selected-frame) 60 20)
                                     (floor (- (nth 3 edges) (nth 1 edges) 4) line))))))))
              (diff-haven-file-pane-release old)
              (diff-haven-file-pane-release new))))))))

(ert-deftest quick-ask-best-place-uses-a-margin-wide-enough-for-the-box ()
  ;; Text fills 10 of 40 columns; flush right the box covers none of it.
  (let* ((facts (quick-ask-test--facts 20 '(0 19 context 10)))
         (place (mr-x/quick-ask--best-place (list (list 0 0 facts 40) (list 40 0 facts 40))
                                            20 5 (list 0 3 4) 0)))
    (should (equal place '(20 . 5)))))

(ert-deftest quick-ask-best-place-is-directly-below-when-everything-is-equal ()
  (let* ((facts (quick-ask-test--facts 20))
         (place (mr-x/quick-ask--best-place (list (list 0 0 facts 40) (list 40 0 facts 40))
                                            20 5 (list 0 5 6) 3)))
    (should (equal place '(3 . 7)))))

(ert-deftest quick-ask-best-place-prefers-context-to-changed-when-nothing-is-blank ()
  (let* ((facts (quick-ask-test--facts 20 '(0 5 context 40) '(6 10 changed 40) '(11 19 context 40)))
         (place (mr-x/quick-ask--best-place (list (list 0 0 facts 40) (list 40 0 (copy-sequence (quick-ask-test--facts 20 '(0 19 changed 40))) 40))
                                            20 5 (list 0 4 5) 0)))
    (should (equal place '(0 . 11)))))

(ert-deftest quick-ask-best-place-is-nil-for-a-box-taller-than-every-candidate ()
  (let ((facts (quick-ask-test--facts 20)))
    (should-not (mr-x/quick-ask--best-place (list (list 0 0 facts 40) (list 40 0 facts 40))
                                            20 25 (list 0 3 4) 0))))

(defmacro quick-ask-test--with-review-geometry (geometry &rest body)
  "Run BODY with `mr-x/quick-ask--review-geometry' giving GEOMETRY and 60 frame rows."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'mr-x/quick-ask--review-geometry) (lambda (_buf) ,geometry))
             ((symbol-function 'frame-height) (lambda (&rest _) 60))
             ((symbol-function 'frame-pixel-width) (lambda (&rest _) 4000)))
     ,@body))

(ert-deftest quick-ask-review-place-reserves-lines-while-the-box-is-short ()
  (let ((facts (quick-ask-test--facts 40)) heights)
    (quick-ask-test--with-review-geometry
        (list :panes (list (list 0 0 facts 40)) :selection (list 0 3 4)
              :yoff 0 :cw 1 :ch 1 :frame (selected-frame))
      (cl-letf (((symbol-function 'mr-x/quick-ask--best-place)
                 (lambda (_panes _width height &rest _) (push height heights) '(0 . 5))))
        (with-temp-buffer
          (mr-x/quick-ask--review-place (current-buffer) 40 3 0)
          (mr-x/quick-ask--review-place (current-buffer) 40 30 0))))
    ;; Pixels are rows here (ch 1), plus the 4 for the border: short -> the
    ;; reserve, tall -> its own height.
    (should (equal (nreverse heights) (list mr-x/quick-ask-reserve-lines 34)))))

(ert-deftest quick-ask-review-place-is-kept-in-every-phase-until-the-source-window-changes ()
  (let ((facts (quick-ask-test--facts 40)) (calls 0) (signature '(1 40 30)))
    (quick-ask-test--with-review-geometry
        (list :panes (list (list 0 0 facts 40)) :selection (list 0 3 4)
              :yoff 0 :cw 1 :ch 1 :frame (selected-frame))
      (cl-letf (((symbol-function 'mr-x/quick-ask--best-place)
                 (lambda (&rest _) (cl-incf calls) (cons calls 20)))
                ((symbol-function 'mr-x/quick-ask--source-signature) (lambda (_buf) signature)))
        (with-temp-buffer
          (let ((first (mr-x/quick-ask--review-place (current-buffer) 40 3 0)))
            (setq mr-x/quick-ask--place first)
            ;; Input, waiting, response, streaming, typing: the same place.
            (dolist (phase '(input waiting response))
              (setq mr-x/quick-ask--phase phase)
              (should (equal (mr-x/quick-ask--review-place (current-buffer) 40 3 0) first)))
            (setq mr-x/quick-ask--awaiting (cons "q" 1) mr-x/quick-ask--typed "half")
            (should (equal (mr-x/quick-ask--review-place (current-buffer) 40 3 0) first))
            (should (= calls 1))
            ;; The review scrolled, or its window resized: placed again.
            (setq signature '(50 40 30))
            (should-not (equal (mr-x/quick-ask--review-place (current-buffer) 40 3 0) first))
            (setq signature '(1 20 30))
            (mr-x/quick-ask--review-place (current-buffer) 40 3 0)
            (should (= calls 3))))))))

(ert-deftest quick-ask-hide-forgets-the-place ()
  (let ((buf (get-buffer-create "*quick-ask*")))
    (unwind-protect
        (with-current-buffer buf
          (setq mr-x/quick-ask--place '(1 2 nil (1 40 30)))
          (cl-letf (((symbol-function 'posframe-hide) #'ignore))
            (mr-x/quick-ask-hide))
          (should-not mr-x/quick-ask--place))
      (kill-buffer buf))))

(ert-deftest quick-ask-review-place-above-the-selection-meets-it-and-accents-only-a-gap ()
  (let ((facts (quick-ask-test--facts 60)) place)
    (quick-ask-test--with-review-geometry
        (list :panes (list (list 0 0 facts 40) (list 40 0 facts 40)) :selection (list 0 30 31)
              :yoff 0 :cw 1 :ch 1 :frame (selected-frame))
      (cl-letf (((symbol-function 'mr-x/quick-ask--best-place) (lambda (&rest _) place)))
        (with-temp-buffer
          ;; Candidate far above, found for the 14 reserved rows; the box is
          ;; 3 rows (+4 px border = 7 rows at ch 1): its bottom meets the selection.
          (setq place '(0 . 5))
          (let ((result (mr-x/quick-ask--review-place (current-buffer) 40 3 0)))
            (should (= (cadr result) (- 30 7)))
            (should-not (nth 2 result)))
          ;; Directly below: no gap.
          (setq place '(0 . 32))
          (should-not (nth 2 (mr-x/quick-ask--review-place (current-buffer) 40 3 0)))
          ;; Below with a gap, and beside in the other pane: accent.
          (setq place '(0 . 40))
          (should (nth 2 (mr-x/quick-ask--review-place (current-buffer) 40 3 0)))
          (setq place '(40 . 5))
          (should (nth 2 (mr-x/quick-ask--review-place (current-buffer) 40 3 0))))))))

(ert-deftest quick-ask-held-place-above-the-selection-keeps-its-bottom-edge-as-the-box-grows ()
  (let ((facts (quick-ask-test--facts 60)) (calls 0))
    (quick-ask-test--with-review-geometry
        (list :panes (list (list 0 0 facts 40) (list 40 0 facts 40)) :selection (list 0 30 31)
              :yoff 0 :cw 1 :ch 1 :frame (selected-frame))
      (cl-letf (((symbol-function 'mr-x/quick-ask--best-place)
                 (lambda (&rest _) (cl-incf calls) '(0 . 5)))
                ((symbol-function 'mr-x/quick-ask--source-signature) (lambda (_buf) '(1 40 60))))
        (with-temp-buffer
          (let ((first (mr-x/quick-ask--review-place (current-buffer) 40 3 0)))
            ;; A 3-row box (7 rows with its border) ends at the selection's top.
            (should (= (+ (cadr first) 7) 30))
            (setq mr-x/quick-ask--place first)
            ;; It grows: the same place is used, the bottom edge stays, no row
            ;; of the selection (30-31) is covered.
            (dolist (case '((8 . 12) (10 . 14) (40 . 14)))
              (let* ((placed (mr-x/quick-ask--review-place (current-buffer) 40 (car case) 0))
                     (shown (cdr case)))
                (should (= (car placed) (car first)))
                (should (= (+ (cadr placed) shown) 30))
                (should (< (+ (cadr placed) shown -1) 30))
                (should-not (nth 2 placed))
                ;; Taller than the 14 reserved rows: capped, never moved above them.
                (should (>= (cadr placed) 16))
                (setq mr-x/quick-ask--place placed)))
            (should (= calls 1))))))))

(ert-deftest quick-ask-settle-caps-a-box-above-the-selection-to-its-reserved-rows ()
  (let (height)
    (cl-letf (((symbol-function 'mr-x/quick-ask--posframe-frame) (lambda (_buf) (selected-frame)))
              ((symbol-function 'frame-parent) (lambda (&rest _) (selected-frame)))
              ((symbol-function 'frame-pixel-height) (lambda (&rest _) 500))
              ((symbol-function 'frame-pixel-width) (lambda (&rest _) 500))
              ((symbol-function 'frame-position) (lambda (&rest _) (cons 0 0)))
              ((symbol-function 'redisplay) #'ignore)
              ((symbol-function 'set-frame-position) #'ignore)
              ((symbol-function 'set-frame-height) (lambda (_f h &rest _) (setq height h)))
              ((symbol-function 'mr-x/quick-ask--review-place) (lambda (&rest _) '(0 100 nil nil (400 300)))))
      (with-temp-buffer
        (mr-x/quick-ask--settle-float (current-buffer))
        (should (= height 296))
        ;; Later chunks must not grow the frame past the reserve and shrink it again.
        (should mr-x/quick-ask--float-full)
        (should (= mr-x/quick-ask--float-height 296))))))

(ert-deftest quick-ask-reopening-drops-the-accent ()
  (let ((source (generate-new-buffer " *qa-source*")) (buf (generate-new-buffer " *qa-box*")))
    (unwind-protect
        (progn
          (with-current-buffer source (insert "one\ntwo\n"))
          (with-current-buffer buf
            (mr-x/quick-ask-mode)
            (setq mr-x/quick-ask--source-buffer source
                  mr-x/quick-ask--source-region (cons 1 4))
            (mr-x/quick-ask--set-accent buf t)
            (should (overlayp mr-x/quick-ask--accent))
            ;; The command reuses the buffer and starts with the mode.
            (mr-x/quick-ask-mode))
          (with-current-buffer source
            (should-not (get-char-property 1 'face))
            (should-not (overlays-in 1 4))))
      (kill-buffer source) (kill-buffer buf))))

(ert-deftest quick-ask-poshandler-and-settle-use-the-review-place-else-the-old-position ()
  (let ((source (generate-new-buffer " *qa-source*")) (buf (generate-new-buffer " *qa-box*"))
        place moved)
    (unwind-protect
        (progn
          (with-current-buffer source (insert "one\ntwo\n"))
          (with-current-buffer buf
            (setq mr-x/quick-ask--source-buffer source mr-x/quick-ask--source-region (cons 1 4)))
          (cl-letf (((symbol-function 'mr-x/quick-ask--review-place) (lambda (&rest _) place))
                    ((symbol-function 'posframe-poshandler-point-bottom-left-corner)
                     (lambda (_info) (cons 10 100)))
                    ((symbol-function 'mr-x/quick-ask--posframe-frame) (lambda (_buf) (selected-frame)))
                    ((symbol-function 'frame-parent) (lambda (&rest _) 'parent))
                    ((symbol-function 'frame-live-p) (lambda (_) t))
                    ((symbol-function 'frame-pixel-width) (lambda (&rest _) 1000))
                    ((symbol-function 'frame-pixel-height)
                     (lambda (frame) (if (eq frame 'parent) 1000 50)))
                    ((symbol-function 'frame-position) (lambda (&rest _) (cons 10 100)))
                    ((symbol-function 'redisplay) #'ignore)
                    ((symbol-function 'set-frame-position) (lambda (_f x y) (setq moved (cons x y)))))
            (let ((info (list :posframe-buffer buf :posframe-height 50 :posframe-width 200
                              :parent-frame-height 1000 :parent-frame-width 1000)))
              ;; A review place wins; nil leaves the old position.
              ;; While posframe measures the card it can still be too tall
              ;; for the held position. Keep even that first pass in bounds.
              (setq place '(7 980 t))
              (should (<= (+ 50 (cdr (mr-x/quick-ask--poshandler info))) 1000))
              (setq place '(7 5 nil))
              (should (equal (mr-x/quick-ask--poshandler info) '(7 . 5)))
              (setq place nil)
              (should (equal (mr-x/quick-ask--poshandler info) '(10 . 100)))
              ;; Settling: an away place gets the accent, a beside one clears it.
              ;; Final pixel sizing can differ from posframe's estimate.
              (setq place '(3 980 t))
              (mr-x/quick-ask--settle-float buf)
              (should (<= (+ 50 (cdr moved)) 1000))
              (setq place '(3 4 t))
              (mr-x/quick-ask--settle-float buf)
              (should (equal moved '(3 . 4)))
              (should (overlayp (buffer-local-value 'mr-x/quick-ask--accent buf)))
              (setq place '(3 4 nil))
              (mr-x/quick-ask--settle-float buf)
              (should-not (buffer-local-value 'mr-x/quick-ask--accent buf))
              (with-current-buffer source (should-not (overlays-in 1 4))))))
      (kill-buffer source) (kill-buffer buf))))

(ert-deftest quick-ask-review-place-is-nil-outside-a-review ()
  (with-temp-buffer
    (setq-local mr-x/quick-ask--source-buffer (current-buffer))
    (should-not (mr-x/quick-ask--review-geometry (current-buffer)))
    (should-not (mr-x/quick-ask--review-place (current-buffer) 40 3 0))))

(ert-deftest quick-ask-accent-marks-the-selection-only-while-the-box-is-away ()
  (let ((facts (quick-ask-test--facts 40)) (source (generate-new-buffer " *qa-source*")))
    (unwind-protect
        (progn
          (with-current-buffer source (insert "one\ntwo\nthree\n"))
          (quick-ask-test--with-review-geometry
              (list :panes (list (list 0 0 facts 40) (list 40 0 facts 40)) :selection (list 0 10 11)
                    :yoff 0 :cw 1 :ch 1 :frame (selected-frame))
            (with-temp-buffer
              (setq-local mr-x/quick-ask--source-buffer source
                          mr-x/quick-ask--source-region (cons 1 8))
              ;; Directly below the selection, in its pane: not away.
              (cl-letf (((symbol-function 'mr-x/quick-ask--best-place) (lambda (&rest _) '(0 . 12))))
                (should-not (nth 2 (mr-x/quick-ask--review-place (current-buffer) 20 3 0))))
              ;; Over the other pane: away.
              (cl-letf (((symbol-function 'mr-x/quick-ask--best-place) (lambda (&rest _) '(40 . 10))))
                (setq mr-x/quick-ask--place nil)
                (should (nth 2 (mr-x/quick-ask--review-place (current-buffer) 20 3 0))))
              (mr-x/quick-ask--set-accent (current-buffer) t)
              (should (overlayp mr-x/quick-ask--accent))
              (with-current-buffer source
                (should (eq (get-char-property 1 'face) 'mr-x/quick-ask-accent)))
              (mr-x/quick-ask--clear-accent)
              (with-current-buffer source
                (should-not (get-char-property 1 'face))))))
      (kill-buffer source))))

;; quick-ask-popup-grows-to-its-content checks vertical fitting.  Width
;; depends on which pane is empty, independent of the length of the answer.
(ert-deftest quick-ask-widens-only-in-an-empty-left-pane ()
  (let* ((blank (quick-ask-test--facts 39))
         (code (quick-ask-test--facts 39 '(0 38 changed 80)))
         (source (window-buffer (selected-window))))
    (with-temp-buffer
      (setq-local mr-x/quick-ask--source-buffer source)
      (pcase-dolist (`(,index ,other ,pixels ,expected)
                     `((1 ,blank 1244 102) (1 ,blank 1140 93)
                       (1 ,blank 960 86) (1 ,code 1244 86) (0 ,blank 1244 86)))
        (let* ((facing (list (if (= index 1) 1 106) 4 other 104))
               (selected (list (if (= index 1) 106 1) 4 code 104))
               (panes (if (= index 1) (list facing selected) (list selected facing)))
               (x (if (= index 1) 12 1276))
               widths heights)
          (quick-ask-test--with-review-geometry
              (list :panes panes :selection (list index 15 22) :cw 12 :ch 30
                    :opposite (list x 126 (+ x pixels) 1315))
            (cl-letf (((symbol-function 'frame-width) (lambda (&rest _) 209))
                      ((symbol-function 'posframe-show)
                       (lambda (_buf &rest args)
                         (push (plist-get args :height) heights)
                         (push (plist-get args :width) widths)))
                      ((symbol-function 'frame-height) (lambda (&rest _) 46))
                      ((symbol-function 'mr-x/quick-ask--content-lines) (lambda (_) 8)))
              (mr-x/quick-ask--show-float (current-buffer) (selected-window)))
            (should (seq-every-p (lambda (w) (= w expected)) widths))
            (should (= (car heights) (if (> expected 86) 39 8)))))))))

(ert-deftest quick-ask-popup-grows-to-its-content ()
  ;; posframe counts lines, but the card pads rows in pixels: a line-count
  ;; height hid the bottom of the answer behind a scroll.
  (diff-haven-session-test--with s
    (let ((buf (get-buffer-create "*quick-ask*")) calls)
      (unwind-protect
          (progn
            (with-current-buffer buf
              (setq-local mr-x/quick-ask--source-buffer (diff-haven-session-new-buffer s))
              (setq-local mr-x/quick-ask--source-region (cons 1 5)))
            (cl-letf (((symbol-function 'posframe-show)
                       (lambda (_buf &rest args) (push args calls) nil))
                      ((symbol-function 'posframe-workable-p) (lambda () t))
                      ((symbol-function 'mr-x/quick-ask--content-lines) (lambda (&rest _) 12)))
              (mr-x/quick-ask--display-response buf))
            (let ((last (car calls)))
              (should (= (plist-get last :height) 12))
              (should (>= (plist-get last :max-height) 12))))
        (when (buffer-live-p buf) (kill-buffer buf))))))

;; quick-ask-popup-grows-to-its-content covers a single show. A later
;; short redraw must retain height while respecting a smaller available gap.
(ert-deftest quick-ask-float-retains-height-until-hidden-or-constrained ()
  (with-temp-buffer
    (let ((px 240) sizes)
      (cl-letf (((symbol-function 'mr-x/quick-ask--posframe-frame) (lambda (_) (selected-frame)))
                ((symbol-function 'frame-char-height) (lambda (&rest _) 20))
                ((symbol-function 'mr-x/quick-ask--content-pixels) (lambda (_) px))
                ((symbol-function 'mr-x/quick-ask--measure-scroll-limit) #'ignore)
                ((symbol-function 'mr-x/quick-ask--settle-float) #'ignore)
                ((symbol-function 'set-frame-height)
                 (lambda (_ h &optional _horizontal pixels) (push (if pixels h (* h 20)) sizes))))
        (mr-x/quick-ask--fit-float (current-buffer) 20)
        (setq px 120)
        (mr-x/quick-ask--fit-float (current-buffer) 20)
        (should (= (car sizes) 240))
        (mr-x/quick-ask--fit-float (current-buffer) 9)
        (should (= (car sizes) 180))
        ;; A short parent outranks even the usual six-line minimum.
        (cl-letf (((symbol-function 'frame-parent) (lambda (_) (selected-frame)))
                  ((symbol-function 'frame-pixel-height) (lambda (_) 100)))
          (mr-x/quick-ask--fit-float (current-buffer) 6)
          (should (= (car sizes) 96)))))))

;; quick-ask-scroll-keeps-context-field-and-footer covers an already full
;; window.  A growing popup can flash an unpinned card between chunks.
(ert-deftest quick-ask-growing-popup-keeps-the-prompt-stable-while-streaming ()
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (mr-x/quick-ask-mode)
      (let (flashes)
        ;; Use the batch frame for the popup, without resizing the terminal.
        (cl-letf (((symbol-function 'mr-x/quick-ask--start-thinking-animation) #'ignore)
                  ((symbol-function 'frame-parent) (lambda (&rest _) (selected-frame)))
                  ((symbol-function 'set-frame-height) #'ignore)
                  ((symbol-function 'redisplay)
                   (lambda (&rest _)
                     (unless (or inhibit-redisplay (window-live-p mr-x/quick-ask--prompt-window))
                       (push (length (window-list)) flashes)))))
          (setq-local posframe--frame (selected-frame)
                      mr-x/quick-ask--posframe t)
          (mr-x/quick-ask--draw-waiting "why?")
          (setq flashes nil)
          (mr-x/quick-ask--append-answer "First")
          (let ((field mr-x/quick-ask--prompt-window)
                (height mr-x/quick-ask--float-height))
            (should (window-live-p field))
            (should-not mr-x/quick-ask--float-full)
            (mr-x/quick-ask--append-answer " line")
            (should (eq field mr-x/quick-ask--prompt-window))
            (mr-x/quick-ask--append-answer "\nSecond line")
            (should (> mr-x/quick-ask--float-height height))
            (should-not flashes)))))))

(ert-deftest quick-ask-popup-that-fits-cannot-scroll ()
  ;; Emacs lets any window scroll its last line to the top; a card that
  ;; fits whole stays pinned at its start.
  (save-window-excursion
    (let ((buf (get-buffer-create " *qa-pin*")))
      (unwind-protect
          (progn
            (switch-to-buffer buf)
            (insert (mapconcat #'number-to-string (number-sequence 1 5) "\n"))
            (setq-local mr-x/quick-ask--scroll-limit (cons (point-min) 0))
            (let ((w (selected-window)))
              (set-window-start w (save-excursion (goto-char (point-min)) (forward-line 3) (point)))
              (mr-x/quick-ask--clamp-scroll w (window-start w))
              (should (= (window-start w) (point-min)))
              ;; A wheel scroll moves the start itself and passes no START.
              (set-window-start w 5)
              (mr-x/quick-ask--clamp-scroll w)
              (should (= (window-start w) (point-min)))
              (setq-local mr-x/quick-ask--scroll-limit nil)
              (set-window-start w 5)
              (mr-x/quick-ask--clamp-scroll w 5)
              (should (= (window-start w) 5))))
        (kill-buffer buf)))))

(ert-deftest quick-ask-popup-taller-than-its-card-stops-at-the-last-row ()
  ;; A card too tall for its popup scrolls, but only until its footer is
  ;; on the bottom edge: a wheel flick used to scroll the whole card away.
  (save-window-excursion
    (let ((buf (get-buffer-create " *qa-pin*")))
      (unwind-protect
          (progn
            (switch-to-buffer buf)
            (insert (mapconcat #'number-to-string (number-sequence 1 9) "\n"))
            (setq-local mr-x/quick-ask--scroll-limit (cons 7 0))
            (let ((w (selected-window)))
              (set-window-start w (point-max))
              (mr-x/quick-ask--clamp-scroll w)
              (should (= (window-start w) 7))
              (set-window-start w 3)
              (mr-x/quick-ask--clamp-scroll w)
              (should (= (window-start w) 3))))
        (kill-buffer buf)))))

(ert-deftest quick-ask-popup-limits-wheel-scrolls-too ()
  ;; A wheel scroll sets the window start directly, which never runs
  ;; `window-scroll-functions': the limit is also checked before redisplay.
  (save-window-excursion
    (let ((buf (get-buffer-create " *qa-pin*")))
      (unwind-protect
          (progn
            (switch-to-buffer buf)
            (insert "card\n")
            (cl-letf (((symbol-function 'mr-x/quick-ask--posframe-frame)
                       (lambda (&rest _) (selected-frame)))
                      ((symbol-function 'mr-x/quick-ask--content-lines) (lambda (&rest _) 3))
                      ((symbol-function 'mr-x/quick-ask--content-pixels) (lambda (&rest _) 3))
                      ((symbol-function 'set-frame-height) #'ignore))
              (mr-x/quick-ask--fit-float buf 10))
            (should (equal mr-x/quick-ask--scroll-limit (cons (point-min) 0)))
            (should (memq #'mr-x/quick-ask--clamp-scroll pre-redisplay-functions))
            (should (memq #'mr-x/quick-ask--clamp-scroll window-scroll-functions)))
        (kill-buffer buf)))))

;; Closest: quick-ask-popup-limits-wheel-scrolls-too checks a single
;; window.  A long answer needs independent scroll and editing positions.
(ert-deftest quick-ask-scroll-keeps-context-field-and-footer ()
  (save-window-excursion
    (let ((buf (generate-new-buffer " *qa-scroll*")))
      (unwind-protect
          (progn
            (switch-to-buffer buf)
            (mr-x/quick-ask-mode)
            (let ((body (selected-window)))
              (cl-letf (((symbol-function 'mr-x/quick-ask--display-response) #'ignore)
                        ((symbol-function 'mr-x/quick-ask--start-thinking-animation) #'ignore))
                (mr-x/quick-ask--show-response "first?" "Short answer.")
                (mr-x/quick-ask--show-response "why?" (make-string 5000 ?a))
                (mr-x/quick-ask--pin body)
                (let ((field (selected-window)))
                  (should-not (eq field body))
                  (should (= (point) mr-x/quick-ask--input-start))
                  ;; Emacs tries to reveal a cursor in the trailing spacer
                  ;; even when the prompt owns focus. Keep it on the answer.
                  (should (eq (char-after (window-point body)) ?a))
                  (should (= (window-start body)
                             (max mr-x/quick-ask--context-end (car mr-x/quick-ask--scroll-limit))))
                  (should (= (window-vscroll body t) (cdr mr-x/quick-ask--scroll-limit)))
                  (insert "draft")
                  (should (equal (mr-x/quick-ask--input-text) "draft"))
                  (dolist (win (get-buffer-window-list buf))
                    (unless (eq win body)
                      (let ((start (window-start win)))
                        (set-window-start win (point-max))
                        (mr-x/quick-ask--clamp-scroll win)
                        (should (= (window-start win) start)))))
                  (set-window-start body (point-min))
                  (mr-x/quick-ask--clamp-scroll body)
                  (should (= (window-start body) mr-x/quick-ask--context-end))
                  (should (= (point) (+ 5 mr-x/quick-ask--input-start)))
                  ;; A page belongs to the answer.  Returning to insert
                  ;; state must find the cursor inside the draft again.
                  (backward-char 2)
                  (let ((this-command 'evil-scroll-up))
                    (mr-x/quick-ask--select-for-command)
                    (should (eq (selected-window) body)))
                  (let ((this-command 'evil-insert))
                    (mr-x/quick-ask--select-for-command)
                    (should (eq (selected-window) field))
                    (should (= (point) (+ 3 mr-x/quick-ask--input-start))))
                  ;; The normal-state gg and G commands still cross the split.
                  (beginning-of-buffer)
                  (mr-x/quick-ask--follow-point)
                  (should (eq (selected-window) body))
                  (end-of-buffer)
                  (mr-x/quick-ask--follow-point)
                  (should (eq (selected-window) field))
                  (should (= (point) (+ 5 mr-x/quick-ask--input-start))))
                (mr-x/quick-ask--draw-waiting "next")
                (let* ((icon (text-property-any (point-min) (point-max) 'diff-haven-ask-anim t))
                       (range (window-parameter mr-x/quick-ask--prompt-window 'mr-x/quick-ask-range)))
                  (should (<= (car range) icon))
                  (should (< icon mr-x/quick-ask--input-start)))
                (should (eq mr-x/quick-ask--body body))
                (should (eq mr-x/quick-ask--prompt-window (selected-window)))
                (should (string-match-p "Short answer" (buffer-string)))
                ;; Reading an earlier page must survive new chunks and completion.
                (let ((start (marker-position mr-x/quick-ask--context-end)))
                  (set-window-start body start)
                  (set-window-vscroll body 0 t)
                  (set-window-point body start)
                  ;; At maximum height streaming skips refitting the windows.
                  (let ((mr-x/quick-ask--float-full t))
                    (mr-x/quick-ask--stream-answer "Here is more.")
                    (should (< mr-x/quick-ask--stream-end
                               (overlay-start mr-x/quick-ask--body-mask))))
                  (should (= (window-start body) start))
                  (cl-letf (((symbol-function 'mr-x/quick-ask--display-response)
                             #'mr-x/quick-ask--refit))
                    (mr-x/quick-ask--show-response "next" "Here is more."))
                  (should (text-property-any (point-min) (point-max) 'diff-haven-ask-rule 'yellow))
                  (should-not (text-property-any (point-min) (point-max) 'diff-haven-ask-anim t))
                  (should (= (window-start body) start))))))
        (kill-buffer buf)))))

;; quick-ask-scroll-keeps-context-field-and-footer checks gg/G and paging.
;; A single normal-state step must cross the hidden divider in either direction.
(ert-deftest quick-ask-normal-motion-skips-the-pinned-divider ()
  (save-window-excursion
    (let ((buf (generate-new-buffer " *qa-motion*"))
          (body (selected-window)))
      (unwind-protect
          (progn
            (switch-to-buffer buf)
            (mr-x/quick-ask-mode)
            (evil-local-mode 1)
            (cl-letf (((symbol-function 'mr-x/quick-ask--display-response) #'ignore))
              (mr-x/quick-ask--show-response
               "why?" (concat (apply #'concat (make-list 60 "answer\n")) "penultimate\nlast row")))
            (mr-x/quick-ask--pin body)
            (evil-normal-state)
            ;; In batch, logical motion sees the body's invisible overlay
            ;; even in the draft window. Exercise visual motion in the GUI.
            (let ((line-move-ignore-invisible (display-graphic-p))
                  (field (selected-window))
                  (last (save-excursion (search-backward "last row"))))
              (execute-kbd-macro "k")
              (should (eq (selected-window) body))
              (should (= (line-beginning-position) last))
              (execute-kbd-macro "k")
              (should (looking-at "penultimate"))
              (execute-kbd-macro "jj")
              (should (eq (selected-window) field))
              (should (= (point) mr-x/quick-ask--input-start))
              (should (= (window-point body) last))
              (evil-insert-state)
              (insert "first\nsecond")
              (evil-normal-state)
              (execute-kbd-macro "k")
              (should (eq (selected-window) field))
              (should (= (line-beginning-position) mr-x/quick-ask--input-start))
              (execute-kbd-macro "k")
              (should (eq (selected-window) body))
              (should (= (line-beginning-position) last))
              (execute-kbd-macro "j")
              (should (= (point) mr-x/quick-ask--input-start))
              (should (equal (mr-x/quick-ask--input-text) "first\nsecond"))))
        (kill-buffer buf)))))

;; Closest: quick-ask-typing-keeps-the-last-answer-row-steady tests an
;; overflowing answer. A short card can instead inherit a partial row
;; from the pinned header even when the whole answer fits.
(ert-deftest quick-ask-short-turn-fits-without-clipping-the-first-row ()
  (skip-unless (display-graphic-p))
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (mr-x/quick-ask-mode)
      (let ((body (selected-window))
            (window-resize-pixelwise t))
        (mr-x/quick-ask--draw-waiting "First question")
        (dolist (answer '(nil "One line"))
          (mr-x/quick-ask--unpin)
          (when answer (mr-x/quick-ask--stream-answer answer))
          (mr-x/quick-ask--unpin)
          (set-window-vscroll body 0 t)
          (let ((height (cdr (window-text-pixel-size body))))
            (setq mr-x/quick-ask--float-height height)
            (if (window-parent body)
                (window-resize body (- height (window-body-height body t)) nil nil t)
              (split-window body height 'below t)))
          (mr-x/quick-ask--pin body)
          (redisplay t)
          (should (window-live-p mr-x/quick-ask--prompt-window))
          (should (= (window-start body) mr-x/quick-ask--context-end))
          (should (zerop (window-vscroll body t)))
          (should (zerop (window-vscroll mr-x/quick-ask--prompt-window t))))))))

;; quick-ask-scroll-keeps-context-field-and-footer checks initial placement.
;; Only graphical redisplay can lose the pixel offset on the next keystroke.
(ert-deftest quick-ask-typing-keeps-the-last-answer-row-steady ()
  (skip-unless (display-graphic-p))
  ;; A wrapped loading message can resize the echo area on the first key.
  ;; Settle the window geometry before measuring changes due to typing.
  (message nil)
  (redisplay t)
  (save-window-excursion
    (let ((buf (generate-new-buffer " *qa-typing*"))
          (body (selected-window))
          (window-resize-pixelwise t))
      (unwind-protect
          (progn
            (switch-to-buffer buf)
            (mr-x/quick-ask-mode)
            (cl-letf (((symbol-function 'mr-x/quick-ask--display-response) #'ignore))
              (mr-x/quick-ask--show-response
               "why?" (mapconcat #'number-to-string (number-sequence 1 100) "\n")))
            ;; A fractional number of lines fits. Following the tail must
            ;; show whole rows, including after growing the prompt.
            (split-window body (- (+ (* 5 (frame-char-height)) 3)) 'below t)
            (mr-x/quick-ask--pin body)
            (dolist (text '("a" "\nb"))
              (insert text)
              (redisplay t)
              (should (zerop (window-vscroll body t)))
              (should (pos-visible-in-window-p (window-point body) body))
              (let ((top (window-start body)))
                (insert "c")
                (redisplay t)
                (should (= (window-start body) top))
                (should (zerop (window-vscroll body t)))))
            ;; A reader who has actually scrolled to a partial line keeps
            ;; both that position and its pixel offset while typing.
            (let ((start (save-excursion (goto-char (window-start body))
                                         (forward-line -2) (point))))
              (set-window-point body (1+ start))
              (set-window-start body start t)
              (redisplay t)
              (set-window-vscroll body 7 t)
              (redisplay t)
              (should (= (window-vscroll body t) 7))
              (insert "d")
              (redisplay t)
              (should (= (window-start body) start))
              (should (= (window-vscroll body t) 7))))
        (kill-buffer buf)))))

(defmacro quick-ask-test--posframes (calls hidden &rest body)
  "Run BODY with posframe stubbed: shows pushed on CALLS, hides on HIDDEN."
  (declare (indent 2))
  `(cl-letf (((symbol-function 'posframe-show)
              ;; Like the real one, which turns line numbers off in its buffer.
              (lambda (b &rest args) (with-current-buffer b (setq-local display-line-numbers nil))
                (push (cons b args) ,calls) nil))
             ((symbol-function 'posframe-hide) (lambda (b) (push b ,hidden)))
             ((symbol-function 'posframe-workable-p) (lambda () t))
             ((symbol-function 'mr-x/quick-ask--content-lines) (lambda (&rest _) 10))
             ((symbol-function 'mr-x/quick-ask--content-pixels) (lambda (&rest _) nil)))
     ,@body))

(defun quick-ask-test--answer-buffer (source)
  (let ((buf (get-buffer-create "*quick-ask*")))
    (with-current-buffer buf
      (mr-x/quick-ask-mode)
      (setq-local mr-x/quick-ask--source-buffer source
                  mr-x/quick-ask--source-region nil
                  mr-x/quick-ask--placement nil
                  mr-x/quick-ask--hidden nil))
    buf))

;; The file-pane geometry test checks where a popup fits. Here the original
;; review window must host the conversation and survive all of its exits.
(ert-deftest quick-ask-uses-and-returns-the-empty-review-pane ()
  (dolist (kind '(added deleted))
    (let* ((added (eq kind 'added))
           (diff-haven-session-test--spec
            (let ((text (apply #'concat (make-list 60 "code\n"))))
              (list (list "code.el" kind (if added "" text) (if added text "")))))
           (mr-x/quick-ask-placement 'float) (mr-x/quick-ask-notify-functions nil) calls hidden)
      (diff-haven-session-test--with s
        (let* ((left (diff-haven-session-old-window s))
               (right (diff-haven-session-new-window s))
               (empty (if added left right)) (source (if added right left))
               (original (window-buffer empty)) (code (window-buffer source))
               (width (window-total-width source)))
          (unwind-protect
              (quick-ask-test--posframes calls hidden
                (select-window source)
                (mr-x/quick-ask)
                (let ((ask (get-buffer "*quick-ask*")))
                  (should (eq (window-buffer empty) ask))
                  (should-not calls)
                  (should (eq (window-buffer (selected-window)) ask))
                  (should (= width (window-total-width source)))
                  (should (eq (window-buffer source) code))
                  (with-current-buffer ask
                    (insert "draft"))
                  ;; A scroll while reading must survive returning the pane.
                  (select-window source)
                  (set-window-point source (diff-haven-session-test--line-start source 6))
                  (set-window-start source (diff-haven-session-test--line-start source 5) t)
                  (diff-haven-session--follow source)
                  (mr-x/quick-ask-hide)
                  (should (eq (window-buffer empty) original))
                  (should (= 5 (diff-haven-session-test--start-line source)
                             (diff-haven-session-test--start-line empty)))
                  (should (eq source (selected-window)))
                  (mr-x/quick-ask-toggle)
                  (with-current-buffer ask
                    (should (equal "draft" (mr-x/quick-ask--input-text)))
                    ;; Batch Emacs 31 can crash measuring visual line numbers
                    ;; in a narrow split. Exercise that gutter in the GUI.
                    (let ((lookup (symbol-function 'get-buffer-window)))
                      (cl-letf (((symbol-function 'mr-x/quick-ask--answer-numbers) #'ignore)
                                ;; A hidden child frame can still win a global lookup.
                                ((symbol-function 'get-buffer-window)
                                 (lambda (buffer &optional frames)
                                   (if (and (eq buffer ask) (eq frames t)) nil
                                     (funcall lookup buffer frames)))))
                        (mr-x/quick-ask--show-response "why?" "Because.")
                        (should (eq mr-x/quick-ask--body empty)))))
                  (should (eq (window-buffer empty) ask))
                  (should-not calls)
                  (mr-x/quick-ask-toggle-placement)
                  (should (eq (window-buffer empty) original))
                  (mr-x/quick-ask-toggle-placement)
                  (should (eq (window-buffer empty) ask))
                  (mr-x/quick-ask--dismiss)
                  (should (eq (window-buffer empty) original))
                  (should (eq source (selected-window)))
                  (should (= width (window-total-width source)))))
            (mr-x/quick-ask--dismiss)))))))

;; Unlike an explicit exit, next-file replaces the borrowed window before
;; Quick Ask is notified. A late answer must leave the new diff intact.
(ert-deftest quick-ask-releases-the-pane-when-the-review-moves-on ()
  (let ((diff-haven-session-test--spec
         '(("added.el" added "" "new\n") ("both.el" modified "old\n" "new\n")))
        (mr-x/quick-ask-placement 'float) (mr-x/quick-ask-notify-functions nil) calls hidden)
    (diff-haven-session-test--with s
      (unwind-protect
          (quick-ask-test--posframes calls hidden
            (select-window (diff-haven-session-new-window s))
            (mr-x/quick-ask)
            (select-window (diff-haven-session-new-window s))
            (diff-haven-session-next-file)
            (with-current-buffer "*quick-ask*"
              (should mr-x/quick-ask--hidden)
              (mr-x/quick-ask--show-response "why?" "Because.")
              (should-not (get-buffer-window (current-buffer))))
            (mr-x/quick-ask--dismiss)
            (should (eq (window-buffer (diff-haven-session-old-window s))
                        (diff-haven-session-old-buffer s)))
            (should (eq (window-buffer (diff-haven-session-new-window s))
                        (diff-haven-session-new-buffer s)))
            (select-window (diff-haven-session-new-window s))
            (mr-x/quick-ask)
            (should calls))
        (mr-x/quick-ask--dismiss)))))

(ert-deftest quick-ask-floats-over-any-buffer-by-default ()
  (save-window-excursion
    (let* ((source (get-buffer-create " *qa-code*")) calls hidden
           (buf (progn (switch-to-buffer source) (insert "code\n") (quick-ask-test--answer-buffer source))))
      (unwind-protect
          (quick-ask-test--posframes calls hidden
            (let ((mr-x/quick-ask-placement 'float))
              (mr-x/quick-ask--show buf))
            (should (eq (car (car calls)) buf))
            (should (integer-or-marker-p (plist-get (cdr (car calls)) :position)))
            (should-not (get-buffer-window buf)))
        (kill-buffer buf) (kill-buffer source)))))

(ert-deftest quick-ask-popup-shows-a-cursor ()
  ;; posframe hides the cursor unless told otherwise; typing blind is jarring.
  (save-window-excursion
    (let* ((source (get-buffer-create " *qa-code*")) calls hidden
           (buf (progn (switch-to-buffer source) (quick-ask-test--answer-buffer source))))
      (unwind-protect
          (quick-ask-test--posframes calls hidden
            ;; The frame default is a box, as in any frame; evil then sets
            ;; the buffer's cursor per state, after every show.
            (with-current-buffer buf (evil-local-mode 1) (evil-insert-state))
            (let ((mr-x/quick-ask-placement 'float))
              (mr-x/quick-ask--show buf))
            (should (eq (plist-get (cdr (car calls)) :cursor) 'box))
            (with-current-buffer buf
              (setq cursor-type 'box)       ; what posframe-show leaves behind
              (setq mr-x/quick-ask--phase 'response)
              (evil-normal-state))
            (setq calls nil)
            (let ((mr-x/quick-ask-placement 'float))
              (mr-x/quick-ask--show buf))
            (should (eq (plist-get (cdr (car calls)) :cursor) 'box))
            (with-current-buffer buf
              ;; Normal state asks for the frame default: t, which is the box.
              (should (eq cursor-type t))))
        (kill-buffer buf) (kill-buffer source)))))

(ert-deftest quick-ask-sends-both-sides-of-a-review-selection ()
  (diff-haven-session-test--with s
    (diff-haven-session-next-file)
    (select-window (diff-haven-session-new-window s))
    (let ((transient-mark-mode t) calls hidden)
      (unwind-protect
          (quick-ask-test--posframes calls hidden
            (goto-char (point-min)) (push-mark (point) t t) (goto-char (point-max))
            (mr-x/quick-ask)
            (with-current-buffer "*quick-ask*"
              (let ((item (car mr-x/quick-ask--context-items)))
                (should (string-match-p "^- y$" (plist-get item :content)))
                (should (string-match-p "^\\+ Y$" (plist-get item :content))))
              (should (string-match-p "1 · Selection · b.el:1–4"
                                      (quick-ask-review-test--chip "b.el:1–4")))
              ;; Parking keeps the plain source text.
              (should (equal mr-x/quick-ask--source-context "x\nY\nz\nw"))))
        (when (get-buffer "*quick-ask*") (kill-buffer "*quick-ask*"))))))

(ert-deftest quick-ask-docks-at-the-bottom-when-asked ()
  (save-window-excursion
    (let* ((source (get-buffer-create " *qa-code*")) calls hidden
           (buf (progn (switch-to-buffer source) (quick-ask-test--answer-buffer source))))
      (unwind-protect
          (quick-ask-test--posframes calls hidden
            (let ((mr-x/quick-ask-placement 'bottom))
              (mr-x/quick-ask--show buf))
            (should-not calls)
            (should (window-live-p (get-buffer-window buf)))
            ;; The window is as tall as the card, not a fixed share of the
            ;; frame: a short card leaves no empty space under its footer.
            (let* ((window (get-buffer-window buf))
                   (cap (round (* 0.4 (window-total-height (frame-root-window)))))
                   (short (window-total-height window)))
              (should (< short cap))
              (with-current-buffer buf
                (let ((inhibit-read-only t)) (dotimes (_ 60) (insert "line\n"))))
              (mr-x/quick-ask--refit buf)
              (should (> (window-total-height window) short))
              (should (<= (window-total-height window) cap))))
        (kill-buffer buf) (kill-buffer source)))))

(ert-deftest quick-ask-hides-and-comes-back-with-its-state ()
  (save-window-excursion
    (let* ((source (get-buffer-create " *qa-code*")) calls hidden
           (buf (progn (switch-to-buffer source) (quick-ask-test--answer-buffer source))))
      (unwind-protect
          (quick-ask-test--posframes calls hidden
            (with-current-buffer buf (insert "typed so far"))
            (let ((mr-x/quick-ask-placement 'float))
              (mr-x/quick-ask--show buf)
              (mr-x/quick-ask-toggle)
              (should (equal hidden (list buf)))
              (should (buffer-local-value 'mr-x/quick-ask--hidden buf))
              (setq calls nil)
              (mr-x/quick-ask-toggle)
              (should (eq (car (car calls)) buf))
              (should-not (buffer-local-value 'mr-x/quick-ask--hidden buf))
              (should (equal (with-current-buffer buf (buffer-string)) "typed so far"))))
        (kill-buffer buf) (kill-buffer source)))))

(ert-deftest quick-ask-switches-between-float-and-bottom ()
  (save-window-excursion
    (let* ((source (get-buffer-create " *qa-code*")) calls hidden
           (buf (progn (switch-to-buffer source) (quick-ask-test--answer-buffer source))))
      (unwind-protect
          (quick-ask-test--posframes calls hidden
            (let ((mr-x/quick-ask-placement 'float))
              (mr-x/quick-ask--show buf)
              (with-current-buffer buf (mr-x/quick-ask-toggle-placement))
              (should (memq buf hidden))
              (should (window-live-p (get-buffer-window buf)))
              (should (eq (buffer-local-value 'mr-x/quick-ask--placement buf) 'bottom))
              (setq calls nil)
              (with-current-buffer buf (mr-x/quick-ask-toggle-placement))
              (should (eq (car (car calls)) buf))
              (should-not (get-buffer-window buf))))
        (kill-buffer buf) (kill-buffer source)))))

(ert-deftest quick-ask-docks-in-the-files-frame-after-the-bottom ()
  ;; Closest case: quick-ask-switches-between-float-and-bottom.  It runs
  ;; outside a review, where the files frame is not a stop at all; this one
  ;; needs a review whose files panel has a frame.  Batch has one frame, so
  ;; it plays the files frame, as in diff-haven-thread-view-test.
  (diff-haven-session-test--with s
    (setf (diff-haven-session-panel-frame s) (selected-frame))
    (unwind-protect
        (let* (calls hidden
               (buf (quick-ask-test--answer-buffer (diff-haven-session-new-buffer s))))
          (diff-haven-panel-open s)
          (unwind-protect
              (quick-ask-test--posframes calls hidden
                (with-current-buffer buf (setq mr-x/quick-ask--placement 'bottom))
                (mr-x/quick-ask--show buf)
                (with-current-buffer buf (mr-x/quick-ask-toggle-placement))
                (let ((window (get-buffer-window buf))
                      (panel (get-buffer-window (diff-haven-session-panel s))))
                  (should (eq (buffer-local-value 'mr-x/quick-ask--placement buf) 'files))
                  (should (window-live-p panel))
                  (should (eq (window-in-direction 'below panel) window))
                  ;; The panel keeps this window when it lays its frame out again.
                  (should (window-parameter window 'diff-haven-panel-keep))
                  (should (eq (selected-window) window))
                  ;; The Files minibuffer gives way to the card's own shortcuts.
                  (with-selected-window panel
                    (run-hooks 'window-configuration-change-hook)
                    (should (overlayp diff-haven-panel--footer-overlay))
                    (should-not (overlay-get diff-haven-panel--footer-overlay 'before-string)))
                  (with-current-buffer buf (mr-x/quick-ask-toggle-placement))
                  (should (eq (buffer-local-value 'mr-x/quick-ask--placement buf) 'float))
                  ;; The single batch frame has no source pane left and may
                  ;; fall back to a bottom dock. Hide that window too.
                  (mr-x/quick-ask-hide)
                  (with-selected-window panel
                    (run-hooks 'window-configuration-change-hook)
                    (should (string-match-p "hunk" (overlay-get diff-haven-panel--footer-overlay
                                                                'before-string))))))
            (kill-buffer buf)))
      (setf (diff-haven-session-panel-frame s) nil))))

;; Closest: quick-ask-docks-in-the-files-frame-after-the-bottom, where the
;; review chat is closed and the box has the frame's lower window alone.
;; Sharing one window with an open chat is a second set of states (who is
;; in front, who leaves), so it is its own case.
(ert-deftest quick-ask-shares-the-chat-window-as-tabs ()
  (diff-haven-thread-test--with s "qa-tabs"
    ;; Batch has one frame, so it plays the files frame, as in
    ;; diff-haven-thread-view-test; the chat gets a fake agent.
    (let* (calls hidden
           (agent (generate-new-buffer " *qa-fake-agent*"))
           (diff-haven-thread-agent-function (lambda (_s) agent))
           (diff-haven-thread-agent-send-function #'ignore)
           (diff-haven-thread-view-markdown-function nil)
           (mr-x/quick-ask-files-layout 'stack)
           (diff-haven-thread-view-slot-function #'mr-x/quick-ask--offer-slot)
           (diff-haven-thread-view-release-function #'mr-x/quick-ask--take-slot)
           (panel (progn (setf (diff-haven-session-panel-frame s) (selected-frame))
                         (diff-haven-panel-open s)
                         (diff-haven-session-panel s)))
           (slot (diff-haven-thread-view-show s))
           (chat (window-buffer slot))
           (buf (quick-ask-test--answer-buffer (diff-haven-session-new-buffer s)))
           ;; What the window's tab line draws (batch formats no mode lines).
           (strip (lambda (window)
                    (and (equal (window-parameter window 'tab-line-format)
                                '(:eval (mr-x/quick-ask--slot-tab-line)))
                         (with-selected-window window (mr-x/quick-ask--slot-tab-line))))))
      (unwind-protect
          (quick-ask-test--posframes calls hidden
            (with-current-buffer buf
              (setq mr-x/quick-ask--placement 'files
                    mr-x/quick-ask--thread-session s))
            ;; Stacked, the default: the box gets a window of its own.
            (mr-x/quick-ask--show buf)
            (should-not (eq (get-buffer-window buf) slot))
            (should (eq (window-buffer slot) chat))
            (with-current-buffer buf (mr-x/quick-ask-hide))
            ;; As tabs: one window under the panel, the box in front.
            (setq mr-x/quick-ask-files-layout 'tabs)
            (mr-x/quick-ask--show buf)
            (should (eq (get-buffer-window buf) slot))
            (should (eq (window-in-direction 'below (get-buffer-window panel)) slot))
            (should-not (window-in-direction 'below slot))
            (should (string-match-p "Chat.*Ask" (funcall strip slot)))
            ;; The chat still has its place: the panel stays compact.
            (with-selected-frame (diff-haven-session-panel-frame s)
              (run-hooks 'window-configuration-change-hook))
            (should (buffer-local-value 'diff-haven-panel--compact panel))
            (with-selected-window slot (mr-x/quick-ask-slot-next))
            (should (eq (window-buffer slot) chat))
            ;; An answer leaves the chat in front and marks the Ask tab.
            (mr-x/quick-ask--display-response buf)
            (should (eq (window-buffer slot) chat))
            (should (string-match-p "Ask •" (funcall strip slot)))
            (with-selected-window slot (mr-x/quick-ask-slot-next))
            (should (eq (window-buffer slot) buf))
            (should-not (string-match-p "•" (funcall strip slot)))
            ;; Hidden, the box gives the window back and the strip goes.
            (with-current-buffer buf (mr-x/quick-ask-hide))
            (should (eq (window-buffer slot) chat))
            (should-not (funcall strip slot))
            ;; The other order: the box alone, then the chat joins it and leaves.
            (diff-haven-thread-view-toggle)
            (mr-x/quick-ask--show buf)
            (let ((alone (get-buffer-window buf)))
              (should (window-live-p alone))
              (should-not (funcall strip alone))
              (should (eq (diff-haven-thread-view-show s) alone))
              (should (eq (window-buffer alone) chat))
              (should (string-match-p "Chat.*Ask" (funcall strip alone)))
              (diff-haven-thread-view-toggle)
              (should (eq (window-buffer alone) buf))
              (should-not (funcall strip alone))))
        (kill-buffer buf)
        (kill-buffer agent)
        ;; Quitting deletes the files frame: here it is the only one.
        (setf (diff-haven-session-panel-frame s) nil)))))

(ert-deftest quick-ask-answer-waits-while-hidden-and-notifies ()
  (save-window-excursion
    (let* ((source (get-buffer-create " *qa-code*")) calls hidden notes
           (mr-x/quick-ask-notify-functions (list (lambda (note) (push note notes))))
           (buf (progn (switch-to-buffer source) (quick-ask-test--answer-buffer source))))
      (unwind-protect
          (quick-ask-test--posframes calls hidden
            (with-current-buffer buf
              (setq mr-x/quick-ask--hidden t)
              (mr-x/quick-ask--show-response "why?" "because"))
            (should-not calls)
            (should (eq (car notes) 'ready))
            (should (eq mr-x/quick-ask-notification 'ready))
            (mr-x/quick-ask-toggle)
            (should calls)
            (should-not mr-x/quick-ask-notification))
        (kill-buffer buf) (kill-buffer source)))))

(ert-deftest quick-ask-question-box-is-a-card ()
  (save-window-excursion
    (switch-to-buffer (get-buffer-create " *qa-code*"))
    (insert "code\n")
    (let (calls hidden)
      (unwind-protect
          (quick-ask-test--posframes calls hidden
            (mr-x/quick-ask)
            (with-current-buffer "*quick-ask*"
              (should-not header-line-format)
              (should (string-match-p "ASK" (buffer-string)))
              (dolist (hint '("C-c f" "file" "C-c C-t" "dock" "C-c C-q" "hide" "C-c C-k" "dismiss"))
                (should (string-match-p (regexp-quote hint) (buffer-string))))
              ;; Asking, a newline and cancelling keep their keys without a hint.
              (let ((case-fold-search nil))
                (dolist (hint '("RET" "newline" "C-g" "cancel"))
                  (should-not (string-match-p (regexp-quote hint) (buffer-string)))))
              (should (eq (lookup-key mr-x/quick-ask-input-map (kbd "C-c C-q")) #'mr-x/quick-ask-hide))
              (should (eq (lookup-key mr-x/quick-ask-input-map (kbd "C-c C-t")) #'mr-x/quick-ask-toggle-placement))))
        (when (get-buffer "*quick-ask*") (kill-buffer "*quick-ask*"))
        (kill-buffer " *qa-code*")))))

(ert-deftest quick-ask-popup-stays-inside-the-frame ()
  ;; A card anchored near the right edge was clipped; near the bottom it
  ;; belongs above the selection.
  (cl-letf (((symbol-function 'posframe-poshandler-point-bottom-left-corner)
             (lambda (_info) '(700 . 300)))
            ((symbol-function 'posframe-poshandler-point-bottom-left-corner-upward)
             (lambda (_info) '(700 . 50))))
    (should (equal (mr-x/quick-ask--poshandler
                    '(:parent-frame-width 1000 :parent-frame-height 800
                      :posframe-width 600 :posframe-height 200))
                   '(396 . 300)))
    (should (equal (mr-x/quick-ask--poshandler
                    '(:parent-frame-width 2000 :parent-frame-height 400
                      :posframe-width 600 :posframe-height 200))
                   '(700 . 50)))))

(ert-deftest quick-ask-popup-never-covers-the-rows-it-asks-about ()
  ;; A tall answer used to flip above the selection's last line and get
  ;; pushed down to the frame's top, burying the whole selection.
  (let ((buf (generate-new-buffer " *qa-rows*")))
    (unwind-protect
        (cl-letf (((symbol-function 'posframe-poshandler-point-bottom-left-corner)
                   (lambda (_info) '(700 . 0))))
          (cl-flet ((y (rows frame-height height)
                      (with-current-buffer buf (setq mr-x/quick-ask--source-rows rows))
                      (cdr (mr-x/quick-ask--poshandler
                            (list :parent-frame-width 2000 :parent-frame-height frame-height
                                  :posframe-width 600 :posframe-height height
                                  :posframe-buffer buf)))))
            ;; Room below: right under the last row.
            (should (= (y '(100 . 200) 800 300) 200))
            ;; Room only above: the card ends just short of the first row.
            (should (= (y '(500 . 700) 800 400) 96))
            ;; Neither gap fits. Choose the larger gap, but keep the
            ;; measurement pass inside the frame until the card shrinks.
            (should (= (mr-x/quick-ask--float-y '(516 . 686) 972 1357) 686))
            (should (<= (+ 972 (y '(516 . 686) 1357 972)) 1357))
            (should (= (y '(516 . 686) 1357 660) 686))
            (should (= (y '(600 . 700) 800 650) 0))))
      (kill-buffer buf))))

(ert-deftest quick-ask-popup-is-capped-to-the-gap-it-sits-in ()
  ;; Rows at 500..700 px of an 800 px frame, 20 px lines: 24 lines of room
  ;; above, 4 below.
  (should (= (mr-x/quick-ask--float-cap '(500 . 700) 800 20 10) 24))
  ;; A card that fits below stays below.
  (should (= (mr-x/quick-ask--float-cap '(100 . 200) 800 20 10) 29))
  ;; The larger gap when it fits in neither.
  (should (= (mr-x/quick-ask--float-cap '(516 . 686) 1357 20 60) 33))
  ;; The selected row ends at 255, but the review chose a blank stretch
  ;; starting at 860. Only 17 lines fit there as the answer streams in.
  (should (= (mr-x/quick-ask--float-cap '(220 . 255) 1385 30 42
                                      '(1500 860 t nil nil nil)) 17))
  ;; Never too small to read, even when the rows fill the frame.
  (should (= (mr-x/quick-ask--float-cap '(10 . 790) 800 20 10) 6)))

(defun quick-ask-test--stream-chunk (chunk)
  "Deliver CHUNK before rendering, in the same order as agent-shell."
  (agent-shell--emit-event :event 'agent-message-chunk :data `((:text-chunk . ,chunk)))
  (goto-char (point-max))
  (let ((range (agent-shell-ui-update-fragment
                (agent-shell-ui-make-fragment-model
                 :namespace-id 1
                 :block-id (format "%s-agent_message_chunk"
                                   (map-elt agent-shell--state :chunked-group-count))
                 :body chunk)
                :append t)))
    (save-restriction
      (narrow-to-region (map-nested-elt range '(:body :start))
                        (map-nested-elt range '(:body :end)))
      (agent-shell-markdown-replace-markup :render-images nil))))

(ert-deftest quick-ask-response-streaming-keeps-exact-markdown ()
  ;; Rendering a partial list item can stash incomplete source markup.
  ;; Quick Ask must capture raw events instead of reconstructing that text.
  (with-temp-buffer
    (let* ((proc (make-pipe-process :name "quick-ask-stream-test"
                                    :buffer (current-buffer) :noquery t))
           (mr-x/quick-ask--sessions (make-hash-table :test #'equal))
           (mr-x/quick-ask--shell-buffer nil)
           (agent-shell-inhibit-system-sleep nil)
           (inhibit-read-only t))
      (unwind-protect
          (progn
            (setq-local major-mode 'agent-shell-mode
                        shell-maker--config t
                        agent-shell--state `((:buffer . ,(current-buffer))
                                             (:event-subscriptions . nil)
                                             (:chunked-group-count . 1)))
            (puthash (mr-x/quick-ask--project-directory default-directory)
                     (current-buffer) mr-x/quick-ask--sessions)
            ;; Reusing a session must not duplicate the text subscriptions.
            (mr-x/quick-ask--ensure-session default-directory)
            (mr-x/quick-ask--ensure-session default-directory)
            (agent-shell--emit-event :event 'agent-message-chunk
                                     :data '((:text-chunk . "Earlier turn.")))
            (agent-shell--emit-event :event 'input-submitted :data '((:prompt . "Why?")))
            (setq-local comint-last-input-end (copy-marker (point-min)))
            (dolist (chunk '("- **Loc" "al selected:** `" "p` stays unchanged.\n"
                             "- `cmd()" "` passes `'/cmd?'`."))
              (quick-ask-test--stream-chunk chunk))
            (agent-shell--emit-event :event 'tool-call-update
                                     :data '((:tool-call-id . "tool") (:tool-call . "Private tool details")))
            (map-put! agent-shell--state :chunked-group-count 2)
            (quick-ask-test--stream-chunk "## Caveat\n\nKeep it local.")
            (agent-shell--emit-event :event 'agent-message-chunk
                                     :data '((:text-chunk . nil)))
            (set-marker (process-mark proc) (point-max))
            (should (equal (mr-x/quick-ask--last-response)
                           "- **Local selected:** `p` stays unchanged.\n- `cmd()` passes `'/cmd?'`.\n\n## Caveat\n\nKeep it local."))
            (let ((response (mr-x/quick-ask--last-response)))
              (with-temp-buffer
                (mr-x/quick-ask-mode)
                (cl-letf (((symbol-function 'mr-x/quick-ask--display-response) #'ignore))
                  (mr-x/quick-ask--show-response "Why?" response))
                (should-not (string-match-p "\\*\\*\\|`\\|##" (buffer-string)))
                (should (string-match-p (regexp-quote "'/cmd?'") (buffer-string)))))
            ;; A later turn with only tools must not reuse the previous answer.
            (agent-shell--emit-event :event 'input-submitted :data '((:prompt . "Next?")))
            (should-not (mr-x/quick-ask--last-response))
            ;; Inside a review the thread's own text is shown just as exactly.
            (quick-ask-review-test--streams-exactly))
        (delete-process proc)))))

(ert-deftest quick-ask-response-renders-markdown-without-changing-code ()
  (with-temp-buffer
    (mr-x/quick-ask-mode)
    (let ((answer "## Answer\n\nUse **shared** and `light`.\n\n```text\n# literal\n**keep me**\n- keep this too\n```"))
      (cl-letf (((symbol-function 'mr-x/quick-ask--display-response) #'ignore))
        (mr-x/quick-ask--show-response "# untouched question" answer))
      (should (equal mr-x/quick-ask--response answer))
      (goto-char (point-min))
      (should (search-forward "# untouched question" nil t))
      (should (search-forward "Answer" nil t))
      (should (get-text-property (1- (point)) 'agent-shell-markdown-source))
      (should (search-forward "shared" nil t))
      (should (equal (get-text-property (1- (point)) 'agent-shell-markdown-source)
                     "**shared**"))
      (should (search-forward "# literal\n**keep me**\n- keep this too" nil t))
      (should-not (string-match-p "```" (buffer-string))))))

(ert-deftest quick-ask-response-keeps-answer-text-that-looks-like-activity ()
  (with-temp-buffer
    (mr-x/quick-ask-mode)
    (cl-letf (((symbol-function 'mr-x/quick-ask--display-response) #'ignore))
      (mr-x/quick-ask--show-response "why?" "▶ Thinking\n\nAn example heading.\n\nKeep it."))
    (should (equal mr-x/quick-ask--response
                   "▶ Thinking\n\nAn example heading.\n\nKeep it."))))

(ert-deftest quick-ask-terminal-fallback-reuses-bottom-window ()
  (diff-haven-session-test--with s
    (select-window (diff-haven-session-new-window s))
    (mr-x/quick-ask)
    (let* ((buf (get-buffer "*quick-ask*"))
           (window (get-buffer-window buf)))
      (unwind-protect
          (cl-letf (((symbol-function 'posframe-workable-p) (lambda () nil)))
            (with-current-buffer buf
              (mr-x/quick-ask--show-response "why" "because"))
            ;; The same dock still owns the answer when the prompt splits off.
            (should (eq (or (buffer-local-value 'mr-x/quick-ask--body buf)
                            (get-buffer-window buf)) window))
            (should (eq (window-buffer window) buf))
            (should (buffer-live-p (diff-haven-session-new-buffer s))))
        (when (buffer-live-p buf)
          (with-current-buffer buf (mr-x/quick-ask--dismiss)))))))

;;; Relative numbers, keyboard focus, file links

(ert-deftest quick-ask-answer-has-relative-line-numbers ()
  ;; The card is read in evil normal state: `5j' needs numbers to count by.
  ;; Only the answer is numbered; the ASK row and the exits are chrome.
  (let ((buf (get-buffer-create "*quick-ask*")))
    (unwind-protect
        (cl-letf (((symbol-function 'mr-x/quick-ask--display-response) #'ignore))
          (with-current-buffer buf
            (mr-x/quick-ask-mode)
            (should-not display-line-numbers)
            (mr-x/quick-ask--show-response "why?" "one\n\ntwo\nthree")
            (should (eq display-line-numbers 'visual))
            (goto-char (point-min))
            (should (get-text-property (point) 'display-line-numbers-disable))
            (search-forward "why?")
            (should (get-text-property (line-beginning-position) 'display-line-numbers-disable))
            (search-forward "two")
            (should-not (get-text-property (line-beginning-position) 'display-line-numbers-disable))
            (search-forward "dismiss")
            (should (get-text-property (line-beginning-position) 'display-line-numbers-disable))
            ;; Earlier answers keep their numbers during a follow-up.
            (cl-letf (((symbol-function 'mr-x/quick-ask--start-thinking-animation) #'ignore))
              (mr-x/quick-ask--draw-waiting "again?")
              (should (eq display-line-numbers 'visual))
              (should (string-search "two" (buffer-string)))
              (mr-x/quick-ask--show-response "again?" "four")
              (should (eq display-line-numbers 'visual)))))
      (kill-buffer buf))))

(ert-deftest quick-ask-answer-keeps-its-line-numbers-in-the-popup ()
  ;; posframe switches line numbers off in the buffer it shows; the answer
  ;; gets them back after every show.
  (save-window-excursion
    (let* ((source (get-buffer-create " *qa-code*")) calls hidden
           (buf (progn (delete-other-windows) (switch-to-buffer source) (insert "code\n")
                       (quick-ask-test--answer-buffer source))))
      (unwind-protect
          (quick-ask-test--posframes calls hidden
            (cl-letf (((symbol-function 'mr-x/quick-ask--display-response) #'ignore))
              (with-current-buffer buf
                (setq-local mr-x/quick-ask--source-origin '(:label "x"))
                (mr-x/quick-ask--show-response "why?" "one\ntwo")))
            (let ((mr-x/quick-ask-placement 'float))
              (mr-x/quick-ask--show buf))
            (should calls)
            (should (eq (buffer-local-value 'display-line-numbers buf) 'visual)))
        (kill-buffer buf) (kill-buffer source)))))

(ert-deftest quick-ask-toggle-focuses-a-visible-card-before-hiding-it ()
  ;; SPC Q from outside a visible card jumps into it; from inside, it hides.
  (save-window-excursion
    (let* ((source (get-buffer-create " *qa-code*")) calls hidden
           (buf (progn (delete-other-windows) (switch-to-buffer source)
                       (quick-ask-test--answer-buffer source))))
      (unwind-protect
          (quick-ask-test--posframes calls hidden
            (let ((mr-x/quick-ask-placement 'bottom))
              (mr-x/quick-ask--show buf)
              (should (eq (window-buffer) buf))
              (select-window (get-buffer-window source))
              (mr-x/quick-ask-toggle)
              (should (eq (window-buffer) buf))
              (should-not (buffer-local-value 'mr-x/quick-ask--hidden buf))
              (mr-x/quick-ask-toggle)
              (should (buffer-local-value 'mr-x/quick-ask--hidden buf))
              (should (eq (window-buffer) source))))
        (kill-buffer buf) (kill-buffer source)))))

(ert-deftest quick-ask-toggle-focuses-the-floating-card ()
  (save-window-excursion
    (let* ((source (get-buffer-create " *qa-code*")) calls hidden focused
           (buf (progn (delete-other-windows) (switch-to-buffer source)
                       (quick-ask-test--answer-buffer source))))
      (unwind-protect
          (quick-ask-test--posframes calls hidden
            (cl-letf (((symbol-function 'mr-x/quick-ask--posframe-frame)
                       (lambda (_) (selected-frame)))
                      ((symbol-function 'select-frame-set-input-focus)
                       (lambda (frame &rest _) (push frame focused))))
              (let ((mr-x/quick-ask-placement 'float))
                (mr-x/quick-ask--show buf)
                (setq focused nil)
                ;; The card is up, but keys go to the source window.
                (should (eq (window-buffer) source))
                (mr-x/quick-ask-toggle)
                (should (equal focused (list (selected-frame))))
                (should-not hidden)
                (should-not (buffer-local-value 'mr-x/quick-ask--hidden buf)))))
        (kill-buffer buf) (kill-buffer source)))))

(ert-deftest quick-ask-file-links-open-in-the-source-window ()
  ;; A file link in the answer opens where the question came from, never in
  ;; the card's own window; the card hides so SPC Q brings it back.
  (save-window-excursion
    (let* ((source (get-buffer-create " *qa-code*")) calls hidden
           (file (make-temp-file "qa" nil ".el" "x\ny\n"))
           (buf (progn (delete-other-windows) (switch-to-buffer source)
                       (quick-ask-test--answer-buffer source)))
           (source-window (selected-window)))
      (unwind-protect
          (quick-ask-test--posframes calls hidden
            (let ((mr-x/quick-ask-placement 'bottom))
              (mr-x/quick-ask--show buf)
              (should (eq (window-buffer) buf))
              (let ((window (with-current-buffer buf
                              (funcall agent-shell-markdown-open-file-function file))))
                (should (eq window source-window))
                (should (equal (buffer-file-name (window-buffer window)) file))
                (should (eq window (selected-window)))
                (should (buffer-local-value 'mr-x/quick-ask--hidden buf)))))
        (when-let* ((fb (get-file-buffer file))) (kill-buffer fb))
        (delete-file file)
        (kill-buffer buf) (kill-buffer source)))))

;; Closest existing case: quick-ask-file-links-open-in-the-source-window.
;; That one asserts the file lands in the source window beside the other
;; windows; an image instead takes the whole frame and must give the layout
;; back, so folding it in would hide which of the two routes broke.
(ert-deftest quick-ask-image-links-open-in-a-lightbox ()
  (save-window-excursion
    (let* ((source (get-buffer-create " *qa-code*")) calls hidden
           (file (make-temp-file "qa" nil ".txt" "picture"))
           (buf (progn (delete-other-windows) (switch-to-buffer source)
                       (quick-ask-test--answer-buffer source))))
      (unwind-protect
          (quick-ask-test--posframes calls hidden
            (let ((mr-x/quick-ask-placement 'bottom))
              (mr-x/quick-ask--show buf)
              (cl-letf (((symbol-function 'mr-x/image-lightbox-p)
                         (lambda (_path) t)))
                (let ((window (with-current-buffer buf
                                (funcall agent-shell-markdown-open-file-function file))))
                  (should (window-live-p window))
                  (should (one-window-p))
                  (should (buffer-local-value 'mr-x-image-lightbox-mode
                                              (window-buffer window)))
                  (should (buffer-local-value 'mr-x/quick-ask--hidden buf))
                  (with-current-buffer (window-buffer window)
                    (mr-x/image-lightbox-close))
                  (should (eq (window-buffer) source))
                  (should-not (get-file-buffer file))))))
        (when-let* ((fb (get-file-buffer file))) (kill-buffer fb))
        (delete-file file)
        (kill-buffer buf) (kill-buffer source)))))

(ert-deftest quick-ask-file-links-in-a-review-follow-the-review-visit-style ()
  ;; From a review pane the link opens like `diff-haven-session-visit' does:
  ;; in-frame, panes replaced, `diff-haven-session-return' brings them back.
  (diff-haven-session-test--with s
    (let* ((pane (window-buffer (diff-haven-session-new-window s)))
           (file (make-temp-file "qa" nil ".el" "x\ny\n"))
           (buf (quick-ask-test--answer-buffer pane))
           (diff-haven-session-visit-style 'in-frame))
      (unwind-protect
          (let ((window (with-current-buffer buf
                          (funcall agent-shell-markdown-open-file-function file))))
            (should (window-live-p window))
            (should (equal (buffer-file-name (window-buffer window)) file))
            (should (diff-haven-session-return-state s))
            (should-not (window-live-p (diff-haven-session-old-window s))))
        (when-let* ((fb (get-file-buffer file))) (kill-buffer fb))
        (delete-file file)
        (kill-buffer buf)))))


(defun quick-ask-review-test--dark-wrap-p (pos)
  "Non-nil when the row at POS wraps onto a prefix painted in the card's dark colour.
The box's own `wrap-prefix' is two bare spaces: on a dark row they show
through in the body colour, a light notch at the left of the second line."
  (let* ((prefix (get-text-property pos 'wrap-prefix))
         (face (and (stringp prefix) (get-text-property 0 'face prefix))))
    (and (stringp prefix)
         (equal (plist-get face :background) (diff-haven-panel--hex 'bg-hard)))))

(ert-deftest quick-ask-dark-rows-stay-dark-when-they-wrap ()
  ;; A long origin, like a walkthrough step, wraps the context row; so can
  ;; the keycaps in a narrow box.  Every dark row keeps its colour.
  (with-temp-buffer
    (mr-x/quick-ask-mode)
    (insert (diff-haven-panel-ask-context "step 2: a label long enough to wrap  /  ~/home-lab"))
    (should (quick-ask-review-test--dark-wrap-p (point-min)))
    (let ((footer (point)))
      (insert (diff-haven-panel-ask-footer '(("RET" "ask" fg) ("C-g" "cancel" dim))))
      (should (quick-ask-review-test--dark-wrap-p
               (text-property-any footer (point-max) 'diff-haven-ask-footer t)))))
  (with-temp-buffer
    (mr-x/quick-ask-mode)
    (diff-haven-panel-ask-card "a long origin  /  ~/home-lab" "why?" "because.")
    (should (quick-ask-review-test--dark-wrap-p (point-min)))
    (goto-char (point-max))
    (forward-line -2)
    (should (quick-ask-review-test--dark-wrap-p (point)))))

;;; The thread in the box

;; Closest existing case: the fake agent of diff-haven-thread-agent-test.el
;; (not required: its tests assume agent-shell is absent).
(defvar quick-ask-review-test--sent nil "Sends the fake agent received, newest first.")

(defun quick-ask-review-test--last-send () (car quick-ask-review-test--sent))
(defun quick-ask-review-test--chunk (text) (funcall (nth 2 (quick-ask-review-test--last-send)) text))
(defun quick-ask-review-test--done (&rest args) (apply (nth 3 (quick-ask-review-test--last-send)) args))

(defun quick-ask-review-test--type (text)
  "Type TEXT into the box's input line and submit it."
  (goto-char mr-x/quick-ask--input-start)
  (insert text)
  (mr-x/quick-ask--submit))

(defun quick-ask-review-test--box ()
  (buffer-substring-no-properties (point-min) (point-max)))

(defmacro quick-ask-review-test--in-review (var &rest body)
  "BODY in a review VAR with a fake answering agent, a pane selected and posframes stubbed."
  (declare (indent 1))
  `(save-window-excursion
     (let ((diff-haven-comment--carried (make-hash-table :test #'equal)))
       (diff-haven-thread-test--with ,var "qa-thread"
         (select-window (diff-haven-session-new-window ,var))
         (let* ((calls nil) (hidden nil) (touched nil)
                (mr-x/quick-ask--shell-buffer nil)
                (quick-ask-review-test--sent nil)
                (agent (generate-new-buffer " *qa-fake-agent*"))
                (diff-haven-thread-agent-function (lambda (_s) agent))
                (diff-haven-thread-agent-send-function
                 (lambda (&rest args) (push args quick-ask-review-test--sent))))
           (add-hook 'diff-haven-thread-changed-functions #'mr-x/quick-ask--on-thread-changed)
           (unwind-protect
               (quick-ask-test--posframes calls hidden
                 (cl-letf (((symbol-function 'mr-x/quick-ask--ensure-session)
                            (lambda (&rest _) (setq touched t) nil)))
                   ,@body))
             (remove-hook 'diff-haven-thread-changed-functions #'mr-x/quick-ask--on-thread-changed)
             (kill-buffer agent)
             (when (get-buffer "*quick-ask*") (kill-buffer "*quick-ask*"))))))))

(defun quick-ask-review-test--streams-exactly ()
  (quick-ask-review-test--in-review s
    (mr-x/quick-ask)
    (with-current-buffer "*quick-ask*"
      (quick-ask-review-test--type "why?"))
    (dolist (chunk '("- **Loc" "al selected:** `" "p` stays unchanged.\n" "- `cmd()` passes `'/cmd?'`."))
      (quick-ask-review-test--chunk chunk))
    ;; Text arrives before completion. Final rendering uses the original Markdown.
    (with-current-buffer "*quick-ask*"
      (should (eq mr-x/quick-ask--phase 'waiting))
      (should (string-match-p "selected" (quick-ask-review-test--box)))
      (goto-char mr-x/quick-ask--input-start)
      (insert " next question ")
      (backward-char 3)
      (should-error (mr-x/quick-ask--submit) :type 'user-error)
      (should (= 1 (length quick-ask-review-test--sent))))
    (quick-ask-review-test--done 'ok)
    (with-current-buffer "*quick-ask*"
      (should (equal (buffer-substring-no-properties mr-x/quick-ask--input-start
                                                     (1- mr-x/quick-ask--input-end))
                     " next question "))
      (should (= (point) (+ mr-x/quick-ask--input-start 12)))
      (should (equal mr-x/quick-ask--response
                     "- **Local selected:** `p` stays unchanged.\n- `cmd()` passes `'/cmd?'`."))
      (should-not (string-match-p "\\*\\*\\|`" (quick-ask-review-test--box)))
      (should (string-match-p (regexp-quote "'/cmd?'") (quick-ask-review-test--box))))))

;; Closest: quick-ask-review-box-makes-a-fix-request-from-an-answer, which
;; draws a sitting of two exchanges.  What typed text looks like in the
;; follow-up line is a distinct behaviour.
(defun quick-ask-review-test--typed-faces ()
  "Faces of text typed at the input start, as typing inserts it (inheriting)."
  (goto-char mr-x/quick-ask--input-start)
  (insert-and-inherit "typed")
  (prog1 (mapcar (lambda (i) (get-text-property i 'face))
                 (number-sequence (- (point) 5) (1- (point))))
    (delete-region (- (point) 5) (point))))

(defun quick-ask-review-test--normal-size-p (faces)
  (seq-every-p (lambda (f) (let ((h (and (listp f) (plist-get f :height)))) (or (null h) (>= h 1))))
               faces))


(ert-deftest quick-ask-review-follow-up-text-is-drawn-at-normal-size ()
  (quick-ask-review-test--in-review s
    (mr-x/quick-ask)
    (with-current-buffer "*quick-ask*" (quick-ask-review-test--type "why?"))
    (quick-ask-review-test--chunk "Because.")
    (quick-ask-review-test--done 'ok)
    (with-current-buffer "*quick-ask*"
      (should (quick-ask-review-test--normal-size-p (quick-ask-review-test--typed-faces)))
      ;; A redraw restores typed text: it is normal size too, and so is more typing.
      (quick-ask-review-test--type-only "draft")
      (setq mr-x/quick-ask--typed (mr-x/quick-ask--input-text))
      (mr-x/quick-ask--draw-exchanges '(("why?" . "Because.")))
      (should (equal (mr-x/quick-ask--input-text) "draft"))
      (should (quick-ask-review-test--normal-size-p
               (mapcar (lambda (i) (get-text-property i 'face))
                       (number-sequence mr-x/quick-ask--input-start
                                        (1- mr-x/quick-ask--input-end)))))
      (should (quick-ask-review-test--normal-size-p (quick-ask-review-test--typed-faces))))))

;; Closest: quick-ask-follow-up-in-a-review-asks-the-thread-with-a-chip.
;; Check the actual scope sent, including switching while composing.
(ert-deftest quick-ask-switches-scope-without-changing-the-draft ()
  (quick-ask-review-test--in-review s
    (let ((transient-mark-mode t))
      (goto-char (point-min)) (push-mark (point) t t) (goto-char (point-max))
      (mr-x/quick-ask))
    (with-current-buffer "*quick-ask*"
      (should (string-match-p "Selection · a.el" (buffer-string)))
      (quick-ask-review-test--type-only "why?\nMore")
      (backward-char 2)
      (let ((offset (- (point) mr-x/quick-ask--input-start)))
        (dolist (name '("File changes · a.el" "Entire review · 3 files" "Selection · a.el"))
          (mr-x/quick-ask)
          (should (string-match-p name (buffer-string)))
          (should (= offset (- (point) mr-x/quick-ask--input-start)))
          (should (equal "why?\nMore" (mr-x/quick-ask--input-text)))))
      (mr-x/quick-ask--submit)
      (let ((prompt (nth 1 (quick-ask-review-test--last-send))))
        (should (string-match-p "Selection in a.el" prompt))
        (should (string-match-p "^-   1)" prompt))
        (should-not (string-match-p "b.el" prompt))))
    (quick-ask-review-test--chunk "Because.")
    (quick-ask-review-test--done 'ok)
    (with-current-buffer "*quick-ask*"
      (quick-ask-review-test--type-only "and now?")
      (mr-x/quick-ask)
      (should (get-text-property (point-min) 'read-only))
      (should (get-text-property (point-min) 'display-line-numbers-disable))
      (should (equal "and now?" (mr-x/quick-ask--input-text)))
      (mr-x/quick-ask--submit)
      (let ((prompt (nth 1 (quick-ask-review-test--last-send))))
        (should (string-match-p "File changes · a.el" prompt))
        (should (string-match-p "^-   1)" prompt))
        (should-not (string-match-p "b.el" prompt))))))

;; Closest: quick-ask-review-header-names-the-review-origin starts from a pane.
(ert-deftest quick-ask-files-panel-defaults-to-the-entire-pr ()
  (quick-ask-review-test--in-review s
    (setf (diff-haven-changeset-number (diff-haven-session-changeset s)) 142)
    (dotimes (i 3) (diff-haven-session-load s i #'ignore))
    (diff-haven-panel-open s)
    (with-current-buffer (diff-haven-session-panel s)
      (goto-char (text-property-any (point-min) (point-max) 'diff-haven-file 1))
      (mr-x/quick-ask))
    (with-current-buffer "*quick-ask*"
      (should (string-match-p "Entire PR · #142 · 3 files" (buffer-string)))
      (mr-x/quick-ask)
      (should (string-match-p "File changes · b.el" (buffer-string)))
      (mr-x/quick-ask)
      (quick-ask-review-test--type "Across files?"))
    (quick-ask-review-test--chunk "Yes.")
    (quick-ask-review-test--done 'ok)
    (with-current-buffer "*quick-ask*"
      (mr-x/quick-ask-fix-from-answer)
      (quick-ask-review-test--type-only "Apply across files.")
      (mr-x/quick-ask-request-queue)
      (let ((draft (car (diff-haven-fix--queued s))))
        (should (string-match-p "Entire PR · #142" (plist-get draft :scope-label)))
        (should (string-match-p "b.el" (plist-get draft :conversation)))
        (diff-haven-fix-send s)
        (unwind-protect
            (with-current-buffer diff-haven-fix--preview-name
              (should (string-match-p "Apply across files." (buffer-string)))
              (should (string-match-p "Across files" (buffer-string))))
          (diff-haven-fix-preview-cancel))))))

;; Closest: quick-ask-sends-both-sides-of-a-review-selection. Here an ordinary
;; file has no selection and its unsaved buffer is narrowed.
(ert-deftest quick-ask-attaches-the-whole-current-file-outside-a-review ()
  (let (calls hidden)
    (unwind-protect
        (quick-ask-test--posframes calls hidden
          (with-temp-buffer
            (setq buffer-file-name "/tmp/full.el")
            (insert "first\nunsaved\nlast")
            (narrow-to-region 7 11)
            (mr-x/quick-ask))
          (with-current-buffer "*quick-ask*"
            (should (string-match-p "first\nunsaved\nlast" (mr-x/quick-ask--format-context-preamble)))
            (should (string-match-p "full.el" (buffer-string)))))
      (when (get-buffer "*quick-ask*") (kill-buffer "*quick-ask*")))))

(ert-deftest quick-ask-review-header-names-the-review-origin ()
  (quick-ask-review-test--in-review s
    (mr-x/quick-ask)
    (with-current-buffer "*quick-ask*"
      (should (string-match-p "ASK.*File changes · a\\.el" (buffer-string)))
      (should (string-match-p "1 · File changes · a\\.el" (quick-ask-review-test--chip "a.el")))))
  ;; Ordinary files also have a park label. Keep the project root here.
  (with-temp-buffer
    (mr-x/quick-ask-mode)
    (setq mr-x/quick-ask--source-origin '(:label "other.el:3"))
    (cl-letf (((symbol-function 'mr-x/quick-ask--project-directory) (lambda (_) "/tmp/project/")))
      (mr-x/quick-ask--update-context-display)
      (should (string-match-p "ASK.*/tmp/project" (buffer-string))))))

(ert-deftest quick-ask-review-follow-up-line-wears-the-agent-shell-prompt ()
  (quick-ask-review-test--in-review s
    (let ((diff-haven-thread-view-prompt "PROMPT")
          (diff-haven-quick-ask-busy-color "#c678dd"))
      (cl-flet ((check-prompt (&optional busy)
                  (let* ((prefix (overlay-get mr-x/quick-ask--field-overlay 'line-prefix))
                         (start (string-match "PROMPT " prefix))
                         (face (if busy
                                   `(:inherit diff-haven-prompt :foreground ,diff-haven-quick-ask-busy-color)
                                 'diff-haven-prompt)))
                    (should start)
                    (should (text-property-any (point-min) (point-max) 'diff-haven-ask-rule
                                               (if busy 'busy 'yellow)))
                    (unless busy (should-not mr-x/quick-ask--heartbeat))
                    (should (equal (get-text-property start 'face prefix) face))
                    (should-not (string-match-p "›" prefix))
                    (when-let* ((question (string-match "why" (buffer-string))))
                      (let ((sent (get-text-property (1+ question) 'line-prefix)))
                        (should (equal (get-text-property (string-match "PROMPT " sent) 'face sent) face)))))))
        (mr-x/quick-ask)
        (with-current-buffer "*quick-ask*"
          (check-prompt)
          (quick-ask-review-test--type "why?")
          (check-prompt t))
        (quick-ask-review-test--chunk "Because.")
        (with-current-buffer "*quick-ask*" (check-prompt t))
        (quick-ask-review-test--done 'ok)
        (with-current-buffer "*quick-ask*" (check-prompt))))
    (with-current-buffer "*quick-ask*"
      (mr-x/quick-ask--draw-exchanges '(("why?" . "Because.")))
      (should (string-match-p (regexp-quote diff-haven-thread-view-prompt)
                              (overlay-get mr-x/quick-ask--field-overlay 'line-prefix))))))

;; Closest: quick-ask-review-follow-up-line-wears-the-agent-shell-prompt
;; checks the prompt face. Here we exercise actual newline and send commands
;; and verify what reaches the agent in both phases.
(ert-deftest quick-ask-multiline-question-and-follow-up-send-with-command-return ()
  (quick-ask-review-test--in-review s
    (mr-x/quick-ask)
    (dolist (phase '(input response))
      (with-current-buffer "*quick-ask*"
        (should (eq phase mr-x/quick-ask--phase))
        (goto-char mr-x/quick-ask--input-start)
        (insert "first")
        (dotimes (_ 2)
          (call-interactively (key-binding (kbd "S-<return>")))
          (should (equal (get-char-property (point) 'line-prefix)
                         (overlay-get mr-x/quick-ask--field-overlay 'wrap-prefix))))
        (insert "last")
        (should (equal (mr-x/quick-ask--input-text) "first\n\nlast"))
        (should (eq (key-binding (kbd "s-RET")) #'mr-x/quick-ask--submit))
        (call-interactively (key-binding (kbd "s-<return>")))
        (should (eq mr-x/quick-ask--phase 'waiting))
        (should-not (eq (key-binding (kbd "s-<return>")) #'mr-x/quick-ask--submit)))
      (quick-ask-review-test--chunk "Answer.")
      (quick-ask-review-test--done 'ok))
    (should (equal (cl-loop for entry in (diff-haven-thread-entries s)
                            when (eq (plist-get entry :kind) 'question)
                            collect (plist-get entry :text))
                   '("first\n\nlast" "first\n\nlast")))))

;; Closest: quick-ask-multiline-question-and-follow-up-send-with-command-return
;; sends the draft. Clearing it must leave the same field ready for reuse.
(ert-deftest quick-ask-command-backspace-clears-only-the-draft ()
  (quick-ask-review-test--in-review s
    (mr-x/quick-ask)
    (dolist (phase '(input response))
      (with-current-buffer "*quick-ask*"
        (should (eq phase mr-x/quick-ask--phase))
        (let ((card (buffer-string))
              (attachments (copy-tree mr-x/quick-ask--context-items)))
          (goto-char mr-x/quick-ask--input-start)
          (insert "first\nsecond\nthird  ")
          (backward-char 8)
          (dolist (key '("s-<backspace>" "s-DEL"))
            (should (eq (key-binding (kbd key)) #'mr-x/quick-ask-clear-prompt))
            (call-interactively (key-binding (kbd key)))
            (should (= (point) mr-x/quick-ask--input-start))
            (should (equal card (buffer-string)))
            (should (equal attachments mr-x/quick-ask--context-items)))
          (insert "replacement")
          (should (equal (mr-x/quick-ask--input-text) "replacement"))
          (when (eq phase 'input) (mr-x/quick-ask--submit))))
      (when (eq phase 'input)
        (quick-ask-review-test--chunk "Keep this answer.")
        (quick-ask-review-test--done 'ok)))
    (should (= 1 (length quick-ask-review-test--sent)))))

;; Closest: quick-ask-review-test--streams-exactly, which draws a finished
;; answer in the box. Requesting changes preserves the selection and both turns.
(ert-deftest quick-ask-review-box-makes-a-fix-request-from-an-answer ()
  (quick-ask-review-test--in-review s
    (let ((transient-mark-mode t))
      (goto-char (point-min)) (push-mark (point) t t) (goto-char (point-max))
      (mr-x/quick-ask))
    (with-current-buffer "*quick-ask*"
      (quick-ask-review-test--type "why?"))
    (quick-ask-review-test--chunk "Because.")
    (quick-ask-review-test--done 'ok)
    (with-current-buffer "*quick-ask*"
      (quick-ask-review-test--type "and then?"))
    (quick-ask-review-test--chunk "Then this.")
    (quick-ask-review-test--done 'ok)
    (with-current-buffer "*quick-ask*"
      (should (string-match-p "C-c C-f.*Request changes" (quick-ask-review-test--box)))
      (let ((first (get-text-property (1+ (string-match "Because" (buffer-string))) 'diff-haven-answer-id)))
        (should first)
        (goto-char (1+ (string-match "Because" (buffer-string))))
        (call-interactively (key-binding (kbd "C-c C-f")))
        (should (equal first (plist-get mr-x/quick-ask--request :answer)))
        (should-not (mr-x/quick-ask--input-text))
        (should-error (mr-x/quick-ask-request-queue) :type 'user-error)
        (quick-ask-review-test--type-only "Use the second idea.")
        (ert-with-message-capture messages
          (call-interactively (key-binding (kbd "C-c C-c")))
          (should (string-match-p "Queued for Angel" messages)))
        (let ((draft (car (diff-haven-fix--queued s))))
          (should (equal "Use the second idea." (plist-get draft :body)))
          (should (equal "a.el" (plist-get draft :path)))
          (should (numberp (plist-get draft :line)))
          (should (string-match-p "Because." (plist-get draft :conversation)))
          (should (string-match-p "Then this." (plist-get draft :conversation)))
          (should (= 2 (length quick-ask-review-test--sent))))))))

(ert-deftest quick-ask-request-send-only-this-request ()
  (quick-ask-review-test--in-review s
    (mr-x/quick-ask)
    (with-current-buffer "*quick-ask*" (quick-ask-review-test--type "why?"))
    (quick-ask-review-test--chunk "Use a guard.")
    (quick-ask-review-test--done 'ok)
    (diff-haven-comment--add s '(:to author :path "a.el" :line 1 :side new :body "Unrelated"))
    (with-temp-buffer
      (let ((author (current-buffer))
            (diff-haven-fix-agent-name "Robin"))
        (cl-letf (((symbol-function 'diff-haven-author-agent-author) (lambda (_) (list :buffer author)))
                  ((symbol-function 'diff-haven-thread-agent--initialized-p) (lambda (_) t))
                  ((symbol-function 'diff-haven-author-agent--mode-of) (lambda (_) "workspace-write")))
          (with-current-buffer "*quick-ask*"
            (quick-ask-review-test--type-only "Another question")
            (mr-x/quick-ask-fix-from-answer)
            (should (string-match-p "To Robin (" (quick-ask-review-test--box)))
            (should-not (mr-x/quick-ask--input-text))
            (quick-ask-review-test--type-only "Add it.")
            (let ((diff-haven-thread-agent--registered (list (cons author s))))
              (should-error (mr-x/quick-ask-request-send) :type 'user-error))
            (let ((diff-haven-thread-agent-send-function
                   (lambda (&rest _)
                     (should-error (mr-x/quick-ask-request-queue) :type 'user-error)
                     (error "busy"))))
              (should-error (mr-x/quick-ask-request-send) :type 'user-error))
            (should (equal "Add it." (mr-x/quick-ask--input-text)))
            (ert-with-message-capture messages
              (call-interactively (key-binding (kbd "s-<return>")))
              (should (string-search (format "Change request sent to Robin (%s)" (buffer-name author))
                                     messages)))
            (should-error (mr-x/quick-ask-request-send) :type 'user-error)
            (should (equal "Another question" (mr-x/quick-ask--input-text)))
            (pcase-let ((`(,target ,prompt . ,_) (quick-ask-review-test--last-send)))
              (should (eq target author))
              (should-not (string-match-p "Robin" prompt))
              (should (string-match-p "Add it." prompt))
              (should (string-match-p "Use a guard." prompt))
              (should (string-match-p "File changes · a.el" prompt))
              (should-not (string-match-p "Unrelated" prompt))
              (should-not (string-match-p "Another question" prompt)))
            (should (= 2 (length quick-ask-review-test--sent)))
            (should (= 1 (length (diff-haven-fix--queued s))))))))))

;; quick-ask-request-send-only-this-request covers delivery.  The PR-only
;; decision that can close the whole review needs its own session per choice.
(ert-deftest quick-ask-pr-offers-pause-only-after-successful-immediate-send ()
  (dolist (choice '(pause continue nil))
    (quick-ask-review-test--in-review s
      (mr-x/quick-ask)
      (with-current-buffer "*quick-ask*" (quick-ask-review-test--type "why?"))
      (quick-ask-review-test--chunk "Add a guard.")
      (quick-ask-review-test--done 'ok)
      (let* ((recipe '(:kind forgejo :host "https://fixture.test" :owner "team" :repo "proj"
                             :number 11 :revs ("a" "b")))
             (key (diff-haven-changeset-key recipe))
             (diff-haven-fix-agent-name "Robin")
             (asked 0)
             (diff-haven-fix-choose-function
              (lambda (prompt choices)
                (cl-incf asked)
                (should (string-search "Robin" prompt))
                (should (string-search "#11" prompt))
                (should (equal (mapcar #'car choices) '("Continue reviewing" "Pause until ready")))
                choice)))
        (setf (diff-haven-changeset-recipe (diff-haven-session-changeset s)) recipe)
        (with-temp-buffer
          (let ((author (current-buffer)))
            (cl-letf (((symbol-function 'diff-haven-author-agent-author) (lambda (_) (list :buffer author)))
                      ((symbol-function 'diff-haven-thread-agent--initialized-p) (lambda (_) t))
                      ((symbol-function 'diff-haven-author-agent--mode-of) (lambda (_) "workspace-write")))
              (with-current-buffer "*quick-ask*"
                (mr-x/quick-ask-fix-from-answer)
                (quick-ask-review-test--type-only "Do it.")
                ;; A temporary author resumed only to create a fork is
                ;; due to be closed. Never entrust it with the request.
                (cl-letf (((symbol-function 'diff-haven-author-agent--owned) (lambda (_) (list author))))
                  (should-error (mr-x/quick-ask-request-send) :type 'user-error))
                (let ((diff-haven-thread-agent-send-function (lambda (&rest _) (error "busy"))))
                  (should-error (mr-x/quick-ask-request-send) :type 'user-error))
                (should (zerop asked))
                (call-interactively (key-binding (kbd "s-<return>")))))))
        (should (= asked 1))
        (should (= (length quick-ask-review-test--sent) 2))
        (should (eq diff-haven-session--current (unless (eq choice 'pause) s)))
        (should (eq 'waiting (plist-get (plist-get (plist-get (diff-haven-store-load key) :extensions)
                                                   :rereview) :state)))))))

;; Unlike quick-ask-request-send-only-this-request, a new chat must
;; receive a pending ref and an empty prompt, never a submitted fix.
(ert-deftest quick-ask-new-chat-attaches-only-the-box-in-the-chosen-directory ()
  (require 'major-pane)
  (quick-ask-review-test--in-review s
    (mr-x/quick-ask)
    (with-current-buffer "*quick-ask*" (quick-ask-review-test--type "why?"))
    (quick-ask-review-test--chunk "Use a guard.")
    (quick-ask-review-test--done 'ok)
    (diff-haven-thread-add s 'question :text "Other review question" :context nil)
    (with-temp-buffer
      (setq-local comint-prompt-regexp "^> ")
      (insert "> ")
      (let ((target (current-buffer)) (origin (expand-file-name "~/"))
            (destination (file-name-as-directory (expand-file-name temporary-file-directory)))
            launch focused)
        (cl-letf (((symbol-function 'diff-haven-author-agent--entry)
                   (lambda (_) (list :cwd origin)))
                  ((symbol-function 'completing-read)
                   (lambda (_prompt _table _pred _match initial _history default &rest _)
                     (should (equal (expand-file-name initial) origin))
                     (should (equal initial default))
                     destination))
                  ((symbol-function 'agent-shell--resolve-preferred-config) (lambda () '(fake)))
                  ((symbol-function 'agent-shell--start)
                   (lambda (&rest args) (setq launch args) target))
                  ((symbol-function 'major-pane-goto-conversation)
                   (lambda (buf) (setq focused buf) (set-buffer buf)))
                  ((symbol-function 'mr-x/agent-shell-smart-insert) #'ignore)
                  ((symbol-function 'agent-shell--insert-to-shell-buffer)
                   (lambda (&rest _) (ert-fail "Sent input to the new chat"))))
          (with-current-buffer "*quick-ask*"
            (quick-ask-review-test--type-only "Unsent follow-up")
            (mr-x/quick-ask-new-chat))
          (should (eq focused target))
          (should (equal destination (plist-get launch :cwd)))
          (should (plist-get launch :new-session))
          (should (equal (buffer-string) "> "))
          (should (= 1 (length agent-shell-refs--list)))
          (should (string-match-p "Quick Ask · 1 exchange"
                                  (overlay-get agent-shell-refs--preview-overlay 'before-string)))
          (let ((context (agent-shell-refs--format-for-send agent-shell-refs--list)))
            (should (string-match-p "File changes · a.el" context))
            (should (string-match-p "Q: why[?]" context))
            (should (string-match-p "A: Use a guard" context))
            (should-not (string-match-p "Other review question\\|Unsent follow-up\\|Please implement" context)))
          (with-current-buffer "*quick-ask*"
            (should mr-x/quick-ask--hidden)
            (should (equal "Unsent follow-up" (mr-x/quick-ask--input-text)))))))))

;; Review sources come from thread entries. Outside reviews, attaching a
;; file to a draft after a context-free question must not leak that file.
(ert-deftest quick-ask-new-chat-default-keeps-unsent-attachments-private ()
  (require 'major-pane)
  (with-temp-buffer
    (let ((target (current-buffer)) (root (mr-x/quick-ask--project-directory default-directory)))
      (with-temp-buffer
        (mr-x/quick-ask-mode)
        (setq mr-x/quick-ask--exchanges '(("First" . "One") ("Second" . "Two"))
              mr-x/quick-ask--phase 'response
              mr-x/quick-ask--context-items '((:type file :label "pending" :content "Private")))
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_prompt _table _pred _match initial &rest _) initial))
                  ((symbol-function 'mr-x/quick-ask--new-recipient)
                   (lambda (directory) (should (equal directory root)) target))
                  ((symbol-function 'mr-x/quick-ask-hide) #'ignore)
                  ((symbol-function 'major-pane-goto-conversation) #'ignore)
                  ((symbol-function 'mr-x/agent-shell-smart-insert) #'ignore))
          (mr-x/quick-ask-new-chat)))
      (let ((context (agent-shell-refs--format-for-send agent-shell-refs--list)))
        (should (string-match-p "Quick Ask · 2 exchanges" context))
        (should (string-match-p "Q: First\nA: One\n\nQ: Second\nA: Two"
                                (agent-shell-refs--ref-text (car agent-shell-refs--list))))
        (should-not (string-match-p "Private" context))))))

;; The queue test below has no interactive directory selection. Cancelling
;; this picker must leave the original box visible and start no agent.
(ert-deftest quick-ask-new-chat-keeps-the-box-on-cancel-or-invalid-directory ()
  (require 'major-pane)
  (with-temp-buffer
    (mr-x/quick-ask-mode)
    (setq mr-x/quick-ask--exchanges '(("why?" . "because"))
          mr-x/quick-ask--phase 'response)
    (let ((root (mr-x/quick-ask--project-directory default-directory)) cancel)
      (cl-letf (((symbol-function 'agent-shell--start)
                 (lambda (&rest _) (ert-fail "Started a chat without a destination")))
                ((symbol-function 'mr-x/quick-ask-hide)
                 (lambda () (ert-fail "Hid the box before launch")))
                ((symbol-function 'completing-read)
                 (lambda (_prompt _table _pred _match initial &rest _)
                   (should (equal (expand-file-name initial) root))
                   (if cancel (signal 'quit nil) (make-temp-name "/tmp/qa-missing-")))))
        (should-error (mr-x/quick-ask-new-chat) :type 'user-error)
        (setq cancel t)
        (should (eq 'cancelled (condition-case nil (mr-x/quick-ask-new-chat)
                                 (quit 'cancelled))))))))

(ert-deftest quick-ask-request-outside-review-keeps-source-until-sent ()
  (let ((mr-x/quick-ask-request-directory (make-temp-file "qa-queue" t))
        sent)
    (unwind-protect
        (with-temp-buffer
          (mr-x/quick-ask-mode)
          (setq mr-x/quick-ask--exchanges '(("What changed?" . "The timeout."))
                mr-x/quick-ask--context-items '((:type file :label "file.el" :content "unsaved text")))
          (cl-letf (((symbol-function 'mr-x/quick-ask--display-response) #'ignore))
            (mr-x/quick-ask--show-exchanges mr-x/quick-ask--exchanges)
            (mr-x/quick-ask-fix-from-answer)
            (should (string-match-p " /  Choose agent on send$" (quick-ask-review-test--box)))
            (should (equal "To new agent" (mr-x/quick-ask--recipient-name 'new)))
            (quick-ask-review-test--type-only "Double it.")
            (mr-x/quick-ask-request-queue)
            (should (= 1 (length (mr-x/quick-ask--queued-files))))
            (let ((root (mr-x/quick-ask--project-directory default-directory))
                  launch)
              (cl-letf (((symbol-function 'mr-x/quick-ask--pick-recipient) (lambda () 'new))
                        ((symbol-function 'agent-shell--resolve-preferred-config) (lambda () '(fake)))
                        ((symbol-function 'agent-shell--start)
                         (lambda (&rest args) (setq launch args) (current-buffer)))
                        ((symbol-function 'run-at-time) #'ignore)
                        ((symbol-function 'diff-haven-thread-agent--initialized-p) (lambda (_) t))
                        ((symbol-function 'diff-haven-author-agent--mode-of) (lambda (_) "workspace-write"))
                        ((symbol-function 'diff-haven-fix-submit) (lambda (_ text) (setq sent text) nil)))
                (mr-x/quick-ask-send-queued)
                (should (string-match-p "unsaved text" sent))
                (should (string-match-p "The timeout." sent))
                (should (string-match-p "Double it." sent))
                (should (equal root (plist-get launch :cwd)))
                (should (plist-get launch :new-session))
                (should-not (mr-x/quick-ask--queued-files))))))
      (delete-directory mr-x/quick-ask-request-directory t))))

(ert-deftest quick-ask-follow-up-outside-a-review-reuses-the-session ()
  (let* ((shell (generate-new-buffer " *qa-shell*"))
         (mr-x/quick-ask--sessions (make-hash-table :test #'equal))
         (mr-x/quick-ask--shell-buffer nil)
         (box (get-buffer-create "*quick-ask*"))
         sent turn-done)
    (unwind-protect
        (progn
          (puthash (mr-x/quick-ask--project-directory default-directory) shell mr-x/quick-ask--sessions)
          (cl-letf (((symbol-function 'mr-x/quick-ask--session-healthy-p) #'buffer-live-p)
                    ((symbol-function 'mr-x/quick-ask--track-response) #'ignore)
                    ((symbol-function 'mr-x/quick-ask--display-response) #'ignore)
                    ((symbol-function 'mr-x/quick-ask--start-thinking-animation) #'ignore)
                    ((symbol-function 'shell-maker-busy) (lambda () nil))
                    ((symbol-function 'agent-shell-unsubscribe) #'ignore)
                    ((symbol-function 'agent-shell-subscribe-to)
                     (lambda (&rest args) (setq turn-done (plist-get args :on-event)) 'token))
                    ((symbol-function 'agent-shell--insert-to-shell-buffer)
                     (lambda (&rest args) (push args sent)))
                    ((symbol-function 'diff-haven-thread-ask)
                     (lambda (&rest _) (error "A follow-up outside a review must not use the thread"))))
            (with-current-buffer box
              (mr-x/quick-ask-mode)
              (mr-x/quick-ask--show-response "why?" "Because.")
              (quick-ask-review-test--type "and then?")
              ;; Waiting for the answer to the follow-up.
              (should (eq mr-x/quick-ask--phase 'waiting))
              (should (eq (plist-get (car sent) :shell-buffer) shell))
              (should (string-match-p "and then\\?\\'" (plist-get (car sent) :text)))
              (should (string-search "Because." (buffer-string)))
              (should (markerp mr-x/quick-ask--input-start))
              (insert "my draft")
              (with-current-buffer shell
                (setq-local major-mode 'agent-shell-mode
                            agent-shell--state (list (cons :chunked-group-count 1)))
                (mr-x/quick-ask--capture-response
                 '((:event . agent-message-chunk) (:data . ((:text-chunk . "Then this."))))))
              (should (string-search "Then this." (buffer-string)))
              (funcall turn-done nil)
              (should (equal (mr-x/quick-ask--input-text) "my draft"))
              (should (eq mr-x/quick-ask--shell-buffer shell))
              (should (equal mr-x/quick-ask--exchanges '(("why?" . "Because.") ("and then?" . "Then this."))))
              (let ((text (quick-ask-review-test--box)))
                (should (< (string-match "why\\?" text) (string-match "Because" text)
                           (string-match "and then" text) (string-match "Then this" text)))))))
      (kill-buffer box) (kill-buffer shell))))

(ert-deftest quick-ask-follow-up-in-a-review-asks-the-thread-with-a-chip ()
  (quick-ask-review-test--in-review s
    (let ((pane (diff-haven-session-new-buffer s)))
      (mr-x/quick-ask)
      (with-current-buffer "*quick-ask*"
        (should (eq mr-x/quick-ask--thread-session s))
        (quick-ask-review-test--type "why?"))
      (quick-ask-review-test--chunk "Because **x**.")
      (quick-ask-review-test--done 'ok)
      (with-current-buffer "*quick-ask*"
        (should (eq mr-x/quick-ask--phase 'response))
        (should (string-match-p "Because x\\." (quick-ask-review-test--box)))
        (quick-ask-review-test--type "and then?")
        (should (eq mr-x/quick-ask--phase 'waiting))
        (should (string-search "Because x." (buffer-string)))
        (should (string-search "and then?" (buffer-string)))
        (should (markerp mr-x/quick-ask--input-start))
        (should-not (mr-x/quick-ask--input-text)))
      (quick-ask-review-test--chunk "Then this.")
      (quick-ask-review-test--done 'ok)
      (let ((questions (seq-filter (lambda (e) (eq (plist-get e :kind) 'question))
                                   (diff-haven-thread-entries s))))
        (should (equal (mapcar (lambda (e) (plist-get e :text)) questions) '("why?" "and then?")))
        ;; A file question has no artificial line range for a fix request.
        (with-current-buffer "*quick-ask*"
          (mr-x/quick-ask-fix-from-answer)
          (quick-ask-review-test--type-only "Simplify this file.")
          (mr-x/quick-ask-request-queue)
          (let ((draft (car (diff-haven-fix--queued s))))
            (should (string-match-p "a.el" (plist-get draft :scope-label)))
            (should-not (plist-get draft :line))))
        (dolist (q questions)
          (should (eq (plist-get (car (plist-get q :context)) :scope) 'file))
          (should (equal (plist-get (car (plist-get q :context)) :path) "a.el"))
          (should (eq (plist-get (car (plist-get q :context)) :side)
                      (buffer-local-value 'diff-haven-pane--side pane)))))
      (with-current-buffer "*quick-ask*"
        (let ((text (quick-ask-review-test--box)))
          (should (< (string-match "why\\?" text) (string-match "Because" text)
                     (string-match "and then" text) (string-match "Then this" text)))))
      ;; The hidden Quick Ask session is never touched.
      (should-not touched)
      (should-not mr-x/quick-ask--shell-buffer))))

(ert-deftest quick-ask-reopened-box-shows-only-what-it-added ()
  (quick-ask-review-test--in-review s
    (mr-x/quick-ask)
    (with-current-buffer "*quick-ask*" (quick-ask-review-test--type "first?"))
    (quick-ask-review-test--chunk "One.")
    (quick-ask-review-test--done 'ok)
    (mr-x/quick-ask)
    (with-current-buffer "*quick-ask*"
      (should-not (string-match-p "first\\?" (quick-ask-review-test--box)))
      (quick-ask-review-test--type "second?"))
    (quick-ask-review-test--chunk "Two.")
    (quick-ask-review-test--done 'ok)
    (with-current-buffer "*quick-ask*"
      (let ((text (quick-ask-review-test--box)))
        (should (string-match-p "second\\?" text))
        (should (string-match-p "Two\\." text))
        (should-not (string-match-p "first\\?\\|One\\." text))))
    (should (= 2 (length (seq-filter (lambda (e) (eq (plist-get e :kind) 'question))
                                     (diff-haven-thread-entries s)))))))

(ert-deftest quick-ask-review-box-shows-failed-answers-and-notices ()
  (quick-ask-review-test--in-review s
    ;; A failed answer is a short line under its question.
    (mr-x/quick-ask)
    (with-current-buffer "*quick-ask*" (quick-ask-review-test--type "why?"))
    (quick-ask-review-test--done 'failed "boom")
    (with-current-buffer "*quick-ask*"
      (should (string-match-p "Failed: boom" (quick-ask-review-test--box)))
      (should (eq mr-x/quick-ask--phase 'response)))
    ;; A question waiting for a busy author shows the notice, then what became of it.
    (let ((diff-haven-thread-agent-function
           (lambda (_s) (diff-haven-thread-agent-wait "busy" "the author is busy"
                                                       (lambda (_retry) (lambda ()))))))
      (with-current-buffer "*quick-ask*"
        (quick-ask-review-test--type "again?")
        (should (eq mr-x/quick-ask--phase 'waiting))
        (should (string-match-p "again\\?" (quick-ask-review-test--box)))
        (should (string-match-p "the author is busy" (quick-ask-review-test--box))))
      (diff-haven-thread-cancel-waiting s)
      (with-current-buffer "*quick-ask*"
        (should (eq mr-x/quick-ask--phase 'response))
        (should (string-match-p "stopped waiting" (quick-ask-review-test--box)))))))

;; Closest existing cases: quick-ask-review-box-shows-failed-answers-and-notices
;; (thread rows the box shows) and quick-ask-permission-asks-in-the-box-and-answers
;; (the prompt outside a review).  Neither has a review agent's request waiting
;; on the reviewer: thread entry -> box -> answer through the thread.
(defun quick-ask-review-test--request (command responses)
  "A review agent's request to run COMMAND; RESPONSES collects option ids."
  (list :tool-call (list :kind "execute" :title "Run a command" :raw-input (list 'command command))
        :options (list (list :kind "allow_once" :option-id "yes")
                       (list :kind "reject_once" :option-id "no")
                       (list :kind "allow_always" :option-id "always"))
        :respond (lambda (id) (push id (car responses)))))

(ert-deftest quick-ask-review-box-asks-for-the-review-agents-permission ()
  (quick-ask-review-test--in-review s
    (let ((diff-haven-thread-agent--session-of-buffer-function (lambda (_b) s))
          (got (list nil)))
      (mr-x/quick-ask)
      (with-current-buffer "*quick-ask*" (quick-ask-review-test--type "why?"))
      (should (diff-haven-thread-agent--respond
               ;; A read-only pipeline is auto-allowed. Redirection needs a decision.
               (quick-ask-review-test--request "cd /tmp && grep x f > result" got)))
      (should-not (car got))
      (with-current-buffer "*quick-ask*"
        (let ((text (quick-ask-review-test--box)))
          (should (string-match-p "Allow tool\\?" text))
          (should (string-match-p "Run a command" text))
          (should (string-match-p "grep x f" text))
          (should-not (string-search "thinking" text))
          (should (< (string-search "Allow tool?" text)
                     (1- (text-property-any (point-min) (point-max) 'diff-haven-ask-anim t))))
          (should (string-match-p "C-c 1 *allow" text))
          (should (string-match-p "C-c 2 *deny" text))
          ;; A review request is allowed once or denied: no "always".
          (should-not (string-match-p "always" text))))
      ;; The test posframe has no real window. Show the same box next
      ;; to the selected review pane and answer from that pane.
      (save-window-excursion
        (let ((before (key-binding (kbd "C-c 3"))))
          (set-window-buffer (split-window-below) (get-buffer "*quick-ask*"))
          (should (eq (key-binding (kbd "C-c 3")) before))
          (should-error (quick-ask-permission-always) :type 'user-error)
          (should (eq (key-binding (kbd "C-c 1")) #'quick-ask-permission-allow))
          (call-interactively (key-binding (kbd "C-c 1")))))
      (should (equal (car got) '("yes")))
      (should-not (diff-haven-thread-permission-waiting-id s))
      (with-current-buffer "*quick-ask*"
        (should-not (string-match-p "Allow tool\\?" (quick-ask-review-test--box)))
        (should (eq mr-x/quick-ask--phase 'waiting)))
      ;; A request answered elsewhere (the chat, SPC c 2) leaves the box too.
      (should (diff-haven-thread-agent--respond (quick-ask-review-test--request "git push" got)))
      (with-current-buffer "*quick-ask*"
        (should (string-match-p "git push" (quick-ask-review-test--box))))
      (should (diff-haven-thread-permission-resolve
               s (diff-haven-thread-permission-waiting-id s) "reject_once"))
      (should (equal (car got) '("no" "yes")))
      (with-current-buffer "*quick-ask*"
        (should-not (string-match-p "Allow tool\\?" (quick-ask-review-test--box))))
      ;; The answer still arrives in the box.
      (quick-ask-review-test--chunk "Because.")
      (quick-ask-review-test--done 'ok)
      (with-current-buffer "*quick-ask*"
        (should (eq mr-x/quick-ask--phase 'response))
        (should-not quick-ask-permission--pending)))))

(ert-deftest quick-ask-continue-in-a-review-opens-the-thread-view ()
  (quick-ask-review-test--single s
    (let (shown (source (diff-haven-session-new-buffer s)))
      (with-temp-buffer
        (setq-local mr-x/quick-ask--source-buffer source)
        (cl-letf (((symbol-function 'mr-x/quick-ask--dismiss) #'ignore)
                  ((symbol-function 'diff-haven-thread-view-show) (lambda (session) (setq shown session))))
          (mr-x/quick-ask--surface-session)
          (should (eq shown s)))))))

(defmacro quick-ask-review-test--author-busy (ready &rest body)
  "BODY with the answering agent busy until READY is set; `retry' holds the retry."
  (declare (indent 1))
  `(let* (retry
          (diff-haven-thread-agent-function
           (lambda (_s)
             (or ,ready
                 (diff-haven-thread-agent-wait "busy" "the author is busy"
                                               (lambda (r) (setq retry r) (lambda ())))))))
     ,@body))

(defun quick-ask-review-test--type-only (text)
  (goto-char mr-x/quick-ask--input-start)
  (insert text))

(defun quick-ask-review-test--questions (s)
  (seq-count (lambda (e) (eq (plist-get e :kind) 'question)) (diff-haven-thread-entries s)))

(ert-deftest quick-ask-box-ignores-a-question-it-did-not-ask ()
  ;; Q1 waits for a busy author; a new box is open and a draft typed when
  ;; the retry adds Q1's entry.  The box keeps its draft and its input.
  (quick-ask-review-test--in-review s
    (let (ready)
      (quick-ask-review-test--author-busy ready
        (diff-haven-thread-ask s "Q1")
        (mr-x/quick-ask)
        (with-current-buffer "*quick-ask*"
          (quick-ask-review-test--type-only "Q2 draft"))
        (setq ready agent)
        (funcall retry)
        (accept-process-output nil 0.2)
        (should (= 1 (quick-ask-review-test--questions s)))
        (with-current-buffer "*quick-ask*"
          (should (eq mr-x/quick-ask--phase 'input))
          (should (equal (mr-x/quick-ask--input-text) "Q2 draft"))
          (should-not (string-match-p "Q1" (quick-ask-review-test--box)))
          (should-not (eq (current-local-map) mr-x/quick-ask-waiting-map)))))))

(ert-deftest quick-ask-abort-drops-a-waiting-review-question ()
  (quick-ask-review-test--in-review s
    (let (ready)
      (quick-ask-review-test--author-busy ready
        (mr-x/quick-ask)
        (with-current-buffer "*quick-ask*" (quick-ask-review-test--type "Q1"))
        (should (diff-haven-thread-waiting-p s))
        (with-current-buffer "*quick-ask*" (mr-x/quick-ask--abort))
        (should-not (diff-haven-thread-waiting-p s))
        ;; Nothing is asked behind the user's back.
        (setq ready agent)
        (accept-process-output nil 0.1)
        (should (= 0 (quick-ask-review-test--questions s)))))))

(ert-deftest quick-ask-refusal-leaves-the-typed-follow-up-and-the-box-alone ()
  (quick-ask-review-test--in-review s
    (mr-x/quick-ask)
    (with-current-buffer "*quick-ask*" (quick-ask-review-test--type "why?"))
    (quick-ask-review-test--chunk "Because.")
    (quick-ask-review-test--done 'ok)
    (let (ready)
      (cl-flet ((refused (why)
                  (with-current-buffer "*quick-ask*"
                    (quick-ask-review-test--type-only "again?")
                    (let ((before (buffer-string)) (n (quick-ask-review-test--questions s)))
                      (should-error (mr-x/quick-ask--submit) :type 'user-error)
                      (ert-info (why)
                        (should (equal (buffer-string) before))
                        (should (equal (mr-x/quick-ask--input-text) "again?"))
                        (should (eq mr-x/quick-ask--phase 'response))
                        (should-not mr-x/quick-ask--awaiting)
                        (should (= n (quick-ask-review-test--questions s))))
                      (delete-region mr-x/quick-ask--input-start (1- mr-x/quick-ask--input-end))))))
        ;; The thread is busy with an answer from elsewhere.
        (let ((busy (diff-haven-thread-add s 'answer :question-id 99 :state 'streaming :text "")))
          (refused "busy")
          (diff-haven-thread-update s (plist-get busy :id) :state 'done))
        ;; A question from elsewhere waits for its agent.
        (quick-ask-review-test--author-busy ready
          (diff-haven-thread-ask s "elsewhere?")
          (should (diff-haven-thread-waiting-p s))
          (refused "waiting")
          (diff-haven-thread-cancel-waiting s))))))

(ert-deftest quick-ask-draft-survives-the-waiting-redraw ()
  (quick-ask-review-test--in-review s
    (mr-x/quick-ask)
    (with-current-buffer "*quick-ask*" (quick-ask-review-test--type "why?"))
    (quick-ask-review-test--chunk "Because.")
    (quick-ask-review-test--done 'ok)
    (let (ready)
      (quick-ask-review-test--author-busy ready
        (diff-haven-thread-ask s "late?")
        (with-current-buffer "*quick-ask*"
          (quick-ask-review-test--type-only "draft")
          (setq mr-x/quick-ask--awaiting (cons "late?" 0))
          (mr-x/quick-ask--thread-sync)
          (should (eq mr-x/quick-ask--phase 'waiting)))
        (diff-haven-thread-cancel-waiting s)
        (with-current-buffer "*quick-ask*"
          (should (eq mr-x/quick-ask--phase 'response))
          (should (equal (mr-x/quick-ask--input-text) "draft")))))))

(ert-deftest quick-ask-failed-turn-outside-a-review-keeps-the-sitting ()
  (with-temp-buffer
    (mr-x/quick-ask-mode)
    (cl-letf (((symbol-function 'mr-x/quick-ask--display-response) #'ignore))
      (mr-x/quick-ask--show-response "why?" "Because.")
      (mr-x/quick-ask--show-response "again?" nil))
    (let ((text (quick-ask-review-test--box)))
      (should (< (string-match "why\\?" text) (string-match "Because" text)
                 (string-match "again\\?" text) (string-match "Failed: no response" text))))
    (should (equal mr-x/quick-ask--response "Because."))
    (should (markerp mr-x/quick-ask--input-start))
    (let ((map (overlay-get mr-x/quick-ask--field-overlay 'local-map)))
      (should (eq (keymap-parent map) mr-x/quick-ask-input-map))
      (should (eq (lookup-key map (kbd "RET")) #'mr-x/quick-ask--submit)))))


;;; Hidden agents start without the multiplexer

(defun review-agent-test--direct-commands (claude codex opencode)
  "The three ACP commands the direct-ACP call shows its thunk, given the configured ones."
  (let ((agent-shell-anthropic-claude-acp-command claude)
        (agent-shell-openai-codex-acp-command codex)
        (agent-shell-opencode-acp-command opencode))
    (funcall #'mr-x/agent-shell-direct-acp-call
             (lambda () (list agent-shell-anthropic-claude-acp-command
                              agent-shell-openai-codex-acp-command
                              agent-shell-opencode-acp-command)))))

(ert-deftest review-agent-start-wrapper-runs-the-thunk-on-direct-acp ()
  "Each configured command loses a leading acp-multiplex; others are left alone."
  (defvar agent-shell-opencode-acp-command)
  ;; Multiplexed: the multiplexer is dropped, OpenCode keeps its absolute path.
  (should (equal '(("claude-agent-acp") ("codex-acp") ("/home/x/opencode" "acp"))
                 (review-agent-test--direct-commands
                  '("acp-multiplex" "claude-agent-acp") '("acp-multiplex" "codex-acp")
                  '("acp-multiplex" "/home/x/opencode" "acp"))))
  ;; No multiplexer on this machine: nothing to drop.
  (should (equal '(("claude-agent-acp") ("codex-acp") ("/home/x/opencode" "acp"))
                 (review-agent-test--direct-commands
                  '("claude-agent-acp") '("codex-acp") '("/home/x/opencode" "acp"))))
  ;; Bound only around the thunk.
  (let ((agent-shell-anthropic-claude-acp-command '("acp-multiplex" "claude-agent-acp")))
    (funcall #'mr-x/agent-shell-direct-acp-call #'ignore)
    (should (equal '("acp-multiplex" "claude-agent-acp") agent-shell-anthropic-claude-acp-command))))

;;; Reference capture inside a review

(defun quick-ask-review-test--load-emacs-org-defuns (&rest names)
  "Evaluate the top-level `defun' of each of NAMES from emacs.org."
  (with-temp-buffer
    (setq-local lexical-binding t)
    (insert-file-contents
     (expand-file-name "../emacs.org" (file-name-directory (or load-file-name buffer-file-name))))
    (dolist (name names)
      (goto-char (point-min))
      (search-forward (format "(defun %s " name))
      (goto-char (match-beginning 0))
      (eval (read (current-buffer)) t))))

(quick-ask-review-test--load-emacs-org-defuns
 'mr-x/agent-shell-direct-command
 'mr-x/agent-shell-direct-acp-call
 'mr-x/review-capture-target
 'mr-x/agent-shell-refs-capture-and-go
 'mr-x/agent-shell-refs-capture-pick-and-go)

(defmacro quick-ask-review-test--with-review-buffer (var session &rest body)
  "Run BODY in a temp buffer with VAR (pane or panel) bound to the live SESSION.
Records the calls to attach, focus and the pickers in `calls'."
  (declare (indent 2))
  `(let ((calls nil)
         (diff-haven-session--current ,session)
         (agent-shell-refs-capture-target-functions '(mr-x/review-capture-target)))
     (cl-letf (((symbol-function 'diff-haven-thread-view-attach)
                (lambda () (push 'attach calls)))
               ((symbol-function 'diff-haven-thread-view-focus)
                (lambda () (push 'focus calls)))
               ((symbol-function 'major-pane-pick-buffer)
                (lambda (&rest _) (push 'picker calls)))
               ((symbol-function 'agent-shell-refs--find-shell-buffer)
                (lambda () (push 'find-chat calls) nil)))
       (with-temp-buffer
         (setq-local ,var 'review-session)
         ,@body))))

;; Closest: review-capture-in-a-pane-attaches-to-the-review-thread.
;; An answer is a quote inside this prompt, never a source line or
;; a reason to send the selection to a separate agent-shell.
(ert-deftest review-capture-quotes-the-selected-answer-in-its-own-prompt ()
  (quick-ask-review-test--in-review s
    (mr-x/quick-ask)
    (with-current-buffer "*quick-ask*" (quick-ask-review-test--type "why?"))
    (quick-ask-review-test--chunk "First line.\nSecond line.")
    (quick-ask-review-test--done 'ok)
    (let* ((chat (diff-haven-thread-view--buffer-for s))
           (box (get-buffer "*quick-ask*"))
           (transient-mark-mode t))
      (dolist (target (list box chat))
        (with-current-buffer target
          (let ((quick (eq target box)))
            (goto-char (if quick mr-x/quick-ask--input-start (point-max)))
            (insert "Draft")
            (goto-char (point-min))
            (search-forward "First line.")
            (push-mark (match-beginning 0) t t)
            (search-forward "Second line.")
            (cl-letf (((symbol-function 'agent-shell-refs--find-shell-buffer)
                       (lambda () (ert-fail "Capture escaped the current conversation"))))
              (mr-x/agent-shell-refs-capture-and-go))
            (insert "Explain.")
            (let ((text (if quick (mr-x/quick-ask--input-text) (diff-haven-thread-view--input))))
              (should (string-prefix-p "Draft\nRef " text))
              (should (string-match-p "> First line.\n> Second line." text))
              (should (string-suffix-p "Explain." text))
              (should (stringp (quick-ask-review-test--chip "Ref ")))
              (should (stringp (quick-ask-review-test--chip "[ref ")))
              (when quick
                (setq mr-x/quick-ask--typed text)
                (mr-x/quick-ask--draw-exchanges mr-x/quick-ask--exchanges)
                (should (stringp (quick-ask-review-test--chip "[ref ")))
                (mr-x/quick-ask-clear-prompt)
                (should-not (mr-x/quick-ask--input-text)))))))
      (with-current-buffer chat
        (diff-haven-thread-view-send)
        (should (string-match-p "> Second line." (plist-get (nth 2 (diff-haven-thread-entries s)) :text)))
        (should (stringp (quick-ask-review-test--chip "[ref ")))))))

;; The capture routing test below stubs attachment.  Exercise actual
;; rendering here, including the transition from pending to sent.
(ert-deftest review-chat-preserves-reference-chips-across-send ()
  (quick-ask-review-test--in-review s
    (let* ((chips '((:path "src/a.el" :start 3 :end 4 :side new :text "source")
                    (:path "src/b.el" :start 2 :end 2 :side old :text "old")))
           (chat (diff-haven-thread-view--buffer-for s)))
      (with-current-buffer chat
        (setq diff-haven-thread-view--chips chips)
        (diff-haven-thread-view--redraw s)
        (let ((first (quick-ask-review-test--chip "[a.el 3-4]"))
              (second (quick-ask-review-test--chip "[b.el 2]")))
          (should (string-match-p "1 · a.el:3-4" first))
          (should (string-match-p "2 · b.el:2" second))
          (goto-char (point-max))
          (insert "why?")
          (should (equal (diff-haven-thread-view--input) "why?"))
          (diff-haven-thread-view-send)
          (should-not diff-haven-thread-view--chips)
          (should (equal-including-properties first (quick-ask-review-test--chip "[a.el 3-4]")))
          (should (equal-including-properties second (quick-ask-review-test--chip "[b.el 2]"))))))))

(ert-deftest review-capture-in-a-pane-attaches-to-the-review-thread ()
  "The three capture commands attach in a pane; only the go ones focus; no picker."
  (quick-ask-review-test--with-review-buffer diff-haven-pane--session 'review-session
    (mr-x/agent-shell-refs-capture-and-go)
    (should (equal '(focus attach) calls))
    (setq calls nil)
    (mr-x/agent-shell-refs-capture-pick-and-go)
    (should (equal '(focus attach) calls))
    (setq calls nil)
    (agent-shell-refs-capture)
    (should (equal '(attach) calls))))

(ert-deftest review-capture-in-the-panel-has-nothing-to-attach ()
  "The panel has no code selection: go commands show the chat, plain capture refuses."
  (quick-ask-review-test--with-review-buffer diff-haven-panel--session 'review-session
    (mr-x/agent-shell-refs-capture-and-go)
    (mr-x/agent-shell-refs-capture-pick-and-go)
    (should (equal '(focus focus) calls))
    (setq calls nil)
    (should-error (agent-shell-refs-capture) :type 'user-error)
    (should-not calls)))

(ert-deftest review-capture-outside-a-review-behaves-as-before ()
  "A stale pane buffer (its session is not the live one) falls through to the normal path."
  (quick-ask-review-test--with-review-buffer diff-haven-pane--session 'other-session
    (should-error (mr-x/agent-shell-refs-capture-and-go) :type 'user-error)
    (should-error (mr-x/agent-shell-refs-capture-pick-and-go) :type 'user-error)
    (should-error (agent-shell-refs-capture) :type 'user-error)
    (should-not (memq 'attach calls))
    (should-not (memq 'focus calls))))

(provide 'quick-ask-review-test)
;;; quick-ask-review-test.el ends here
