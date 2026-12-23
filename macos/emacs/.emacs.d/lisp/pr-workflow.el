;;; pr-workflow.el --- Shared GitHub and Forgejo PR actions -*- lexical-binding: t; -*-

;;; Commentary:
;; Keep provider UIs and credentials, while sharing entry points and commands.
;; A Magit diff remembers its PR only while its original range is displayed.

;;; Code:
(require 'cl-lib)
(require 'subr-x)
(require 'hydra)
(require 'forge)
(require 'forgejo-db)
(require 'forgejo-pull)
(require 'forgejo-vc)
(require 'forgejo-review)
(require 'forgejo-merge)
(require 'forgejo-review-ediff)
(require 'diff-haven-changeset)
(require 'diff-haven-session)
(require 'diff-haven-panel)
(require 'diff-haven-store)
(require 'diff-haven-walkthrough)
(require 'diff-haven-walkthrough-agent)
(require 'diff-haven-comment)
(require 'diff-haven-rereview)
(require 'mr-x-review-alerts)

(declare-function mr-x/review-inbox-forgejo-open "review-inbox")
(declare-function agent-shell-notify--deliver-plain "agent-shell-notify")
(defvar agent-shell-notify-display-asleep-function)

(defun mr-x/pr-rereview--github (recipe &optional callback)
  "Fetch RECIPE's PR directly from GitHub, asynchronously with CALLBACK."
  (let* ((default-directory (plist-get recipe :directory))
         (repo (or (forge-get-repository :tracked?)
                   (user-error "No Forge repository for this clone")))
         (path (format "/repos/:owner/:repo/pulls/%d" (plist-get recipe :number))))
    (if callback
        (forge--rest repo "GET" path nil
          :callback (lambda (pr &rest _) (funcall callback pr))
          :errorback (lambda (&rest _) (funcall callback nil)))
      (forge--rest repo "GET" path nil))))

(defun mr-x/pr-rereview-fetch (recipe callback)
  "Check only the PR named by RECIPE once the author finishes."
  (pcase (plist-get recipe :kind)
    ('forgejo
     (forgejo-api-get
      (plist-get recipe :host)
      (format "repos/%s/%s/pulls/%d" (plist-get recipe :owner)
              (plist-get recipe :repo) (plist-get recipe :number))
      nil (lambda (pr _headers) (funcall callback pr))
      :error-callback (lambda (_error) (funcall callback nil))))
    ('github (mr-x/pr-rereview--github recipe callback))
    (_ (funcall callback nil))))

(defun mr-x/pr-rereview-open (record)
  "Build the latest full PR for RECORD before replacing the current review."
  (let ((recipe (plist-get record :recipe)))
    (pcase (plist-get recipe :kind)
      ('forgejo
       (require 'review-inbox)
       (mr-x/review-inbox-forgejo-open (list :recipe recipe :title (plist-get record :title))))
      ('github
       (let* ((pr (mr-x/pr-rereview--github recipe))
              (base (alist-get 'base pr))
              (head (alist-get 'head pr))
              (request (plist-get (plist-get record :extensions) :rereview))
              (dir (plist-get request :directory)))
         (diff-haven-changeset-github-pr
          (if (and dir (file-directory-p dir)) dir (plist-get recipe :directory))
          (plist-get recipe :owner) (plist-get recipe :name) (plist-get recipe :number)
          :title (alist-get 'title pr)
          :base-ref (alist-get 'ref base) :head-ref (alist-get 'ref head)
          :base-rev (alist-get 'sha base) :head-rev (alist-get 'sha head))))
      (_ (user-error "No PR provider for this review")))))

(defun mr-x/pr-rereview-notify (title body)
  "Send a background macOS notification without waking a sleeping display."
  (require 'agent-shell-notify)
  (unless (funcall agent-shell-notify-display-asleep-function)
    (agent-shell-notify--deliver-plain title body)))

(setq diff-haven-rereview-fetch-function #'mr-x/pr-rereview-fetch
      diff-haven-rereview-open-function #'mr-x/pr-rereview-open
      diff-haven-rereview-notify-function #'mr-x/pr-rereview-notify)

(mr-x-review-alerts-install)

(with-eval-after-load 'diff-haven-store
  (add-to-list 'diff-haven-store-refresh-functions
               (cons 'forgejo (lambda (recipe record)
                                (mr-x/pr--review-forgejo (plist-get recipe :host) (plist-get recipe :owner)
                                                         (plist-get recipe :repo) (plist-get recipe :number)
                                                         (lambda (session)
                                                           (diff-haven-store-refresh-complete session record)))))))

(with-eval-after-load 'diff-haven-walkthrough
  (add-to-list 'diff-haven-walkthrough-open-functions
               (cons 'forgejo (lambda (target)
                                (mr-x/pr--review-forgejo (plist-get target :host) (plist-get target :owner)
                                                         (plist-get target :repo) (plist-get target :number))
                                nil))))

(defvar-local mr-x/pr--diff-context nil
  "PR identity and range for a diff opened through the shared workflow.")

(defvar diff-haven-pane--session)
(defvar diff-haven-panel--session)
(declare-function diff-haven-session-changeset "diff-haven-session")
(declare-function diff-haven-changeset-recipe "diff-haven-changeset")
(declare-function diff-haven-session--other-frame "diff-haven-session")

(defvar-local mr-x/pr-recipe nil
  "Recipe of the pull request the PR commands act on in this buffer, or nil.
Bound around a PR command run for one pull request outside a review
session.  It comes before anything else the buffer shows, except a review
inbox page's own item, which `mr-x/review-inbox-page-recipe' gives.")

(declare-function mr-x/review-inbox-page-recipe "review-inbox" (&optional buffer))

(defun mr-x/pr--session-context ()
  "The PR context of the review session this pane or panel shows.
Nil outside a review, and for a review of a git range, which has no PR."
  (when-let* ((session (or (bound-and-true-p diff-haven-pane--session)
                           (bound-and-true-p diff-haven-panel--session)))
              (recipe (diff-haven-changeset-recipe (diff-haven-session-changeset session))))
    (mr-x/pr--recipe-context recipe)))

(defun mr-x/pr--recipe-context (recipe)
  "The PR context of RECIPE, a forgejo or github review recipe, or nil.
A GitHub recipe needs its clone tracked by Forge, with the PR in Forge's
database."
  (pcase (plist-get recipe :kind)
    ('forgejo
     (list :backend 'forgejo :host (plist-get recipe :host)
           :owner (plist-get recipe :owner) :name (plist-get recipe :repo)
           :number (plist-get recipe :number)))
    ('github
     (let* ((default-directory (plist-get recipe :directory))
            (repo (forge-get-repository :tracked?))
            (pr (and repo (forge-get-pullreq repo (plist-get recipe :number)))))
       (when (and repo pr)
         (list :backend 'github :repository repo :pullreq pr
               :host (concat "https://" (oref repo githost))
               :owner (oref repo owner) :name (oref repo name)
               :number (plist-get recipe :number)))))))

(defun mr-x/pr-context (&optional require-pr)
  "Resolve the current repository and, when available, pull request.
REQUIRE-PR means to reject contexts without a specific PR.
A review inbox page answers with the PR it shows now, a buffer with
`mr-x/pr-recipe' with that PR, and a review pane or panel with the PR
its session reviews."
  (let* ((recipe (or (and (fboundp 'mr-x/review-inbox-page-recipe) (mr-x/review-inbox-page-recipe))
                     mr-x/pr-recipe))
         (session (or (and recipe (mr-x/pr--recipe-context recipe))
                      (mr-x/pr--session-context)))
         (fj (and (not session) (bound-and-true-p forgejo-repo--host)
                  (or (derived-mode-p 'forgejo-pull-list-mode 'forgejo-pull-view-mode)
                      (and (derived-mode-p 'diff-mode)
                           (bound-and-true-p forgejo-diff--pr-number)))))
         (remembered (and (not session) (derived-mode-p 'magit-diff-mode)
                          mr-x/pr--diff-context
                          (equal magit-buffer-diff-range
                                 (plist-get mr-x/pr--diff-context :range))
                          mr-x/pr--diff-context))
         ;; A number mentioned in discussion/diff text is not an action target.
         (pr (unless (or session fj remembered)
               (cond ((derived-mode-p 'forge-pullreq-mode) forge-buffer-topic)
                     ((derived-mode-p 'forge-topics-mode 'magit-status-mode)
                      (magit-section-value-if 'pullreq)))))
         (repo (unless (or session fj remembered)
                 (if (forge-pullreq-p pr)
                     (forge-get-repository pr)
                   (forge-get-repository :stub? nil 'notatpt))))
         (context
          (cond
           (session session)
           (remembered remembered)
           (fj
            (list :backend 'forgejo :host forgejo-repo--host
                  :owner forgejo-repo--owner :name forgejo-repo--name
                  :number (cond
                           ((derived-mode-p 'forgejo-pull-list-mode) (tabulated-list-get-id))
                           ((derived-mode-p 'forgejo-pull-view-mode) (alist-get 'number forgejo-view--data))
                           (t forgejo-diff--pr-number))))
           ((and repo (forge-github-repository-p repo))
            (list :backend 'github :repository repo :pullreq pr
                    :host (concat "https://" (oref repo githost))
                    :owner (oref repo owner) :name (oref repo name)
                    :number (and pr (oref pr number))))
           ((and repo (forge-forgejo-repository-p repo))
            (list :backend 'forgejo :host (forgejo--host-url-for-hostname (oref repo forge))
                  :owner (oref repo owner) :name (oref repo name))))))
    (unless context (user-error "Open a repository hosted on GitHub or configured Forgejo"))
    (when (and require-pr (not (integerp (plist-get context :number))))
      (user-error "Select a PR in the list or open its detail buffer first"))
    (plist-put context :directory default-directory)))

(defun mr-x/pr--read-repository ()
  "Pick a git repository among the known projects."
  (require 'projectile)
  (let ((repos (seq-filter (lambda (dir) (file-directory-p (expand-file-name ".git" dir)))
                           (projectile-relevant-known-projects))))
    (unless repos (user-error "No known git repositories"))
    (file-name-as-directory
     (expand-file-name (completing-read "Pull requests of repository: " repos nil t)))))

(defun mr-x/pr-list (&optional pick)
  "Open this repository's pull requests using its provider.
With a prefix argument, PICK, choose the repository first instead of
taking it from the current buffer."
  (interactive "P")
  (if pick
      ;; A scratch buffer so the chosen directory, not the current
      ;; buffer's mode or PR, decides the context.
      (with-temp-buffer
        (setq default-directory (mr-x/pr--read-repository))
        (mr-x/pr--list-here))
    (mr-x/pr--list-here)))

(defun mr-x/pr--list-here ()
  "List the pull requests of the repository of `default-directory'."
  (let* ((c (mr-x/pr-context))
         (repo (plist-get c :repository)))
    (pcase (plist-get c :backend)
      ('github
       (if (eq (oref repo condition) :tracked)
           (progn (forge-topics-setup-buffer repo nil :type 'pullreq)
                  (forge--pull repo))
         (forge-add-repository)))
      ('forgejo
       (let ((forgejo-repo--host (plist-get c :host)))
         (forgejo-pull-list (plist-get c :owner) (plist-get c :name))
         ;; The list's own sync only asks for open PRs changed since the last
         ;; one, so a PR merged meanwhile never comes back and stays listed.
         ;; The forced refresh is the sync that closes what the server dropped.
         (forgejo-pull-refresh))))))

(defun mr-x/forgejo-close-missing-when-none-open
    (orig host owner repo numbers &optional is-pull)
  "Call ORIG, treating an empty NUMBERS as \"nothing is open\".
Upstream skips the update entirely when NUMBERS is nil, so once a
repository's last open PR is merged the cache keeps it open forever.
Both callers pass NUMBERS only from a complete, open-only sync; a failed
or partial fetch never reaches this function."
  (if numbers
      (funcall orig host owner repo numbers is-pull)
    (forgejo-db--execute
     (format "UPDATE issues SET state = 'closed'
              WHERE host = ? AND owner = ? AND repo = ?
              AND state = 'open' %s"
             (if is-pull "AND is_pull = 1" "AND is_pull = 0"))
     (list host (downcase owner) (downcase repo)))))

(advice-add 'forgejo-db-close-missing :around
            #'mr-x/forgejo-close-missing-when-none-open)

(defun mr-x/pr--visit (context)
  "Visit the PR described by CONTEXT."
  (let ((default-directory (plist-get context :directory)))
    (pcase (plist-get context :backend)
      ('github (forge-visit-topic (plist-get context :pullreq)))
      ('forgejo
       (let ((forgejo-repo--host (plist-get context :host)))
         (forgejo-pull-view (plist-get context :owner) (plist-get context :name)
                           (plist-get context :number))
         (unless (and (equal forgejo-repo--host (plist-get context :host))
                      (equal forgejo-repo--owner (plist-get context :owner))
                      (equal forgejo-repo--name (plist-get context :name))
                      (equal (alist-get 'number forgejo-view--data) (plist-get context :number)))
           (user-error "PR details are loading; run the action again when they appear")))))))

(defun mr-x/pr-view ()
  "Open the selected PR's description and discussion."
  (interactive)
  (mr-x/pr--visit (mr-x/pr-context t)))

(defun mr-x/pr-diff ()
  "Open the full diff of the PR at point or being visited."
  (interactive)
  (let ((c (mr-x/pr-context t)))
    (pcase (plist-get c :backend)
      ('github
       (let ((range (forge--pullreq-range (plist-get c :pullreq) t)))
         (unless range (user-error "PR commits are not available yet; refresh the PR list first"))
         (with-current-buffer (magit-diff-range range)
           (setq-local mr-x/pr--diff-context (plist-put c :range range)))))
      ('forgejo (mr-x/pr--visit c) (forgejo-pull-view-diff)))))

(defun mr-x/pr-refresh ()
  "Fetch current PR data, or fully refresh the current list.
From a diff, return to the PR detail so the diff can be reopened afterward."
  (interactive)
  (let ((c (mr-x/pr-context)))
    (pcase (plist-get c :backend)
      ('github
       (when (and (derived-mode-p 'magit-diff-mode) (plist-get c :number))
         (mr-x/pr--visit c))
       (forge--pull (plist-get c :repository)))
      ('forgejo
       (if (derived-mode-p 'forgejo-pull-list-mode)
           (forgejo-pull-refresh)
         (if (plist-get c :number)
             (progn (mr-x/pr--visit c) (forgejo-view-refresh))
           (mr-x/pr-list)))))))

(defun mr-x/pr-comment ()
  "Compose a general comment on the selected PR."
  (interactive)
  (let ((c (mr-x/pr-context t)))
    (mr-x/pr--visit c)
    (pcase (plist-get c :backend)
      ('github (forge-create-post))
      ('forgejo (forgejo-view-comment)))))

(defun mr-x/pr--review (event)
  "Compose an approval or request-changes review, selected by EVENT."
  (let ((c (mr-x/pr-context t)))
    (mr-x/pr--visit c)
    (pcase (plist-get c :backend)
      ('github
       (if (eq event 'approve) (forge-approve-pullreq) (forge-request-changes)))
      ('forgejo
       (let* ((refresh (forgejo--post-action-callback))
              (body (forgejo-utils-read-body)))
         ;; Upstream's general review command posts even when compose returns
         ;; nil on cancel.  Only a submitted string may reach the HTTP layer.
         (when (stringp body)
           (forgejo-review--post-review
            (plist-get c :host) (plist-get c :owner) (plist-get c :name)
            (plist-get c :number)
            `((event . ,(if (eq event 'approve) "APPROVED" "REQUEST_CHANGES"))
              (body . ,body))
            (lambda (_data _headers)
              (funcall refresh)
              (message "PR review submitted")))))))))

(defun mr-x/pr-approve ()
  "Compose an approval for the selected PR."
  (interactive)
  (mr-x/pr--review 'approve))

(defun mr-x/pr-request-changes ()
  "Compose a request-changes review for the selected PR."
  (interactive)
  (mr-x/pr--review 'request-changes))

(defun mr-x/pr--github-merge (context)
  "Merge CONTEXT on GitHub with a confirmed head and no local checkout changes."
  (let* ((repo (plist-get context :repository))
         (number (plist-get context :number))
         (path (format "/repos/:owner/:repo/pulls/%d" number))
         (origin (current-buffer))
         (valid (lambda ()
                  (or (and (buffer-live-p origin)
                           (with-current-buffer origin
                             (let ((current (ignore-errors (mr-x/pr-context t))))
                               (cl-every (lambda (key) (equal (plist-get context key)
                                                             (plist-get current key)))
                                         '(:backend :host :owner :name :number)))))
                      (progn (message "Merge of %s/%s#%d stopped: its buffer no longer shows it"
                                      (plist-get context :owner) (plist-get context :name) number)
                             nil)))))
    (forge--rest repo "GET" "/repos/:owner/:repo" nil
      :callback
      (lambda (settings &rest _)
        (when (funcall valid)
          (forge--rest repo "GET" path nil
            :callback
            (lambda (data &rest _)
              (when (funcall valid)
                (unless (and (equal (alist-get 'state data) "open")
                             (not (eq (alist-get 'merged data) t))
                             (not (eq (alist-get 'draft data) t))
                             (eq (alist-get 'mergeable data) t))
                  (user-error "GitHub does not currently report this PR ready to merge"))
                (let* ((head (alist-get 'sha (alist-get 'head data)))
                       (base (alist-get 'ref (alist-get 'base data)))
                       (methods (cl-loop for (flag . method) in
                                         '((allow_merge_commit . "merge")
                                           (allow_squash_merge . "squash")
                                           (allow_rebase_merge . "rebase"))
                                         when (eq (alist-get flag settings) t) collect method)))
                  (unless (and (stringp head)
                               (string-match-p "\\`[[:xdigit:]]\\{40,64\\}\\'" head)
                               (stringp base))
                    (user-error "GitHub returned incomplete PR commit information"))
                  (unless methods (user-error "No merge method is enabled for this repository"))
                  (let ((method (completing-read "Merge method: " methods nil t nil nil (car methods))))
                    (when (and (yes-or-no-p
                                (format "Merge %s/%s#%d (%s) into %s on %s using %s, head %s? "
                                        (plist-get context :owner) (plist-get context :name)
                                        number (alist-get 'title data) base (plist-get context :host)
                                        method (substring head 0 12)))
                               (funcall valid))
                      (forge--rest repo "PUT" (concat path "/merge")
                        `((sha . ,head) (merge_method . ,method))
                        :callback
                        (lambda (result &rest _)
                          (unless (eq (alist-get 'merged result) t)
                            (user-error "GitHub did not merge the PR: %s" (alist-get 'message result)))
                          (let (refresh-error)
                            (condition-case err (forge--pull repo)
                              (error (setq refresh-error (error-message-string err))))
                            (message "Merged PR #%d into %s%s" number base
                                     (if refresh-error (concat "; refresh failed: " refresh-error) ""))))))))))))))))

(defun mr-x/pr-merge ()
  "Merge the selected PR on its provider, with explicit confirmation."
  (interactive)
  (let ((c (mr-x/pr-context t)))
    (pcase (plist-get c :backend)
      ('github (mr-x/pr--github-merge c))
      ('forgejo (mr-x/pr--visit c) (mr-x/forgejo-merge-pr)))))

(defun mr-x/pr--github-review-context ()
  "The GitHub PR context here, or nil."
  (ignore-errors
    (let ((c (mr-x/pr-context t)))
      (and (eq (plist-get c :backend) 'github) (plist-get c :pullreq) c))))

(defun mr-x/pr-review-available-p ()
  "Whether this buffer shows a PR the review session can open."
  (or (mr-x/forgejo-ediff-available-p)
      (and (mr-x/pr--github-review-context) t)))

(defun mr-x/pr--github-review-changeset (c)
  "A review changeset for GitHub PR context C, read from its local clone."
  (let* ((repo (plist-get c :repository))
         (pr (plist-get c :pullreq))
         (dir (or (forge-get-worktree repo)
                  (user-error "Review needs a local clone of %s/%s"
                              (plist-get c :owner) (plist-get c :name)))))
    (diff-haven-changeset-github-pr dir (plist-get c :owner) (plist-get c :name) (plist-get c :number)
                                :title (oref pr title)
                                :base-ref (oref pr base-ref) :head-ref (oref pr head-ref)
                                :base-rev (oref pr base-rev) :head-rev (oref pr head-rev))))

(defun mr-x/pr-review-session (&optional fresh)
  "Review this PR one file at a time: an open Forgejo PR diff, or a GitHub PR."
  (interactive)
  (let ((changeset
         (cond
          ((mr-x/forgejo-ediff-available-p)
           (diff-haven-changeset-forgejo-pr forgejo-repo--host forgejo-repo--owner forgejo-repo--name
                                        forgejo-diff--pr-number (diff-haven-changeset-forgejo-patch-files)))
          ((mr-x/pr--github-review-context)
           (mr-x/pr--github-review-changeset (mr-x/pr--github-review-context)))
          (t (user-error "Open a Forgejo PR diff (SPC , d) or a GitHub PR first")))))
    ;; A review quit with a walkthrough comes back as it was left.
    (if fresh
        (let ((session (diff-haven-session-start changeset)))
          (diff-haven-panel-open session)
          session)
      (diff-haven-store-open changeset))))

(defun mr-x/pr--forgejo-diff-request (host owner repo number fn)
  "Call FN with the URL of the patch of Forgejo PR NUMBER of OWNER/REPO on HOST.
Inside FN, `url-request-method' and `url-request-extra-headers' carry the
request and HOST's token, so a `url-retrieve' there sends them; the token
goes nowhere else.  A trailing slash on HOST is dropped.  Return FN's value."
  (let* ((host (string-trim-right host "/+"))
         (url-request-method "GET")
         (url-request-extra-headers
          `(("Authorization" . ,(encode-coding-string
                                 (concat "token " (forgejo-token host)) 'ascii)))))
    (funcall fn (format "%s/api/v1/repos/%s/%s/pulls/%d.diff" host owner repo number))))

(defun mr-x/pr--response-body ()
  "The body of the HTTP response in the current buffer, after its headers."
  (goto-char (point-min))
  (re-search-forward "\r?\n\r?\n" nil t)
  (buffer-substring-no-properties (point) (point-max)))

(defun mr-x/pr--review-forgejo (host owner repo number &optional after-refresh)
  "Fetch Forgejo PR NUMBER of OWNER/REPO on HOST, then review it.
Needs no PR buffer: this is the route from a PR list row or details.
With AFTER-REFRESH, open fresh changeset content and call it with the new session."
  ;; Same request and diff buffer as `forgejo-pull-view-diff', so the
  ;; session sees exactly what the raw PR diff would have shown.
  (mr-x/pr--forgejo-diff-request
   host owner repo number
   (lambda (url)
     (url-retrieve
      url
      (lambda (status)
        (let ((response (current-buffer)))
          (unwind-protect
              (condition-case err
                  (if (and after-refresh diff-haven-session--current)
                      (message "PR refresh skipped: another review is already open")
                    (if-let* ((failure (plist-get status :error)))
                        (message "PR review: fetching %s/%s#%d failed: %S" owner repo number failure)
                      (let ((text (mr-x/pr--response-body))
                            (name (format "*forgejo-diff: %s/%s#%d*" owner repo number)))
                        ;; It also switches the selected window to the diff;
                        ;; only the review frames should appear.
                        (save-window-excursion
                          (forgejo-view--show-diff-buffer name text host owner repo number))
                        (let ((session (with-current-buffer name
                                         (if after-refresh (mr-x/pr-review-session t)
                                           (mr-x/pr-review-session)))))
                          (when after-refresh (funcall after-refresh session))))))
                (error (message "PR review: %s" (error-message-string err))))
            (when (buffer-live-p response) (kill-buffer response)))))
      nil t))))

(defun mr-x/pr--url-recipe (url)
  "Return the PR identity in web URL, or nil.
Accept Forgejo pulls and GitHub pull links, including tabs and anchors."
  (when (and (stringp url)
             (string-match
              "\\`\\(https?://[^/?#]+\\)/\\([^/?#]+\\)/\\([^/?#]+\\)/\\(pulls?\\)/\\([1-9][0-9]*\\)\\(?:/[^?#]*\\)?\\(?:[?#].*\\)?\\'"
              url))
    (let ((host (match-string 1 url))
          (owner (match-string 2 url))
          (repo (match-string 3 url))
          (route (match-string 4 url))
          (number (string-to-number (match-string 5 url))))
      (cond
       ((and (equal host "https://github.com") (equal route "pull"))
        (list :kind 'github :host host :owner owner :repo repo :number number))
       ((and (not (equal host "https://github.com")) (equal route "pulls"))
        (list :kind 'forgejo :host host :owner owner :repo repo :number number))))))

(defun mr-x/pr-review-url-p (url)
  "Whether URL is a PR link on GitHub or a configured Forgejo instance."
  (when-let* ((recipe (mr-x/pr--url-recipe url)))
    (or (eq (plist-get recipe :kind) 'github)
        (seq-some (lambda (entry)
                    (equal (string-remove-suffix "/" (car entry))
                           (plist-get recipe :host)))
                  forgejo-hosts))))

(defun mr-x/pr-review-open (url)
  "Open the PR at URL in Diff Haven, skipping the PR views.
GitHub needs a local clone and the PR in Forge's database.  Forgejo
fetches the PR directly.  Links to tabs or comments open the whole review."
  (interactive "sPR URL: ")
  (let* ((recipe (or (mr-x/pr--url-recipe url)
                     (user-error "Not a supported PR URL: %s" url)))
         (host (plist-get recipe :host))
         (owner (plist-get recipe :owner))
         (name (plist-get recipe :repo))
         (number (plist-get recipe :number)))
    (message "Opening %s/%s#%d in Diff Haven…" owner name number)
    (if (eq (plist-get recipe :kind) 'forgejo)
        (mr-x/pr--review-forgejo host owner name number)
      (let* ((repo (forge-get-repository (list "github.com" owner name) nil :tracked?))
             (pr (and repo (forge-get-pullreq repo number))))
        (unless pr
          (user-error "Track %s/%s and fetch PR #%d in Forge first" owner name number))
        (let ((default-directory
               (or (forge-get-worktree repo)
                   (user-error "Review needs a local clone of %s/%s" owner name))))
          (diff-haven-store-open
           (mr-x/pr--github-review-changeset
            (list :backend 'github :repository repo :pullreq pr
                  :owner owner :name name :number number))))))))

;;;; PR actions from the review viewer

(defvar mr-x/review-pr-action-retries 8
  "How many times a viewer action waits for a loading PR view, 0.7 s apart.")

(defun mr-x/review-pr-action (command &optional here)
  "Run COMMAND, a PR action, for the PR this review pane or panel shows.
The action's PR view or compose buffer opens in the main frame, the first
visible frame that is not a review frame, so the review stays up;
\\[diff-haven-session-resume] returns to it.  With HERE, the command runs in
the review frame inside a window excursion: for an action that only asks
questions, so its prompts appear where the user is looking and the PR
view never replaces a pane.  A Forgejo PR view loads asynchronously;
while it does, the action tries again on its own."
  (let ((pane (current-buffer))
        (session (or (bound-and-true-p diff-haven-pane--session)
                     (bound-and-true-p diff-haven-panel--session))))
    (unless session (user-error "Not in a review"))
    (unless (mr-x/pr--session-context)
      (user-error "This review is a git range, not a PR"))
    (unless here
      (select-frame-set-input-focus (or (diff-haven-session--other-frame session) (make-frame))))
    (mr-x/review-pr--attempt command pane session mr-x/review-pr-action-retries here)))

(defvar mr-x/pr-action-retry-delay 0.7
  "Seconds a PR action waits before trying again while its PR view loads.")

(defun mr-x/pr-run-retrying (buffer command retries &optional after here frame)
  "Run COMMAND in BUFFER; while its Forgejo PR view loads, retry RETRIES times.
A Forgejo PR view loads asynchronously and the PR commands signal \"PR
details are loading\" until it has.  AFTER, when non-nil, is called with
no arguments once COMMAND has run.  HERE keeps the windows as they were
once COMMAND returns.  FRAME is the frame the action was asked from; a
retry passes it, because a timer runs with whatever frame is selected
then.  On the daemon that can be its windowless first frame, where a
compose buffer is out of sight and its recursive edit locks the
keyboard of every visible frame."
  (if (and frame (frame-live-p frame) (not (eq frame (selected-frame))))
      (with-selected-frame frame
        (mr-x/pr-run-retrying buffer command retries after here frame))
    (if (not (buffer-live-p buffer))
        (message "PR action not run: its buffer was closed")
      (condition-case err
          (progn
            (if here
                (save-window-excursion (with-current-buffer buffer (funcall command)))
              (with-current-buffer buffer (funcall command)))
            (when after (funcall after)))
        (user-error
         (let ((loading (string-match-p "\\`PR details are loading" (error-message-string err))))
           (cond ((and loading (> retries 0))
                  (run-at-time mr-x/pr-action-retry-delay nil
                               #'mr-x/pr-run-retrying buffer command (1- retries) after here
                               (selected-frame)))
                 (loading (message "PR details did not load; try %s again"
                                   (if (symbolp command) command "the action")))
                 (t (signal (car err) (cdr err))))))))))

(defun mr-x/review-pr--attempt (command pane session retries &optional here)
  "Run COMMAND in PANE for SESSION; on a loading PR view, retry RETRIES times.
HERE keeps the windows as they were once COMMAND returns."
  ;; The action posts later from its compose buffer; `gr' refetches too.
  (mr-x/pr-run-retrying pane command retries (lambda () (mr-x/pr-readiness-fetch session)) here))

(defun mr-x/review-pr--draft-session ()
  "The review session of this pane or panel when it holds forge draft comments.
Fix requests for the author are drafts too, but never posted: with only
those, a verdict is the plain one."
  (when-let ((session (or (bound-and-true-p diff-haven-pane--session)
                          (bound-and-true-p diff-haven-panel--session))))
    (require 'diff-haven-comment)
    (and (diff-haven-comment-drafts session 'forge) session)))

;;;###autoload
(defun mr-x/review-pr-comment ()
  "Comment on the PR this review shows.
With draft line comments, post them as one review; else compose a
general comment in the main frame."
  (interactive)
  (if-let* ((session (mr-x/review-pr--draft-session)))
      (diff-haven-comment-submit session 'comment)
    (mr-x/review-pr-action #'mr-x/pr-comment)))

;;;###autoload
(defun mr-x/review-pr-approve ()
  "Approve the PR this review shows, with its draft line comments if any."
  (interactive)
  (if-let* ((session (mr-x/review-pr--draft-session)))
      (diff-haven-comment-submit session 'approve)
    (mr-x/review-pr-action #'mr-x/pr-approve)))

;;;###autoload
(defun mr-x/review-pr-request-changes ()
  "Request changes on the PR this review shows, with its draft line comments if any."
  (interactive)
  (let ((session (or (bound-and-true-p diff-haven-pane--session)
                     (bound-and-true-p diff-haven-panel--session)
                     (user-error "Not in a review"))))
    (diff-haven-comment-submit session 'request-changes)))

;;;###autoload
(defun mr-x/review-pr-merge ()
  "Merge the PR this review shows; its method and confirm prompts ask here."
  (interactive)
  (mr-x/review-pr-action #'mr-x/pr-merge t))

;;;; Posting a review with line comments

(defun mr-x/pr--forgejo-review-payload (recipe verdict summary drafts)
  "The Forgejo review request for VERDICT, SUMMARY and DRAFTS on RECIPE's PR."
  (let ((head (cadr (plist-get recipe :revs))))
    `((event . ,(pcase verdict ('approve "APPROVED") ('request-changes "REQUEST_CHANGES") (_ "COMMENT")))
      ,@(and (not (string-empty-p summary)) `((body . ,summary)))
      ,@(and (stringp head) `((commit_id . ,head)))
      (comments
       . ,(vconcat
           (mapcar (lambda (d)
                     ;; Forgejo comments one line: a range goes on its last
                     ;; line and names itself in the text.
                     `((path . ,(plist-get d :path))
                       (body . ,(if (plist-get d :start-line)
                                    (format "Lines %d-%d:\n%s" (plist-get d :start-line)
                                            (plist-get d :line) (plist-get d :body))
                                  (plist-get d :body)))
                       (,(if (eq (plist-get d :side) 'old) 'old_position 'new_position)
                        . ,(plist-get d :line))))
                   drafts))))))

(defun mr-x/pr--github-review-payload (recipe verdict summary drafts)
  "The GitHub review request for VERDICT, SUMMARY and DRAFTS on RECIPE's PR."
  (let ((head (plist-get recipe :head-rev)))
    `((event . ,(pcase verdict ('approve "APPROVE") ('request-changes "REQUEST_CHANGES") (_ "COMMENT")))
      ,@(and (not (string-empty-p summary)) `((body . ,summary)))
      ,@(and (stringp head) `((commit_id . ,head)))
      (comments
       . ,(vconcat
           (mapcar (lambda (d)
                     (let ((side (if (eq (plist-get d :side) 'old) "LEFT" "RIGHT")))
                       `((path . ,(plist-get d :path))
                         (body . ,(plist-get d :body))
                         (line . ,(plist-get d :line))
                         (side . ,side)
                         ,@(and (plist-get d :start-line)
                                `((start_line . ,(plist-get d :start-line))
                                  (start_side . ,side))))))
                   drafts))))))

(defun mr-x/pr-submit-review (session verdict summary drafts success failure)
  "Post a review of SESSION's PR.  For `diff-haven-comment-submit-function'."
  (let* ((recipe (diff-haven-changeset-recipe (diff-haven-session-changeset session)))
         (number (plist-get recipe :number))
         (posted (lambda (&rest _)
                   (funcall success)
                   (mr-x/pr-readiness-fetch session))))
    (pcase (plist-get recipe :kind)
      ('forgejo
       (forgejo-api-post
        (plist-get recipe :host)
        (format "repos/%s/%s/pulls/%d/reviews" (plist-get recipe :owner) (plist-get recipe :repo) number)
        nil
        (mr-x/pr--forgejo-review-payload recipe verdict summary drafts)
        posted
        :error-callback
        (lambda (err) (funcall failure (or (plist-get err :message) (format "%S" err))))))
      ('github
       (let ((repo (plist-get (with-temp-buffer
                                (setq-local diff-haven-pane--session session)
                                (mr-x/pr--session-context))
                              :repository)))
         (if (not repo)
             (funcall failure "no Forge repository for this clone")
           (forge--rest repo "POST" (format "/repos/:owner/:repo/pulls/%d/reviews" number)
             (mr-x/pr--github-review-payload recipe verdict summary drafts)
             :callback posted
             :errorback (lambda (err &rest _)
                          (funcall failure (if (stringp err) err (format "%S" err))))))))
      (_ (funcall failure "This review is not a PR")))))

(setq diff-haven-comment-submit-function #'mr-x/pr-submit-review)

;;;; Merge readiness in the viewer's top bar

(defvar mr-x/pr-readiness--table (make-hash-table :test #'eq :weakness 'key)
  "Readiness by review session: a plist, or (:error MESSAGE), or `loading'.")

(defun mr-x/pr-readiness--true-p (value)
  "Non-nil when JSON VALUE is true."
  (eq value t))

(defun mr-x/pr-readiness--list (value)
  "JSON VALUE as a list: nil for JSON null, which decodes as `:null'."
  (and (listp value) value))

(defun mr-x/pr-readiness--reviews (reviews approved-states changes-states)
  "Count REVIEWS: the latest review of each user decides, dismissed ones aside.
Return (APPROVALS . CHANGES-REQUESTED)."
  (let ((latest nil))
    (dolist (review (mr-x/pr-readiness--list reviews))
      (let ((user (or (alist-get 'login (alist-get 'user review))
                      (alist-get 'id (alist-get 'user review))))
            (state (alist-get 'state review)))
        (cond ((or (mr-x/pr-readiness--true-p (alist-get 'dismissed review))
                   (equal state "DISMISSED"))
               (setf (alist-get user latest nil nil #'equal) nil))
              ((member state approved-states)
               (setf (alist-get user latest nil nil #'equal) 'approved))
              ((member state changes-states)
               (setf (alist-get user latest nil nil #'equal) 'changes)))))
    (cons (cl-count 'approved latest :key #'cdr)
          (and (cl-find 'changes latest :key #'cdr) t))))

(defun mr-x/pr-readiness--status (status &optional check-runs)
  "The checks verdict from a combined STATUS and GitHub CHECK-RUNS:
`success', `pending', `failure', or nil when there are no checks."
  (let ((verdicts nil))
    (dolist (s (mr-x/pr-readiness--list (alist-get 'statuses status)))
      (push (pcase (alist-get 'state s)
              ("success" 'success) ("pending" 'pending) (_ 'failure))
            verdicts))
    (dolist (run (mr-x/pr-readiness--list (alist-get 'check_runs check-runs)))
      (push (if (equal (alist-get 'status run) "completed")
                (if (member (alist-get 'conclusion run) '("success" "neutral" "skipped"))
                    'success 'failure)
              'pending)
            verdicts))
    (cond ((null verdicts) nil)
          ((memq 'failure verdicts) 'failure)
          ((memq 'pending verdicts) 'pending)
          (t 'success))))

(defun mr-x/pr-readiness--state (pr)
  "The PR's state from its API alist PR: `open', `draft', `merged' or `closed'."
  (cond ((mr-x/pr-readiness--true-p (alist-get 'merged pr)) 'merged)
        ((mr-x/pr-readiness--true-p (alist-get 'draft pr)) 'draft)
        ((equal (alist-get 'state pr) "open") 'open)
        (t 'closed)))

(defun mr-x/pr-readiness--parse-forgejo (pr reviews status)
  "Readiness from Forgejo's PR, REVIEWS and commit STATUS alists."
  (pcase-let ((`(,approvals . ,changes)
               (mr-x/pr-readiness--reviews reviews '("APPROVED") '("REQUEST_CHANGES"))))
    (list :state (mr-x/pr-readiness--state pr)
          :mergeable (and (mr-x/pr-readiness--true-p (alist-get 'mergeable pr)) t)
          :checks (mr-x/pr-readiness--status status)
          :approvals approvals :changes-requested changes)))

(defun mr-x/pr-readiness--parse-github (pr reviews status check-runs)
  "Readiness from GitHub's PR, REVIEWS, combined STATUS and CHECK-RUNS alists."
  (pcase-let ((`(,approvals . ,changes)
               (mr-x/pr-readiness--reviews reviews '("APPROVED") '("CHANGES_REQUESTED"))))
    (list :state (mr-x/pr-readiness--state pr)
          :mergeable (pcase (alist-get 'mergeable pr)
                       ('t t) ((or :json-false :false) nil) (_ 'unknown))
          :checks (mr-x/pr-readiness--status status check-runs)
          :approvals approvals :changes-requested changes)))

(defun mr-x/pr-readiness--text (ready)
  "The top bar's readiness segment for READY, a readiness plist."
  (let ((txt (lambda (s token &optional bold)
               (diff-haven-panel--txt s token :height 0.92 :weight (and bold 'medium)))))
    (if (plist-get ready :error)
        (funcall txt "readiness ?" 'dim)
      (mapconcat
       #'identity
       (delq nil
             (list (pcase (plist-get ready :state)
                     ('open (pcase (plist-get ready :mergeable)
                              ('t (funcall txt "✓ mergeable" 'green t))
                              ('unknown (funcall txt "mergeable ?" 'dim))
                              (_ (funcall txt "✗ conflicts" 'red t))))
                     ('merged (funcall txt "merged" 'dim))
                     ('draft (funcall txt "draft" 'dim))
                     (_ (funcall txt "closed" 'dim)))
                   (pcase (plist-get ready :checks)
                     ('success (funcall txt "checks ✓" 'green))
                     ('pending (funcall txt "checks ● pending" 'yellow))
                     ('failure (funcall txt "checks ✗" 'red t))
                     (_ nil))
                   (cond ((plist-get ready :changes-requested)
                          (funcall txt "changes requested" 'red t))
                         ((> (or (plist-get ready :approvals) 0) 0)
                          (funcall txt (format "%d approved" (plist-get ready :approvals)) 'green))
                         (t nil))))
       "   "))))

(defun mr-x/pr-readiness-segment (session)
  "The readiness segment for SESSION's top bar, or nil.
For `diff-haven-panel-bar-functions'."
  (let ((ready (gethash session mr-x/pr-readiness--table)))
    (and (listp ready) ready (mr-x/pr-readiness--text ready))))

(defun mr-x/pr-readiness--store (session ready)
  "Keep READY for SESSION and redraw its bar."
  (puthash session ready mr-x/pr-readiness--table)
  (when (eq session diff-haven-session--current)
    (diff-haven-panel--show-bar session)))

(defun mr-x/pr-readiness-fetch (&optional session)
  "Fetch merge readiness for SESSION's PR and show it in the top bar.
Nothing happens for a review of a git range."
  (let* ((session (or session diff-haven-session--current))
         (recipe (and session (diff-haven-changeset-recipe (diff-haven-session-changeset session)))))
    (pcase (plist-get recipe :kind)
      ('forgejo (mr-x/pr-readiness--fetch-forgejo session recipe))
      ('github (mr-x/pr-readiness--fetch-github session recipe)))))

(defun mr-x/pr-readiness--fail (session err)
  "Record ERR as SESSION's readiness failure."
  (let ((message (if (stringp err) err (format "%S" err))))
    (message "PR readiness: %s" message)
    (mr-x/pr-readiness--store session (list :error message))))

;; The readiness fetch already holds the PR, body included, so the author's
;; handoff is collected from it with no extra request.
(defun mr-x/pr-handoff--collect (session pr)
  "Store the author handoff in PR's body on SESSION, against PR's head."
  (when (require 'diff-haven-handoff nil t)
    (let ((body (alist-get 'body pr)))
      (diff-haven-handoff-collect session (and (stringp body) body)
                              (alist-get 'sha (alist-get 'head pr)))
      (when (fboundp 'diff-haven-author-agent-pr-state)
        (ignore-errors (diff-haven-author-agent-pr-state session (mr-x/pr-readiness--state pr)))))
    (when (eq session diff-haven-session--current)
      (diff-haven-panel--show-bar session))))

(defun mr-x/pr-readiness--fetch-forgejo-recipe (recipe callback)
  "Fetch Forgejo readiness for RECIPE and call CALLBACK with it."
  (let* ((host (plist-get recipe :host))
         (owner (plist-get recipe :owner)) (repo (plist-get recipe :repo))
         (base (format "repos/%s/%s/pulls/%d" owner repo (plist-get recipe :number)))
         (pr nil)
         (fail (lambda (err)
                 (let ((message (plist-get err :message)))
                   (funcall callback
                            (list :error (if (stringp message) message (format "%S" message)))
                            pr)))))
    (forgejo-api-get
     host base nil
     (lambda (pr-alist _headers)
       (setq pr pr-alist)
       (funcall callback nil pr)
       (forgejo-api-get
        host (concat base "/reviews") nil
        (lambda (reviews _headers)
          (forgejo-api-get
           host (format "repos/%s/%s/commits/%s/status" owner repo
                        (alist-get 'sha (alist-get 'head pr)))
           nil
           (lambda (status _headers)
             (funcall callback (mr-x/pr-readiness--parse-forgejo pr reviews status) pr))
           :error-callback fail))
        :error-callback fail))
     :error-callback fail)))

(defun mr-x/pr-readiness--fetch-github-recipe (recipe callback)
  "Fetch GitHub readiness for RECIPE, through Forge, and call CALLBACK with it."
  (let* ((repo (let ((default-directory (plist-get recipe :directory)))
                 (forge-get-repository :tracked?)))
         (number (plist-get recipe :number))
         (pr nil)
         (fail (lambda (err &rest _)
                 (funcall callback
                          (list :error (if (stringp err) err (format "%S" err))) pr))))
    (if (not repo)
        (funcall callback (list :error "no Forge repository for this clone") nil)
      (forge--rest repo "GET" (format "/repos/:owner/:repo/pulls/%d" number) nil
        :errorback fail
        :callback
        (lambda (pr-alist &rest _)
          (setq pr pr-alist)
          (funcall callback nil pr)
          (forge--rest repo "GET" (format "/repos/:owner/:repo/pulls/%d/reviews" number) nil
            :errorback fail
            :callback
            (lambda (reviews &rest _)
              (let ((sha (alist-get 'sha (alist-get 'head pr))))
                (forge--rest repo "GET" (format "/repos/:owner/:repo/commits/%s/status" sha) nil
                  :errorback fail
                  :callback
                  (lambda (status &rest _)
                    (forge--rest repo "GET" (format "/repos/:owner/:repo/commits/%s/check-runs" sha) nil
                      :errorback fail
                      :callback
                      (lambda (check-runs &rest _)
                        (funcall callback
                                 (mr-x/pr-readiness--parse-github pr reviews status check-runs)
                                 pr)))))))))))))

(defun mr-x/pr-readiness-fetch-recipe (recipe callback)
  "Fetch merge readiness for the pull request RECIPE names; needs no session.
As soon as the pull request itself arrives, call (funcall CALLBACK nil PR):
READY nil means still loading, PR is the raw alist (its `body' holds the author
handoff).  Then call CALLBACK exactly once more with the final READY: the
parsed readiness plist, or (:error MESSAGE).  PR is the alist whenever it was
fetched (also when the reviews, status or check-runs request fails), and nil
only when the pull request request itself failed or the kind is unsupported;
in those cases there is no early call, just the one final call."
  (pcase (plist-get recipe :kind)
    ('forgejo (mr-x/pr-readiness--fetch-forgejo-recipe recipe callback))
    ('github (mr-x/pr-readiness--fetch-github-recipe recipe callback))
    (kind (funcall callback (list :error (format "no readiness for a %s review" kind)) nil))))

(defun mr-x/pr-readiness--fetch-session (session recipe)
  "Fetch readiness for SESSION from RECIPE.
Collect the handoff when the pull request arrives, store readiness at the end."
  (puthash session 'loading mr-x/pr-readiness--table)
  (mr-x/pr-readiness-fetch-recipe
   recipe
   (lambda (ready pr)
     (cond ((null ready) (mr-x/pr-handoff--collect session pr))
           ((plist-get ready :error) (mr-x/pr-readiness--fail session (plist-get ready :error)))
           (t (mr-x/pr-readiness--store session ready))))))

(defun mr-x/pr-readiness--fetch-forgejo (session recipe)
  "Fetch Forgejo readiness for SESSION from RECIPE."
  (mr-x/pr-readiness--fetch-session session recipe))

(defun mr-x/pr-readiness--fetch-github (session recipe)
  "Fetch GitHub readiness for SESSION from RECIPE, through Forge."
  (mr-x/pr-readiness--fetch-session session recipe))

(defun mr-x/pr-readiness--on-display (session)
  "Fetch readiness the first time SESSION's panes show."
  (unless (gethash session mr-x/pr-readiness--table)
    (mr-x/pr-readiness-fetch session)))

(defun mr-x/pr-readiness--on-refresh (&rest _)
  "Refetch readiness after `gr' reloads the review."
  (mr-x/pr-readiness-fetch))

(add-hook 'diff-haven-panel-bar-functions #'mr-x/pr-readiness-segment)
(add-hook 'diff-haven-session-display-hook #'mr-x/pr-readiness--on-display)
(advice-add 'diff-haven-session-refresh :after #'mr-x/pr-readiness--on-refresh)

(defvar mr-x/review-git-range-history nil
  "History of review presets and manually entered Git ranges.")

(defun mr-x/review--read-git-range ()
  "Pick a common comparison or enter any Git revision or range.
Return an empty string for the working tree, which remains the default."
  (let* ((presets '(("Uncommitted changes" . "")
                    ("Staged changes" . "--staged")
                    ("Latest commit" . "HEAD")
                    ("Last 3 commits" . "HEAD~3..HEAD")
                    ("Branch changes since main" . "main...HEAD")))
         (annotate (lambda (candidate)
                     (when-let ((range (cdr (assoc candidate presets))))
                       (concat "  " (propertize
                                     (if (string-empty-p range) "working tree vs HEAD" range)
                                     'face 'completions-annotations)))))
         (choice
          (string-trim
           (completing-read
            "Review (pick or type a Git range): "
            (lambda (string predicate action)
              (if (eq action 'metadata)
                  `(metadata (category . diff-haven-git-range)
                             (annotation-function . ,annotate)
                             (display-sort-function . identity)
                             (cycle-sort-function . identity))
                (complete-with-action action presets string predicate)))
            nil nil nil 'mr-x/review-git-range-history (caar presets)))))
    (or (cdr (assoc choice presets)) choice)))

(defun mr-x/review-git-range (&optional range)
  "Review a git RANGE of the current repository.
When RANGE is omitted, pick a preset or type any revision or range.
Empty input means the working tree against HEAD; \"--staged\" the index."
  (interactive)
  (let* ((root (or (magit-toplevel) (user-error "Not inside a git repository")))
         (range (or range (mr-x/review--read-git-range)))
         (changeset (diff-haven-changeset-git-range root (unless (string-empty-p range) range))))
    (diff-haven-store-open changeset)))

(defun mr-x/review ()
  "Review the PR in this buffer, or else pick a git range to review.
A PR list row, PR details and a raw PR diff all count as the PR."
  (interactive)
  (let ((c (ignore-errors (mr-x/pr-context))))
    (if (not (integerp (plist-get c :number)))
        (mr-x/review-git-range)
      (if (or (mr-x/pr-review-available-p) (not (eq (plist-get c :backend) 'forgejo)))
          (mr-x/pr-review-session)
        (mr-x/pr--review-forgejo (plist-get c :host) (plist-get c :owner)
                                 (plist-get c :name) (plist-get c :number))))))

(defhydra hydra-pr (:hint nil :exit t)
  "
 PR
 Review              Read                     Merge
 _r_: review          _v_: details   _l_: list   _m_: merge (confirm)
 _c_: comment         _d_: raw diff  _g_: refresh
 _a_: approve         _e_: Ediff this file
 _x_: request changes                          _q_: quit"
  ("r" mr-x/review)
  ("c" mr-x/pr-comment)
  ("a" mr-x/pr-approve)
  ("x" mr-x/pr-request-changes)
  ("v" mr-x/pr-view)
  ("d" mr-x/pr-diff)
  ("e" mr-x/forgejo-diff-ediff)
  ("l" mr-x/pr-list)
  ("g" mr-x/pr-refresh)
  ("m" mr-x/pr-merge)
  ("q" nil))

(provide 'pr-workflow)
;;; pr-workflow.el ends here
