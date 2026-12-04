;;; review-inbox.el --- Forgejo and GitHub pull requests in the review inbox -*- lexical-binding: t; -*-

;;; Commentary:
;; Two providers for Diff Haven's review inbox, registered at load:
;;
;; - `forgejo': the open pull requests of every repository of each host in
;;   `forgejo-hosts', one search request per host, through the forgejo
;;   package's own API function and credentials.
;; - `github': the open pull requests of the GitHub repositories Forge
;;   tracks among `diff-haven-inbox-directories', read from Forge's database.
;;
;; A page's details arrive in parts: the description, handoff and actions
;; at once from the listed row; then the fresh pull request, its readiness
;; (through `mr-x/pr-readiness-fetch-recipe') and its file list.  The file
;; list is cached here by item key and update time.
;;
;; This file loads without forge, forgejo or pr-workflow: those are reached
;; only when a provider runs, which the config does after loading them.

;;; Code:
(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'parse-time)
(require 'url)
(require 'diff-haven-changeset)
(require 'diff-haven-handoff)
(require 'diff-haven-inbox)
(require 'diff-haven-provider-git)

(defvar forgejo-hosts)
(defvar mr-x/pr-recipe)
(defvar mr-x/review-pr-action-retries)
(declare-function forgejo-api-get "forgejo-api")
(declare-function forgejo-api-get-all "forgejo-api")
(declare-function forgejo-utils-browse-pull "forgejo-utils")
(declare-function forge-get-repository "forge-repo")
(declare-function forge-github-repository-p "forge-github")
(declare-function forge--list-topics "forge-topic")
(declare-function forge--topics-spec "forge-topic")
(declare-function forge--rest "forge-client")
(declare-function forge--pull "forge-commands")
(declare-function forge-browse-topic "forge-commands")
(declare-function eieio-oref "eieio-core")
(declare-function mr-x/pr-context "pr-workflow")
(declare-function mr-x/pr-run-retrying "pr-workflow")
(declare-function mr-x/pr--forgejo-diff-request "pr-workflow")
(declare-function mr-x/pr--response-body "pr-workflow")
(declare-function mr-x/pr--recipe-context "pr-workflow")
(declare-function mr-x/pr--github-review-changeset "pr-workflow")
(declare-function mr-x/pr-readiness-fetch-recipe "pr-workflow")
(declare-function mr-x/pr-readiness--text "pr-workflow")
(declare-function mr-x/pr-approve "pr-workflow")
(declare-function mr-x/pr-merge "pr-workflow")
(declare-function mr-x/pr-comment "pr-workflow")
(declare-function mr-x/pr-request-changes "pr-workflow")

;;;; Shared

(defun mr-x/review-inbox--time (string)
  "The time an ISO 8601 STRING names, or nil."
  (and (stringp string) (ignore-errors (parse-iso8601-time-string string))))

(defun mr-x/review-inbox--number (value)
  "VALUE when it is a number, else nil (JSON null decodes as a keyword)."
  (and (numberp value) value))

(defun mr-x/review-inbox--slot (object slot)
  "The value of SLOT of the Forge OBJECT; Forge's classes load later."
  (eieio-oref object slot))

(defun mr-x/review-inbox--directories ()
  "The known local project directories, from `diff-haven-inbox-directories'."
  (let ((dirs (if (functionp diff-haven-inbox-directories)
                  (funcall diff-haven-inbox-directories)
                diff-haven-inbox-directories)))
    (delete-dups (mapcar (lambda (d) (file-name-as-directory (expand-file-name d)))
                         (seq-filter (lambda (d) (and (not (file-remote-p d)) (file-directory-p d)))
                                     dirs)))))

(defun mr-x/review-inbox--body-details (body)
  "Details from a pull request BODY: :description and :handoff.
With a handoff block, the description is BODY without the hidden route."
  (let* ((body (and (stringp body) body))
         (handoff (diff-haven-handoff-parse body)))
    (list :description
          (and body (string-trim
                     (if handoff
                         (replace-regexp-in-string
                          "<!--[ \t]*review-handoff[ \t]+v1\\(?:.\\|\n\\)*?-->" "" body)
                       body)))
          :handoff handoff)))

