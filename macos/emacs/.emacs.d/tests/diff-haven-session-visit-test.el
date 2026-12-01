;;; diff-haven-session-visit-test.el --- Visit the real file and come back -*- lexical-binding: t; -*-
(require 'ert)
(require 'diff-haven-session)
;; Loaded up front so the store variables below bind dynamically: pause
;; style visits save records, and they must land in a temp directory.
(require 'diff-haven-store)

(defun diff-haven-visit-test--git (dir &rest args)
  (let ((default-directory dir))
    (with-temp-buffer
      (unless (zerop (apply #'call-process "git" nil t nil args)) (error "git %s: %s" args (buffer-string)))
      (string-trim (buffer-string)))))

(defmacro diff-haven-visit-test--with-repo (var &rest body)
  "A repo whose working tree changes line 3 of a.txt."
  (declare (indent 1))
  `(let ((,var (file-name-as-directory (make-temp-file "diff-haven-visit" t))))
     (unwind-protect
         (progn
           (diff-haven-visit-test--git ,var "init" "-q" "-b" "main")
           (diff-haven-visit-test--git ,var "config" "user.email" "t@example.com")
           (diff-haven-visit-test--git ,var "config" "user.name" "t")
           (with-temp-file (expand-file-name "a.txt" ,var) (insert "1\n2\n3\n4\n5\n"))
           (diff-haven-visit-test--git ,var "add" ".")
           (diff-haven-visit-test--git ,var "commit" "-q" "-m" "base")
           (with-temp-file (expand-file-name "a.txt" ,var) (insert "1\n2\nTHREE\n4\n5\n"))
           ,@body)
       (dolist (b (buffer-list))
         (when (and (buffer-file-name b) (string-prefix-p ,var (buffer-file-name b))) (kill-buffer b)))
       (delete-directory ,var t))))

(ert-deftest diff-haven-session-quit-runs-quit-functions ()
  (diff-haven-visit-test--with-repo dir
    (save-window-excursion
      (let* ((seen nil)
             (diff-haven-session-quit-functions (list (lambda (s) (push s seen))))
             (s (diff-haven-session-start (diff-haven-source-git-range dir))))
        (diff-haven-session-quit)
        (should (equal seen (list s)))))))

(ert-deftest diff-haven-session-pane-state-round-trips ()
  (diff-haven-visit-test--with-repo dir
    (save-window-excursion
      (let ((s (diff-haven-session-start (diff-haven-source-git-range dir))))
        (unwind-protect
            (let ((state (diff-haven-session-pane-state s)))
              (should (integerp (plist-get (plist-get state :new) :row)))
              (with-current-buffer (diff-haven-session-new-buffer s) (goto-char (point-max)))
              (diff-haven-session-restore-pane-state s state)
              (with-current-buffer (diff-haven-session-new-buffer s)
                (should (equal (diff-haven-session--row-at
                                (window-point (get-buffer-window (current-buffer) t)))
                               (plist-get (plist-get state :new) :row)))))
          (diff-haven-session-quit))))))

(ert-deftest diff-haven-session-visit-in-frame-opens-line-and-returns ()
  (diff-haven-visit-test--with-repo dir
    (save-window-excursion
      (let ((diff-haven-session-visit-style 'in-frame)
            (s (diff-haven-session-start (diff-haven-source-git-range dir))))
        (unwind-protect
            (progn
              (with-selected-window (diff-haven-session-new-window s)
                (goto-char (diff-haven-session--row-position (diff-haven-session-new-buffer s) 2))
                (diff-haven-session-visit))
              (should (equal (buffer-file-name (window-buffer (selected-window)))
                             (expand-file-name "a.txt" dir)))
              ;; `with-selected-window' above restores the current buffer on
              ;; exit (`save-current-buffer'), even though the window keeps
              ;; showing the visited file; batch has one frame, so that
              ;; restored buffer is `*scratch*', not the pane's prior buffer.
              ;; Read the line from the window's own buffer instead of the
              ;; ambient current-buffer.
              (should (= (with-current-buffer (window-buffer (selected-window))
                          (line-number-at-pos (window-point (selected-window))))
                        3))
              (diff-haven-session-return)
              (should (eq (window-buffer (diff-haven-session-new-window s)) (diff-haven-session-new-buffer s)))
              (should (window-live-p (diff-haven-session-old-window s))))
          (diff-haven-session-quit))))))

(ert-deftest diff-haven-session-visit-functions-win ()
  (diff-haven-visit-test--with-repo dir
    (save-window-excursion
      (let* ((diff-haven-session-visit-style 'in-frame) (called nil)
             (diff-haven-session-visit-functions (list (lambda (_s file side line) (setq called (list (plist-get file :path) side line)) t)))
             (s (diff-haven-session-start (diff-haven-source-git-range dir))))
        (unwind-protect
            (progn
              (with-selected-window (diff-haven-session-new-window s)
                (goto-char (diff-haven-session--row-position (diff-haven-session-new-buffer s) 2))
                (diff-haven-session-visit))
              (should (equal called '("a.txt" new 3))))
          (diff-haven-session-quit))))))

(defun diff-haven-visit-test--fake-source ()
  (make-diff-haven-source
   :name "fake" :title "Fake" :range-label "x -> y" :recipe '(:kind fake :id "visit")
   :files (lambda () (list (list :path "a.el" :old-path "a.el" :kind 'modified)))
   :text (lambda (_file side cb) (funcall cb (if (eq side 'old) "1\n2\n" "1\nTWO\n")))
   :origin (lambda (file start _end) (list :label (format "%s:%d" (plist-get file :path) start)))))

(ert-deftest diff-haven-session-visit-on-an-extra-line-opens-its-row ()
  ;; RET on read-only extra lines (the walkthrough card) opens the source
  ;; line they stand above; on the filler facing them, that row's line on
  ;; the other side.
  (save-window-excursion
    (let* ((diff-haven-session-visit-style 'in-frame) (called nil)
           (diff-haven-session-visit-functions
            (list (lambda (_s file side line) (setq called (list (plist-get file :path) side line)) t)))
           (diff-haven-session-layout-extras-functions (list (lambda (_s _i) (list (list 1 'new "NOTE\n")))))
           (s (diff-haven-session-start (diff-haven-visit-test--fake-source))))
      (unwind-protect
          (progn
            (with-selected-window (diff-haven-session-new-window s)
              (goto-char (diff-haven-session--row-position (diff-haven-session-new-buffer s) 1))
              (should (looking-at-p "NOTE"))
              (diff-haven-session-visit))
            (should (equal called '("a.el" new 2)))
            (diff-haven-session-return)
            (with-selected-window (diff-haven-session-old-window s)
              (goto-char (diff-haven-session--row-position (diff-haven-session-old-buffer s) 1))
              (should (get-text-property (point) 'diff-haven-extra))
              (diff-haven-session-visit))
            (should (equal called '("a.el" old 2))))
        (diff-haven-session-quit)))))

(defmacro diff-haven-visit-test--with-store (&rest body)
  `(let ((diff-haven-store-directory (file-name-as-directory (make-temp-file "diff-haven-visit-store" t)))
         (diff-haven-store--memory (make-hash-table :test #'equal)))
     (unwind-protect (save-window-excursion ,@body)
       (when diff-haven-session--current (diff-haven-session-quit))
       (delete-directory diff-haven-store-directory t))))

(ert-deftest diff-haven-session-visit-pause-style-keeps-review-when-it-cannot-open ()
  ;; No visit function and no file link: nothing can open, so the review
  ;; is never paused.
  (diff-haven-visit-test--with-store
   (let* ((diff-haven-session-visit-style 'pause) (diff-haven-session-visit-functions nil)
          (s (diff-haven-session-start
              (make-diff-haven-source
               :name "fake" :title "Fake" :range-label "x -> y" :recipe '(:kind fake :id "visit")
               :files (lambda () (list (list :path "a.el" :old-path "a.el" :kind 'modified)))
               :text (lambda (_file side cb) (funcall cb (if (eq side 'old) "1\n2\n" "1\nTWO\n")))
               :origin (lambda (file start _end) (list :label (format "%s:%d" (plist-get file :path) start)))))))
     (with-selected-window (diff-haven-session-new-window s)
       (goto-char (diff-haven-session--row-position (diff-haven-session-new-buffer s) 1))
       (should-error (diff-haven-session-visit) :type 'user-error))
     (should (eq diff-haven-session--current s)))))

(ert-deftest diff-haven-session-visit-pause-style-resumes-when-opening-fails ()
  (diff-haven-visit-test--with-repo dir
    (diff-haven-visit-test--with-store
     (let* ((diff-haven-session-visit-style 'pause)
            (diff-haven-session-visit-functions (list (lambda (&rest _) (error "Open failed"))))
            (s (diff-haven-session-start (diff-haven-source-git-range dir))))
       (with-selected-window (diff-haven-session-new-window s)
         (goto-char (diff-haven-session--row-position (diff-haven-session-new-buffer s) 2))
         (should-error (diff-haven-session-visit)))
       (should diff-haven-session--current)
       (should (equal (plist-get (diff-haven-session-file diff-haven-session--current) :path) "a.txt"))))))

(provide 'diff-haven-session-visit-test)
