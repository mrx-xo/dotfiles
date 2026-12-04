;;; review-inbox-test.el --- Forgejo and GitHub providers of the review inbox -*- lexical-binding: t; -*-
;; Every request is faked: `forgejo-api-get', Forge's database and the
;; readiness fetch are stubbed.  Hosts, owners and repositories are invented.
(require 'ert)
(require 'cl-lib)
(require 'forge)
(require 'forgejo-pull)
(require 'pr-workflow)
(require 'review-inbox)

(defconst review-inbox-test--host "https://example.test")
(defconst review-inbox-test--other "https://other.example.test")

(defconst review-inbox-test--fixture
  (expand-file-name "fixtures/forgejo-search-pulls.json"
                    (file-name-directory (or load-file-name buffer-file-name))))

(defun review-inbox-test--rows ()
  "The search rows of the fixture, decoded the way `forgejo-api-get' decodes them."
  (with-temp-buffer
    (insert-file-contents review-inbox-test--fixture)
    (json-parse-buffer :object-type 'alist :array-type 'list
                       :null-object :null :false-object :false)))

(defun review-inbox-test--item (number)
  "The fixture's pull request NUMBER as an item of the first host."
  (mr-x/review-inbox--forgejo-item
   review-inbox-test--host
   (seq-find (lambda (row) (eql (alist-get 'number row) number)) (review-inbox-test--rows))))

(defmacro review-inbox-test--with-hosts (hosts &rest body)
  "Run BODY with HOSTS as `forgejo-hosts' and no remembered completeness."
  (declare (indent 1))
  `(let ((forgejo-hosts (mapcar #'list ,hosts))
         (mr-x/review-inbox--forgejo-complete nil))
     ,@body))

(defun review-inbox-test--search-stub (answers &optional record)
  "A `forgejo-api-get' answering the search per host from ANSWERS.
ANSWERS maps a host to (ROWS . HEADERS), or to (:error MESSAGE).
RECORD, when given, is called with (HOST ENDPOINT PARAMS) of each call."
  (lambda (host endpoint params callback &rest args)
    (when record (funcall record (list host endpoint params)))
    (let ((answer (cdr (assoc host answers))))
      (if (eq (car answer) :error)
          (funcall (plist-get args :error-callback) (list :message (cadr answer)))
        (funcall callback (car answer) (cdr answer))))))

;;;; Forgejo items

(ert-deftest review-inbox-forgejo-item-from-search-row ()
  (dolist (row (review-inbox-test--rows))
    (let* ((item (mr-x/review-inbox--forgejo-item review-inbox-test--host row))
           (repository (alist-get 'repository row)))
      (should (equal (plist-get item :key)
                     (diff-haven-changeset-key
                      (list :kind 'forgejo :host review-inbox-test--host
                            :owner (alist-get 'owner repository) :repo (alist-get 'name repository)
                            :number (alist-get 'number row)))))
      (should (equal (plist-get item :project) (alist-get 'name repository)))
      (should (eq (plist-get item :state) 'waiting))
      (should (eq (plist-get item :provider) 'forgejo))
      (should (equal (plist-get item :title) (alist-get 'title row)))
      (should (eql (plist-get item :number) (alist-get 'number row)))
      (should (equal (plist-get item :updated)
                     (parse-iso8601-time-string (alist-get 'updated_at row)))))))

(ert-deftest review-inbox-forgejo-list-asks-each-host-once-and-keeps-a-failure-to-its-host ()
  (review-inbox-test--with-hosts (list review-inbox-test--host review-inbox-test--other)
    (let* ((calls nil) (answers nil)
           (rows (review-inbox-test--rows)))
      (cl-letf (((symbol-function 'forgejo-api-get)
                 (review-inbox-test--search-stub
                  `((,review-inbox-test--host . (,rows :total-count 2))
                    (,review-inbox-test--other . (:error "HTTP 500 Internal Server Error")))
                  (lambda (call) (push call calls)))))
        (mr-x/review-inbox-forgejo-list (lambda (answer) (push answer answers))))
      (should (= (length calls) 2))
      (dolist (call calls)
        (should (equal (nth 1 call) "repos/issues/search"))
        (should (equal (cdr (assoc "type" (nth 2 call))) "pulls"))
        (should (equal (cdr (assoc "state" (nth 2 call))) "open"))
        (should (equal (cdr (assoc "limit" (nth 2 call))) "50")))
      (should (= (length answers) 1))
      (let* ((answer (car answers))
             (errors (seq-filter (lambda (i) (plist-get i :error)) answer))
             (items (seq-remove (lambda (i) (plist-get i :error)) answer)))
        (should (= (length items) 2))
        (should (equal (mapcar (lambda (i) (plist-get i :project)) items) '("repo" "tools")))
        (should (= (length errors) 1))
        (should (string-match-p "HTTP 500" (plist-get (car errors) :error)))
        (should (eq (plist-get (car errors) :provider) 'forgejo)))
      ;; Only the host that answered completely covers its pull requests.
      (should (mr-x/review-inbox--forgejo-covers
               (list :kind 'forgejo :host review-inbox-test--host :owner "owner" :repo "repo" :number 99)))
      (should-not (mr-x/review-inbox--forgejo-covers
                   (list :kind 'forgejo :host review-inbox-test--other :owner "owner" :repo "repo" :number 99))))))

(ert-deftest review-inbox-forgejo-covers-only-complete-answers-of-known-hosts ()
  (review-inbox-test--with-hosts (list review-inbox-test--host review-inbox-test--other)
    (let* ((row (car (review-inbox-test--rows)))
           (full (make-list 50 row))
           (recipe (lambda (host) (list :kind 'forgejo :host host :owner "owner" :repo "repo" :number 99))))
      (cl-letf (((symbol-function 'forgejo-api-get)
                 (review-inbox-test--search-stub
                  `((,review-inbox-test--host . (,full :total-count 50))
                    (,review-inbox-test--other . ((,row) :total-count 12))))))
        (mr-x/review-inbox-forgejo-list #'ignore))
      ;; A full page, or a larger total, may hide open pull requests.
      (should-not (mr-x/review-inbox--forgejo-covers (funcall recipe review-inbox-test--host)))
      (should-not (mr-x/review-inbox--forgejo-covers (funcall recipe review-inbox-test--other)))
      (cl-letf (((symbol-function 'forgejo-api-get)
                 (review-inbox-test--search-stub
                  `((,review-inbox-test--host . ((,row) :total-count nil))
                    (,review-inbox-test--other . ((,row) :total-count 1))))))
        (mr-x/review-inbox-forgejo-list #'ignore))
      (should (mr-x/review-inbox--forgejo-covers (funcall recipe review-inbox-test--host)))
      (should (mr-x/review-inbox--forgejo-covers (funcall recipe (concat review-inbox-test--other "/"))))
      (should-not (mr-x/review-inbox--forgejo-covers (funcall recipe "https://unknown.example.test")))
      (should-not (mr-x/review-inbox--forgejo-covers
                   (list :kind 'github :owner "owner" :name "repo" :number 99))))))

(ert-deftest review-inbox-providers-registered-with-covers ()
  (dolist (name '(forgejo github))
    (let ((provider (alist-get name diff-haven-providers)))
      (should provider)
      (dolist (key '(:list :details :open :covers))
        (should (functionp (plist-get provider key)))))))

;;;; Details

(defmacro review-inbox-test--with-fetches (ready files &rest body)
  "Run BODY with the readiness fetch answering READY and the file list FILES.
READY nil makes the readiness fetch fail; FILES nil makes the file list fail.
`fetches' counts file list requests inside BODY."
  (declare (indent 2))
  `(let ((fetches 0))
     (cl-letf (((symbol-function 'mr-x/pr-readiness-fetch-recipe)
                (lambda (_recipe callback)
                  (let ((pr '((body . "Fresh body.") (comments . 4) (review_comments . 1)
                              (additions . 12) (deletions . 3)
                              (head (ref . "feature")) (base (ref . "main")))))
                    (funcall callback nil pr)
                    (funcall callback (or ,ready '(:error "HTTP 502")) pr))))
               ((symbol-function 'forgejo-api-get-all)
                (lambda (_host _endpoint _params callback)
                  (cl-incf fetches)
                  (if ,files
                      (funcall callback ,files '(:total-count 1))
                    (funcall callback nil '(:partial t :error (:message "HTTP 500")))))))
       ,@body)))

(defun review-inbox-test--details (item)
  "Every answer of the details of ITEM, oldest first."
  (let ((answers nil))
    (mr-x/review-inbox--details item (lambda (details) (push details answers)))
    (nreverse answers)))

(defconst review-inbox-test--ready
  '(:state open :mergeable t :checks success :approvals 1 :changes-requested nil))

(defconst review-inbox-test--files
  '(((filename . "tool.el") (status . "modified") (additions . 10) (deletions . 2))
    ((filename . "tool-test.el") (status . "added") (additions . 2) (deletions . 1))))

(ert-deftest review-inbox-details-with-handoff-arrive-in-parts ()
  (let ((mr-x/review-inbox--files-cache (make-hash-table :test #'equal))
        (item (review-inbox-test--item 7)))
    (review-inbox-test--with-fetches review-inbox-test--ready review-inbox-test--files
      (let* ((answers (review-inbox-test--details item))
             (first (car answers))
             (last (car (last answers))))
        ;; At once, from the search row.
        (should (equal (plist-get (plist-get first :handoff) :head) "1234567890abcdef"))
        (should (equal (plist-get first :handoff)
                       (diff-haven-handoff-parse (plist-get item :body))))
        (should (string-match-p "Waits for the lock" (plist-get first :description)))
        (should-not (string-match-p "review-handoff" (plist-get first :description)))
        (should (equal (mapcar #'cadr (plist-get first :actions))
                       '("approve" "merge" "comment" "request changes" "browser")))
        (should (cl-every (lambda (a) (commandp (nth 2 a))) (plist-get first :actions)))
        (should-not (plist-get first :checks))
        ;; Every answer carries the whole plist so far.
        (should (> (length answers) 3))
        (dolist (answer answers) (should (plist-get answer :actions)))
        (should (equal (plist-get last :description) "Fresh body."))
        (should-not (plist-get last :handoff))
        (should (= (plist-get last :discussion-count) 5))
        (should (equal (plist-get last :branches) "feature → main"))
        (should (plist-get last :checks))
        (should (equal (plist-get last :readiness) review-inbox-test--ready))
        (should (equal (plist-get last :files)
                       '((:path "tool.el" :status modified :added 10 :removed 2)
                         (:path "tool-test.el" :status added :added 2 :removed 1))))))))

(ert-deftest review-inbox-details-without-handoff-give-the-description ()
  (let ((mr-x/review-inbox--files-cache (make-hash-table :test #'equal))
        (item (review-inbox-test--item 3)))
    (cl-letf (((symbol-function 'mr-x/pr-readiness-fetch-recipe) #'ignore)
              ((symbol-function 'forgejo-api-get-all) #'ignore))
      (let ((answers (review-inbox-test--details item)))
        (should (= (length answers) 1))
        (should (equal (plist-get (car answers) :description)
                       "Reads the widget list from the settings file."))
        (should-not (plist-get (car answers) :handoff))
        (should (= (plist-get (car answers) :discussion-count) 2))))))

(ert-deftest review-inbox-details-failed-parts-add-nothing ()
  (let ((mr-x/review-inbox--files-cache (make-hash-table :test #'equal))
        (item (review-inbox-test--item 3)))
    (review-inbox-test--with-fetches nil nil
      (let ((last (car (last (review-inbox-test--details item)))))
        (should-not (plist-get last :checks))
        (should-not (plist-get last :files))
        (should (equal (plist-get last :description) "Fresh body."))))
    ;; A fetch that signals is a failed part too.
    (cl-letf (((symbol-function 'mr-x/pr-readiness-fetch-recipe) (lambda (&rest _) (error "Boom")))
              ((symbol-function 'forgejo-api-get-all) (lambda (&rest _) (error "Boom"))))
      (should (plist-get (car (last (review-inbox-test--details item))) :actions)))))

(ert-deftest review-inbox-details-file-list-requested-once-per-key-and-update ()
  (let ((mr-x/review-inbox--files-cache (make-hash-table :test #'equal))
        (item (review-inbox-test--item 7)))
    (review-inbox-test--with-fetches review-inbox-test--ready review-inbox-test--files
      (review-inbox-test--details item)
      (let ((again (review-inbox-test--details item)))
        (should (= fetches 1))
        (should (plist-get (car (last again)) :files)))
      (review-inbox-test--details (plist-put (copy-sequence item) :updated (current-time)))
      (should (= fetches 2)))
    ;; A failed list is asked for again.
    (review-inbox-test--with-fetches review-inbox-test--ready nil
      (let ((item (review-inbox-test--item 3)))
        (review-inbox-test--details item)
        (review-inbox-test--details item)
        (should (= fetches 2))))))

;;;; Actions

(defun review-inbox-test--action (item label)
  "The command of ITEM's action LABEL."
  (nth 2 (seq-find (lambda (a) (equal (nth 1 a) label))
                   (mr-x/review-inbox--actions item))))

(ert-deftest review-inbox-actions-act-on-the-item ()
  (let ((item (review-inbox-test--item 7)))
    (with-temp-buffer
      (setq default-directory temporary-file-directory)
      (dolist (pair '(("approve" . mr-x/pr-approve) ("merge" . mr-x/pr-merge)
                      ("comment" . mr-x/pr-comment) ("request changes" . mr-x/pr-request-changes)))
        (let ((seen nil))
          (cl-letf (((symbol-function (cdr pair)) (lambda () (setq seen (mr-x/pr-context t)))))
            (funcall (review-inbox-test--action item (car pair))))
          (should (eq (plist-get seen :backend) 'forgejo))
          (should (equal (plist-get seen :host) review-inbox-test--host))
          (should (equal (plist-get seen :owner) "owner"))
          (should (equal (plist-get seen :name) "tools"))
          (should (= (plist-get seen :number) 7))))
      (let ((opened nil))
        (cl-letf (((symbol-function 'forgejo-utils-browse-pull)
                   (lambda (&rest args) (setq opened args))))
          (funcall (review-inbox-test--action item "browser")))
        (should (equal opened (list review-inbox-test--host "owner" "tools" 7)))))))

(ert-deftest review-inbox-actions-retry-while-the-pull-request-loads ()
  (let ((item (review-inbox-test--item 7))
        (mr-x/pr-action-retry-delay 0)
        (tries 0))
    (with-temp-buffer
      (cl-letf (((symbol-function 'mr-x/pr-approve)
                 (lambda ()
                   (when (< (cl-incf tries) 3)
                     (user-error "PR details are loading; run the action again when they appear")))))
        (funcall (review-inbox-test--action item "approve"))
        (let ((deadline (+ (float-time) 2)))
          (while (and (< tries 3) (< (float-time) deadline))
            (accept-process-output nil 0.01))))
      (should (= tries 3)))))

(ert-deftest review-inbox-closed-paused-row-uses-its-record ()
  ;; The package's orphan row for a paused review no longer listed: no
  ;; :recipe or :body of its own, the recipe only in the saved record.
  (let* ((mr-x/review-inbox--files-cache (make-hash-table :test #'equal))
         (recipe (list :kind 'forgejo :host review-inbox-test--host :owner "owner" :repo "tools" :number 7))
         (item (list :provider 'forgejo :key (diff-haven-changeset-key recipe) :project "tools"
                     :title "Teach the tool to wait" :number 7 :state 'waiting
                     :closed t :orphan t
                     :paused (list :record (list :key (diff-haven-changeset-key recipe) :recipe recipe)
                                   :place "1 of 2 files viewed")))
         (asked nil))
    (review-inbox-test--with-fetches review-inbox-test--ready review-inbox-test--files
      (cl-letf* ((fetch (symbol-function 'mr-x/pr-readiness-fetch-recipe))
                 ((symbol-function 'mr-x/pr-readiness-fetch-recipe)
                  (lambda (r callback) (setq asked r) (funcall fetch r callback))))
        (let* ((answers (review-inbox-test--details item))
               (last (car (last answers))))
          (should (equal asked recipe))
          (should (= fetches 1))
          (should (plist-get last :files))
          (should (plist-get last :checks))
          (should (equal (plist-get last :description) "Fresh body."))
          (dolist (answer answers)
            (should (equal (mapcar #'cadr (plist-get answer :actions)) '("browser"))))
          (let ((opened nil))
            (with-temp-buffer
              (cl-letf (((symbol-function 'forgejo-utils-browse-pull)
                         (lambda (&rest args) (setq opened args))))
                (funcall (nth 2 (car (plist-get last :actions))))))
            (should (equal opened (list review-inbox-test--host "owner" "tools" 7)))))))))

;;;; Opening

(ert-deftest review-inbox-forgejo-open-needs-no-checkout ()
  (let* ((item (review-inbox-test--item 3))
         (default-directory (file-name-as-directory (make-temp-file "inbox-no-clone" t)))
         (diff-haven-inbox-directories nil))
    (unwind-protect
        (cl-letf (((symbol-function 'mr-x/review-inbox--forgejo-patch-files)
                   (lambda (host owner repo number)
                     (should (equal (list host owner repo number)
                                    (list review-inbox-test--host "owner" "repo" 3)))
                     '((:path "a.el" :old-path "a.el" :kind modified :blobs ("aaaaaaa" "bbbbbbb"))))))
          (let ((changeset (funcall (plist-get (alist-get 'forgejo diff-haven-providers) :open) item)))
            (should (diff-haven-changeset-p changeset))
            (should (equal (diff-haven-changeset-key (diff-haven-changeset-recipe changeset))
                           (plist-get item :key)))
            (should (equal (diff-haven-changeset-title changeset) "Parse the widget list"))
            ;; No clone of this repository here: no real files, still a review.
            (should-not (diff-haven-changeset-checkout-root changeset 'new))))
      (delete-directory default-directory t))))

;;;; GitHub

(defmacro review-inbox-test--with-github (&rest body)
  "Run BODY with a tracked GitHub repository in a temporary known project.
`dir' is the project, `repo' and `pr' Forge objects, `other' an untracked project.
`forge--pull' is stubbed: `pulls' holds (REPO . CALLBACK) of each pull started."
  (declare (indent 0))
  `(let* ((dir (file-name-as-directory (make-temp-file "inbox-github" t)))
          (other (file-name-as-directory (make-temp-file "inbox-plain" t)))
          (diff-haven-inbox-directories (list dir other))
          (mr-x/review-inbox--github-listed nil)
          (mr-x/review-inbox--github-pulled nil)
          (pulls nil)
          (repo (forge-github-repository :id "repo-id" :forge "github.com"
                                         :githost "github.com" :apihost "api.github.com"
                                         :owner "owner" :name "repo"))
          (pr (forge-pullreq :id "pr-id" :repository "repo-id" :number 5
                             :title "Count the widgets" :state 'open
                             :updated "2026-12-02T12:00:00Z" :body "Counts them."
                             :base-ref "main" :head-ref "count")))
     (unwind-protect
         (cl-letf (((symbol-function 'forge-get-repository)
                    (lambda (&rest _)
                      (and (equal (file-name-as-directory default-directory) dir) repo)))
                   ((symbol-function 'forge-get-pullreq)
                    (lambda (r number) (and (eq r repo) (= number 5) pr)))
                   ((symbol-function 'mr-x/review-inbox--github-open-pullreqs)
                    (lambda (r) (and (eq r repo) (list pr))))
                   ((symbol-function 'forge--pull)
                    (lambda (r &optional callback _since) (push (cons r callback) pulls))))
           ,@body)
       (delete-directory dir t)
       (delete-directory other t))))

(defun review-inbox-test--github-answer ()
  "The GitHub provider's answer, waited for."
  (let ((answer 'none) (deadline (+ (float-time) 2)))
    (mr-x/review-inbox-github-list (lambda (a) (setq answer a)))
    (while (and (eq answer 'none) (< (float-time) deadline))
      (accept-process-output nil 0.01))
    answer))

(ert-deftest review-inbox-github-items-from-forge-database ()
  (review-inbox-test--with-github
    (let ((items (review-inbox-test--github-answer)))
      (should (= (length items) 1))
      (let ((item (car items)))
        (should (equal (plist-get item :key)
                       (diff-haven-changeset-key
                        (list :kind 'github :owner "owner" :name "repo" :number 5))))
        (should (equal (plist-get item :project) "repo"))
        (should (equal (plist-get item :title) "Count the widgets"))
        (should (eq (plist-get item :state) 'waiting))
        (should (equal (plist-get item :updated) (parse-iso8601-time-string "2026-12-02T12:00:00Z")))))
    (should (mr-x/review-inbox--github-covers
             (list :kind 'github :directory dir :owner "owner" :name "repo" :number 9)))
    (should-not (mr-x/review-inbox--github-covers
                 (list :kind 'github :directory dir :owner "owner" :name "elsewhere" :number 9)))
    (should-not (mr-x/review-inbox--github-covers
                 (list :kind 'forgejo :host review-inbox-test--host :owner "owner" :repo "repo" :number 9)))))

(ert-deftest review-inbox-github-open-without-clone-names-the-repository ()
  (review-inbox-test--with-github
    (let ((item (car (review-inbox-test--github-answer))))
      (cl-letf (((symbol-function 'forge-get-worktree) #'ignore))
        (let ((err (should-error (funcall (plist-get (alist-get 'github diff-haven-providers) :open) item)
                                 :type 'user-error)))
          (should (string-match-p "owner/repo" (error-message-string err))))))))

;; Kept: the pull runs in the background and answers again.
(ert-deftest review-inbox-github-pulls-in-the-background-and-answers-again ()
  (review-inbox-test--with-github
    (let ((answers nil) (deadline (+ (float-time) 2)))
      (mr-x/review-inbox-github-list (lambda (a) (push a answers)))
      (while (and (null answers) (< (float-time) deadline))
        (accept-process-output nil 0.01))
      (should (= (length answers) 1))
      (should (= (length pulls) 1))
      (should (eq (car (car pulls)) repo))
      ;; The pull finishes: a second answer, from the database.
      (funcall (cdr (car pulls)) repo)
      (should (= (length answers) 2))
      (should (equal (plist-get (car (car answers)) :key)
                     (plist-get (car (cadr answers)) :key)))
      ;; Listing again within the interval answers but does not pull.
      (should (equal (review-inbox-test--github-answer) (car answers)))
      (should (= (length pulls) 1))
      ;; Past the interval it pulls again; a pull that signals is only a message.
      (let ((mr-x/review-inbox-github-refresh-interval 0)
            (messages nil))
        (cl-letf (((symbol-function 'forge--pull) (lambda (&rest _) (error "Offline")))
                  ((symbol-function 'message)
                   (lambda (fmt &rest args) (push (apply #'format fmt args) messages))))
          (should (review-inbox-test--github-answer))
          (let ((deadline (+ (float-time) 1)))
            (while (and (null messages) (< (float-time) deadline))
              (accept-process-output nil 0.01))))
        (should (seq-find (lambda (m) (string-match-p "pulling owner/repo failed" m)) messages))))))

;;;; Loading

(ert-deftest review-inbox-loads-without-forge-forgejo-or-agent-shell ()
  (let* ((emacs (expand-file-name invocation-name invocation-directory))
         (lisp (file-name-directory (locate-library "review-inbox")))
         (haven (file-name-directory (locate-library "diff-haven-inbox")))
         (status (call-process emacs nil nil nil "--batch" "-Q" "-L" lisp "-L" haven
                               "-l" "review-inbox"
                               "--eval" "(kill-emacs (if (or (featurep 'forge) (featurep 'forgejo-api) (featurep 'agent-shell) (not (alist-get 'forgejo diff-haven-providers))) 1 0))")))
    (should (eql status 0))))

(provide 'review-inbox-test)
;;; review-inbox-test.el ends here