(defun mr-x/review-inbox--pr-details (pr)
  "Details from the API alist PR of a pull request: body, counts and branches."
  (let ((comments (mr-x/review-inbox--number (alist-get 'comments pr)))
        (review-comments (mr-x/review-inbox--number (alist-get 'review_comments pr)))
        (head (alist-get 'ref (alist-get 'head pr)))
        (base (alist-get 'ref (alist-get 'base pr))))
    (append (mr-x/review-inbox--body-details (alist-get 'body pr))
            (and (or comments review-comments)
                 (list :discussion-count (+ (or comments 0) (or review-comments 0))))
            (and (mr-x/review-inbox--number (alist-get 'additions pr))
                 (list :added (alist-get 'additions pr)))
            (and (mr-x/review-inbox--number (alist-get 'deletions pr))
                 (list :removed (alist-get 'deletions pr)))
            (and (stringp head) (stringp base)
                 (list :branches (format "%s → %s" head base))))))

(defun mr-x/review-inbox--file (row)
  "A page file entry from a pull request files ROW of the Forgejo or GitHub API."
  (list :path (alist-get 'filename row)
        :status (and (stringp (alist-get 'status row)) (intern (alist-get 'status row)))
        :added (or (mr-x/review-inbox--number (alist-get 'additions row)) 0)
        :removed (or (mr-x/review-inbox--number (alist-get 'deletions row)) 0)))

;;;; Actions

(defun mr-x/review-inbox--recipe (item)
  "ITEM's recipe: its own, or that of the paused review it stands for.
A paused review its provider no longer lists is an orphan row whose recipe
is only in its saved record."
  (or (plist-get item :recipe)
      (plist-get (plist-get (plist-get item :paused) :record) :recipe)))

(defun mr-x/review-inbox--command (item command)
  "An interactive command running COMMAND on ITEM's pull request.
While the PR view it opens is loading, it tries again on its own."
  (lambda ()
    (interactive)
    (setq-local mr-x/pr-recipe (mr-x/review-inbox--recipe item))
    (mr-x/pr-run-retrying (current-buffer) command
                          (or (bound-and-true-p mr-x/review-pr-action-retries) 8))))

(defun mr-x/review-inbox-browse ()
  "Open the pull request this buffer acts on in the browser."
  (interactive)
  (let ((c (mr-x/pr-context t)))
    (pcase (plist-get c :backend)
      ('forgejo
       (unless (fboundp 'forgejo-utils-browse-pull) (require 'forgejo-utils))
       (forgejo-utils-browse-pull (plist-get c :host) (plist-get c :owner)
                                  (plist-get c :name) (plist-get c :number)))
      ('github (forge-browse-topic (plist-get c :pullreq))))))

(defun mr-x/review-inbox--actions (item)
  "The page actions of ITEM's pull request, as (KEY LABEL COMMAND).
A closed pull request, or one no longer listed, only opens in the browser."
  (mapcar (pcase-lambda (`(,key ,label ,command))
            (list key label (mr-x/review-inbox--command item command)))
          (append (unless (or (plist-get item :closed) (plist-get item :orphan))
                    '(("a" "approve" mr-x/pr-approve)
                      ("m" "merge" mr-x/pr-merge)
                      ("c" "comment" mr-x/pr-comment)
                      ("x" "request changes" mr-x/pr-request-changes)))
                  '(("o" "browser" mr-x/review-inbox-browse)))))

;;;; Details

(defvar mr-x/review-inbox--files-cache (make-hash-table :test #'equal)
  "File lists of pull requests by (KEY . UPDATED) of their item.")

(defun mr-x/review-inbox--fetch-files (item callback)
  "Fetch ITEM's file list; call CALLBACK with its entries, or nil on failure."
  (let ((recipe (mr-x/review-inbox--recipe item))
        (done (lambda (rows) (funcall callback (and rows (mapcar #'mr-x/review-inbox--file rows))))))
    (pcase (plist-get recipe :kind)
      ('forgejo
       (forgejo-api-get-all
        (plist-get recipe :host)
        (format "repos/%s/%s/pulls/%d/files" (plist-get recipe :owner) (plist-get recipe :repo)
                (plist-get recipe :number))
        '(("limit" . "50"))
        (lambda (rows headers) (funcall done (and (not (plist-get headers :partial)) rows)))))
      ('github
       (let ((repo (with-temp-buffer
                     (setq default-directory (plist-get recipe :directory))
                     (forge-get-repository :tracked? nil 'notatpt))))
         (if (not repo)
             (funcall done nil)
           (forge--rest repo "GET" (format "/repos/:owner/:repo/pulls/%d/files" (plist-get recipe :number))
             '((per_page . 100))
             :unpaginate t
             :callback (lambda (rows &rest _) (funcall done rows))
             :errorback (lambda (&rest _) (funcall done nil)))))))))

(defun mr-x/review-inbox--files (item callback)
  "Call CALLBACK with ITEM's file list, from the cache or fetched; nil on failure."
  (let ((key (cons (plist-get item :key) (plist-get item :updated))))
    (if-let* ((files (gethash key mr-x/review-inbox--files-cache)))
        (funcall callback files)
      (mr-x/review-inbox--fetch-files
       item (lambda (files)
              (when files (puthash key files mr-x/review-inbox--files-cache))
              (funcall callback files))))))

(defun mr-x/review-inbox--details (item callback)
  "Call CALLBACK with the page details of ITEM, a pull request, as they arrive.
At once: :description, :handoff, :discussion-count and :actions from the
listed row.  Again with the fresh body, counts and :branches when the pull
request arrives, with :checks (text) and :readiness (plist) when its
readiness does, and with :files when the file list does.  Every call
carries the whole plist so far.  A part that fails adds nothing."
  (let ((details nil))
    (cl-flet ((emit (parts)
                (while parts
                  (setq details (plist-put details (pop parts) (pop parts))))
                (funcall callback (copy-sequence details))))
      (emit (append (mr-x/review-inbox--body-details (plist-get item :body))
                    (and (plist-get item :discussion-count)
                         (list :discussion-count (plist-get item :discussion-count)))
                    (list :actions (mr-x/review-inbox--actions item))))
      (ignore-errors
        (mr-x/pr-readiness-fetch-recipe
         (mr-x/review-inbox--recipe item)
         (lambda (ready pr)
           (cond ((null ready) (when pr (emit (mr-x/review-inbox--pr-details pr))))
                 ((plist-get ready :error) nil)
                 (t (emit (list :checks (or (ignore-errors (mr-x/pr-readiness--text ready))
                                            (format "%s" (plist-get ready :checks)))
                                :readiness ready)))))))
      (ignore-errors
        (mr-x/review-inbox--files item (lambda (files) (when files (emit (list :files files)))))))))

;;;; Forgejo

(defconst mr-x/review-inbox-forgejo-limit 50
  "Open pull requests asked of each Forgejo host; one page, never more.")

(defvar mr-x/review-inbox--forgejo-complete nil
  "Alist of (HOST . COMPLETE): whether HOST's latest search listed every open PR.")

(defun mr-x/review-inbox--host (host)
  "HOST's URL without trailing slashes, for comparing."
  (string-trim-right host "/+"))

(defun mr-x/review-inbox--forgejo-hosts ()
  "The URLs of the hosts in `forgejo-hosts'."
  (mapcar (lambda (entry) (if (consp entry) (car entry) entry))
          (bound-and-true-p forgejo-hosts)))

(defun mr-x/review-inbox--forgejo-item (host row)
  "The inbox item for the search ROW, an open pull request on HOST."
  (let* ((repository (alist-get 'repository row))
         (owner (alist-get 'owner repository))
         (repo (alist-get 'name repository))
         (number (alist-get 'number row))
         (recipe (list :kind 'forgejo :host host :owner owner :repo repo :number number)))
    (list :provider 'forgejo
          :key (diff-haven-changeset-key recipe)
          :project repo
          :title (alist-get 'title row)
          :number number
          :updated (mr-x/review-inbox--time (alist-get 'updated_at row))
          :state 'waiting
          :recipe recipe
          :body (and (stringp (alist-get 'body row)) (alist-get 'body row))
          :discussion-count (mr-x/review-inbox--number (alist-get 'comments row)))))

(defun mr-x/review-inbox--complete-p (rows headers)
  "Non-nil when ROWS, with HEADERS, are every open pull request of the host."
  (let ((total (plist-get headers :total-count)))
    (and (< (length rows) mr-x/review-inbox-forgejo-limit)
         (or (not (numberp total)) (<= total (length rows))))))

(defun mr-x/review-inbox-forgejo-list (callback)
  "Call CALLBACK once with the open pull requests of every Forgejo host.
A host whose request fails gives one item carrying :error instead."
  (unless (fboundp 'forgejo-api-get) (require 'forgejo-api nil t))
  (let* ((hosts (mr-x/review-inbox--forgejo-hosts))
         (answers (make-vector (length hosts) nil))
         (left (length hosts)))
    (if (null hosts)
        (funcall callback nil)
      (cl-loop
       for host in hosts
       for i from 0
       do (let ((i i) (host host) (answered nil))
            (cl-flet ((done (items complete)
                        (unless answered
                          (setq answered t)
                          (setf (alist-get (mr-x/review-inbox--host host)
                                           mr-x/review-inbox--forgejo-complete nil nil #'equal)
                                complete)
                          (aset answers i items)
                          (when (zerop (cl-decf left))
                            (funcall callback (apply #'append (append answers nil))))))
                      (failed (text)
                        (list (list :provider 'forgejo :error (format "%s: %s" host text)))))
              (condition-case err
                  (forgejo-api-get
                   host "repos/issues/search"
                   `(("type" . "pulls") ("state" . "open")
                     ("limit" . ,(number-to-string mr-x/review-inbox-forgejo-limit)))
                   (lambda (rows headers)
                     (done (mapcar (lambda (row) (mr-x/review-inbox--forgejo-item host row)) rows)
                           (mr-x/review-inbox--complete-p rows headers)))
                   :error-callback
                   (lambda (error)
                     (let ((text (plist-get error :message)))
                       (done (failed (if (stringp text) text (format "%S" error))) nil))))
                (error (done (failed (error-message-string err)) nil)))))))))

(defun mr-x/review-inbox--forgejo-covers (recipe)
  "Non-nil when the latest Forgejo answer would have listed RECIPE if open.
Its host must be in `forgejo-hosts' and have answered completely."
  (and (eq (plist-get recipe :kind) 'forgejo)
       (stringp (plist-get recipe :host))
       (let ((host (mr-x/review-inbox--host (plist-get recipe :host))))
         (and (member host (mapcar #'mr-x/review-inbox--host (mr-x/review-inbox--forgejo-hosts)))
              (alist-get host mr-x/review-inbox--forgejo-complete nil nil #'equal)
              t))))

(defun mr-x/review-inbox--forgejo-patch-files (host owner repo number)
  "The files of the patch of pull request NUMBER of OWNER/REPO on HOST.
Fetched while the caller waits: opening a review needs them."
  (let ((buffer (mr-x/pr--forgejo-diff-request
                 host owner repo number
                 (lambda (url) (url-retrieve-synchronously url t nil 30)))))
    (unless buffer (user-error "Could not fetch the diff of %s/%s#%d" owner repo number))
    (unwind-protect
        (with-current-buffer buffer
          (unless (eql (bound-and-true-p url-http-response-status) 200)
            (user-error "Could not fetch the diff of %s/%s#%d" owner repo number))
          (let ((text (decode-coding-string (mr-x/pr--response-body) 'utf-8)))
            (with-temp-buffer
              (insert text)
              (diff-haven-changeset-forgejo-patch-files))))
      (kill-buffer buffer))))

(defun mr-x/review-inbox--clone-guess (repo)
  "A known project named REPO, else `default-directory'.
The review checks that it is a clone of the pull request's repository
before reading files from it; without one, it reads them from the host."
  (or (seq-find (lambda (dir)
                  (string-equal-ignore-case (file-name-nondirectory (directory-file-name dir)) repo))
                (mr-x/review-inbox--directories))
      default-directory))

(defun mr-x/review-inbox-forgejo-open (item)
  "The changeset of ITEM, a Forgejo pull request.  Needs no local clone."
  (let* ((recipe (mr-x/review-inbox--recipe item))
         (host (plist-get recipe :host)) (owner (plist-get recipe :owner))
         (repo (plist-get recipe :repo)) (number (plist-get recipe :number))
         (files (mr-x/review-inbox--forgejo-patch-files host owner repo number))
         (default-directory (mr-x/review-inbox--clone-guess repo)))
    (diff-haven-changeset-forgejo-pr host owner repo number files (plist-get item :title))))

;;;; GitHub

(defvar mr-x/review-inbox--github-listed nil
  "(OWNER . NAME) of the repositories the latest GitHub answer listed.")

(defun mr-x/review-inbox--github-open-pullreqs (repo)
  "The open pull requests of the Forge repository REPO, from Forge's database."
  (forge--list-topics (forge--topics-spec :type 'pullreq :active nil :state 'open :limit nil) repo))

(defun mr-x/review-inbox--github-item (directory repo pullreq)
  "The inbox item for PULLREQ of REPO, whose clone is DIRECTORY."
  (let* ((owner (mr-x/review-inbox--slot repo 'owner)) (name (mr-x/review-inbox--slot repo 'name))
         (number (mr-x/review-inbox--slot pullreq 'number))
         (recipe (list :kind 'github :directory directory :owner owner :name name :number number))
         (body (mr-x/review-inbox--slot pullreq 'body)))
    (list :provider 'github
          :key (diff-haven-changeset-key recipe)
          :project name
          :title (mr-x/review-inbox--slot pullreq 'title)
          :number number
          :updated (mr-x/review-inbox--time (mr-x/review-inbox--slot pullreq 'updated))
          :state 'waiting
          :recipe recipe
          :body (and (stringp body) body))))

(defvar mr-x/review-inbox-github-refresh-interval 600
  "Seconds between background pulls of one GitHub repository by the inbox.")

(defvar mr-x/review-inbox--github-pulled nil
  "Alist of ((OWNER . NAME) . TIME): when the inbox last started pulling each.")

(defun mr-x/review-inbox--github-read ()
  "The GitHub items in Forge's database, and the repositories read, as a cons.
Reads the open pull requests of the tracked GitHub repositories among the
known projects.  Records the repositories in `mr-x/review-inbox--github-listed'."
  (let ((items nil) (listed nil) (repos nil))
    (dolist (dir (mr-x/review-inbox--directories))
      (when-let* ((repo (with-temp-buffer
                          (setq default-directory dir)
                          (ignore-errors (forge-get-repository :tracked? nil 'notatpt))))
                  (_ (forge-github-repository-p repo))
                  (id (cons (mr-x/review-inbox--slot repo 'owner) (mr-x/review-inbox--slot repo 'name)))
                  (_ (not (member id listed))))
        (push id listed)
        (push repo repos)
        (dolist (pullreq (mr-x/review-inbox--github-open-pullreqs repo))
          (push (mr-x/review-inbox--github-item dir repo pullreq) items))))
    (setq mr-x/review-inbox--github-listed listed)
    (cons (nreverse items) (nreverse repos))))

(defun mr-x/review-inbox--github-answer (callback)
  "Call CALLBACK with the GitHub items in Forge's database.
Return the repositories read."
  (pcase-let ((`(,answer . ,repos)
               (condition-case err
                   (if (require 'forge nil t)
                       (mr-x/review-inbox--github-read)
                     (list (list :error "Forge is not installed")))
                 (error (list (list :error (error-message-string err)))))))
    (funcall callback answer)
    repos))

(defun mr-x/review-inbox--github-pull (repo callback)
  "Pull REPO with Forge in the background, then answer CALLBACK again.
At most once per `mr-x/review-inbox-github-refresh-interval' seconds per
repository.  A failure is only a message."
  (let* ((owner (mr-x/review-inbox--slot repo 'owner))
         (name (mr-x/review-inbox--slot repo 'name))
         (id (cons owner name))
         (last (alist-get id mr-x/review-inbox--github-pulled nil nil #'equal)))
    (unless (and last (< (- (float-time) last) mr-x/review-inbox-github-refresh-interval))
      (setf (alist-get id mr-x/review-inbox--github-pulled nil nil #'equal) (float-time))
      (condition-case err
          ;; Forge calls this only when the pull succeeded.
          (forge--pull repo (lambda (&rest _) (mr-x/review-inbox--github-answer callback)))
        (error (message "Review inbox: pulling %s/%s failed: %s"
                        owner name (error-message-string err)))))))

(defun mr-x/review-inbox-github-list (callback)
  "Call CALLBACK with the GitHub items, read from Forge's database after a timer.
Then pull each listed repository in the background and answer again as
each pull finishes."
  (run-at-time 0 nil
               (lambda ()
                 (dolist (repo (mr-x/review-inbox--github-answer callback))
                   (mr-x/review-inbox--github-pull repo callback)))))

(defun mr-x/review-inbox--github-covers (recipe)
  "Non-nil when RECIPE is a GitHub pull request of a repository just listed.
That is, of a repository the latest GitHub answer listed from."
  (and (eq (plist-get recipe :kind) 'github)
       (member (cons (plist-get recipe :owner) (plist-get recipe :name))
               mr-x/review-inbox--github-listed)
       t))

(defun mr-x/review-inbox-github-open (item)
  "The changeset of ITEM, a GitHub pull request.  Needs its local clone."
  (let* ((recipe (mr-x/review-inbox--recipe item))
         (context (or (mr-x/pr--recipe-context recipe)
                      (user-error "Forge does not know %s/%s#%d"
                                  (plist-get recipe :owner) (plist-get recipe :name)
                                  (plist-get recipe :number)))))
    (let ((default-directory (plist-get recipe :directory)))
      (mr-x/pr--github-review-changeset context))))

;;;; Registration

(diff-haven-provider-register 'forgejo
                              :list #'mr-x/review-inbox-forgejo-list
                              :details #'mr-x/review-inbox--details
                              :open #'mr-x/review-inbox-forgejo-open
                              :covers #'mr-x/review-inbox--forgejo-covers)

(diff-haven-provider-register 'github
                              :list #'mr-x/review-inbox-github-list
                              :details #'mr-x/review-inbox--details
                              :open #'mr-x/review-inbox-github-open
                              :covers #'mr-x/review-inbox--github-covers)

(provide 'review-inbox)
;;; review-inbox.el ends here
