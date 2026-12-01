;;; diff-haven-source-test.el --- Sources feed the review session -*- lexical-binding: t; -*-
(require 'ert)
(require 'diff-haven-source)

(defun diff-haven-source-test--git (dir &rest args)
  (let ((default-directory dir))
    (with-temp-buffer
      (unless (zerop (apply #'call-process "git" nil t nil args))
        (error "git %s failed: %s" args (buffer-string)))
      (string-trim (buffer-string)))))

(defmacro diff-haven-source-test--with-repo (var &rest body)
  "Make a repo with two commits: a.txt modified, b.txt added, c.txt deleted, bin.dat binary."
  (declare (indent 1))
  `(let ((,var (make-temp-file "diff-haven-repo" t)))
     (unwind-protect
         (progn
           (diff-haven-source-test--git ,var "init" "-q" "-b" "main")
           (diff-haven-source-test--git ,var "config" "user.email" "t@example.com")
           (diff-haven-source-test--git ,var "config" "user.name" "t")
           (with-temp-file (expand-file-name "a.txt" ,var) (insert "one\ntwo\nthree\n"))
           (with-temp-file (expand-file-name "c.txt" ,var) (insert "gone\n"))
           (with-temp-file (expand-file-name "bin.dat" ,var) (insert "x\0y"))
           (diff-haven-source-test--git ,var "add" ".")
           (diff-haven-source-test--git ,var "commit" "-q" "-m" "base")
           (with-temp-file (expand-file-name "a.txt" ,var) (insert "one\nTWO\nthree\n"))
           (with-temp-file (expand-file-name "b.txt" ,var) (insert "new\n"))
           (with-temp-file (expand-file-name "bin.dat" ,var) (insert "x\0z"))
           (delete-file (expand-file-name "c.txt" ,var))
           (diff-haven-source-test--git ,var "add" "-A")
           (diff-haven-source-test--git ,var "commit" "-q" "-m" "change")
           ,@body)
       (delete-directory ,var t))))

(ert-deftest diff-haven-source-git-range-lists-kinds ()
  (diff-haven-source-test--with-repo dir
    (let* ((src (diff-haven-source-git-range dir "HEAD~1..HEAD"))
           (files (funcall (diff-haven-source-files src))))
      (should (equal (mapcar (lambda (f) (cons (plist-get f :path) (plist-get f :kind))) files)
                     '(("a.txt" . modified) ("b.txt" . added) ("bin.dat" . modified) ("c.txt" . deleted))))
      (should (plist-get (nth 2 files) :binary))
      (should-not (plist-get (car files) :binary)))))

(ert-deftest diff-haven-source-git-range-texts ()
  (diff-haven-source-test--with-repo dir
    (let* ((src (diff-haven-source-git-range dir "HEAD~1..HEAD"))
           (files (funcall (diff-haven-source-files src)))
           (got nil))
      (funcall (diff-haven-source-text src) (car files) 'old (lambda (s) (setq got s)))
      (should (equal got "one\ntwo\nthree\n"))
      (funcall (diff-haven-source-text src) (car files) 'new (lambda (s) (setq got s)))
      (should (equal got "one\nTWO\nthree\n"))
      (funcall (diff-haven-source-text src) (nth 1 files) 'old (lambda (s) (setq got s)))
      (should (equal got ""))
      (funcall (diff-haven-source-text src) (nth 3 files) 'new (lambda (s) (setq got s)))
      (should (equal got "")))))

(ert-deftest diff-haven-source-git-range-worktree-reads-live-file ()
  (diff-haven-source-test--with-repo dir
    (with-temp-file (expand-file-name "a.txt" dir) (insert "one\nlive\nthree\n"))
    (let* ((src (diff-haven-source-git-range dir nil))
           (files (funcall (diff-haven-source-files src)))
           (got nil))
      (should (equal (mapcar (lambda (f) (plist-get f :path)) files) '("a.txt")))
      (funcall (diff-haven-source-text src) (car files) 'new (lambda (s) (setq got s)))
      (should (equal got "one\nlive\nthree\n")))))

(ert-deftest diff-haven-source-git-range-single-commit-is-commit-vs-parent ()
  (diff-haven-source-test--with-repo dir
    (with-temp-file (expand-file-name "a.txt" dir) (insert "dirty\n"))
    (let* ((src (diff-haven-source-git-range dir "HEAD"))
           (files (funcall (diff-haven-source-files src)))
           (got nil))
      (should (equal (mapcar (lambda (f) (plist-get f :path)) files) '("a.txt" "b.txt" "bin.dat" "c.txt")))
      (funcall (diff-haven-source-text src) (car files) 'new (lambda (s) (setq got s)))
      (should (equal got "one\nTWO\nthree\n")))))

(ert-deftest diff-haven-source-git-range-labels ()
  (diff-haven-source-test--with-repo dir
    (let ((src (diff-haven-source-git-range dir "HEAD~1..HEAD")))
      (should (equal (diff-haven-source-name src) "git"))
      (should (string-match-p "HEAD~1..HEAD" (diff-haven-source-range-label src)))
      (let ((origin (funcall (diff-haven-source-origin src) (list :path "a.txt") 2 3)))
        (should (equal (plist-get origin :label) "a.txt:2-3 @ HEAD~1..HEAD"))
        (should (string-prefix-p "file:" (plist-get origin :link)))))))

(ert-deftest diff-haven-source-git-binary-rename-and-staged-text ()
  (diff-haven-source-test--with-repo dir
    (diff-haven-source-test--git dir "mv" "bin.dat" "renamed.dat")
    (with-temp-file (expand-file-name "a.txt" dir) (insert "staged\n"))
    (diff-haven-source-test--git dir "add" "a.txt")
    (let* ((src (diff-haven-source-git-range dir "--staged"))
           (files (funcall (diff-haven-source-files src))) got)
      (should (eq (plist-get (cadr files) :kind) 'renamed))
      (should (plist-get (cadr files) :binary))
      (with-temp-file (expand-file-name "a.txt" dir) (insert "later\n"))
      (diff-haven-source-test--git dir "add" "a.txt")
      (funcall (diff-haven-source-text src) (car files) 'new (lambda (s) (setq got s)))
      (should (equal got "staged\n")))))

(ert-deftest diff-haven-source-git-pins-commit-references ()
  (diff-haven-source-test--with-repo dir
    (let* ((src (diff-haven-source-git-range dir "HEAD"))
           (file (car (funcall (diff-haven-source-files src)))) got)
      (with-temp-file (expand-file-name "a.txt" dir) (insert "later\n"))
      (diff-haven-source-test--git dir "add" "a.txt")
      (diff-haven-source-test--git dir "commit" "-qm" "later")
      (funcall (diff-haven-source-text src) file 'new (lambda (s) (setq got s)))
      (should (equal got "one\nTWO\nthree\n")))))

(ert-deftest diff-haven-source-git-initial-commit-and-open-range ()
  (diff-haven-source-test--with-repo dir
    (let* ((src (diff-haven-source-git-range dir "HEAD~1"))
           (files (funcall (diff-haven-source-files src))) got)
      (should (= (length files) 3))
      (should (seq-every-p (lambda (f) (eq (plist-get f :kind) 'added)) files))
      (funcall (diff-haven-source-text src) (car files) 'old (lambda (s) (setq got s)))
      (should (equal got "")))
    (let* ((src (diff-haven-source-git-range dir "HEAD~1..")) got)
      (funcall (diff-haven-source-text src) (car (funcall (diff-haven-source-files src)))
               'new (lambda (s) (setq got s)))
      (should (equal got "one\nTWO\nthree\n")))))

(ert-deftest diff-haven-source-git-read-errors-are-not-empty-files ()
  (diff-haven-source-test--with-repo dir
    (should-error (diff-haven-source--git-show dir "does-not-exist" "a.txt") :type 'user-error)))

(ert-deftest diff-haven-source-git-tilde-path-stays-inside-repository ()
  (diff-haven-source-test--with-repo dir
    (make-directory (concat dir "/~"))
    (with-temp-file (concat dir "/~/notes.txt") (insert "base\n"))
    (diff-haven-source-test--git dir "add" "-f" "~/notes.txt")
    (diff-haven-source-test--git dir "commit" "-qm" "tilde directory")
    (with-temp-file (concat dir "/~/notes.txt") (insert "changed\n"))
    (let* ((src (diff-haven-source-git-range dir))
           (file (car (funcall (diff-haven-source-files src))))
           (reader (symbol-function 'insert-file-contents))
           got)
      (cl-letf (((symbol-function 'insert-file-contents)
                 (lambda (name &rest args)
                   (should (equal name (concat dir "/~/notes.txt")))
                   (apply reader name args))))
        (funcall (diff-haven-source-text src) file 'new (lambda (text) (setq got text))))
      (should (equal got "changed\n"))
      (should (equal (plist-get (funcall (diff-haven-source-origin src) file 1 1) :link)
                     (concat "file:" (abbreviate-file-name dir) "/~/notes.txt::1"))))))

(ert-deftest diff-haven-source-git-does-not-read-through-an-escaping-parent-symlink ()
  (diff-haven-source-test--with-repo dir
    (let ((outside (make-temp-file "diff-haven-outside-" t)))
      (unwind-protect
          (progn
            (make-directory (concat dir "/nested"))
            (with-temp-file (concat dir "/nested/file.txt") (insert "base\n"))
            (diff-haven-source-test--git dir "add" "nested/file.txt")
            (diff-haven-source-test--git dir "commit" "-qm" "nested")
            (with-temp-file (concat dir "/nested/file.txt") (insert "changed\n"))
            (let* ((src (diff-haven-source-git-range dir))
                   (file (car (funcall (diff-haven-source-files src)))))
              (delete-file (concat dir "/nested/file.txt"))
              (delete-directory (concat dir "/nested"))
              (make-symbolic-link outside (concat dir "/nested"))
              (cl-letf (((symbol-function 'insert-file-contents)
                         (lambda (&rest _) (ert-fail "Attempted outside read"))))
                (should-error (funcall (diff-haven-source-text src) file 'new #'ignore)
                              :type 'user-error))))
        (delete-directory outside t)))))

(require 'forgejo-pull)
(require 'forgejo-review-ediff)

(ert-deftest diff-haven-source-old-side-is-explicit-in-persistable-origin-label ()
  (dolist (source (list (diff-haven-source-git-range temporary-file-directory "HEAD~1..HEAD")
                        (diff-haven-source-forgejo-pr "https://forge.example" "team" "project" 1 nil)))
    (let ((origin (funcall (diff-haven-source-origin source)
                           '(:path "new.txt" :origin-path "old.txt" :side old) 3 4)))
      (should (eq (plist-get origin :side) 'old))
      (should (string-match-p "old.txt:3-4.*(old)" (plist-get origin :label))))))

(defconst diff-haven-source-test--patch
  (concat "diff --git a/a.el b/a.el\nindex 1111111..2222222 100644\n--- a/a.el\n+++ b/a.el\n@@ -1 +1 @@\n-old\n+new\n"
          "diff --git a/new.md b/new.md\nnew file mode 100644\nindex 0000000..3333333\n--- /dev/null\n+++ b/new.md\n@@ -0,0 +1 @@\n+hi\n"
          "diff --git a/img.png b/img.png\nindex 4444444..5555555 100644\nBinary files a/img.png and b/img.png differ\n"
          "diff --git a/gone.txt b/gone.txt\ndeleted file mode 100644\nindex 6666666..0000000\n--- a/gone.txt\n+++ /dev/null\n@@ -1 +0,0 @@\n-bye\n"))

(defmacro diff-haven-source-test--with-patch (&rest body)
  (declare (indent 0))
  `(with-temp-buffer
     (insert diff-haven-source-test--patch)
     (diff-mode)
     (setq-local forgejo-repo--host "https://forge.example")
     (setq-local forgejo-repo--owner "team")
     (setq-local forgejo-repo--name "project")
     (setq-local forgejo-diff--pr-number 41)
     ,@body))

(ert-deftest diff-haven-source-forgejo-patch-files-kinds-and-blobs ()
  (diff-haven-source-test--with-patch
    (let ((files (diff-haven-source-forgejo-patch-files)))
      (should (equal (mapcar (lambda (f) (list (plist-get f :path) (plist-get f :kind) (plist-get f :binary))) files)
                     '(("a.el" modified nil) ("new.md" added nil) ("img.png" modified t) ("gone.txt" deleted nil))))
      (should (equal (plist-get (car files) :blobs) '("1111111" "2222222")))
      (should (equal (plist-get (nth 1 files) :old-path) nil)))))

(ert-deftest diff-haven-source-forgejo-pure-rename-does-not-abort-the-list ()
  (with-temp-buffer
    (insert diff-haven-source-test--patch
            "diff --git a/x.txt b/y.txt\nsimilarity index 100%\nrename from x.txt\nrename to y.txt\n")
    (diff-mode)
    (let ((files (diff-haven-source-forgejo-patch-files)))
      (should (equal (length files) 5))
      (should (equal (plist-get (nth 4 files) :kind) 'renamed))
      ;; Same content on both sides: nothing to load, and not binary either.
      (should (plist-get (nth 4 files) :unchanged))
      (should-not (plist-get (nth 4 files) :binary)))))

(ert-deftest diff-haven-source-forgejo-text-checks-blob-and-decodes ()
  (diff-haven-source-test--with-patch
    (let* ((files (diff-haven-source-forgejo-patch-files))
           (calls nil) (got nil)
           (src (diff-haven-source-forgejo-pr "https://forge.example" "team" "project" 41 files)))
      (cl-letf (((symbol-function 'forgejo-api-get)
                 (lambda (host path params cb &rest _args)
                   (push (list path params) calls)
                   (cond ((string-suffix-p "pulls/41" path)
                          (funcall cb '((merge_base . "base1") (head . ((sha . "head1")))) nil))
                         (t (funcall cb `((sha . "2222222abc") (encoding . "base64")
                                          (content . ,(base64-encode-string "new\n")))
                                     nil))))))
        (funcall (diff-haven-source-text src) (car files) 'new (lambda (s) (setq got s)))
        (should (equal got "new\n"))
        (should (equal (cadr (car calls)) '(("ref" . "head1"))))
        (should (string-match-p "contents/a.el" (car (car calls))))))))

(ert-deftest diff-haven-source-forgejo-fills-title-and-branches-from-metadata ()
  (diff-haven-source-test--with-patch
    (let* ((files (diff-haven-source-forgejo-patch-files))
           (src (diff-haven-source-forgejo-pr "https://forge.example" "team" "project" 41 files))
           (updated nil)
           (diff-haven-source-updated-functions (list (lambda (s) (push s updated)))))
      (should (equal (diff-haven-source-number src) 41))
      (cl-letf (((symbol-function 'forgejo-api-get)
                 (lambda (_host path _params cb &rest _args)
                   (if (string-suffix-p "pulls/41" path)
                       (funcall cb '((title . "Cache the PR list") (merge_base . "base1")
                                     (base . ((ref . "main")))
                                     (head . ((sha . "head1") (ref . "feat/cache"))))
                                nil)
                     (funcall cb `((sha . "2222222abc") (encoding . "base64")
                                   (content . ,(base64-encode-string "new\n")))
                              nil)))))
        (funcall (diff-haven-source-text src) (car files) 'new #'ignore)
        (should (equal (diff-haven-source-title src) "Cache the PR list"))
        (should (equal (diff-haven-source-subtitle src) "team / project   feat/cache -> main"))
        (should (equal updated (list src)))))))

;; Decoding with plain utf-8 guessed the line endings and turned CRLF into
;; LF, so a line-ending-only change compared as identical text.
(ert-deftest diff-haven-source-forgejo-text-keeps-crlf ()
  (diff-haven-source-test--with-patch
    (let* ((files (diff-haven-source-forgejo-patch-files))
           (src (diff-haven-source-forgejo-pr "https://forge.example" "team" "project" 41 files))
           got)
      (cl-letf (((symbol-function 'forgejo-api-get)
                 (lambda (_host path _params cb &rest _args)
                   (if (string-suffix-p "pulls/41" path)
                       (funcall cb '((merge_base . "base1") (head . ((sha . "head1")))) nil)
                     (funcall cb `((sha . "2222222abc") (encoding . "base64")
                                   (content . ,(base64-encode-string "a\r\nb\r\n")))
                              nil)))))
        (funcall (diff-haven-source-text src) (car files) 'new (lambda (s) (setq got s)))
        (should (equal got "a\r\nb\r\n"))))))

(ert-deftest diff-haven-source-forgejo-text-rejects-drifted-blob ()
  (diff-haven-source-test--with-patch
    (let* ((files (diff-haven-source-forgejo-patch-files))
           (src (diff-haven-source-forgejo-pr "https://forge.example" "team" "project" 41 files))
           failure)
      (cl-letf (((symbol-function 'forgejo-api-get)
                 (lambda (_host path _params cb &rest _args)
                   (if (string-suffix-p "pulls/41" path)
                       (funcall cb '((merge_base . "base1") (head . ((sha . "head1")))) nil)
                     (funcall cb `((sha . "9999999") (encoding . "base64")
                                   (content . ,(base64-encode-string "x"))) nil)))))
        (funcall (diff-haven-source-text src) (car files) 'new
                 (lambda (text &optional error) (should-not text) (setq failure error)))
        (should (string-match-p "changed since this patch" failure))))))

(ert-deftest diff-haven-source-forgejo-reports-metadata-and-content-errors ()
  (diff-haven-source-test--with-patch
    (dolist (stage '(metadata content))
      (let* ((files (diff-haven-source-forgejo-patch-files))
             (src (diff-haven-source-forgejo-pr "https://forge.example" "team" "project" 41 files))
             failure)
        (cl-letf (((symbol-function 'forgejo-api-get)
                   (lambda (_host path _params cb &rest args)
                     (if (and (eq stage 'content) (string-suffix-p "pulls/41" path))
                         (funcall cb '((merge_base . "base1") (head . ((sha . "head1")))) nil)
                       (funcall (plist-get args :error-callback)
                                '(:status 403 :message "access denied"))))))
          (funcall (diff-haven-source-text src) (car files) 'new
                   (lambda (text &optional error) (should-not text) (setq failure error)))
          (should (string-match-p "access denied" failure)))))))

(ert-deftest diff-haven-source-forgejo-absent-side-is-empty-without-api ()
  (diff-haven-source-test--with-patch
    (let* ((files (diff-haven-source-forgejo-patch-files))
           (src (diff-haven-source-forgejo-pr "https://forge.example" "team" "project" 41 files))
           (got 'unset))
      (cl-letf (((symbol-function 'forgejo-api-get) (lambda (&rest _) (error "no api call expected"))))
        (funcall (diff-haven-source-text src) (nth 1 files) 'old (lambda (s) (setq got s)))
        (should (equal got ""))))))

(ert-deftest diff-haven-source-forgejo-binary-paths-and-empty-addition ()
  (with-temp-buffer
    (insert "diff --git a/a/img.png b/a/img.png\nindex 1111111..2222222\nBinary files differ\n"
            "diff --git \"a/tab\\timg.png\" \"b/tab\\timg.png\"\nindex 1111111..2222222\nBinary files differ\n"
            "diff --git a/empty.txt b/empty.txt\nnew file mode 100644\nindex 0000000..e69de29\n")
    (let ((files (diff-haven-source-forgejo-patch-files)))
      (should (equal (mapcar (lambda (f) (plist-get f :path)) files)
                     '("a/img.png" "tab\timg.png" "empty.txt")))
      (should (eq (plist-get (nth 2 files) :kind) 'added)))))

(ert-deftest diff-haven-source-forgejo-mode-only-is-unchanged-not-binary ()
  (with-temp-buffer
    (insert "diff --git a/script.sh b/script.sh\nold mode 100644\nnew mode 100755\n"
            "diff --git a/img.png b/img.png\nindex 1111111..2222222\nBinary files differ\n")
    (let ((files (diff-haven-source-forgejo-patch-files)))
      (should-not (plist-get (nth 0 files) :binary))
      (should (plist-get (nth 0 files) :unchanged))
      (should (equal (plist-get (nth 0 files) :mode) '("100644" . "100755")))
      (should (plist-get (nth 1 files) :binary))
      (should-not (plist-get (nth 1 files) :unchanged)))))

(ert-deftest diff-haven-source-git-mode-only-is-unchanged-with-modes ()
  (let ((dir (make-temp-file "diff-haven-mode" t)))
    (unwind-protect
        (progn
          (diff-haven-source-test--git dir "init" "-q" "-b" "main")
          (diff-haven-source-test--git dir "config" "user.email" "t@example.com")
          (diff-haven-source-test--git dir "config" "user.name" "t")
          (with-temp-file (expand-file-name "run.sh" dir) (insert "echo hi\n"))
          (diff-haven-source-test--git dir "add" ".")
          (diff-haven-source-test--git dir "commit" "-q" "-m" "base")
          (set-file-modes (expand-file-name "run.sh" dir) #o755)
          (diff-haven-source-test--git dir "commit" "-q" "-am" "exec")
          (let ((file (car (funcall (diff-haven-source-files (diff-haven-source-git-range dir "HEAD~1..HEAD"))))))
            (should (equal (plist-get file :path) "run.sh"))
            (should-not (plist-get file :binary))
            (should (plist-get file :unchanged))
            (should (equal (plist-get file :mode) '("100644" . "100755")))))
      (delete-directory dir t))))

(ert-deftest diff-haven-source-forgejo-labels-each-side-with-branch-and-commit ()
  (diff-haven-source-test--with-patch
    (let* ((files (diff-haven-source-forgejo-patch-files))
           (src (diff-haven-source-forgejo-pr "https://forge.example" "team" "project" 41 files)))
      (cl-letf (((symbol-function 'forgejo-api-get)
                 (lambda (_host path _params cb &rest _args)
                   (if (string-suffix-p "pulls/41" path)
                       (funcall cb '((merge_base . "9c1e2f4aaaa") (base . ((ref . "main")))
                                     (head . ((sha . "41d0aa7bbbb") (ref . "feat/cache"))))
                                nil)
                     (funcall cb `((sha . "2222222abc") (encoding . "base64")
                                   (content . ,(base64-encode-string "new\n")))
                              nil)))))
        (funcall (diff-haven-source-text src) (car files) 'new #'ignore)
        (should (equal (diff-haven-source-old-label src) "main @ 9c1e2f4"))
        (should (equal (diff-haven-source-new-label src) "feat/cache @ 41d0aa7"))))))

(ert-deftest diff-haven-source-git-labels-each-side-with-branch-and-commit ()
  (let ((dir (make-temp-file "diff-haven-labels" t)))
    (unwind-protect
        (cl-flet ((git (&rest args) (string-trim (apply #'diff-haven-source-test--git dir args)))
                  (labels (range)
                    (let ((src (diff-haven-source-git-range dir range)))
                      (funcall (diff-haven-source-files src))
                      (list (diff-haven-source-old-label src) (diff-haven-source-new-label src)))))
          (git "init" "-q" "-b" "main")
          (git "config" "user.email" "t@example.com")
          (git "config" "user.name" "t")
          (with-temp-file (expand-file-name "a.txt" dir) (insert "one\n"))
          (git "add" ".")
          (git "commit" "-q" "-m" "base")
          (git "switch" "-q" "-c" "feature")
          (with-temp-file (expand-file-name "a.txt" dir) (insert "two\n"))
          (git "commit" "-q" "-am" "change")
          (let ((base (substring (git "rev-parse" "main") 0 7))
                (head (substring (git "rev-parse" "feature") 0 7)))
            (should (equal (labels "main...feature")
                           (list (format "main @ %s" base) (format "feature @ %s" head))))
            ;; HEAD reads as the branch it points at.
            (should (equal (labels "main...HEAD")
                           (list (format "main @ %s" base) (format "feature @ %s" head))))
            (with-temp-file (expand-file-name "a.txt" dir) (insert "three\n"))
            (should (equal (labels nil) (list (format "feature @ %s" head) "working tree")))
            (git "add" "a.txt")
            (should (equal (labels "--staged") (list (format "feature @ %s" head) "index")))))
      (delete-directory dir t))))
(defmacro diff-haven-source-test--with-merged-pr (dir base head &rest body)
  "A repo where branch topic changed a.txt and was merged back into main.
BASE and HEAD are bound to the PR's base and head commits."
  (declare (indent 3))
  `(let ((,dir (make-temp-file "diff-haven-gh" t)))
     (unwind-protect
         (progn
           (diff-haven-source-test--git ,dir "init" "-q" "-b" "main")
           (diff-haven-source-test--git ,dir "config" "user.email" "t@example.com")
           (diff-haven-source-test--git ,dir "config" "user.name" "t")
           (with-temp-file (expand-file-name "a.txt" ,dir) (insert "one\ntwo\n"))
           (diff-haven-source-test--git ,dir "add" ".")
           (diff-haven-source-test--git ,dir "commit" "-q" "-m" "base")
           (let ((,base (diff-haven-source-test--git ,dir "rev-parse" "HEAD")))
             (diff-haven-source-test--git ,dir "switch" "-q" "-c" "topic")
             (with-temp-file (expand-file-name "a.txt" ,dir) (insert "one\nTWO\n"))
             (diff-haven-source-test--git ,dir "commit" "-q" "-am" "change")
             (let ((,head (diff-haven-source-test--git ,dir "rev-parse" "HEAD")))
               (diff-haven-source-test--git ,dir "switch" "-q" "main")
               (diff-haven-source-test--git ,dir "merge" "-q" "--no-ff" "-m" "merge" "topic")
               ,@body)))
       (delete-directory ,dir t))))

(ert-deftest diff-haven-source-github-reviews-a-merged-pr-by-its-shas ()
  ;; Forge's own range, main...refs/pullreqs/N, is empty once main has the
  ;; head; the recorded base and head commits still describe the PR.
  (diff-haven-source-test--with-merged-pr dir base head
    (let ((src (diff-haven-source-github-pr dir "team" "project" 11
                                        :title "Fix navigation" :base-ref "main" :head-ref "topic"
                                        :base-rev base :head-rev head)))
      (should (equal (diff-haven-source-test--git dir "diff" "--name-only" (concat "main..." head)) ""))
      (should (equal (diff-haven-source-name src) "github"))
      (should (equal (diff-haven-source-number src) 11))
      (should (equal (diff-haven-source-title src) "Fix navigation"))
      (should (equal (diff-haven-source-subtitle src) "team / project   topic -> main"))
      (should (equal (diff-haven-source-range-label src) "team/project#11"))
      (let ((files (funcall (diff-haven-source-files src))))
        (should (equal (mapcar (lambda (f) (plist-get f :path)) files) '("a.txt")))
        ;; Pane headers name the PR's branches, not the bare commit range.
        (should (equal (diff-haven-source-old-label src) (format "main @ %s" (substring base 0 7))))
        (should (equal (diff-haven-source-new-label src) (format "topic @ %s" (substring head 0 7))))
        (let (old new)
          (funcall (diff-haven-source-text src) (car files) 'old (lambda (s) (setq old s)))
          (funcall (diff-haven-source-text src) (car files) 'new (lambda (s) (setq new s)))
          (should (equal old "one\ntwo\n"))
          (should (equal new "one\nTWO\n")))
        (let ((origin (funcall (diff-haven-source-origin src) (car files) 2 2)))
          (should (string-match-p "team/project#11 a\\.txt:2" (plist-get origin :label)))
          (should (equal (plist-get origin :url) "https://github.com/team/project/pull/11/files")))))))

(ert-deftest diff-haven-source-github-missing-commit-asks-for-a-refresh ()
  (diff-haven-source-test--with-merged-pr dir base _head
    (should-error (diff-haven-source-github-pr dir "team" "project" 11
                                           :base-rev base :head-rev (make-string 40 ?a))
                  :type 'user-error)))

(ert-deftest diff-haven-source-git-range-recipe-pins-revisions ()
  (diff-haven-source-test--with-repo dir
    (let ((src (diff-haven-source-git-range dir "HEAD~1..HEAD")))
      (should (equal (plist-get (diff-haven-source-recipe src) :kind) 'git-range))
      (should (equal (plist-get (diff-haven-source-recipe src) :range) "HEAD~1..HEAD"))
      (should-not (plist-get (diff-haven-source-recipe src) :revs))
      (funcall (diff-haven-source-files src))
      (let ((revs (plist-get (diff-haven-source-recipe src) :revs)))
        (should (equal (car revs) (diff-haven-source-test--git dir "rev-parse" "HEAD~1")))
        (should (equal (cdr revs) (diff-haven-source-test--git dir "rev-parse" "HEAD")))))))

(ert-deftest diff-haven-source-key-normalises-directories ()
  (should (equal (diff-haven-source-key '(:kind git-range :directory "/tmp/x" :range nil))
                 (diff-haven-source-key '(:kind git-range :directory "/tmp/x/" :range nil))))
  (should (string-match-p "worktree\\'" (diff-haven-source-key '(:kind git-range :directory "/tmp/x"))))
  (should (equal (diff-haven-source-key '(:kind forgejo :host "https://h" :owner "o" :repo "r" :number 3))
                 "forgejo:https://h/o/r#3"))
  (should (equal (diff-haven-source-key '(:kind github :owner "o" :name "n" :number 9)) "github:o/n#9")))

(ert-deftest diff-haven-source-forgejo-recipe ()
  (let ((src (diff-haven-source-forgejo-pr "https://h" "o" "r" 4 nil "Title")))
    (should (equal (diff-haven-source-recipe src)
                   '(:kind forgejo :host "https://h" :owner "o" :repo "r" :number 4 :title "Title")))))

(provide 'diff-haven-source-test)
