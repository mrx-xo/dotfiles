;;; pr-workflow-test.el --- Shared PR workflow checks -*- lexical-binding: t; -*-
(require 'ert)
(require 'cl-lib)
(require 'forge)
(require 'forgejo-pull)
(require 'pr-workflow nil t)

(defmacro pr-test--github (&rest body)
  (declare (indent 0))
  `(with-temp-buffer
     (setq default-directory temporary-file-directory
           major-mode 'forge-pullreq-mode)
     (let* ((repo (forge-github-repository :id "repo" :forge "github.com"
                                         :githost "github.com" :apihost "api.github.com"
                                         :owner "team" :name "project"))
            (pr (forge-pullreq :id "pull" :repository "repo" :number 11
                              :title "Fix navigation" :base-ref "main" :state 'open))
            (forge-buffer-repository "repo")
            (forge-buffer-topic pr)
            (real-get-repository (symbol-function 'forge-get-repository)))
       (oset repo condition :tracked)
       ;; Isolate the DB lookup; keep Forge's PR and repository objects real.
       (cl-letf (((symbol-function 'forge-get-repository)
                  (lambda (object &rest args)
                    (if (or (eq object pr)
                            (and (eq object :id) (equal (car args) "repo")))
                        repo
                      (apply real-get-repository object args)))))
         ,@body))))

(defmacro pr-test--forgejo (&rest body)
  (declare (indent 0))
  `(with-temp-buffer
     (setq default-directory temporary-file-directory
           major-mode 'forgejo-pull-view-mode)
     (setq-local forgejo-repo--host "https://forge.example")
     (setq-local forgejo-repo--owner "team")
     (setq-local forgejo-repo--name "project")
     (setq-local forgejo-view--data '((number . 11)))
     ,@body))

(ert-deftest pr-context-uses-visited-github-pr-outside-checkout ()
  (pr-test--github
    (let ((c (mr-x/pr-context t)))
      (should (eq (plist-get c :backend) 'github))
      (should (eq (plist-get c :repository) repo))
      (should (= (plist-get c :number) 11)))))

(ert-deftest pr-context-recognizes-forgejo-detail-list-and-diff ()
  (pr-test--forgejo
    (should (eq (plist-get (mr-x/pr-context t) :backend) 'forgejo))
    (setq major-mode 'forgejo-pull-list-mode)
    (setq-local tabulated-list-format [("PR" 8 t)])
    (setq-local tabulated-list-entries '((12 ["12"])))
    (tabulated-list-print)
    (goto-char (point-min))
    (should (= (plist-get (mr-x/pr-context t) :number) 12))
    (setq major-mode 'diff-mode)
    (setq-local forgejo-diff--pr-number 13)
    (should (= (plist-get (mr-x/pr-context t) :number) 13))))

(ert-deftest pr-context-does-not-reuse-identity-for-unrelated-magit-diff ()
  (pr-test--github
    (let ((context (mr-x/pr-context t)))
      (setq major-mode 'magit-diff-mode forge-buffer-topic nil)
      (setq-local magit-buffer-diff-range "origin/main...refs/pullreqs/11")
      (setq-local mr-x/pr--diff-context
                  (plist-put context :range magit-buffer-diff-range))
      (should (= (plist-get (mr-x/pr-context t) :number) 11))
      (setq magit-buffer-diff-range "HEAD~1..HEAD")
      (cl-letf (((symbol-function 'forge-current-pullreq) (lambda (&rest _) pr)))
        (should-error (mr-x/pr-context t) :type 'user-error)))))

(ert-deftest pr-context-detail-actions-ignore-another-pr-mentioned-at-point ()
  (pr-test--github
    (let ((other (forge-pullreq :id "other" :number 99 :repository "repo")))
      (cl-letf (((symbol-function 'forge-current-pullreq) (lambda (&rest _) other)))
        (should (= (plist-get (mr-x/pr-context t) :number) 11))))))

(ert-deftest pr-forgejo-loading-detail-does-not-silently-drop-actions ()
  (pr-test--forgejo
    (cl-letf (((symbol-function 'forgejo-pull-view)
               (lambda (&rest _) (setq-local forgejo-view--data nil)))
              ((symbol-function 'forgejo-pull-view-diff)
               (lambda () (ert-fail "Diff ran before detail was ready"))))
      (should-error (mr-x/pr-diff) :type 'user-error))))

(ert-deftest pr-forgejo-local-repository-keeps-configured-web-port ()
  (with-temp-buffer
    (let ((repo (forge-forgejo-repository :id "fj" :forge "forge.example"
                                         :githost "forge.example" :apihost "forge.example/api/v1"
                                         :owner "team" :name "project"))
          (forgejo-hosts '(("http://forge.example:3000"))))
      (cl-letf (((symbol-function 'forge-get-repository) (lambda (&rest _) repo)))
        (should (equal (plist-get (mr-x/pr-context) :host) "http://forge.example:3000"))))))

(ert-deftest pr-list-prefix-picks-the-repository ()
  (pr-test--github
    (let ((chosen (file-name-as-directory (make-temp-file "pr-pick" t)))
          resolved-in listed)
      (cl-letf (((symbol-function 'mr-x/pr--read-repository) (lambda () chosen))
                ((symbol-function 'forge-get-repository)
                 (lambda (&rest _) (setq resolved-in default-directory) repo))
                ((symbol-function 'forge-topics-setup-buffer)
                 (lambda (r &rest _) (setq listed r)))
                ((symbol-function 'forge--pull) #'ignore))
        (mr-x/pr-list '(4))
        ;; The pick wins over the PR buffer the command was called from.
        (should (equal resolved-in chosen))
        (should (eq listed repo))))))

(ert-deftest pr-list-routes-to-each-provider ()
  (pr-test--github
    (let (listed pulled)
      (cl-letf (((symbol-function 'forge-topics-setup-buffer)
                 (lambda (r &rest _) (setq listed r)))
                ((symbol-function 'forge--pull) (lambda (r &rest _) (setq pulled r))))
        (mr-x/pr-list)
        (should (eq listed repo))
        (should (eq pulled repo)))))
  (pr-test--forgejo
    (let (calls)
      (cl-letf (((symbol-function 'forgejo-pull-list)
                 (lambda (owner name)
                   (push (list 'list forgejo-repo--host owner name) calls)))
                ((symbol-function 'forgejo-pull-refresh)
                 (lambda () (push 'refresh calls))))
        (mr-x/pr-list)
        ;; The forced refresh must follow the list, or merged PRs linger.
        (should (equal (reverse calls)
                       '((list "https://forge.example" "team" "project")
                         refresh)))))))

(defvar forgejo-db)
(defvar forgejo-db-dir)

(ert-deftest pr-forgejo-empty-open-sync-closes-cached-prs ()
  (let* ((dir (make-temp-file "forgejo-db-test" t))
         (forgejo-db-dir dir)
         (forgejo-db nil)
         (row (lambda (n state)
                `((id . ,n) (number . ,n) (title . ,(format "PR %d" n))
                  (state . ,state) (created_at . "2026-09-20T00:00:00Z")
                  (updated_at . "2026-09-20T00:00:00Z"))))
         (states (lambda (repo)
                   (forgejo-db--select
                    "SELECT number, state FROM issues
                     WHERE host = ? AND owner = ? AND repo = ? ORDER BY number"
                    (list "forge.example" "team" repo)))))
    (unwind-protect
        (progn
          (forgejo-db-save-issues "forge.example" "Team" "Project"
                                  (list (funcall row 1 "open") (funcall row 2 "open")) t)
          (forgejo-db-save-issues "forge.example" "team" "project"
                                  (list (funcall row 3 "open")))
          (forgejo-db-save-issues "forge.example" "team" "other"
                                  (list (funcall row 4 "open")) t)
          ;; Non-empty: only the PR the server no longer lists closes.
          (forgejo-db-close-missing "forge.example" "team" "project" '(2) t)
          (should (equal (funcall states "project")
                         '((1 "closed") (2 "open") (3 "open"))))
          ;; Empty: every open PR closes; issues and other repos are untouched.
          (forgejo-db-close-missing "forge.example" "Team" "Project" nil t)
          (should (equal (funcall states "project")
                         '((1 "closed") (2 "closed") (3 "open"))))
          (should (equal (funcall states "other") '((4 "open")))))
      (when (sqlitep forgejo-db) (sqlite-close forgejo-db))
      (delete-directory dir t))))

(ert-deftest pr-forgejo-approval-cancel-does-not-submit-empty-approval ()
  (pr-test--forgejo
    (cl-letf (((symbol-function 'mr-x/pr--visit) #'ignore)
              ((symbol-function 'forgejo-utils-read-body) (lambda (&rest _) nil))
              ((symbol-function 'forgejo-api-post)
               (lambda (&rest _) (ert-fail "Cancelled approval reached HTTP"))))
      (mr-x/pr-approve))))

(ert-deftest pr-forgejo-review-type-and-target-survive-composition ()
  (dolist (case '((mr-x/pr-approve . "APPROVED")
                  (mr-x/pr-request-changes . "REQUEST_CHANGES")))
    (pr-test--forgejo
      (let (request)
        (cl-letf (((symbol-function 'mr-x/pr--visit) #'ignore)
                  ((symbol-function 'forgejo-utils-read-body)
                   (lambda (&rest _)
                     (setq-local forgejo-repo--owner "different-team")
                     "Review text"))
                  ((symbol-function 'forgejo-api-post)
                   (lambda (host endpoint _params body &rest _)
                     (setq request (list host endpoint body)))))
          (funcall (car case))
          (should (equal (cadr request) "repos/team/project/pulls/11/reviews"))
          (should (equal (alist-get 'event (nth 2 request)) (cdr case))))))))

(defmacro pr-test--github-api (&rest body)
  (declare (indent 0))
  `(let ((accept t) sent prompt methods pulled
         (response '((merged . t)))
         (head (make-string 40 ?a)))
     (cl-letf (((symbol-function 'forge--rest)
                (lambda (_repo method endpoint &optional params &rest args)
                  (let ((callback (plist-get args :callback)))
                    (pcase (list method endpoint)
                      (`("GET" "/repos/:owner/:repo")
                       (funcall callback '((allow_merge_commit . t) (allow_squash_merge . :false)) nil))
                      (`("GET" "/repos/:owner/:repo/pulls/11")
                       (funcall callback `((state . "open") (mergeable . t) (title . "Fix navigation")
                                           (head . ((sha . ,head))) (base . ((ref . "main")))) nil))
                      (`("PUT" "/repos/:owner/:repo/pulls/11/merge")
                       (setq sent params) (funcall callback response nil))
                      (_ (ert-fail (format "Unexpected API request %s %s" method endpoint)))))))
               ((symbol-function 'completing-read)
                (lambda (_prompt choices &rest _) (setq methods choices) (car choices)))
               ((symbol-function 'yes-or-no-p) (lambda (text) (setq prompt text) accept))
               ((symbol-function 'forge--pull) (lambda (&rest _) (setq pulled t)))
               ((symbol-function 'magit-call-git)
                (lambda (&rest _) (ert-fail "Merge changed the checkout"))))
       ,@body)))

(ert-deftest pr-github-merge-confirms-and-pins-head-without-local-checkout ()
  (pr-test--github
    (pr-test--github-api
      (mr-x/pr-merge)
      (should (equal sent `((sha . ,head) (merge_method . "merge"))))
      (should (equal methods '("merge")))
      (should (string-match-p "team/project#11" prompt))
      (should (string-match-p "main" prompt))
      (should pulled))))

(ert-deftest pr-github-merge-cancel-and-server-refusal-never-report-success ()
  (pr-test--github
    (pr-test--github-api
      (setq accept nil)
      (mr-x/pr-merge)
      (should-not sent)
      (should-not pulled)))
  (pr-test--github
    (pr-test--github-api
      (setq response '((merged . :false) (message . "Checks pending")))
      (should-error (mr-x/pr-merge) :type 'user-error)
      (should-not pulled))))

(require 'diff-haven-changeset-test)

(ert-deftest pr-workflow-review-session-builds-forgejo-changeset ()
  (diff-haven-changeset-test--with-patch
    (let (started)
      (cl-letf (((symbol-function 'diff-haven-session-start) (lambda (src) (setq started src) nil))
                ((symbol-function 'diff-haven-panel-open) #'ignore))
        (mr-x/pr-review-session)
        (should (equal (diff-haven-changeset-name started) "forgejo"))
        (should (equal (diff-haven-changeset-range-label started) "team/project#41"))
        (should (equal (length (funcall (diff-haven-changeset-files started))) 4))))))

(ert-deftest pr-workflow-review-open-fetches-diff-and-starts-session ()
  (let (requested token-host reviewed)
    (cl-letf (((symbol-function 'forgejo-token) (lambda (host) (setq token-host host) "tok"))
              ((symbol-function 'url-retrieve)
               (lambda (url callback &rest _)
                 (setq requested (list url url-request-method
                                       (cdr (assoc "Authorization" url-request-extra-headers))))
                 (with-temp-buffer
                   (insert "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\ndiff --git a/x b/x\n")
                   (funcall callback nil))))
              ((symbol-function 'mr-x/pr-review-session)
               (lambda () (setq reviewed (list (buffer-name) forgejo-repo--host forgejo-repo--owner
                                               forgejo-repo--name forgejo-diff--pr-number
                                               (buffer-string))))))
      (unwind-protect
          (save-window-excursion
            (let ((shown (window-buffer (selected-window))))
              (dolist (suffix '("" "/" "/files#diff-1" "?tab=files" "#issuecomment-1"))
                (mr-x/pr-review-open
                 (concat "https://forge.example/team/project/pulls/7" suffix)))
              ;; Only the review frames appear; the invoking window keeps its buffer.
              (should (eq (window-buffer (selected-window)) shown)))
            (should (equal requested '("https://forge.example/api/v1/repos/team/project/pulls/7.diff"
                                       "GET" "token tok")))
            (should (equal token-host "https://forge.example"))
            (should (equal reviewed '("*forgejo-diff: team/project#7*" "https://forge.example"
                                      "team" "project" 7 "diff --git a/x b/x\n"))))
        (when (get-buffer "*forgejo-diff: team/project#7*")
          (kill-buffer "*forgejo-diff: team/project#7*"))))))

;; The review-open case above passes a host without a slash; a host from
;; `forgejo-hosts' may end in one.
(ert-deftest pr-workflow-forgejo-diff-request-trims-the-host ()
  (dolist (host '("https://forge.example" "https://forge.example/"))
    (let (token-host)
      (cl-letf (((symbol-function 'forgejo-token) (lambda (h) (setq token-host h) "tok")))
        (should (equal (mr-x/pr--forgejo-diff-request host "team" "project" 7 #'identity)
                       "https://forge.example/api/v1/repos/team/project/pulls/7.diff"))
        (should (equal token-host "https://forge.example"))))))

(ert-deftest pr-workflow-review-open-rejects-non-pr-url ()
  (dolist (url '("https://forge.example/team/project"
                 "https://forge.example/team/project/pulls/7.diff"
                 "https://forge.example/team/project/pulls/0"
                 "https://forge.example/team/project/issues/7"
                 "https://github.com/team/project/pulls/7"
                 "https://example.org/team/project/pull/7"))
    (should-error (mr-x/pr-review-open url) :type 'user-error)))

(ert-deftest pr-workflow-review-open-github-uses-linked-repository ()
  "Closest case: `pr-workflow-review-open-fetches-diff-and-starts-session'.
GitHub resolves a tracked repository and local clone rather than fetching
Forgejo's diff; it must never choose the invoking chat's repository."
  (pr-test--github
    (let (lookup reviewed opened)
      (cl-letf (((symbol-function 'forge-get-repository)
                 (lambda (&rest args) (setq lookup args) repo))
                ((symbol-function 'forge-get-pullreq)
                 (lambda (repository number)
                   (should (eq repository repo))
                   (should (= number 11))
                   pr))
                ((symbol-function 'forge-get-worktree)
                 (lambda (_) temporary-file-directory))
                ((symbol-function 'mr-x/pr--github-review-changeset)
                 (lambda (context) (setq reviewed context) 'changeset))
                ((symbol-function 'diff-haven-store-open)
                 (lambda (changeset) (setq opened changeset))))
        (mr-x/pr-review-open "https://github.com/team/project/pull/11/files#diff-1")
        (should (equal lookup '(("github.com" "team" "project") nil :tracked?)))
        (should (eq (plist-get reviewed :repository) repo))
        (should (eq (plist-get reviewed :pullreq) pr))
        (should (eq opened 'changeset))
        (setq opened nil)
        (cl-letf (((symbol-function 'forge-get-pullreq) (lambda (&rest _) nil)))
          (should-error (mr-x/pr-review-open "https://github.com/team/project/pull/11")
                        :type 'user-error))
        (cl-letf (((symbol-function 'forge-get-worktree) (lambda (_) nil)))
          (should-error (mr-x/pr-review-open "https://github.com/team/project/pull/11")
                        :type 'user-error))
        (should-not opened)))))

(ert-deftest pr-workflow-refresh-fetches-fresh-changeset-before-restoring-extensions ()
  (let ((diff-haven-session--current nil) callback opened completed)
    (cl-letf (((symbol-function 'forgejo-token) (lambda (_host) "test-token"))
              ((symbol-function 'url-retrieve)
               (lambda (_url fn &rest _) (setq callback fn)))
              ((symbol-function 'mr-x/pr-review-session)
               (lambda (&optional fresh) (setq opened fresh) 'fresh-session)))
      (unwind-protect
          (save-window-excursion
            (mr-x/pr--review-forgejo "https://forge.example" "team" "project" 7
                                     (lambda (session) (setq completed session)))
            (should-not completed)
            (with-temp-buffer
              (insert "HTTP/1.1 200 OK\r\n\r\ndiff --git a/x b/x\n")
              (funcall callback nil))
            (should opened)
            (should (eq completed 'fresh-session)))
        (when (get-buffer "*forgejo-diff: team/project#7*")
          (kill-buffer "*forgejo-diff: team/project#7*"))))))

(ert-deftest pr-workflow-review-session-builds-github-changeset-from-forge-shas ()
  (pr-test--github
    (oset pr base-rev "b1") (oset pr head-rev "h1") (oset pr head-ref "fix-nav")
    (let (args started)
      (cl-letf (((symbol-function 'forge-get-worktree) (lambda (_repo) "/tmp/project/"))
                ((symbol-function 'diff-haven-changeset-github-pr)
                 (lambda (&rest a) (setq args a) 'github-changeset))
                ((symbol-function 'diff-haven-store-open) (lambda (src) (setq started src) nil)))
        (should (mr-x/pr-review-available-p))
        (mr-x/pr-review-session)
        (should (eq started 'github-changeset))
        (should (equal (seq-take args 4) '("/tmp/project/" "team" "project" 11)))
        (should (equal (plist-get (nthcdr 4 args) :base-rev) "b1"))
        (should (equal (plist-get (nthcdr 4 args) :head-rev) "h1"))
        (should (equal (plist-get (nthcdr 4 args) :title) "Fix navigation"))
        (should (equal (plist-get (nthcdr 4 args) :head-ref) "fix-nav"))))))

(ert-deftest pr-workflow-github-review-needs-a-local-clone ()
  (pr-test--github
    (oset pr base-rev "b1") (oset pr head-rev "h1")
    (cl-letf (((symbol-function 'forge-get-worktree) (lambda (_repo) nil)))
      (should-error (mr-x/pr-review-session) :type 'user-error))))

(ert-deftest pr-workflow-review-session-rejects-non-forgejo-buffer ()
  (with-temp-buffer
    (should-error (mr-x/pr-review-session) :type 'user-error)))

(ert-deftest pr-workflow-review-git-range-prompts-and-starts ()
  (let (started)
    (cl-letf (((symbol-function 'diff-haven-session-start) (lambda (src) (setq started src) nil))
              ((symbol-function 'diff-haven-panel-open) #'ignore)
              ((symbol-function 'magit-toplevel) (lambda (&rest _) "/tmp/repo/"))
              ((symbol-function 'read-string)
               (lambda (&rest _) (ert-fail "Expected the range picker, not read-string")))
              ((symbol-function 'completing-read) (lambda (&rest _) "main...HEAD")))
      (mr-x/review-git-range)
      (should (equal (diff-haven-changeset-name started) "git"))
      (should (equal (diff-haven-changeset-range-label started) "main...HEAD")))))

(ert-deftest pr-workflow-range-picker-offers-annotated-presets-and-free-input ()
  (cl-letf (((symbol-function 'completing-read)
             (lambda (_prompt table predicate require-match initial history default &rest _)
               (should-not require-match)
               (should-not initial)
               (should (eq history 'mr-x/review-git-range-history))
               (should (equal default "Uncommitted changes"))
               (should (equal (all-completions "" table predicate)
                              '("Uncommitted changes" "Staged changes" "Latest commit"
                                "Last 3 commits" "Branch changes since main")))
               (let* ((metadata (completion-metadata "" table predicate))
                      (annotate (completion-metadata-get metadata 'annotation-function)))
                 (should (eq (completion-metadata-get metadata 'display-sort-function)
                             'identity))
                 (should (string-match-p "--staged" (funcall annotate "Staged changes")))
                 (should (string-match-p "HEAD~3\\.\\.HEAD"
                                         (funcall annotate "Last 3 commits"))))
               "Uncommitted changes")))
    (should (equal (mr-x/review--read-git-range) ""))))

(ert-deftest pr-workflow-range-picker-resolves-every-preset ()
  (dolist (case '(("Uncommitted changes" . "")
                  ("Staged changes" . "--staged")
                  ("Latest commit" . "HEAD")
                  ("Last 3 commits" . "HEAD~3..HEAD")
                  ("Branch changes since main" . "main...HEAD")))
    (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) (car case))))
      (should (equal (mr-x/review--read-git-range) (cdr case))))))

(ert-deftest pr-workflow-range-picker-accepts-blank-and-arbitrary-ranges ()
  (dolist (case '(("" . "") ("  " . "")
                  ("feature/my-topic" . "feature/my-topic")
                  (" origin/main...HEAD " . "origin/main...HEAD")
                  ("HEAD~7..HEAD~2" . "HEAD~7..HEAD~2")
                  ("--staged" . "--staged")))
    (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) (car case))))
      (should (equal (mr-x/review--read-git-range) (cdr case))))))

(ert-deftest pr-workflow-range-picker-starts-working-tree-and-staged-changesets ()
  (dolist (case '(("Uncommitted changes" . "working tree vs HEAD")
                  ("Staged changes" . "staged vs HEAD")))
    (let (started)
      (cl-letf (((symbol-function 'diff-haven-session-start) (lambda (src) (setq started src) nil))
                ((symbol-function 'magit-toplevel) (lambda (&rest _) "/tmp/repo/"))
                ((symbol-function 'completing-read) (lambda (&rest _) (car case))))
        (mr-x/review-git-range)
        (should (equal (diff-haven-changeset-range-label started) (cdr case)))))))

(ert-deftest pr-workflow-explicit-git-range-bypasses-picker ()
  (let (started)
    (cl-letf (((symbol-function 'diff-haven-session-start) (lambda (src) (setq started src) nil))
              ((symbol-function 'magit-toplevel) (lambda (&rest _) "/tmp/repo/"))
              ((symbol-function 'completing-read)
               (lambda (&rest _) (ert-fail "Explicit range opened a picker"))))
      (mr-x/review-git-range "HEAD~2..HEAD")
      (should (equal (diff-haven-changeset-range-label started) "HEAD~2..HEAD"))
      (mr-x/review-git-range "")
      (should (equal (diff-haven-changeset-range-label started) "working tree vs HEAD")))))

(ert-deftest pr-workflow-range-picker-cancel-does-not-start-a-session ()
  (let (started cancelled)
    (cl-letf (((symbol-function 'diff-haven-session-start) (lambda (&rest _) (setq started t)))
              ((symbol-function 'magit-toplevel) (lambda (&rest _) "/tmp/repo/"))
              ((symbol-function 'completing-read) (lambda (&rest _) (signal 'quit nil))))
      (condition-case nil (mr-x/review-git-range) (quit (setq cancelled t)))
      (should cancelled)
      (should-not started))))

(ert-deftest pr-workflow-hydra-has-review-keys-and-no-folding ()
  (should (fboundp 'mr-x/pr-review-session))
  (should (fboundp 'mr-x/review-git-range))
  (should-not (fboundp 'mr-x/pr-menu))
  (dolist (pair '(("r" . mr-x/review) ("d" . mr-x/pr-diff) ("l" . mr-x/pr-list)
                  ("g" . mr-x/pr-refresh) ("m" . mr-x/pr-merge)))
    (should (string-prefix-p (format "hydra-pr/%s" (cdr pair))
                             (symbol-name (lookup-key hydra-pr/keymap (kbd (car pair)))))))
  (should-not (fboundp 'mr-x/pr-diff-files))
  (should-not (fboundp 'mr-x/pr-diff-toggle-file)))

(ert-deftest pr-workflow-review-picks-pr-or-range ()
  (let (called)
    (cl-letf (((symbol-function 'mr-x/review-git-range) (lambda () (push 'range called)))
              ((symbol-function 'mr-x/pr-review-session) (lambda () (push 'patch called)))
              ((symbol-function 'mr-x/pr--review-forgejo)
               (lambda (&rest args) (push (cons 'fetch args) called))))
      ;; Outside a hosted repo: the range picker.
      (cl-letf (((symbol-function 'mr-x/pr-context) (lambda (&rest _) (user-error "No repo"))))
        (mr-x/review))
      ;; A repo but no PR selected: still the range picker.
      (cl-letf (((symbol-function 'mr-x/pr-context)
                 (lambda (&rest _) (list :backend 'forgejo :host "h" :owner "o" :name "n"))))
        (mr-x/review))
      ;; A Forgejo PR row or details: fetch it, no raw diff needed.
      (cl-letf (((symbol-function 'mr-x/pr-context)
                 (lambda (&rest _) (list :backend 'forgejo :host "h" :owner "o" :name "n" :number 7)))
                ((symbol-function 'mr-x/pr-review-available-p) #'ignore))
        (mr-x/review))
      ;; Already in its raw diff: review that patch.
      (cl-letf (((symbol-function 'mr-x/pr-context)
                 (lambda (&rest _) (list :backend 'forgejo :host "h" :owner "o" :name "n" :number 7)))
                ((symbol-function 'mr-x/pr-review-available-p) (lambda () t)))
        (mr-x/review))
      ;; A GitHub PR goes to its own review changeset.
      (cl-letf (((symbol-function 'mr-x/pr-context)
                 (lambda (&rest _) (list :backend 'github :number 3)))
                ((symbol-function 'mr-x/pr-review-available-p) #'ignore))
        (mr-x/review))
      (should (equal (nreverse called) '(range range (fetch "h" "o" "n" 7) patch patch))))))

;;;; PR actions from the review viewer

(require 'diff-haven-session)

(defun pr-test--session-buffer (recipe)
  "A pane buffer showing a review session whose changeset has RECIPE."
  (let ((buffer (generate-new-buffer " *pr-test-pane*")))
    (with-current-buffer buffer
      (setq default-directory temporary-file-directory)
      (setq-local diff-haven-pane--session
                  (make-diff-haven-session :changeset (make-diff-haven-changeset :recipe recipe)
                                           :files (vector) :current 0 :hunk 0
                                           :directory temporary-file-directory)))
    buffer))

(ert-deftest pr-context-comes-from-the-review-session-forgejo ()
  (let ((buffer (pr-test--session-buffer
                 '(:kind forgejo :host "https://forge.example" :owner "team" :repo "project" :number 7))))
    (unwind-protect
        (with-current-buffer buffer
          (let ((c (mr-x/pr-context t)))
            (should (eq (plist-get c :backend) 'forgejo))
            (should (equal (plist-get c :host) "https://forge.example"))
            (should (equal (plist-get c :owner) "team"))
            (should (equal (plist-get c :name) "project"))
            (should (= (plist-get c :number) 7))
            (should (equal (plist-get c :directory) temporary-file-directory))))
      (kill-buffer buffer))))

(ert-deftest pr-context-comes-from-the-review-session-github ()
  (pr-test--github
    (let ((buffer (pr-test--session-buffer
                   (list :kind 'github :directory temporary-file-directory
                         :owner "team" :name "project" :number 11))))
      (unwind-protect
          (cl-letf* ((get-repo (symbol-function 'forge-get-repository))
                     ((symbol-function 'forge-get-repository)
                      (lambda (object &rest args) (if (eq object :tracked?) repo (apply get-repo object args))))
                     ((symbol-function 'forge-get-pullreq) (lambda (&rest _) pr)))
            (with-current-buffer buffer
              (let ((c (mr-x/pr-context t)))
                (should (eq (plist-get c :backend) 'github))
                (should (eq (plist-get c :repository) repo))
                (should (eq (plist-get c :pullreq) pr))
                (should (= (plist-get c :number) 11)))))
        (kill-buffer buffer)))))

(ert-deftest pr-context-review-of-a-git-range-is-not-a-pr ()
  (let ((buffer (pr-test--session-buffer
                 (list :kind 'git-range :directory temporary-file-directory :range "main...HEAD"))))
    (unwind-protect
        (with-current-buffer buffer
          (should-not (mr-x/pr--session-context))
          (should-error (mr-x/review-pr-comment) :type 'user-error))
      (kill-buffer buffer))))

(ert-deftest pr-review-action-runs-in-the-main-frame-with-the-pane-current ()
  (let ((buffer (pr-test--session-buffer
                 '(:kind forgejo :host "https://forge.example" :owner "team" :repo "project" :number 7)))
        (main (selected-frame)) ran)
    (unwind-protect
        (cl-letf (((symbol-function 'diff-haven-session--other-frame) (lambda (_) main))
                  ((symbol-function 'select-frame-set-input-focus) (lambda (f) (push (list 'focus f) ran)))
                  ((symbol-function 'mr-x/pr-comment) (lambda () (push (list 'ran (current-buffer)) ran)))
                  ((symbol-function 'mr-x/pr-readiness-fetch) (lambda (&rest _) (push 'refetch ran))))
          (with-current-buffer buffer (mr-x/review-pr-comment))
          (should (equal (nreverse ran) (list (list 'focus main) (list 'ran buffer) 'refetch))))
      (kill-buffer buffer))))

(ert-deftest pr-review-merge-stays-in-the-review-frame ()
  ;; Merge only asks questions; they must appear where the user looks, in
  ;; the review frame, and the PR view must not take over a pane.
  (let ((buffer (pr-test--session-buffer
                 '(:kind forgejo :host "https://forge.example" :owner "team" :repo "project" :number 7)))
        (frame (selected-frame)) focused ran)
    (unwind-protect
        (cl-letf (((symbol-function 'diff-haven-session--other-frame) (lambda (_) 'other-frame))
                  ((symbol-function 'select-frame-set-input-focus) (lambda (f) (push f focused)))
                  ((symbol-function 'mr-x/pr-readiness-fetch) #'ignore)
                  ((symbol-function 'mr-x/pr-merge)
                   (lambda () (switch-to-buffer (get-buffer-create " *pr-view*"))
                     (push (list 'ran (selected-frame)) ran))))
          (let ((before (window-buffer (selected-window))))
            (with-current-buffer buffer (mr-x/review-pr-merge))
            (should-not focused)
            (should (equal ran (list (list 'ran frame))))
            ;; The window excursion put the earlier buffer back.
            (should (eq (window-buffer (selected-window)) before))))
      (kill-buffer buffer) (ignore-errors (kill-buffer " *pr-view*")))))

(ert-deftest pr-review-action-retries-while-the-pr-view-loads ()
  ;; The Forgejo PR view arrives asynchronously; the action tries again on
  ;; its own instead of asking for a second keypress.
  (let ((buffer (pr-test--session-buffer
                 '(:kind forgejo :host "https://forge.example" :owner "team" :repo "project" :number 7)))
        (attempts 0) timers)
    (unwind-protect
        (cl-letf (((symbol-function 'diff-haven-session--other-frame) (lambda (_) (selected-frame)))
                  ((symbol-function 'select-frame-set-input-focus) #'ignore)
                  ((symbol-function 'mr-x/pr-readiness-fetch) #'ignore)
                  ((symbol-function 'run-at-time) (lambda (_time _repeat fn &rest args) (push (cons fn args) timers)))
                  ((symbol-function 'mr-x/pr-comment)
                   (lambda () (cl-incf attempts)
                     (when (< attempts 3)
                       (user-error "PR details are loading; run the action again when they appear")))))
          (with-current-buffer buffer (mr-x/review-pr-comment))
          (should (= attempts 1))
          (while timers
            (let ((timer (pop timers))) (apply (car timer) (cdr timer))))
          (should (= attempts 3)))
      (kill-buffer buffer))))

(ert-deftest pr-review-action-gives-up-after-a-while ()
  (let ((buffer (pr-test--session-buffer
                 '(:kind forgejo :host "https://forge.example" :owner "team" :repo "project" :number 7)))
        (attempts 0) timers messages)
    (unwind-protect
        (cl-letf (((symbol-function 'diff-haven-session--other-frame) (lambda (_) (selected-frame)))
                  ((symbol-function 'select-frame-set-input-focus) #'ignore)
                  ((symbol-function 'mr-x/pr-readiness-fetch) #'ignore)
                  ((symbol-function 'run-at-time) (lambda (_time _repeat fn &rest args) (push (cons fn args) timers)))
                  ((symbol-function 'message) (lambda (fmt &rest args) (push (apply #'format fmt args) messages)))
                  ((symbol-function 'mr-x/pr-comment)
                   (lambda () (cl-incf attempts)
                     (user-error "PR details are loading; run the action again when they appear"))))
          (with-current-buffer buffer (mr-x/review-pr-comment))
          (while timers
            (let ((timer (pop timers))) (apply (car timer) (cdr timer))))
          (should (= attempts (1+ mr-x/review-pr-action-retries)))
          (should (seq-find (lambda (m) (string-match-p "did not load" m)) messages)))
      (kill-buffer buffer))))

;;;; Merge readiness

(ert-deftest pr-readiness-parses-forgejo ()
  (let ((ready (mr-x/pr-readiness--parse-forgejo
                '((state . "open") (merged . :json-false) (mergeable . t) (head . ((sha . "abc"))))
                '(((user . ((login . "ann"))) (state . "REQUEST_CHANGES"))
                  ((user . ((login . "ann"))) (state . "APPROVED"))
                  ((user . ((login . "bob"))) (state . "COMMENT"))
                  ((user . ((login . "cy"))) (state . "APPROVED") (dismissed . t)))
                '((state . "success") (statuses . (((state . "success"))))))))
    (should (equal ready '(:state open :mergeable t :checks success :approvals 1 :changes-requested nil))))
  ;; Conflicts, a standing request for changes, and pending checks.
  (let ((ready (mr-x/pr-readiness--parse-forgejo
                '((state . "open") (merged . :json-false) (mergeable . :json-false) (head . ((sha . "abc"))))
                '(((user . ((login . "ann"))) (state . "APPROVED"))
                  ((user . ((login . "ann"))) (state . "REQUEST_CHANGES")))
                '((state . "pending") (statuses . (((state . "pending"))))))))
    (should (equal ready '(:state open :mergeable nil :checks pending :approvals 0 :changes-requested t))))
  ;; Merged, and no checks at all: Forgejo sends null lists and :false.
  (should (equal (mr-x/pr-readiness--parse-forgejo
                  '((state . "closed") (merged . t) (mergeable . t) (draft . :false) (head . ((sha . "abc"))))
                  :null '((state . "") (statuses . :null)))
                 '(:state merged :mergeable t :checks nil :approvals 0 :changes-requested nil))))

;; Stubs forgejo-api-get: the path suffix in FAIL-ON (or nil) fails with MESSAGE.
(defun pr-test--fetch-recipe (fail-on message pr reviews status)
  "Run the Forgejo recipe fetch and return (CALLS PATHS)."
  (let ((calls nil) (paths nil)
        (recipe '(:kind forgejo :host "example.test" :owner "owner" :repo "repo" :number 7)))
    (cl-letf (((symbol-function 'forgejo-api-get)
               (lambda (host path _query callback &rest args)
                 (push (cons host path) paths)
                 (if (and fail-on (string-match-p fail-on path))
                     (funcall (plist-get args :error-callback) (list :message message))
                   (funcall callback
                            (cond ((string-suffix-p "/reviews" path) reviews)
                                  ((string-suffix-p "/status" path) status)
                                  (t pr))
                            nil)))))
      (mr-x/pr-readiness-fetch-recipe recipe (lambda (ready raw) (push (list ready raw) calls))))
    (list (nreverse calls) (nreverse paths))))

(ert-deftest pr-readiness-fetch-recipe-needs-no-session ()
  (let* ((pr '((state . "open") (merged . :json-false) (mergeable . t) (body . "handoff")
               (head . ((sha . "abc")))))
         (reviews '(((user . ((login . "ann"))) (state . "APPROVED"))))
         (status '((state . "success") (statuses . (((state . "success")))))))
    ;; Early call with the pull request, then one final call; no session anywhere.
    (let ((r (pr-test--fetch-recipe nil nil pr reviews status)))
      (should (equal (car r)
                     (list (list nil pr)
                           (list (mr-x/pr-readiness--parse-forgejo pr reviews status) pr))))
      (should (equal (cadr r)
                     '(("example.test" . "repos/owner/repo/pulls/7")
                       ("example.test" . "repos/owner/repo/pulls/7/reviews")
                       ("example.test" . "repos/owner/repo/commits/abc/status")))))
    ;; The pull request request fails: one call, no pull request.
    (should (equal (car (pr-test--fetch-recipe "/7\\'" "boom" pr reviews status))
                   '(((:error "boom") nil))))
    ;; Later requests fail: the early call, then the error with the pull request.
    (should (equal (car (pr-test--fetch-recipe "/reviews\\'" "boom" pr reviews status))
                   (list (list nil pr) (list '(:error "boom") pr))))
    (should (equal (car (pr-test--fetch-recipe "/status\\'" "boom" pr reviews status))
                   (list (list nil pr) (list '(:error "boom") pr)))))
  ;; An unsupported kind reports through the callback instead of signalling.
  (let ((got 'unset))
    (mr-x/pr-readiness-fetch-recipe '(:kind git-range) (lambda (ready raw) (setq got (list ready raw))))
    (should (eq (caar got) :error))
    (should (null (cadr got)))))

(ert-deftest pr-readiness-session-fetch-collects-handoff-despite-late-failure ()
  (let ((session (make-symbol "session")) (collected nil)
        (pr '((state . "open") (body . "handoff") (head . ((sha . "abc"))))))
    (cl-letf (((symbol-function 'mr-x/pr-handoff--collect)
               (lambda (s p) (push (list s p) collected)))
              ((symbol-function 'mr-x/pr-readiness--store) #'ignore)
              ((symbol-function 'message) #'ignore)
              ((symbol-function 'forgejo-api-get)
               (lambda (_host path _query callback &rest args)
                 (if (string-suffix-p "/status" path)
                     (funcall (plist-get args :error-callback) '(:message "boom"))
                   (funcall callback (if (string-suffix-p "/reviews" path) nil pr) nil)))))
      (mr-x/pr-readiness--fetch-forgejo
       session '(:kind forgejo :host "example.test" :owner "owner" :repo "repo" :number 7)))
    (should (equal collected (list (list session pr))))))

;; Unlike pr-readiness-session-fetch-collects-handoff-despite-late-failure,
;; re-review needs just one head check, and a notification without a live chat.
(ert-deftest pr-rereview-checks-only-the-target-and-notifies-without-focus ()
  (require 'agent-shell-notify)
  (let ((agent-shell-notify-display-asleep-function (lambda () nil))
        requests delivered result)
    (cl-letf (((symbol-function 'forgejo-api-get)
               (lambda (host path _query callback &rest _)
                 (push (list host path) requests)
                 (funcall callback '((head . ((sha . "new")))) nil)))
              ((symbol-function 'agent-shell-notify--deliver-plain)
               (lambda (title body) (push (list title body) delivered))))
      (funcall diff-haven-rereview-fetch-function
               '(:kind forgejo :host "https://test" :owner "me" :repo "proj" :number 9)
               (lambda (pr) (setq result pr)))
      (should (equal requests '(("https://test" "repos/me/proj/pulls/9"))))
      (should (equal result '((head . ((sha . "new"))))))
      (funcall diff-haven-rereview-notify-function "Test title" "Test body")
      (let ((agent-shell-notify-display-asleep-function (lambda () t)))
        (funcall diff-haven-rereview-notify-function "Sleeping" "Do not wake"))
      (should (equal delivered '(("Test title" "Test body")))))
    (let* ((recipe (list :kind 'github :directory default-directory :owner "me" :name "proj" :number 9))
           (live '((base . ((sha . "base"))) (head . ((sha . "fresh"))))))
      (cl-letf (((symbol-function 'forge-get-repository) (lambda (_) 'repo))
                ((symbol-function 'forge--rest)
                 (lambda (repo method path _ &rest opts)
                   (should (eq 'repo repo))
                   (should (equal method "GET"))
                   (should (equal path "/repos/:owner/:repo/pulls/9"))
                   (if-let* ((callback (plist-get opts :callback)))
                       (funcall callback live nil)
                     live)))
                ((symbol-function 'diff-haven-changeset-github-pr)
                 (lambda (_ _owner _name _number &rest args)
                   (list (plist-get args :base-rev) (plist-get args :head-rev)))))
        (funcall diff-haven-rereview-fetch-function recipe (lambda (pr) (setq result pr)))
        (should (equal result live))
        (should (equal (funcall diff-haven-rereview-open-function (list :recipe recipe))
                       '("base" "fresh")))))))

(ert-deftest pr-readiness-parses-github ()
  (let ((ready (mr-x/pr-readiness--parse-github
                '((state . "open") (merged . :json-false) (draft . :json-false) (mergeable . t)
                  (mergeable_state . "clean") (head . ((sha . "abc"))))
                '(((user . ((login . "ann"))) (state . "APPROVED"))
                  ((user . ((login . "bob"))) (state . "CHANGES_REQUESTED"))
                  ((user . ((login . "bob"))) (state . "DISMISSED")))
                '((state . "success") (statuses . (((state . "success")))))
                '((check_runs . (((status . "completed") (conclusion . "success"))
                                 ((status . "in_progress") (conclusion . nil))))))))
    (should (equal ready '(:state open :mergeable t :checks pending :approvals 1 :changes-requested nil))))
  ;; A failed check run wins; a draft; mergeable still computing.
  (let ((ready (mr-x/pr-readiness--parse-github
                '((state . "open") (merged . :false) (draft . t) (mergeable . nil)
                  (mergeable_state . "unknown") (head . ((sha . "abc"))))
                nil
                '((state . "pending") (statuses . nil))
                '((check_runs . (((status . "completed") (conclusion . "failure"))))))))
    (should (equal ready '(:state draft :mergeable unknown :checks failure :approvals 0 :changes-requested nil))))
  ;; GitHub's false spelling, and null check runs.
  (should (equal (plist-get (mr-x/pr-readiness--parse-github
                             '((state . "open") (merged . :false) (draft . :false) (mergeable . :false)
                               (head . ((sha . "abc"))))
                             nil '((statuses . :null)) '((check_runs . :null)))
                            :mergeable)
                 nil)))

(ert-deftest pr-readiness-text-reads-like-the-design ()
  (cl-flet ((plain (ready) (substring-no-properties (mr-x/pr-readiness--text ready))))
    (should (equal (plain '(:state open :mergeable t :checks success :approvals 2 :changes-requested nil))
                   "✓ mergeable   checks ✓   2 approved"))
    (should (equal (plain '(:state open :mergeable nil :checks pending :approvals 0 :changes-requested t))
                   "✗ conflicts   checks ● pending   changes requested"))
    (should (equal (plain '(:state merged :mergeable t :checks nil :approvals 1 :changes-requested nil))
                   "merged   1 approved"))
    (should (equal (plain '(:state draft :mergeable unknown :checks failure :approvals 0 :changes-requested nil))
                   "draft   checks ✗"))
    (should (equal (plain '(:error "boom")) "readiness ?"))))

(ert-deftest pr-readiness-segment-shows-only-for-pr-sessions ()
  (let* ((pr (make-diff-haven-session :changeset (make-diff-haven-changeset
                                                  :recipe '(:kind forgejo :host "h" :owner "o" :repo "r" :number 1))
                                      :files (vector) :current 0 :hunk 0))
         (range (make-diff-haven-session :changeset (make-diff-haven-changeset
                                                     :recipe '(:kind git-range :directory "/tmp/" :range "a..b"))
                                         :files (vector) :current 0 :hunk 0)))
    (clrhash mr-x/pr-readiness--table)
    (should-not (mr-x/pr-readiness-segment pr))
    (should-not (mr-x/pr-readiness-segment range))
    (puthash pr '(:state open :mergeable t :checks nil :approvals 0 :changes-requested nil)
             mr-x/pr-readiness--table)
    (should (equal (substring-no-properties (mr-x/pr-readiness-segment pr)) "✓ mergeable"))
    (should-not (mr-x/pr-readiness-segment range))))

(defconst pr-test--drafts
  '((:id 1 :path "src/a.el" :side new :line 12 :start-line nil :text "x" :body "One line.")
    (:id 2 :path "src/a.el" :side old :line 9 :start-line 7 :text "y" :body "A range.")))

(ert-deftest pr-forgejo-review-payload ()
  (let ((payload (mr-x/pr--forgejo-review-payload
                  '(:kind forgejo :host "https://h" :owner "o" :repo "r" :number 4 :revs ("base" "headsha"))
                  'request-changes "Please fix." pr-test--drafts)))
    (should (equal (alist-get 'event payload) "REQUEST_CHANGES"))
    (should (equal (alist-get 'body payload) "Please fix."))
    (should (equal (alist-get 'commit_id payload) "headsha"))
    (let ((comments (alist-get 'comments payload)))
      (should (vectorp comments))
      (should (equal (aref comments 0)
                     '((path . "src/a.el") (body . "One line.") (new_position . 12))))
      ;; Forgejo has no ranges: the last line, with the range named in the text.
      (should (equal (aref comments 1)
                     '((path . "src/a.el") (body . "Lines 7-9:\nA range.") (old_position . 9)))))))

(ert-deftest pr-forgejo-review-payload-events-and-empty-parts ()
  (let ((recipe '(:kind forgejo :host "https://h" :owner "o" :repo "r" :number 4)))
    (should (equal (alist-get 'event (mr-x/pr--forgejo-review-payload recipe 'approve "" nil)) "APPROVED"))
    (should (equal (alist-get 'event (mr-x/pr--forgejo-review-payload recipe 'comment "" nil)) "COMMENT"))
    ;; No head known yet and no summary: neither key is sent.
    (let ((payload (mr-x/pr--forgejo-review-payload recipe 'comment "" pr-test--drafts)))
      (should-not (assq 'commit_id payload))
      (should-not (assq 'body payload)))))

(ert-deftest pr-github-review-payload ()
  (let ((payload (mr-x/pr--github-review-payload
                  '(:kind github :owner "o" :name "r" :number 4 :head-rev "headsha")
                  'approve "" pr-test--drafts)))
    (should (equal (alist-get 'event payload) "APPROVE"))
    (should-not (assq 'body payload))
    (should (equal (alist-get 'commit_id payload) "headsha"))
    (let ((comments (alist-get 'comments payload)))
      (should (vectorp comments))
      (should (equal (aref comments 0)
                     '((path . "src/a.el") (body . "One line.") (line . 12) (side . "RIGHT"))))
      (should (equal (aref comments 1)
                     '((path . "src/a.el") (body . "A range.") (line . 9) (side . "LEFT")
                       (start_line . 7) (start_side . "LEFT")))))
    (should (equal (alist-get 'event (mr-x/pr--github-review-payload
                                      '(:kind github :number 4) 'request-changes "x" nil))
                   "REQUEST_CHANGES"))))

(ert-deftest pr-submit-review-posts-to-forgejo-and-reports ()
  (let* ((session (make-diff-haven-session
                   :changeset (make-diff-haven-changeset
                               :recipe '(:kind forgejo :host "https://h" :owner "o" :repo "r" :number 4))))
         posted ok failed)
    (cl-letf (((symbol-function 'forgejo-api-post)
               (lambda (host endpoint _params body callback &rest args)
                 (setq posted (list host endpoint body))
                 (if (equal (alist-get 'body body) "fail")
                     (funcall (plist-get args :error-callback) '(:message "422 nope"))
                   (funcall callback nil nil))))
              ((symbol-function 'mr-x/pr-readiness-fetch) #'ignore))
      (mr-x/pr-submit-review session 'comment "hello" pr-test--drafts
                             (lambda () (setq ok t)) (lambda (m) (setq failed m)))
      (should ok)
      (should (equal (nth 0 posted) "https://h"))
      (should (equal (nth 1 posted) "repos/o/r/pulls/4/reviews"))
      (mr-x/pr-submit-review session 'comment "fail" pr-test--drafts
                             #'ignore (lambda (m) (setq failed m)))
      (should (equal failed "422 nope")))))

(ert-deftest pr-viewer-actions-use-the-drafts-when-there-are-some ()
  (let* ((session (make-diff-haven-session
                   :changeset (make-diff-haven-changeset :recipe '(:kind forgejo :host "h" :owner "o" :repo "r" :number 4))))
         called)
    (with-temp-buffer
      (setq-local diff-haven-pane--session session)
      (cl-letf (((symbol-function 'diff-haven-comment-submit)
                 (lambda (s verdict) (setq called (list 'drafts (eq s session) verdict))))
                ((symbol-function 'mr-x/review-pr-action)
                 (lambda (command &rest _) (setq called (list 'plain command)))))
        (mr-x/review-pr-request-changes)
        (should (equal called '(drafts t request-changes)))
        (setf (diff-haven-session-comments session) '((:id 1)))
        (mr-x/review-pr-request-changes)
        (should (equal called '(drafts t request-changes)))
        (mr-x/review-pr-approve)
        (should (equal called '(drafts t approve)))
        (mr-x/review-pr-comment)
        (should (equal called '(drafts t comment)))
        ;; Fix requests for the author are not forge drafts: with only those,
        ;; request changes still uses the review composer; other actions stay plain.
        (setf (diff-haven-session-comments session) '((:id 2 :to author)))
        (mr-x/review-pr-request-changes)
        (should (equal called '(drafts t request-changes)))
        (mr-x/review-pr-approve)
        (should (equal called '(plain mr-x/pr-approve)))
        (mr-x/review-pr-comment)
        (should (equal called '(plain mr-x/pr-comment)))))))


(ert-deftest review-author-agent-old-name-still-loads ()
  "An agent-pr from before the diff-haven rename requires the old feature
and calls the old function names; both must still work."
  (require 'review-author-agent)
  (should (featurep 'diff-haven-author-agent))
  (dolist (pair '((review-author-agent-record . diff-haven-author-agent-record)
                  (review-author-agent-mark-start . diff-haven-author-agent-mark-start)))
    (should (eq (indirect-function (car pair)) (indirect-function (cdr pair))))))

(provide 'pr-workflow-test)
