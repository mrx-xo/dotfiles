;;; diff-haven-handoff-test.el --- The author's published walkthrough -*- lexical-binding: t; -*-
(require 'ert)
(require 'diff-haven-handoff)
(require 'diff-haven-walkthrough-agent)

(defconst diff-haven-handoff-test--route
  "{\"steps\":[{\"path\":\"a.el\",\"side\":\"new\",\"line_start\":3,\"line_end\":3,\"title\":\"Three\",\"body\":\"Why three.\"}],
    \"session\":{\"agent\":\"claude\",\"id\":\"abc\"}}")

(defun diff-haven-handoff-test--body (&optional head route)
  (format "Fixes the thing.\r\n\r\n<details><summary>Review handoff</summary>\r\n\r\n## Intent\r\nMake three THREE.\r\n\r\n<!-- review-handoff v1 head=%s\r\n%s\r\n-->\r\n</details>\r\n"
          (or head "1234567890abcdef") (or route diff-haven-handoff-test--route)))

;;; Parsing

(ert-deftest diff-haven-handoff-parse-reads-block ()
  (let ((h (diff-haven-handoff-parse (diff-haven-handoff-test--body))))
    (should (equal (plist-get h :head) "1234567890abcdef"))
    (should (equal (plist-get (car (plist-get h :steps)) :title) "Three"))
    (should (eq (plist-get (car (plist-get h :steps)) :side) 'new))
    (should (equal (plist-get (plist-get h :session) :id) "abc"))
    (should (string-match-p "## Intent" (plist-get h :text)))
    (should-not (string-match-p "diff-haven-handoff\\|<summary>\\|Fixes the thing" (plist-get h :text)))))

(ert-deftest diff-haven-handoff-parse-absent ()
  (should-not (diff-haven-handoff-parse "Just a description."))
  (should-not (diff-haven-handoff-parse nil))
  (should-not (diff-haven-handoff-parse :null)))

(ert-deftest diff-haven-handoff-parse-malformed-never-signals ()
  (let ((h (diff-haven-handoff-parse (diff-haven-handoff-test--body nil "{\"steps\": ["))))
    (should (string-prefix-p "invalid handoff route" (plist-get h :error))))
  (should (plist-get (diff-haven-handoff-parse "<!-- review-handoff v1 head=abcdef1 {}") :error))
  (should (plist-get (diff-haven-handoff-parse (diff-haven-handoff-test--body nil "{\"steps\":[]}")) :error)))

(ert-deftest diff-haven-handoff-parse-last-block-wins ()
  (let ((h (diff-haven-handoff-parse
            (concat (diff-haven-handoff-test--body "aaaaaaa1")
                    (diff-haven-handoff-test--body "bbbbbbb2")))))
    (should (equal (plist-get h :head) "bbbbbbb2"))))

(ert-deftest diff-haven-handoff-parse-without-details ()
  (let ((h (diff-haven-handoff-parse
            (format "Intro text.\n<!-- review-handoff v1 head=abcdef12\n%s\n-->\n"
                    diff-haven-handoff-test--route))))
    (should (equal (plist-get h :text) "Intro text."))))

(ert-deftest diff-haven-handoff-same-commit ()
  (should (diff-haven-handoff-same-commit-p "abcdef1" "ABCDEF1234"))
  (should-not (diff-haven-handoff-same-commit-p "abcdef1" "abcdef2999"))
  (should-not (diff-haven-handoff-same-commit-p "abc" "abcdef")))

(ert-deftest diff-haven-handoff-read-file ()
  (let* ((dir (make-temp-file "handoff" t))
         (file (expand-file-name "abcdef1234567.json" dir)))
    (unwind-protect
        (progn
          (should-not (diff-haven-handoff-read-file (expand-file-name "missing.json" dir)))
          (with-temp-file file (insert diff-haven-handoff-test--route))
          (let ((h (diff-haven-handoff-read-file file)))
            (should (equal (plist-get h :head) "abcdef1234567"))
            (should (= (length (plist-get h :steps)) 1))))
      (delete-directory dir t))))

;;; Sessions

(defconst diff-haven-handoff-test--spec
  '(("a.el" "1\n2\n3\n4\n5\n" "1\n2\nTHREE\n4\n5\n")))

(defun diff-haven-handoff-test--source (&optional recipe)
  (make-diff-haven-source
   :name "fake" :title "Fake" :range-label "x -> y" :recipe (or recipe '(:kind fake :id "handoff"))
   :files (lambda () (mapcar (lambda (s) (list :path (car s) :old-path (car s) :kind 'modified))
                             diff-haven-handoff-test--spec))
   :text (lambda (file side cb)
           (let ((s (assoc (plist-get file :path) diff-haven-handoff-test--spec)))
             (funcall cb (if (eq side 'old) (nth 1 s) (nth 2 s)))))
   :origin (lambda (file start _end) (list :label (format "%s:%d" (plist-get file :path) start)))))

(defmacro diff-haven-handoff-test--with (var recipe &rest body)
  (declare (indent 2))
  `(let ((diff-haven-store-directory (file-name-as-directory (make-temp-file "diff-haven-handoff" t)))
         (diff-haven-store--memory (make-hash-table :test #'equal)))
     (save-window-excursion
       (let ((,var (diff-haven-session-start (diff-haven-handoff-test--source ,recipe))))
         (diff-haven-session-load ,var 0 #'ignore)
         (unwind-protect (progn ,@body)
           (when diff-haven-session--current (diff-haven-session-quit))
           (delete-directory diff-haven-store-directory t))))))

(ert-deftest diff-haven-handoff-collect-fresh-and-stale ()
  (diff-haven-handoff-test--with s nil
    (should-not (diff-haven-handoff-get s))
    (diff-haven-handoff-collect s (diff-haven-handoff-test--body "1234567890abcdef") "1234567890abcdef99")
    (should-not (plist-get (diff-haven-handoff-get s) :stale))
    (diff-haven-handoff-collect s (diff-haven-handoff-test--body "1234567890abcdef") "fedcba9876543210")
    (should (plist-get (diff-haven-handoff-get s) :stale))
    (diff-haven-handoff-collect s "no handoff here" "fedcba9876543210")
    (should-not (diff-haven-handoff-get s))))

(ert-deftest diff-haven-handoff-start-marks-author ()
  (diff-haven-handoff-test--with s nil
    (diff-haven-handoff-collect s (diff-haven-handoff-test--body "1234567") "1234567")
    (should (equal (diff-haven-handoff-start s) "ok 1 of 1 steps"))
    (should (plist-get (diff-haven-session-walkthrough s) :author))
    (should (string-match-p "## Intent" (diff-haven-handoff-context-text s)))
    (should (string-match-p "\"abc\"" (diff-haven-handoff-context-text s)))))

(ert-deftest diff-haven-handoff-context-only-for-author-route ()
  (diff-haven-handoff-test--with s nil
    (diff-haven-handoff-collect s (diff-haven-handoff-test--body "1234567") "1234567")
    (should-not (diff-haven-handoff-context-text s))))

(ert-deftest diff-haven-handoff-card-labels-author ()
  (let ((step (list :path "a.el" :title "T" :body "B")))
    (should (string-match-p "AUTHOR WALKTHROUGH" (format "%s" (diff-haven-walkthrough--card step 1 1 80 t))))
    (should (string-match-p "AGENT WALKTHROUGH" (format "%s" (diff-haven-walkthrough--card step 1 1 80))))))

(ert-deftest diff-haven-handoff-bar-ready ()
  (diff-haven-handoff-test--with s nil
    (should-not (diff-haven-handoff--bar s))
    (diff-haven-handoff-collect s (diff-haven-handoff-test--body "1234567") "1234567")
    (should (string-match-p "WALK ready" (diff-haven-handoff--bar s)))
    (diff-haven-handoff-start s)
    (should-not (diff-haven-handoff--bar s))))

;;; W

(ert-deftest diff-haven-handoff-w-retry-keeps-author-route ()
  (diff-haven-handoff-test--with s nil
    (diff-haven-handoff-collect s (diff-haven-handoff-test--body "1234567") "1234567")
    (let (asked)
      (cl-letf (((symbol-function 'diff-haven-walkthrough-request) (lambda () (setq asked t)))
                ((symbol-function 'diff-haven-handoff-start) (lambda (_) "retry: loading a.el")))
        (diff-haven-walkthrough-agent-dwim)
        (should-not asked)))))

(ert-deftest diff-haven-handoff-w-plays-author-route ()
  (diff-haven-handoff-test--with s nil
    (diff-haven-handoff-collect s (diff-haven-handoff-test--body "1234567") "1234567")
    (let (asked)
      (cl-letf (((symbol-function 'diff-haven-walkthrough-request) (lambda () (setq asked t))))
        (diff-haven-walkthrough-agent-dwim)
        (should-not asked)
        (should (plist-get (diff-haven-session-walkthrough s) :author))))))

(ert-deftest diff-haven-handoff-w-prefix-asks-agent ()
  (diff-haven-handoff-test--with s nil
    (diff-haven-handoff-collect s (diff-haven-handoff-test--body "1234567") "1234567")
    (let (asked)
      (cl-letf (((symbol-function 'diff-haven-walkthrough-request) (lambda () (setq asked t))))
        (diff-haven-walkthrough-agent-dwim '(4))
        (should asked)))))

(ert-deftest diff-haven-handoff-w-stale-and-error ()
  (diff-haven-handoff-test--with s nil
    (let (asked)
      (cl-letf (((symbol-function 'diff-haven-walkthrough-request) (lambda () (setq asked t)))
                ((symbol-function 'read-key) (lambda (&rest _) ?x)))
        (diff-haven-handoff-collect s (diff-haven-handoff-test--body "1234567") "7654321")
        (diff-haven-walkthrough-agent-dwim)
        (should asked)
        (setq asked nil)
        (diff-haven-handoff-collect s (diff-haven-handoff-test--body "1234567" "{bad") "1234567")
        (diff-haven-walkthrough-agent-dwim)
        (should asked)
        (setq asked nil)
        (diff-haven-handoff-collect s (diff-haven-handoff-test--body "1234567") "7654321")
        (cl-letf (((symbol-function 'read-key) (lambda (&rest _) ?u)))
          (diff-haven-walkthrough-agent-dwim))
        (should-not asked)
        (should (plist-get (diff-haven-session-walkthrough s) :author))))))

(ert-deftest diff-haven-handoff-w-without-handoff-asks-agent ()
  (diff-haven-handoff-test--with s nil
    (let (asked)
      (cl-letf (((symbol-function 'diff-haven-walkthrough-request) (lambda () (setq asked t))))
        (diff-haven-walkthrough-agent-dwim)
        (should asked)))))

(ert-deftest diff-haven-handoff-git-range-local-file ()
  (let* ((repo (make-temp-file "handoff-repo" t))
         (default-directory (file-name-as-directory repo)))
    (unwind-protect
        (progn
          (call-process "git" nil nil nil "init" "-q")
          (let ((head "abcdef0123456789abcdef0123456789abcdef01"))
            (make-directory (expand-file-name ".git/review-handoffs" repo) t)
            (with-temp-file (expand-file-name (format ".git/review-handoffs/%s.json" head) repo)
              (insert diff-haven-handoff-test--route))
            (diff-haven-handoff-test--with s (list :kind 'git-range :directory repo :range "x"
                                               :revs (cons "0000000" head))
              (let ((h (diff-haven-handoff-get s)))
                (should h)
                (should-not (plist-get h :stale))
                (should (equal (diff-haven-handoff-start s) "ok 1 of 1 steps"))))
            (diff-haven-handoff-test--with s (list :kind 'git-range :directory repo :range "y"
                                               :revs (cons "0000000" "1111111111111111"))
              (should-not (diff-haven-handoff-get s))
              ;; The miss is remembered, not looked up again.
              (should (plist-get (plist-get (diff-haven-session-extensions s) :handoff) :none)))))
      (delete-directory repo t))))

(ert-deftest diff-haven-handoff-survives-store-round-trip ()
  (diff-haven-handoff-test--with s nil
    (diff-haven-handoff-collect s (diff-haven-handoff-test--body "1234567") "1234567")
    (let ((copy (copy-tree (diff-haven-session-extensions s))))
      (should (equal (car (read-from-string (prin1-to-string copy))) copy)))))

(ert-deftest diff-haven-handoff-missing-bar-only-for-prs-without-one ()
  (diff-haven-handoff-test--with s '(:kind forgejo :host "h" :owner "o" :repo "r" :number 1)
    (should-not (diff-haven-handoff--missing-bar s))
    (diff-haven-handoff-collect s "Just a description." "1234567")
    (should-not (diff-haven-handoff-get s))
    (should (string-match-p "no handoff" (diff-haven-handoff--missing-bar s)))
    (diff-haven-handoff-collect s (diff-haven-handoff-test--body "1234567") "1234567")
    (should-not (diff-haven-handoff--missing-bar s)))
  (diff-haven-handoff-test--with s nil
    (diff-haven-handoff-collect s "Just a description." "1234567")
    (should-not (diff-haven-handoff--missing-bar s))))
