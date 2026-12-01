;;; diff-haven-comment-test.el --- Draft comments in a review -*- lexical-binding: t; -*-
(require 'ert)
(require 'diff-haven-comment)

(defvar diff-haven-comment-test--spec
  '(("a.el" "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n" "1\n2\nTHREE\n4\n5\n6\n7\n8\n9\n10\n11\nTWELVE\n")
    ("b.el" "x\ny\n" "x\nY\n")
    ("c.el" "p\nq\n" "p\nq\nr\n"))
  "Files as (PATH OLD NEW).  a.el changes lines 3 and 12, its last.")

(defun diff-haven-comment-test--source (&optional kind)
  (let ((spec diff-haven-comment-test--spec))
    (make-diff-haven-source
     :name "fake" :title "Fake" :range-label "x -> y"
     :recipe (append (list :kind (or kind 'fake) :id "comment")
                     ;; A git-range key is made from its directory.
                     (and kind (list :directory temporary-file-directory)))
     :files (lambda () (mapcar (lambda (s) (list :path (car s) :old-path (car s) :kind 'modified)) spec))
     :text (lambda (file side cb)
             (let ((s (assoc (plist-get file :path) spec)))
               (funcall cb (if (eq side 'old) (nth 1 s) (nth 2 s)))))
     :origin (lambda (file start _end) (list :label (format "%s:%d" (plist-get file :path) start))))))

(defmacro diff-haven-comment-test--with (var &rest body)
  "Run BODY with VAR a live session on the fake source, all files loaded."
  (declare (indent 1))
  `(let ((diff-haven-store-directory (file-name-as-directory (make-temp-file "diff-haven-comment" t)))
         (diff-haven-store--memory (make-hash-table :test #'equal))
         (diff-haven-comment--carried (make-hash-table :test #'equal))
         (diff-haven-comment-compose-styles '((test ignore ignore)))
         (diff-haven-comment-compose-style 'test))
     (save-window-excursion
       (let ((,var (diff-haven-session-start (diff-haven-comment-test--source))))
         (dotimes (i (length (diff-haven-session-files ,var)))
           (diff-haven-session-load ,var i #'ignore))
         (unwind-protect (progn ,@body)
           (when (get-buffer "*review-comment*") (kill-buffer "*review-comment*"))
           (when diff-haven-session--current (diff-haven-session-quit))
           (delete-directory diff-haven-store-directory t))))))

(defun diff-haven-comment-test--file (session path)
  (seq-find (lambda (f) (equal (plist-get f :path) path)) (diff-haven-session-files session)))

(ert-deftest diff-haven-comment-rows-by-side-line ()
  (diff-haven-comment-test--with s
    (let ((a (diff-haven-comment-test--file s "a.el")) (c (diff-haven-comment-test--file s "c.el")))
      (should (equal (diff-haven-comment--rows a 'new 3 3) '(2)))
      (should (equal (diff-haven-comment--rows a 'old 10 12) '(9 10 11)))
      ;; c.el line 3 exists only on the new side.
      (should (equal (diff-haven-comment--rows c 'new 3 3) '(2)))
      (should-not (diff-haven-comment--rows c 'old 3 3)))))

(ert-deftest diff-haven-comment-hunk-rule ()
  (diff-haven-comment-test--with s
    (let ((a (diff-haven-comment-test--file s "a.el")))
      ;; Hunks sit on rows 2 and 11; three rows of context on each side count.
      (should (diff-haven-comment--commentable-p a '(2)))
      (should (diff-haven-comment--commentable-p a '(0)))
      (should (diff-haven-comment--commentable-p a '(5)))
      (should-not (diff-haven-comment--commentable-p a '(6)))
      (should-not (diff-haven-comment--commentable-p a '(7)))
      (should (diff-haven-comment--commentable-p a '(8)))
      (should (diff-haven-comment--commentable-p a '(9 10 11)))
      ;; A range must stay inside one hunk's window, and no rows is no place.
      (should-not (diff-haven-comment--commentable-p a '(5 6 7 8)))
      (should-not (diff-haven-comment--commentable-p a nil)))))

(ert-deftest diff-haven-comment-line-text-and-labels ()
  (diff-haven-comment-test--with s
    (let ((a (diff-haven-comment-test--file s "a.el")))
      (should (equal (diff-haven-comment--line-text a 'new 3) "THREE"))
      (should (equal (diff-haven-comment--line-text a 'old 3) "3"))
      (should (equal (diff-haven-comment--where '(:line 12)) "line 12"))
      (should (equal (diff-haven-comment--where '(:line 12 :start-line 10)) "lines 10-12"))
      (should (equal (diff-haven-comment--label '(:path "a.el" :side new :line 12 :start-line 10))
                     "a.el:10-12 (new)")))))

(ert-deftest diff-haven-comment-reanchor-follows-the-text ()
  (diff-haven-comment-test--with s
    (let* ((a (diff-haven-comment-test--file s "a.el"))
           (moved (diff-haven-comment--reanchor
                   '(:id 1 :path "a.el" :side new :line 5 :start-line nil :text "THREE" :body "b" :pending t) a))
           (range (diff-haven-comment--reanchor
                   '(:id 2 :path "a.el" :side new :line 9 :start-line 8 :text "TWELVE" :body "b" :pending t) a))
           (gone (diff-haven-comment--reanchor
                  '(:id 3 :path "a.el" :side new :line 3 :start-line nil :text "no such line" :body "b" :pending t) a))
           (off-hunk (diff-haven-comment--reanchor
                      '(:id 4 :path "a.el" :side new :line 2 :start-line nil :text "7" :body "b" :pending t) a)))
      (should (= (plist-get moved :line) 3))
      (should-not (plist-get moved :pending))
      (should-not (plist-get moved :outdated))
      ;; A range keeps its length: 8-9 becomes 11-12.
      (should (= (plist-get range :line) 12))
      (should (= (plist-get range :start-line) 11))
      (should (plist-get gone :outdated))
      (should (= (plist-get gone :line) 3))
      ;; Line 7 still exists but is outside every hunk now: not postable.
      (should (plist-get off-hunk :outdated))
      (should-not (plist-get off-hunk :pending)))))

(defun diff-haven-comment-test--at (session side line)
  "Make SIDE's pane of SESSION current with point on source LINE."
  (let* ((buffer (if (eq side 'old) (diff-haven-session-old-buffer session)
                   (diff-haven-session-new-buffer session)))
         (row (car (diff-haven-comment--rows (diff-haven-session-file session) side line line))))
    (set-buffer buffer)
    (deactivate-mark)
    (goto-char (diff-haven-session--source-position buffer row))))

(defun diff-haven-comment-test--write (text)
  "Type TEXT into the open compose buffer and save it."
  (with-current-buffer "*review-comment*"
    (insert text)
    (diff-haven-comment-compose-finish)))

(defun diff-haven-comment-test--pane-lines (session side)
  (with-current-buffer (if (eq side 'old) (diff-haven-session-old-buffer session)
                         (diff-haven-session-new-buffer session))
    (split-string (buffer-substring-no-properties (point-min) (point-max)) "\n")))

(ert-deftest diff-haven-comment-c-writes-a-draft-and-shows-its-card ()
  (diff-haven-comment-test--with s
    (diff-haven-comment-test--at s 'new 3)
    (diff-haven-comment-dwim)
    (should (get-buffer "*review-comment*"))
    (diff-haven-comment-test--write "Why THREE?")
    (should-not (get-buffer "*review-comment*"))
    (let ((draft (car (diff-haven-session-comments s))))
      (should (equal (diff-haven-comment--without draft :id)
                     '(:path "a.el" :side new :line 3 :start-line nil :text "THREE" :body "Why THREE?")))
      (should (= (plist-get draft :id) 1)))
    (let* ((new (diff-haven-comment-test--pane-lines s 'new))
           (old (diff-haven-comment-test--pane-lines s 'old))
           (three (cl-position-if (lambda (l) (string-match-p "THREE" l)) new))
           (card (cl-position-if (lambda (l) (string-match-p "Why THREE\\?" l)) new)))
      ;; The card is under its line and the panes stay level.
      (should (> card three))
      (should (< card (cl-position-if (lambda (l) (string-match-p "^ *4 " l)) new)))
      (should (string-match-p "DRAFT" (nth (1- card) new)))
      (should (= (length old) (length new))))))

(ert-deftest diff-haven-comment-on-the-last-line-shows-under-it ()
  (diff-haven-comment-test--with s
    (diff-haven-comment-test--at s 'new 12)
    (diff-haven-comment-dwim)
    (diff-haven-comment-test--write "End of file.")
    (let* ((new (diff-haven-comment-test--pane-lines s 'new))
           (twelve (cl-position-if (lambda (l) (string-match-p "TWELVE" l)) new))
           (card (cl-position-if (lambda (l) (string-match-p "End of file\\." l)) new)))
      (should card)
      (should (> card twelve)))))

(ert-deftest diff-haven-comment-selection-makes-a-range-on-one-side ()
  (diff-haven-comment-test--with s
    (diff-haven-comment-test--at s 'old 10)
    (let ((begin (point))
          (end (progn (diff-haven-comment-test--at s 'old 12) (line-end-position))))
      (set-mark begin) (goto-char end) (activate-mark)
      (let ((transient-mark-mode t)) (diff-haven-comment-dwim)))
    (diff-haven-comment-test--write "These three.")
    (let ((draft (car (diff-haven-session-comments s))))
      (should (eq (plist-get draft :side) 'old))
      (should (= (plist-get draft :start-line) 10))
      (should (= (plist-get draft :line) 12))
      (should (equal (plist-get draft :text) "12")))))

(ert-deftest diff-haven-comment-refuses-where-it-cannot-be-posted ()
  (diff-haven-comment-test--with s
    ;; Line 7 is outside every hunk and its context.
    (diff-haven-comment-test--at s 'new 7)
    (should (equal (cadr (should-error (diff-haven-comment-dwim) :type 'user-error))
                   "Comment on a changed line or its context"))
    ;; c.el's added line 3 has no old side.
    (diff-haven-session-show 2)
    (set-buffer (diff-haven-session-old-buffer s))
    (goto-char (diff-haven-session--source-position (current-buffer) 2))
    (should-error (diff-haven-comment-dwim) :type 'user-error)
    (should-not (diff-haven-session-comments s))
    (should-not (get-buffer "*review-comment*"))))

(ert-deftest diff-haven-comment-refuses-a-git-range ()
  (diff-haven-comment-test--with _s
    (let ((s (diff-haven-session-start (diff-haven-comment-test--source 'git-range))))
      (diff-haven-session-load s 0 #'ignore)
      (diff-haven-comment-test--at s 'new 3)
      (should (equal (cadr (should-error (diff-haven-comment-dwim) :type 'user-error))
                     "This review is a git range, not a PR")))))

(ert-deftest diff-haven-comment-empty-body-and-cancel-leave-nothing ()
  (diff-haven-comment-test--with s
    (diff-haven-comment-test--at s 'new 3)
    (diff-haven-comment-dwim)
    (diff-haven-comment-test--write "   \n ")
    (should-not (diff-haven-session-comments s))
    (should-not (get-buffer "*review-comment*"))
    (diff-haven-comment-test--at s 'new 3)
    (diff-haven-comment-dwim)
    (with-current-buffer "*review-comment*" (insert "half") (diff-haven-comment-compose-cancel))
    (should-not (diff-haven-session-comments s))
    (should-not (get-buffer "*review-comment*"))))

(ert-deftest diff-haven-comment-c-on-a-card-edits-and-D-deletes ()
  (diff-haven-comment-test--with s
    (diff-haven-comment-test--at s 'new 3)
    (diff-haven-comment-dwim)
    (diff-haven-comment-test--write "First.")
    (set-buffer (diff-haven-session-new-buffer s))
    (goto-char (point-min))
    (search-forward "First.")
    (should (equal (plist-get (diff-haven-comment--draft-at s (point)) :body) "First."))
    (diff-haven-comment-dwim)
    (with-current-buffer "*review-comment*"
      (should (equal (buffer-string) "First."))
      (erase-buffer))
    (diff-haven-comment-test--write "Second.")
    (should (= (length (diff-haven-session-comments s)) 1))
    (should (equal (plist-get (car (diff-haven-session-comments s)) :body) "Second."))
    (set-buffer (diff-haven-session-new-buffer s))
    (goto-char (point-min))
    (search-forward "Second.")
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) nil)))
      (diff-haven-comment-delete)
      (should (= (length (diff-haven-session-comments s)) 1)))
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
      (diff-haven-comment-delete))
    (should-not (diff-haven-session-comments s))
    (should-not (cl-some (lambda (l) (string-match-p "Second\\." l))
                         (diff-haven-comment-test--pane-lines s 'new)))
    ;; D away from a card says so.
    (diff-haven-comment-test--at s 'new 3)
    (should-error (diff-haven-comment-delete) :type 'user-error)))

(ert-deftest diff-haven-comment-card-keeps-every-word ()
  (let* ((body "Première ligne — naïve.\n\nSecond paragraph with a long sentence that has to wrap because it is far wider than the narrow card this test asks for.")
         (card (substring-no-properties
                (diff-haven-comment--card (list :id 7 :path "a.el" :side 'new :line 3 :body body) 50))))
    (dolist (word (split-string body "[ \n]+" t))
      (should (string-match-p (regexp-quote word) card)))
    (should (string-match-p "DRAFT" card))
    (should (string-match-p "line 3" card))))

(ert-deftest diff-haven-comment-only-one-compose-at-a-time ()
  (diff-haven-comment-test--with s
    ;; A compose that is on screen: a second c is refused.  (One that
    ;; lost its window is brought back instead; see the test below.)
    (let ((diff-haven-comment-compose-styles
           (list (list 'shown (lambda (buffer &rest _) (display-buffer buffer '((display-buffer-at-bottom))))
                       #'diff-haven-comment--hide-window)))
          (diff-haven-comment-compose-style 'shown))
      (diff-haven-comment-test--at s 'new 3)
      (diff-haven-comment-dwim)
      (should (get-buffer-window "*review-comment*" t))
      (diff-haven-comment-test--at s 'new 4)
      (should-error (diff-haven-comment-dwim) :type 'user-error))
    ;; A quit while composing closes the buffer and raises nothing.
    (let ((diff-haven-session--pausing t)) (diff-haven-session-quit))
    (should-not (get-buffer "*review-comment*"))))

(ert-deftest diff-haven-comment-quit-asks-about-unsent-drafts ()
  (diff-haven-comment-test--with s
    (diff-haven-comment-test--at s 'new 3)
    (diff-haven-comment-dwim)
    (diff-haven-comment-test--write "Keep me.")
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) nil)))
      (should-error (diff-haven-session-quit t) :type 'user-error))
    (should (eq diff-haven-session--current s))
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
      (diff-haven-session-quit t))
    (should-not diff-haven-session--current)))

(ert-deftest diff-haven-comment-window-style-splits-under-the-pane ()
  (diff-haven-comment-test--with s
    (let* ((diff-haven-comment-compose-styles
            '((window diff-haven-comment--show-window diff-haven-comment--hide-window)))
           (diff-haven-comment-compose-style 'window)
           (pane (get-buffer-window (diff-haven-session-new-buffer s))))
      (when pane
        (select-window pane)
        (diff-haven-comment-test--at s 'new 3)
        (diff-haven-comment-dwim)
        (should (eq (window-buffer (selected-window)) (get-buffer "*review-comment*")))
        (with-current-buffer "*review-comment*"
          ;; One style installed: the toggle says so and changes nothing.
          (diff-haven-comment-compose-toggle-style)
          (should (eq (plist-get diff-haven-comment--compose :style) 'window))
          (insert "From the window.")
          (diff-haven-comment-compose-finish))
        (should-not (get-buffer-window "*review-comment*"))
        (should (= (length (diff-haven-session-comments s)) 1))))))

(ert-deftest diff-haven-comment-drafts-follow-their-lines-across-a-refresh ()
  (diff-haven-comment-test--with s
    (diff-haven-comment-test--at s 'new 3)
    (diff-haven-comment-dwim)
    (diff-haven-comment-test--write "On THREE.")
    (diff-haven-comment-test--at s 'new 12)
    (diff-haven-comment-dwim)
    (diff-haven-comment-test--write "On TWELVE.")
    ;; A refresh quits as a pause and starts the review again from its
    ;; source, which has moved: one line was added on top, TWELVE is gone.
    (let ((diff-haven-session--pausing t)) (diff-haven-session-quit))
    (let* ((diff-haven-comment-test--spec
            '(("a.el" "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n" "0\n1\n2\nTHREE\n4\n5\n6\n7\n8\n9\n10\n11\n12\n")
              ("b.el" "x\ny\n" "x\nY\n")))
           (fresh (diff-haven-session-start (diff-haven-comment-test--source))))
      (diff-haven-session-load fresh 0 #'ignore)
      (diff-haven-session--ensure-layout fresh)
      (let ((three (seq-find (lambda (d) (equal (plist-get d :body) "On THREE."))
                             (diff-haven-session-comments fresh)))
            (twelve (seq-find (lambda (d) (equal (plist-get d :body) "On TWELVE."))
                              (diff-haven-session-comments fresh))))
        (should (= (plist-get three :line) 4))
        (should-not (plist-get three :pending))
        (should-not (plist-get three :outdated))
        (should (plist-get twelve :outdated))
        (should (cl-some (lambda (l) (string-match-p "OUTDATED" l))
                         (diff-haven-comment-test--pane-lines fresh 'new)))))))

(ert-deftest diff-haven-comment-drafts-survive-an-unasked-quit ()
  ;; The frame closed by the window manager: nobody was asked.
  (diff-haven-comment-test--with s
    (diff-haven-comment-test--at s 'new 3)
    (diff-haven-comment-dwim)
    (diff-haven-comment-test--write "Do not lose me.")
    (diff-haven-session-quit)
    (let ((again (diff-haven-session-start (diff-haven-comment-test--source))))
      (diff-haven-session-load again 0 #'ignore)
      (diff-haven-session--ensure-layout again)
      (should (equal (mapcar (lambda (d) (plist-get d :body)) (diff-haven-session-comments again))
                     '("Do not lose me."))))))

(ert-deftest diff-haven-comment-discarded-drafts-do-not-come-back ()
  (diff-haven-comment-test--with s
    (diff-haven-comment-test--at s 'new 3)
    (diff-haven-comment-dwim)
    (diff-haven-comment-test--write "Discard me.")
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
      (diff-haven-session-quit t))
    (let ((again (diff-haven-session-start (diff-haven-comment-test--source))))
      (should-not (diff-haven-session-comments again)))))

(ert-deftest diff-haven-comment-settle-all-marks-drafts-of-missing-files-outdated ()
  (diff-haven-comment-test--with s
    (setf (diff-haven-session-comments s)
          '((:id 1 :path "gone.el" :side new :line 1 :start-line nil :text "x" :body "b" :pending t)
            (:id 2 :path "b.el" :side new :line 2 :start-line nil :text "Y" :body "b" :pending t)))
    (let (called)
      (diff-haven-comment--settle-all s (lambda () (setq called t)))
      (should called))
    (let ((gone (car (diff-haven-session-comments s))) (b (cadr (diff-haven-session-comments s))))
      (should (plist-get gone :outdated))
      (should-not (plist-get gone :pending))
      (should-not (plist-get b :outdated))
      (should-not (plist-get b :pending)))))

(defmacro diff-haven-comment-test--with-drafts (var &rest body)
  "Like `diff-haven-comment-test--with', with one draft on a.el line 3 and one outdated."
  (declare (indent 1))
  `(diff-haven-comment-test--with ,var
     (setf (diff-haven-session-comments ,var)
           (list (list :id 1 :path "a.el" :side 'new :line 3 :start-line nil :text "THREE" :body "Why?")
                 (list :id 2 :path "a.el" :side 'old :line 9 :start-line nil :text "nine" :body "Old note."
                       :outdated t)))
     ,@body))

(ert-deftest diff-haven-comment-submit-posts-one-review-and-clears-the-drafts ()
  (diff-haven-comment-test--with-drafts s
    (let* (call
           (diff-haven-comment-submit-function
            (lambda (session verdict summary drafts success _failure)
              (setq call (list session verdict summary drafts))
              (funcall success))))
      (diff-haven-comment-submit s 'request-changes)
      (with-current-buffer "*review-comment*"
        (should (string-match-p "Request changes with 1 line comment" (format "%s" header-line-format)))
        (insert "Please fix.")
        (diff-haven-comment-compose-finish))
      (should (eq (nth 0 call) s))
      (should (eq (nth 1 call) 'request-changes))
      ;; The outdated draft rides in the summary, quoted with its place.
      (should (string-prefix-p "Please fix." (nth 2 call)))
      (should (string-match-p "a\\.el:9" (nth 2 call)))
      (should (string-match-p "Old note\\." (nth 2 call)))
      (should (equal (mapcar (lambda (d) (plist-get d :id)) (nth 3 call)) '(1)))
      (should-not (diff-haven-session-comments s))
      (should-not (get-buffer "*review-comment*")))))

(ert-deftest diff-haven-comment-failed-post-keeps-drafts-and-summary ()
  (diff-haven-comment-test--with-drafts s
    (let ((diff-haven-comment-submit-function
           (lambda (_session _verdict _summary _drafts _success failure)
             (funcall failure "422 line is not part of the diff"))))
      (diff-haven-comment-submit s 'comment)
      (with-current-buffer "*review-comment*"
        (insert "My summary.")
        (diff-haven-comment-compose-finish))
      (should (= (length (diff-haven-session-comments s)) 2))
      (with-current-buffer "*review-comment*"
        (should (equal (buffer-string) "My summary."))
        (should-not buffer-read-only)
        (should-not (plist-get diff-haven-comment--compose :posting))))))

(ert-deftest diff-haven-comment-post-in-flight-cannot-be-sent-twice ()
  (diff-haven-comment-test--with-drafts s
    (let* ((calls 0) finish
           (diff-haven-comment-submit-function
            (lambda (_session _verdict _summary _drafts success _failure)
              (cl-incf calls) (setq finish success))))
      (diff-haven-comment-submit s 'comment)
      (with-current-buffer "*review-comment*"
        (diff-haven-comment-compose-finish)
        (should buffer-read-only)
        (should-error (diff-haven-comment-compose-finish) :type 'user-error)
        (should-error (diff-haven-comment-compose-cancel) :type 'user-error))
      (should (= calls 1))
      (funcall finish)
      (should-not (get-buffer "*review-comment*")))))

(ert-deftest diff-haven-comment-submit-rules ()
  (diff-haven-comment-test--with-drafts s
    (let ((diff-haven-comment-submit-function nil))
      (should-error (diff-haven-comment-submit s 'comment) :type 'user-error))
    (let* (sent
           (diff-haven-comment-submit-function
            (lambda (_s _v summary _d success _f) (setq sent summary) (funcall success))))
      ;; Request changes needs a summary; the compose stays open for it.
      (diff-haven-comment-submit s 'request-changes)
      (with-current-buffer "*review-comment*"
        (should-error (diff-haven-comment-compose-finish) :type 'user-error))
      (should (get-buffer "*review-comment*"))
      (should-not sent)
      (with-current-buffer "*review-comment*" (diff-haven-comment-compose-cancel))
      ;; A comment verdict may have none.
      (diff-haven-comment-submit s 'comment)
      (with-current-buffer "*review-comment*" (diff-haven-comment-compose-finish))
      (should (stringp sent))
      (should-not (diff-haven-session-comments s)))
    ;; Nothing to send.
    (let ((diff-haven-comment-submit-function #'ignore))
      (should-error (diff-haven-comment-submit s 'comment) :type 'user-error))))

(ert-deftest diff-haven-comment-compose-closes-despite-a-kill-buffer-query ()
  ;; perspective.el's `persp-maybe-kill-buffer' refuses to kill a buffer
  ;; shared with another frame's perspective; the compose buffer must go
  ;; all the same, or every later `c' is refused as "finish the open one".
  (diff-haven-comment-test--with s
    (let ((kill-buffer-query-functions (list (lambda () nil))))
      (diff-haven-comment-test--at s 'new 3)
      (diff-haven-comment-dwim)
      (diff-haven-comment-test--write "Saved.")
      (should-not (get-buffer "*review-comment*"))
      (should (= (length (diff-haven-session-comments s)) 1))
      (diff-haven-comment-test--at s 'new 4)
      (diff-haven-comment-dwim)
      (should (get-buffer "*review-comment*"))
      (with-current-buffer "*review-comment*" (diff-haven-comment-compose-cancel))
      (should-not (get-buffer "*review-comment*")))))

(ert-deftest diff-haven-comment-drafts-of-an-unasked-quit-survive-a-restart ()
  ;; The frame is closed by the window manager, then Emacs restarts: the
  ;; in-memory carry is gone, so the saved record must still hold them.
  (diff-haven-comment-test--with s
    (diff-haven-comment-test--at s 'new 3)
    (diff-haven-comment-dwim)
    (diff-haven-comment-test--write "Across a restart.")
    (let ((key (diff-haven-source-key (diff-haven-source-recipe (diff-haven-session-source s)))))
      (diff-haven-session-quit)
      (clrhash diff-haven-comment--carried)
      (clrhash diff-haven-store--memory)
      (let ((record (diff-haven-store-load key)))
        (should record)
        (should (equal (mapcar (lambda (d) (plist-get d :body)) (plist-get record :comments))
                       '("Across a restart.")))))))

(ert-deftest diff-haven-comment-discarded-drafts-leave-no-record ()
  (diff-haven-comment-test--with s
    (diff-haven-comment-test--at s 'new 3)
    (diff-haven-comment-dwim)
    (diff-haven-comment-test--write "Discard me.")
    (let ((key (diff-haven-source-key (diff-haven-source-recipe (diff-haven-session-source s)))))
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
        (diff-haven-session-quit t))
      (clrhash diff-haven-store--memory)
      (should-not (diff-haven-store-load key)))))

(ert-deftest diff-haven-comment-provider-error-leaves-the-compose-usable ()
  ;; A provider that signals instead of calling back must not leave the
  ;; compose read-only and "posting" for ever.
  (diff-haven-comment-test--with-drafts s
    (let ((diff-haven-comment-submit-function
           (lambda (&rest _) (error "No token for this host"))))
      (diff-haven-comment-submit s 'comment)
      (with-current-buffer "*review-comment*"
        (insert "Summary.")
        (diff-haven-comment-compose-finish)
        (should-not buffer-read-only)
        (should-not (plist-get diff-haven-comment--compose :posting))
        (should (equal (buffer-string) "Summary.")))
      (should (= (length (diff-haven-session-comments s)) 2)))))

(ert-deftest diff-haven-comment-success-after-the-review-closed-clears-the-carried-drafts ()
  ;; The review frame is closed while the post is in flight.  Its drafts
  ;; were carried; once posted they must not come back to be sent twice.
  (diff-haven-comment-test--with-drafts s
    (let* (finish
           (key (diff-haven-source-key (diff-haven-source-recipe (diff-haven-session-source s))))
           (diff-haven-comment-submit-function
            (lambda (_s _v _summary _d success _f) (setq finish success))))
      (diff-haven-comment-submit s 'comment)
      (with-current-buffer "*review-comment*" (diff-haven-comment-compose-finish))
      (diff-haven-session-quit)
      (should (gethash key diff-haven-comment--carried))
      (funcall finish)
      (should-not (gethash key diff-haven-comment--carried))
      (clrhash diff-haven-store--memory)
      (should-not (plist-get (diff-haven-store-load key) :comments))
      (let ((again (diff-haven-session-start (diff-haven-comment-test--source))))
        (should-not (diff-haven-session-comments again))))))

(ert-deftest diff-haven-comment-close-leaves-the-compose-window-before-hiding ()
  ;; The box is a child frame with keyboard focus.  Deleting it while it
  ;; is selected aborted the kill and left the buffer behind, so the
  ;; close must move the selection to the pane first.
  (diff-haven-comment-test--with s
    (let* (hidden-from
           (diff-haven-comment-compose-styles
            (list (list 'probe
                        (lambda (buffer _window _position)
                          (select-window (display-buffer buffer '((display-buffer-at-bottom)))))
                        (lambda (buffer)
                          (setq hidden-from (window-buffer (selected-window)))
                          (diff-haven-comment--hide-window buffer)))))
           (diff-haven-comment-compose-style 'probe)
           (pane (get-buffer-window (diff-haven-session-new-buffer s))))
      (when pane
        (select-window pane)
        (diff-haven-comment-test--at s 'new 3)
        (diff-haven-comment-dwim)
        (should (eq (window-buffer (selected-window)) (get-buffer "*review-comment*")))
        (diff-haven-comment-test--write "Leave first.")
        (should-not (eq hidden-from (get-buffer "*review-comment*")))
        (should-not (get-buffer "*review-comment*"))
        (should (= (length (diff-haven-session-comments s)) 1))))))

(ert-deftest diff-haven-comment-c-brings-back-a-compose-that-lost-its-window ()
  ;; If the box vanishes (its frame deleted by something else), `c' shows
  ;; the compose again with its text instead of refusing for ever.
  (diff-haven-comment-test--with s
    (let* ((shown 0)
           (diff-haven-comment-compose-styles
            (list (list 'probe (lambda (&rest _) (cl-incf shown)) #'ignore)))
           (diff-haven-comment-compose-style 'probe))
      (diff-haven-comment-test--at s 'new 3)
      (diff-haven-comment-dwim)
      (with-current-buffer "*review-comment*" (insert "half typed"))
      (should (= shown 1))
      ;; No window shows it: a second c re-shows it rather than erroring.
      (diff-haven-comment-test--at s 'new 4)
      (diff-haven-comment-dwim)
      (should (= shown 2))
      (should (equal (with-current-buffer "*review-comment*" (buffer-string)) "half typed"))
      (should-not (diff-haven-session-comments s)))))

(provide 'diff-haven-comment-test)
;;; diff-haven-comment-test.el ends here
