;;; diff-haven-store-test.el --- Pause, resume and the saved record -*- lexical-binding: t; -*-
(require 'ert)
(require 'diff-haven-store)

(defconst diff-haven-store-test--spec
  '(("a.el" modified "(defun a ()\n  1)\n" "(defun a ()\n  2)\n")
    ("b.el" modified "x\ny\nz\n" "x\nY\nz\nw\n")
    ("c.el" modified "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n" "1\nTWO\n3\n4\n5\n6\n7\n8\nNINE\n10\n")))

(defun diff-haven-store-test--source (id)
  (let ((spec diff-haven-store-test--spec))
    (make-diff-haven-source
     :name "fake" :title "Fake" :range-label "x -> y" :recipe (list :kind 'fake :id id)
     :files (lambda () (mapcar (lambda (s) (list :path (nth 0 s) :old-path (nth 0 s) :kind (nth 1 s))) spec))
     :text (lambda (file side cb)
             (let ((s (seq-find (lambda (x) (equal (car x) (plist-get file :path))) spec)))
               (funcall cb (if (eq side 'old) (nth 2 s) (nth 3 s)))))
     :origin (lambda (file start _end) (list :label (format "%s:%d" (plist-get file :path) start))))))

(defmacro diff-haven-store-test--env (&rest body)
  `(let ((diff-haven-store-directory (file-name-as-directory (make-temp-file "diff-haven-store" t)))
         (diff-haven-store--memory (make-hash-table :test #'equal)))
     (unwind-protect (save-window-excursion ,@body)
       (when diff-haven-session--current (diff-haven-session-quit))
       (delete-directory diff-haven-store-directory t))))

(ert-deftest diff-haven-store-record-round-trips-through-disk ()
  (diff-haven-store-test--env
   (let ((s (diff-haven-session-start (diff-haven-store-test--source "r1"))))
     (diff-haven-session-show 1 0)
     (diff-haven-session-toggle-viewed)
     (let* ((record (diff-haven-store-save s))
            (_ (clrhash diff-haven-store--memory))
            (loaded (diff-haven-store-load (plist-get record :key))))
       (should (equal (plist-get loaded :current-path) "b.el"))
       (should (equal (plist-get loaded :viewed) '("b.el")))
       (should (equal (plist-get (nth 1 (plist-get loaded :files)) :new-text) "x\nY\nz\nw\n"))
       (should (equal (plist-get loaded :key) "(:kind fake :id \"r1\")"))))))

(ert-deftest diff-haven-store-pause-and-resume-from-disk ()
  (diff-haven-store-test--env
   (let ((s (diff-haven-session-start (diff-haven-store-test--source "r2"))))
     (diff-haven-panel-open s)
     (diff-haven-session-show 1 0)
     (diff-haven-session-toggle-viewed)
     (diff-haven-session-pause)
     (should-not diff-haven-session--current)
     (clrhash diff-haven-store--memory)
     (let ((r (diff-haven-session-resume)))
       (should (eq r diff-haven-session--current))
       (should (equal (plist-get (diff-haven-session-file r) :path) "b.el"))
       (should (equal (diff-haven-session-viewed r) '(1)))
       (should (buffer-live-p (diff-haven-session-panel r)))))))

(ert-deftest diff-haven-store-restore-keeps-folds-and-hunk ()
  (diff-haven-store-test--env
   (let ((s (diff-haven-session-start (diff-haven-store-test--source "r3"))))
     (diff-haven-panel-open s)
     (diff-haven-session-show 2 1)
     (with-current-buffer (diff-haven-session-panel s) (setq diff-haven-panel--toggled '(0)))
     (diff-haven-session-pause)
     (let ((r (diff-haven-session-resume)))
       (should (equal (diff-haven-session-current r) 2))
       (should (equal (diff-haven-session-hunk r) 1))
       (should (equal (buffer-local-value 'diff-haven-panel--toggled (diff-haven-session-panel r)) '(0)))))))

(ert-deftest diff-haven-store-skips-corrupt-record ()
  (diff-haven-store-test--env
   (make-directory diff-haven-store-directory t)
   (with-temp-file (expand-file-name "junk.eld" diff-haven-store-directory) (insert "(:version 1 :key"))
   (should (null (diff-haven-store-list)))
   (should (file-exists-p (expand-file-name "junk.eld" diff-haven-store-directory)))))

(ert-deftest diff-haven-store-quit-drops-pause-keeps ()
  (diff-haven-store-test--env
   (let* ((s (diff-haven-session-start (diff-haven-store-test--source "r4")))
          (key (diff-haven-source-key (diff-haven-source-recipe (diff-haven-session-source s)))))
     (diff-haven-store-save s)
     (diff-haven-session-quit)
     (should-not (diff-haven-store-load key))
     (setq s (diff-haven-session-start (diff-haven-store-test--source "r4")))
     (diff-haven-session-pause)
     (should (diff-haven-store-load key))
     (let ((diff-haven-session-keep-on-quit t))
       (diff-haven-session-resume)
       (diff-haven-session-quit)
       (should (diff-haven-store-load key))))))

(ert-deftest diff-haven-store-quit-keeps-a-walkthrough ()
  ;; A walkthrough is the agent's work: quitting must not throw it away,
  ;; while a review without one leaves nothing behind.
  (diff-haven-store-test--env
   (let* ((s (diff-haven-session-start (diff-haven-store-test--source "r5")))
          (key (diff-haven-source-key (diff-haven-source-recipe (diff-haven-session-source s)))))
     (setf (diff-haven-session-walkthrough s) (list :steps (vector (list :path "a.el" :side 'new :line-start 2 :line-end 2 :title "The change" :body "2 replaces 1.")) :index 0))
     (diff-haven-session-quit)
     (should (plist-get (plist-get (diff-haven-store-load key) :walkthrough) :steps))
     (setq s (diff-haven-session-start (diff-haven-store-test--source "r5")))
     (diff-haven-session-quit)
     (should-not (diff-haven-store-load key)))))

(ert-deftest diff-haven-store-open-resumes-a-saved-review ()
  ;; Opening the same review again picks up where it was quit; a review
  ;; with nothing saved starts fresh with its panel.
  (diff-haven-store-test--env
   (let ((s (diff-haven-session-start (diff-haven-store-test--source "r6"))))
     (diff-haven-panel-open s)
     (diff-haven-session-show 1 0)
     (setf (diff-haven-session-walkthrough s) (list :steps (vector (list :path "a.el" :side 'new :line-start 2 :line-end 2 :title "The change" :body "2 replaces 1.")) :index 0))
     (diff-haven-session-quit)
     (let ((r (diff-haven-store-open (diff-haven-store-test--source "r6"))))
       (should (eq r diff-haven-session--current))
       (should (equal (plist-get (diff-haven-session-file r) :path) "b.el"))
       (should (plist-get (diff-haven-session-walkthrough r) :steps))
       (should (buffer-live-p (diff-haven-session-panel r)))
       (diff-haven-session-quit))
     (let ((r (diff-haven-store-open (diff-haven-store-test--source "r7"))))
       (should (equal (plist-get (diff-haven-session-file r) :path) "a.el"))
       (should-not (diff-haven-session-walkthrough r))
       (should (buffer-live-p (diff-haven-session-panel r)))))))

(ert-deftest diff-haven-store-resume-picks-newest-and-pauses-live ()
  (diff-haven-store-test--env
   (diff-haven-session-start (diff-haven-store-test--source "old"))
   (diff-haven-session-pause)
   (diff-haven-session-start (diff-haven-store-test--source "new"))
   (diff-haven-session-pause)
   (should (equal (plist-get (car (diff-haven-store-list)) :key) "(:kind fake :id \"new\")"))
   (let ((r (diff-haven-session-resume)))
     (should (equal (plist-get (diff-haven-source-recipe (diff-haven-session-source r)) :id) "new")))))

(ert-deftest diff-haven-store-pending-walkthrough-stays-in-memory ()
  ;; A walkthrough request still waiting on the agent survives a pause in
  ;; memory, token and all, so its reply can land on the resumed review.
  ;; Nothing waits on it after a restart, so the disk copy leaves it out.
  (diff-haven-store-test--env
   (let* ((s (diff-haven-session-start (diff-haven-store-test--source "pending")))
          (key (diff-haven-source-key (diff-haven-source-recipe (diff-haven-session-source s))))
          (token (make-symbol "walk")))
     (setf (diff-haven-session-walkthrough s) (list :status 'planning :request token))
     (diff-haven-session-pause)
     (should (eq (plist-get (plist-get (diff-haven-store-load key) :walkthrough) :request) token))
     (should-not (plist-get (diff-haven-store--read (diff-haven-store--path key)) :walkthrough)))))

(defun diff-haven-store-test--key (id)
  (diff-haven-source-key (list :kind 'fake :id id)))

(ert-deftest diff-haven-store-starting-another-review-keeps-the-first ()
  (diff-haven-store-test--env
   (diff-haven-session-start (diff-haven-store-test--source "A"))
   (diff-haven-session-show 2 1)
   (diff-haven-session-start (diff-haven-store-test--source "B"))
   (let ((record (diff-haven-store-load (diff-haven-store-test--key "A"))))
     (should record)
     (should (equal (plist-get record :current-path) "c.el"))
     (should (file-exists-p (diff-haven-store--path (diff-haven-store-test--key "A")))))))

(ert-deftest diff-haven-store-failed-refresh-keeps-the-record ()
  (diff-haven-store-test--env
   (let ((diff-haven-store-refresh-functions
          (list (cons 'fake (lambda (_recipe _record) (error "Refresh failed"))))))
     (diff-haven-session-start (diff-haven-store-test--source "gr"))
     (diff-haven-session-pause)
     (diff-haven-session-resume)
     (should-error (diff-haven-session-refresh))
     (should (diff-haven-store-load (diff-haven-store-test--key "gr")))
     (clrhash diff-haven-store--memory)
     (should (diff-haven-store-load (diff-haven-store-test--key "gr"))))))

(ert-deftest diff-haven-store-resume-keeps-the-directory ()
  (diff-haven-store-test--env
   (let ((dir (file-name-as-directory (make-temp-file "diff-haven-dir" t))))
     (unwind-protect
         (progn
           (let ((default-directory dir)) (diff-haven-session-start (diff-haven-store-test--source "dir")))
           (diff-haven-session-pause)
           (clrhash diff-haven-store--memory)
           (let* ((default-directory "/") (r (diff-haven-session-resume)))
             (should (equal (diff-haven-session-directory r) dir))))
       (delete-directory dir t)))))

(ert-deftest diff-haven-store-resume-pick-uses-the-fresh-pause ()
  ;; Picking the live review pauses it first; the fresh pause, not the
  ;; older autosave the picker listed, is what comes back.
  (diff-haven-store-test--env
   (let ((s (diff-haven-session-start (diff-haven-store-test--source "pick"))))
     (diff-haven-session-show 1 0)
     (diff-haven-store-save s)
     (diff-haven-session-show 2 0)
     (cl-letf (((symbol-function 'completing-read) (lambda (_prompt cands &rest _) (car (car cands)))))
       (let ((r (diff-haven-session-resume t)))
         (should (equal (plist-get (diff-haven-session-file r) :path) "c.el")))))))

(ert-deftest diff-haven-store-failed-restore-puts-the-record-back ()
  (diff-haven-store-test--env
   (diff-haven-session-start (diff-haven-store-test--source "restore"))
   (diff-haven-session-pause)
   (let* ((key (diff-haven-store-test--key "restore"))
          (record (diff-haven-store-load key)))
     ;; diff-haven-session-start quits on this error, which drops the record.
     (cl-letf (((symbol-function 'diff-haven-session-show) (lambda (&rest _) (error "Show failed"))))
       (should-error (diff-haven-store-restore record)))
     (should-not diff-haven-session--current)
     (should (eq (gethash key diff-haven-store--memory) record))
     (should (file-exists-p (diff-haven-store--path key))))))

(defun diff-haven-store-test--git (dir &rest args)
  (let ((default-directory dir))
    (with-temp-buffer
      (unless (zerop (apply #'call-process "git" nil t nil args)) (error "git %s: %s" args (buffer-string)))
      (string-trim (buffer-string)))))

(defmacro diff-haven-store-test--with-repo (var &rest body)
  "A repo whose working tree changes line 3 of a.txt."
  (declare (indent 1))
  `(let ((,var (file-name-as-directory (make-temp-file "diff-haven-store-visit" t))))
     (unwind-protect
         (progn
           (diff-haven-store-test--git ,var "init" "-q" "-b" "main")
           (diff-haven-store-test--git ,var "config" "user.email" "t@example.com")
           (diff-haven-store-test--git ,var "config" "user.name" "t")
           (with-temp-file (expand-file-name "a.txt" ,var) (insert "1\n2\n3\n4\n5\n"))
           (diff-haven-store-test--git ,var "add" ".")
           (diff-haven-store-test--git ,var "commit" "-q" "-m" "base")
           (with-temp-file (expand-file-name "a.txt" ,var) (insert "1\n2\nTHREE\n4\n5\n"))
           ,@body)
       (dolist (b (buffer-list))
         (when (and (buffer-file-name b) (string-prefix-p ,var (buffer-file-name b))) (kill-buffer b)))
       (delete-directory ,var t))))

(ert-deftest diff-haven-store-visit-pause-style-pauses-and-opens ()
  (diff-haven-store-test--env
   (diff-haven-store-test--with-repo dir
     (let ((diff-haven-session-visit-style 'pause)
           (s (diff-haven-session-start (diff-haven-source-git-range dir))))
       (with-selected-window (diff-haven-session-new-window s)
         (goto-char (diff-haven-session--row-position (diff-haven-session-new-buffer s) 2))
         (diff-haven-session-visit))
       (should-not diff-haven-session--current)
       (should (diff-haven-store-load (diff-haven-source-key (diff-haven-source-recipe (diff-haven-source-git-range dir)))))
       (should (equal (buffer-file-name (window-buffer (selected-window)))
                      (expand-file-name "a.txt" dir)))
       (should (= (with-current-buffer (window-buffer (selected-window))
                    (line-number-at-pos (window-point (selected-window))))
                  3))))))

(defun diff-haven-store-test--repo ()
  (let ((dir (file-name-as-directory (make-temp-file "diff-haven-moved" t))))
    (dolist (args '(("init" "-q" "-b" "main") ("config" "user.email" "t@example.com") ("config" "user.name" "t")))
      (let ((default-directory dir)) (apply #'call-process "git" nil nil nil args)))
    (with-temp-file (expand-file-name "a.txt" dir) (insert "1\n2\n"))
    (let ((default-directory dir))
      (call-process "git" nil nil nil "add" ".")
      (call-process "git" nil nil nil "commit" "-q" "-m" "base"))
    (with-temp-file (expand-file-name "a.txt" dir) (insert "1\nTWO\n"))
    dir))

(ert-deftest diff-haven-store-moved-detects-worktree-edit ()
  (diff-haven-store-test--env
   (let* ((dir (diff-haven-store-test--repo))
          (s (diff-haven-session-start (diff-haven-source-git-range dir)))
          (record (diff-haven-store-save s))
          notice)
     (unwind-protect
         (progn
           (diff-haven-store-moved-p record (lambda (n) (setq notice n)))
           (should-not notice)
           (with-temp-file (expand-file-name "a.txt" dir) (insert "1\nTWO\nthree\n"))
           (diff-haven-store-moved-p record (lambda (n) (setq notice n)))
           (should (string-match-p "working tree changed" notice)))
       (diff-haven-session-quit)
       (delete-directory dir t)))))

(ert-deftest diff-haven-store-resume-shows-banner-and-refresh-reloads ()
  (diff-haven-store-test--env
   (let* ((dir (diff-haven-store-test--repo)))
     (unwind-protect
         (progn
           (diff-haven-panel-open (diff-haven-session-start (diff-haven-source-git-range dir)))
           (diff-haven-session-toggle-viewed)
           (diff-haven-session-pause)
           (with-temp-file (expand-file-name "a.txt" dir) (insert "1\nTWO\nthree\n"))
           (let ((r (diff-haven-session-resume)))
             (should (string-match-p "changed" (diff-haven-session-notice r)))
             (should (equal (plist-get (diff-haven-session-file r) :new-text) "1\nTWO\n"))
             (diff-haven-session-refresh)
             (let ((fresh diff-haven-session--current))
               (should-not (eq fresh r))
               (should-not (diff-haven-session-notice fresh))
               (should (equal (diff-haven-session-viewed fresh) '(0))))))
       (when diff-haven-session--current (diff-haven-session-quit))
       (delete-directory dir t)))))

(ert-deftest diff-haven-store-moved-forgejo-compares-head ()
  (require 'forgejo-api)
  (let ((record '(:recipe (:kind forgejo :host "h" :owner "o" :repo "r" :number 7 :revs ("a" "b"))))
        notice)
    (cl-letf (((symbol-function 'forgejo-api-get)
               (lambda (_h _p _q cb &rest _) (funcall cb '((head . ((sha . "c")))) nil))))
      (diff-haven-store-moved-p record (lambda (n) (setq notice n))))
    (should (string-match-p "PR #7 has new commits" notice))))

(ert-deftest diff-haven-store-keeps-draft-comments ()
  (diff-haven-store-test--env
   (let* ((s (diff-haven-session-start (diff-haven-store-test--source "c1")))
          (drafts (list (list :id 1 :path "b.el" :side 'new :line 2 :start-line nil :text "Y"
                              :body "Première ligne — naïve.\n\nSecond paragraph."))))
     (setf (diff-haven-session-comments s) drafts)
     (let* ((record (diff-haven-store-save s))
            (_ (clrhash diff-haven-store--memory))
            (loaded (diff-haven-store-load (plist-get record :key))))
       (should (equal (plist-get loaded :comments) drafts))
       (let ((diff-haven-session--pausing t)) (diff-haven-session-quit))
       (let ((back (diff-haven-store-restore loaded)))
         (should (equal (diff-haven-session-comments back) drafts)))))))

(ert-deftest diff-haven-store-record-without-comments-restores-none ()
  (diff-haven-store-test--env
   (let* ((s (diff-haven-session-start (diff-haven-store-test--source "c2")))
          (record (diff-haven-store-record s)))
     (let ((diff-haven-session--pausing t)) (diff-haven-session-quit))
     (let ((back (diff-haven-store-restore (cl-loop for (k v) on record by #'cddr
                                                unless (eq k :comments) append (list k v)))))
       (should-not (diff-haven-session-comments back))))))

(provide 'diff-haven-store-test)
