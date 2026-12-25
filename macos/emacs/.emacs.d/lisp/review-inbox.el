;;; review-inbox.el --- Forgejo and GitHub pull requests in the review inbox -*- lexical-binding: t; -*-

;;; Commentary:
;; Two providers for Diff Haven's review inbox, registered at load:
;;
;; - `forgejo': the open pull requests of every repository of each host in
;;   `forgejo-hosts', one paged search per host, through the forgejo
;;   package's own API function and credentials; each host's rows appear
;;   as they arrive.  A host with no stored token is not asked at all.
;; - `github': the open pull requests of the GitHub repositories Forge
;;   tracks among `diff-haven-inbox-directories', read from Forge's database.
;;
;; A page's details arrive in parts: the description, handoff and actions
;; at once from the listed row; then the fresh pull request, its readiness
;; (through `mr-x/pr-readiness-fetch-recipe') and its file list.  Answers
;; carry :pending until readiness and the file list have each arrived or
;; failed, and :failed for those that failed.  The file list is cached here
;; by item key and update time.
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
(declare-function forgejo-api-get-all "forgejo-api")
(declare-function forgejo--hosts-token "forgejo")
(declare-function forgejo--auth-source-token "forgejo")
(declare-function forgejo-api-get-paged "forgejo-api")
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
  "ITEM's recipe: its own, or that of the saved review it stands for.
A saved review, paused or finished, its provider no longer lists is an
orphan row whose recipe is only in its saved record."
  (or (plist-get item :recipe)
      (plist-get (plist-get (or (plist-get item :paused) (plist-get item :finished)) :record)
                 :recipe)))

(defun mr-x/review-inbox-page-recipe (&optional buffer)
  "The recipe of the item the inbox page BUFFER shows now, or nil.
BUFFER defaults to the current buffer.  `mr-x/pr-context' asks this
first, so the PR commands in a page act on what the page shows."
  (when-let* ((item (diff-haven-inbox-page-item buffer)))
    (mr-x/review-inbox--recipe item)))

(defun mr-x/review-inbox--command (item command)
  "An interactive command running COMMAND on ITEM's pull request.
While the PR view it opens is loading, it tries again on its own.  Each
try runs only while its buffer, when an inbox page, still shows ITEM;
otherwise it says so and does nothing.  The recipe is bound around
COMMAND only, so nothing of ITEM stays behind in the buffer."
  (lambda ()
    (interactive)
    (let ((key (plist-get item :key))
          (recipe (mr-x/review-inbox--recipe item)))
      (mr-x/pr-run-retrying
       (current-buffer)
       (lambda ()
         (let ((shown (diff-haven-inbox-page-item)))
           (if (and shown (not (equal (plist-get shown :key) key)))
               (message "Not run: this page no longer shows %s" (or (plist-get item :title) key))
             (let ((mr-x/pr-recipe recipe))
               (funcall command)))))
       (or (bound-and-true-p mr-x/review-pr-action-retries) 8)))))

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
  "Fetch ITEM's file list; call CALLBACK with its entries, or `failed'.
An empty list is an answer: the pull request changes no file.  A recipe
that is missing or of another kind fails at once."
  (let* ((recipe (mr-x/review-inbox--recipe item))
         (done (lambda (rows) (funcall callback (mapcar #'mr-x/review-inbox--file rows))))
         (fail (lambda () (funcall callback 'failed))))
    (pcase (plist-get recipe :kind)
      ('forgejo
       (forgejo-api-get-all
        (plist-get recipe :host)
        (format "repos/%s/%s/pulls/%d/files" (plist-get recipe :owner) (plist-get recipe :repo)
                (plist-get recipe :number))
        '(("limit" . "50"))
        (lambda (rows headers) (if (plist-get headers :partial) (funcall fail) (funcall done rows)))))
      ('github
       (let ((repo (with-temp-buffer
                     (setq default-directory (plist-get recipe :directory))
                     (forge-get-repository :tracked? nil 'notatpt))))
         (if (not repo)
             (funcall fail)
           (forge--rest repo "GET" (format "/repos/:owner/:repo/pulls/%d/files" (plist-get recipe :number))
             '((per_page . 100))
             :unpaginate t
             :callback (lambda (rows &rest _) (funcall done rows))
             :errorback (lambda (&rest _) (funcall fail))))))
      (_ (funcall fail)))))

(defun mr-x/review-inbox--files (item callback)
  "Call CALLBACK with ITEM's file list, from the cache or fetched, or `failed'.
A list, empty ones included, is cached; a failure is asked again."
  (let* ((key (cons (plist-get item :key) (plist-get item :updated)))
         (files (gethash key mr-x/review-inbox--files-cache 'none)))
    (if (listp files)
        (funcall callback files)
      (mr-x/review-inbox--fetch-files
       item (lambda (files)
              (when (listp files) (puthash key files mr-x/review-inbox--files-cache))
              (funcall callback files))))))

(defconst mr-x/review-inbox--parts '(checks files)
  "The parts of a page's details fetched after the listed row, in order.")

(defun mr-x/review-inbox--details (item callback)
  "Call CALLBACK with the page details of ITEM, a pull request, as they arrive.
At once: :description, :handoff, :discussion-count and :actions from the
listed row.  Again with the fresh body, counts and :branches when the pull
request arrives, with :checks (text) and :readiness (plist) when its
readiness does, and with :files when the file list does.  Every call
carries the whole plist so far.  Until readiness and the file list have
each arrived or failed, it carries :pending, the parts still coming; a
part that fails is answered at once and listed in :failed."
  (let ((details nil)
        (pending (copy-sequence mr-x/review-inbox--parts))
        (failed nil))
    (cl-labels ((emit (parts)
                  (while parts
                    (setq details (plist-put details (pop parts) (pop parts))))
                  (funcall callback
                           (append (copy-sequence details)
                                   (and pending (list :pending (copy-sequence pending)))
                                   (and failed
                                        (list :failed (seq-filter (lambda (part) (memq part failed))
                                                                  mr-x/review-inbox--parts))))))
                (finish (part parts &optional fail)
                  (when (memq part pending)
                    (setq pending (delq part pending))
                    (when fail (push part failed))
                    (emit parts))))
      (emit (append (mr-x/review-inbox--body-details (plist-get item :body))
                    (and (plist-get item :discussion-count)
                         (list :discussion-count (plist-get item :discussion-count)))
                    (list :actions (mr-x/review-inbox--actions item))))
      (condition-case nil
          (mr-x/pr-readiness-fetch-recipe
           (mr-x/review-inbox--recipe item)
           (lambda (ready pr)
             (let ((pr-parts (and pr (mr-x/review-inbox--pr-details pr))))
               (cond ((null ready) (when pr (emit pr-parts)))
                     ((plist-get ready :error) (finish 'checks pr-parts t))
                     (t (finish 'checks
                                (append pr-parts
                                        (list :checks (or (ignore-errors (mr-x/pr-readiness--text ready))
                                                          (format "%s" (plist-get ready :checks)))
                                              :readiness ready))))))))
        (error (finish 'checks nil t)))
      (condition-case nil
          (mr-x/review-inbox--files item (lambda (files)
                                           (if (listp files)
                                               (finish 'files (list :files files))
                                             (finish 'files nil t))))
        (error (finish 'files nil t))))))

;;;; Forgejo

(defconst mr-x/review-inbox-forgejo-limit 50
  "Open pull requests asked of each Forgejo host per page of its search.")

(defvar mr-x/review-inbox--forgejo-complete nil
  "Alist of (HOST . COMPLETE): whether HOST's latest search listed every open PR.
Nil while that search is still paging.")

(defvar mr-x/review-inbox--forgejo-generation 0
  "The number of the latest Forgejo listing.
A listing's late pages and ends, once a newer listing has started,
neither answer nor write `mr-x/review-inbox--forgejo-complete': a
cancelled search goes on in the background, and its completeness says
nothing about the newer listing's rows.")

(defun mr-x/review-inbox--host (host)
  "HOST's URL without trailing slashes, for comparing."
  (string-trim-right host "/+"))

(defun mr-x/review-inbox--forgejo-hosts ()
  "The URLs of the hosts in `forgejo-hosts'."
  (mapcar (lambda (entry) (if (consp entry) (car entry) entry))
          (bound-and-true-p forgejo-hosts)))

(defun mr-x/review-inbox--forgejo-token-p (host)
  "Non-nil unless HOST is known to have no stored token.
Looks where `forgejo-token' looks, without its offer to make one: never
prompts, and the token itself is neither kept nor shown.  While the
forgejo package is not loaded nothing is known, and the host is asked."
  (if (not (fboundp 'forgejo--hosts-token))
      t
    (condition-case nil
        (and (or (forgejo--hosts-token host)
                 (and (bound-and-true-p forgejo-token-use-auth-source)
                      (fboundp 'forgejo--auth-source-token)
                      (forgejo--auth-source-token host))
                 (bound-and-true-p forgejo-token))
             t)
      (error nil))))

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
          :state (if (eq (alist-get 'draft (alist-get 'pull_request row)) t) 'draft 'waiting)
          :recipe recipe
          :body (and (stringp (alist-get 'body row)) (alist-get 'body row))
          :discussion-count (mr-x/review-inbox--number (alist-get 'comments row)))))

(defun mr-x/review-inbox--complete-p (rows last-page headers)
  "Non-nil when ROWS, every page so far, are every open pull request of the host.
LAST-PAGE is how many rows the last page had; HEADERS are its headers,
from a search that ended without error.  With a total count, ROWS must
reach it; without one, the last page must be short of the limit."
  (let ((total (plist-get headers :total-count)))
    (and (not (plist-get headers :partial))
         (if (numberp total)
             (>= (length rows) total)
           (< last-page mr-x/review-inbox-forgejo-limit)))))

(defun mr-x/review-inbox-forgejo-list (callback)
  "Call CALLBACK with the open pull requests of every Forgejo host, as they arrive.
Each host's search is paged with `forgejo-api-get-paged'.  After every
page, and when each host's search ends, CALLBACK gets every item so far,
of all hosts, so a slow or failing host never hides another's rows.  A
host whose search fails gives one item carrying :error, beside the rows
of the pages it did list.  A host covers its pull requests, see
`mr-x/review-inbox--forgejo-covers', only once all its pages arrived
without error.  A host with no stored token is skipped: no request, no
error item, and it covers nothing.  Only the latest listing answers or
marks a host complete; see `mr-x/review-inbox--forgejo-generation'."
  (unless (fboundp 'forgejo-api-get-paged) (require 'forgejo-api nil t))
  (let* ((generation (cl-incf mr-x/review-inbox--forgejo-generation))
         (hosts (seq-filter
                 (lambda (host)
                   (or (mr-x/review-inbox--forgejo-token-p host)
                       (progn (setf (alist-get (mr-x/review-inbox--host host)
                                               mr-x/review-inbox--forgejo-complete nil nil #'equal)
                                    nil)
                              nil)))
                 (mr-x/review-inbox--forgejo-hosts)))
         (answers (make-vector (length hosts) nil)))
    (if (null hosts)
        (funcall callback nil)
      (cl-loop
       for host in hosts
       for i from 0
       do (let ((i i) (host host) (rows nil) (last-page 0) (ended nil))
            (cl-labels ((current-p ()
                          (eql generation mr-x/review-inbox--forgejo-generation))
                        (complete (value)
                          (when (current-p)
                            (setf (alist-get (mr-x/review-inbox--host host)
                                             mr-x/review-inbox--forgejo-complete nil nil #'equal)
                                  value)))
                        (publish (&optional failure)
                          (when (current-p)
                            (aset answers i
                                  (append (mapcar (lambda (row) (mr-x/review-inbox--forgejo-item host row)) rows)
                                          (and failure
                                               (list (list :provider 'forgejo
                                                           :error (format "%s: %s" host failure))))))
                            (funcall callback (apply #'append (append answers nil)))))
                        (page (data _headers _number)
                          (unless ended
                            (setq rows (append rows data) last-page (length data))
                            (publish)))
                        (done (_all headers)
                          (unless ended
                            (setq ended t)
                            (let* ((error-info (plist-get headers :error))
                                   (text (and (plist-get headers :partial)
                                              (or (and (stringp (plist-get error-info :message))
                                                       (plist-get error-info :message))
                                                  (format "%S" error-info)))))
                              (complete (and (not text) (mr-x/review-inbox--complete-p rows last-page headers)))
                              (publish (and text (if rows (format "listing stopped after %d: %s"
                                                                  (length rows) text)
                                                   text)))))))
              (complete nil)
              (condition-case err
                  (forgejo-api-get-paged
                   host "repos/issues/search"
                   `(("type" . "pulls") ("state" . "open")
                     ("limit" . ,(number-to-string mr-x/review-inbox-forgejo-limit)))
                   #'page #'done)
                (error (done nil (list :partial t :error (list :message (error-message-string err))))))))))))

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

(defvar mr-x/review-inbox--github-fresh nil
  "(OWNER . NAME) of the repositories a background pull completed for.
Only these, in this Emacs session, can show a paused review closed:
Forge's database alone may simply be out of date.")

(defun mr-x/review-inbox--github-open-pullreqs (repo)
  "The open pull requests of the Forge repository REPO, from Forge's database."
  (forge--list-topics (forge--topics-spec :type 'pullreq :active nil :state 'open :limit nil) repo))

(defvar mr-x/review-inbox--github-hidden nil
  "(OWNER NAME NUMBER) of the open pull requests the latest GitHub answer left out.
They are somebody else's to review, see `mr-x/review-inbox--github-mine-p';
`mr-x/review-inbox--github-covers' never takes one for closed.")

(declare-function ghub--username "ghub")

(defun mr-x/review-inbox--github-user (repo)
  "The user's login on the GitHub host of REPO, or nil when it is not configured."
  (ignore-errors (ghub--username (mr-x/review-inbox--slot repo 'apihost))))

(defun mr-x/review-inbox--github-reviewers (pullreq)
  "The logins whose review PULLREQ requests, from Forge's database."
  (mapcar (lambda (row) (nth 1 row)) (mr-x/review-inbox--slot pullreq 'review-requests)))

(defun mr-x/review-inbox--github-mine-p (repo pullreq user)
  "Non-nil when PULLREQ of REPO is USER's to review.
That is: USER owns REPO, wrote PULLREQ, or is asked to review it.  With
USER nil, the login being unknown, every pull request is."
  (or (null user)
      (cl-some (lambda (login) (and (stringp login) (string-equal-ignore-case login user)))
               (cons (mr-x/review-inbox--slot repo 'owner)
                     (cons (mr-x/review-inbox--slot pullreq 'author)
                           (mr-x/review-inbox--github-reviewers pullreq))))))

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
          :state (if (mr-x/review-inbox--slot pullreq 'draft-p) 'draft 'waiting)
          :recipe recipe
          :body (and (stringp body) body))))

(defvar mr-x/review-inbox--github-callback nil
  "The callback of the latest GitHub listing.
A background pull answers it, whichever listing started the pull: the
pull makes its repository fresh, and only an answer read after the pull
may then vouch for that repository's pull requests.")

(defvar mr-x/review-inbox-github-refresh-interval 600
  "Seconds between background pulls of one GitHub repository by the inbox.")

(defvar mr-x/review-inbox--github-pulled nil
  "Alist of ((OWNER . NAME) . TIME): when the inbox last started pulling each.")

(defun mr-x/review-inbox--github-read ()
  "The GitHub items in Forge's database, and the repositories read, as a cons.
The repositories are (REPO . DIRECTORY), DIRECTORY the known project
whose clone it is.  Reads the open pull requests of the tracked GitHub
repositories among the known projects, keeping those that are the
user's to review (`mr-x/review-inbox--github-mine-p').  Records the
repositories in `mr-x/review-inbox--github-listed' and the pull requests
left out in `mr-x/review-inbox--github-hidden'."
  (let ((items nil) (listed nil) (repos nil) (hidden nil))
    (dolist (dir (mr-x/review-inbox--directories))
      (when-let* ((repo (with-temp-buffer
                          (setq default-directory dir)
                          (ignore-errors (forge-get-repository :tracked? nil 'notatpt))))
                  (_ (forge-github-repository-p repo))
                  (id (cons (mr-x/review-inbox--slot repo 'owner) (mr-x/review-inbox--slot repo 'name)))
                  (_ (not (member id listed))))
        (push id listed)
        (push (cons repo dir) repos)
        (let ((user (mr-x/review-inbox--github-user repo)))
          (dolist (pullreq (mr-x/review-inbox--github-open-pullreqs repo))
            (if (mr-x/review-inbox--github-mine-p repo pullreq user)
                (push (mr-x/review-inbox--github-item dir repo pullreq) items)
              (push (list (car id) (cdr id) (mr-x/review-inbox--slot pullreq 'number)) hidden))))))
    (setq mr-x/review-inbox--github-listed listed
          mr-x/review-inbox--github-hidden hidden)
    (cons (nreverse items) (nreverse repos))))

(defun mr-x/review-inbox--github-answer (callback)
  "Call CALLBACK with the GitHub items in Forge's database.
Return the repositories read, as (REPO . DIRECTORY)."
  (pcase-let ((`(,answer . ,repos)
               (condition-case err
                   (if (require 'forge nil t)
                       (mr-x/review-inbox--github-read)
                     (list (list :error "Forge is not installed")))
                 (error (list (list :error (error-message-string err)))))))
    (funcall callback answer)
    repos))

(defun mr-x/review-inbox--github-pull (repo directory callback)
  "Pull REPO with Forge in the background, then answer CALLBACK again.
The pull runs with DIRECTORY, REPO's clone, as `default-directory'.
CALLBACK is answered only when no listing set
`mr-x/review-inbox--github-callback'.  At
most once per `mr-x/review-inbox-github-refresh-interval' seconds per
repository.  A completed pull marks REPO fresh, see
`mr-x/review-inbox--github-fresh'; a failure is only a message.

Forge asks whether to update the remote when the repository moved on
GitHub, and offers no way to pull without that question; it is left to
Forge."
  (let* ((owner (mr-x/review-inbox--slot repo 'owner))
         (name (mr-x/review-inbox--slot repo 'name))
         (id (cons owner name))
         (last (alist-get id mr-x/review-inbox--github-pulled nil nil #'equal)))
    (unless (and last (< (- (float-time) last) mr-x/review-inbox-github-refresh-interval))
      (setf (alist-get id mr-x/review-inbox--github-pulled nil nil #'equal) (float-time))
      (condition-case err
          (let ((default-directory (file-name-as-directory directory)))
            ;; Forge calls this only when the pull succeeded.
            (forge--pull repo (lambda (&rest _)
                                (cl-pushnew id mr-x/review-inbox--github-fresh :test #'equal)
                                ;; A newer listing read the database before
                                ;; this pull: it is the one answered again.
                                (mr-x/review-inbox--github-answer
                                 (or mr-x/review-inbox--github-callback callback)))))
        (error (message "Review inbox: pulling %s/%s failed: %s"
                        owner name (error-message-string err)))))))

(defun mr-x/review-inbox-github-list (callback)
  "Call CALLBACK with the GitHub items, read from Forge's database after a timer.
Then pull each listed repository in the background and answer again as
each pull finishes, see `mr-x/review-inbox--github-callback'."
  (setq mr-x/review-inbox--github-callback callback)
  (run-at-time 0 nil
               (lambda ()
                 (pcase-dolist (`(,repo . ,directory) (mr-x/review-inbox--github-answer callback))
                   (mr-x/review-inbox--github-pull repo directory callback)))))

(defun mr-x/review-inbox--github-covers (recipe)
  "Non-nil when RECIPE is a GitHub pull request of a repository just listed.
That is, of a repository the latest GitHub answer listed from, whose
background pull completed in this session: an answer from Forge's
database alone never shows a review closed.  Nor does an open pull
request the answer left out as somebody else's."
  (let ((id (cons (plist-get recipe :owner) (plist-get recipe :name))))
    (and (eq (plist-get recipe :kind) 'github)
         (member id mr-x/review-inbox--github-listed)
         (member id mr-x/review-inbox--github-fresh)
         (not (member (list (car id) (cdr id) (plist-get recipe :number))
                      mr-x/review-inbox--github-hidden))
         t)))

(defun mr-x/review-inbox-github-open (item)
  "The changeset of ITEM, a GitHub pull request.  Needs its local clone."
  (let* ((recipe (mr-x/review-inbox--recipe item))
         (context (or (mr-x/pr--recipe-context recipe)
                      (user-error "Forge does not know %s/%s#%d"
                                  (plist-get recipe :owner) (plist-get recipe :name)
                                  (plist-get recipe :number)))))
    (let ((default-directory (plist-get recipe :directory)))
      (mr-x/pr--github-review-changeset context))))

;;;; Known projects

(declare-function projectile-known-projects "projectile")

(defun mr-x/review-inbox-known-projects ()
  "Projectile's known projects, or nil when projectile is not loaded.
For `diff-haven-inbox-directories', read each time the inbox asks."
  (and (fboundp 'projectile-known-projects) (projectile-known-projects)))

;;;; The page
;;
;; `mr-x/review-inbox-page' draws an item's page for
;; `diff-haven-inbox-page-function': what the author meant, decided and
;; proved, then the files, then the keys.  It only inserts text; the
;; package fetches the details, redraws on each part and binds the keys.

(defconst mr-x/review-inbox--handoff-order '("Intent" "Decisions" "Evidence")
  "The handoff's sections, shown first and in this order.")

(defconst mr-x/review-inbox--fill-column 78
  "Where the page's paragraphs wrap.")

(defun mr-x/review-inbox--face (text face)
  "TEXT with FACE, added under the faces TEXT already has."
  (let ((text (copy-sequence text)))
    (add-face-text-property 0 (length text) face t text)
    text))

(defconst mr-x/review-inbox--html-tags
  '("details" "summary" "br" "p" "sub" "sup" "b" "i" "em" "strong" "code" "kbd" "div" "span")
  "HTML tags removed from the page's text.  Any other <...> stays as written.")

(defun mr-x/review-inbox--unwrap (text marker)
  "TEXT with emphasis MARKER removed where it pairs up around non-space text.
When in doubt the text stays as written.  The opening marker must be at
the start, or follow whitespace or one of ( [ \" \\=';  the closing one must
be at the end, or precede whitespace, or punctuation then whitespace or
the end.  So snake_case, lisp/*.el, __init__.py, 2 * 3 * 4 and
foo(*args, **kw) stay."
  (let* ((m (regexp-quote marker))
         (char (substring marker 0 1))
         (regexp (concat m "\\([^ \t" char "]\\|[^ \t" char "].*?[^ \t" char "]\\)" m))
         (opens (lambda (pos)
                  (or (< pos 0) (memq (aref text pos) '(?\s ?\t ?\( ?\[ ?\" ?\')))))
         (closes (lambda (pos)
                   (while (and (< pos (length text)) (memq (aref text pos) '(?. ?, ?\; ?: ?! ?? ?\) ?\] ?\" ?\')))
                     (setq pos (1+ pos)))
                   (or (>= pos (length text)) (memq (aref text pos) '(?\s ?\t)))))
         (start 0) (out nil))
    (while (string-match regexp text start)
      (let ((from (match-beginning 0)) (to (match-end 0)) (inner (match-string 1 text)))
        (if (and (funcall opens (1- from)) (funcall closes to))
            (progn (push (substring text start from) out)
                   (push inner out)
                   (setq start to))
          (push (substring text start (1+ from)) out)
          (setq start (1+ from)))))
    (push (substring text start) out)
    (apply #'concat (nreverse out))))

(defun mr-x/review-inbox--prose (text)
  "TEXT, markdown outside any code span, as plain text.
Known HTML tags and comments go, an autolink shows its URL, a link its
text, and emphasis markers that pair up are removed."
  (let* ((case-fold-search t)
         (s (replace-regexp-in-string "<!--.*?-->" "" text))
         (s (replace-regexp-in-string "<\\(\\(?:https?\\|mailto\\):[^ \t<>]+\\)>" "\\1" s))
         (s (replace-regexp-in-string
             (concat "</?" (regexp-opt mr-x/review-inbox--html-tags) "\\(?:[ \t][^>]*\\)?/?>") "" s))
         (s (replace-regexp-in-string "!?\\[\\([^]]*\\)\\](\\([^) \t]*\\))" "\\1" s)))
    (dolist (marker '("**" "__" "*" "_") s)
      (setq s (mr-x/review-inbox--unwrap s marker)))))

(defun mr-x/review-inbox--inline (line)
  "LINE of markdown as text: no emphasis markers, links as their text.
A code span keeps its text exactly, colored, without its backticks; the
markup rules apply only between code spans."
  (let ((start 0) (out nil))
    (while (string-match "\\(`+\\)\\(.+?\\)\\1" line start)
      ;; Read the match before `--prose', whose regexps replace it.
      (let ((from (match-beginning 0)) (to (match-end 0)) (code (match-string 2 line)))
        (push (mr-x/review-inbox--prose (substring line start from)) out)
        (push (mr-x/review-inbox--face code 'font-lock-variable-use-face) out)
        (setq start to)))
    (push (mr-x/review-inbox--prose (substring line start)) out)
    (apply #'concat (nreverse out))))

(defun mr-x/review-inbox--marker (text evidence)
  "The marker of the list item TEXT and TEXT without what the marker says.
In the EVIDENCE section, \"Tested:\" becomes a check and \"Not verified:\"
a cross."
  (let ((case-fold-search t))
    (cond ((and evidence (string-match "\\`\\(?:tested\\|verified\\)[ \t]*:[ \t]*" text))
           (cons (mr-x/review-inbox--face "✓" 'font-lock-function-name-face) (substring text (match-end 0))))
          ((and evidence (string-match "\\`\\(?:not verified\\|not tested\\|untested\\|unverified\\)[ \t]*:[ \t]*" text))
           (cons (mr-x/review-inbox--face "✗" 'font-lock-property-use-face) (substring text (match-end 0))))
          ((string-match "\\`\\[ \\][ \t]+" text)
           (cons (mr-x/review-inbox--face "○" 'font-lock-punctuation-face) (substring text (match-end 0))))
          ((string-match "\\`\\[[xX]\\][ \t]+" text)
           (cons (mr-x/review-inbox--face "✓" 'font-lock-function-name-face) (substring text (match-end 0))))
          (t (cons (mr-x/review-inbox--face "›" 'font-lock-punctuation-face) text)))))

(defun mr-x/review-inbox--insert-filled (text first rest)
  "Insert TEXT after the prefix FIRST, wrapped with continuation prefix REST."
  (let ((start (point)))
    (insert first text)
    (let ((fill-column mr-x/review-inbox--fill-column)
          (fill-prefix rest)
          (adaptive-fill-mode nil))
      (fill-region-as-paragraph start (point)))
    (unless (bolp) (insert "\n"))))

(defun mr-x/review-inbox--insert-markdown (text &optional evidence)
  "Insert the markdown TEXT as indented, wrapped text with no markers.
EVIDENCE marks tested and unverified list items; see
`mr-x/review-inbox--marker'."
  (let* ((text (replace-regexp-in-string "<!--\\(?:.\\|\n\\)*?-->" "" text))
         (text (replace-regexp-in-string "<summary>\\(?:.\\|\n\\)*?</summary>" "" text))
         (paragraph nil) (fence nil) (blank nil) (started nil))
    (cl-flet* ((separate ()
                 (when (and blank started) (insert "\n"))
                 (setq blank nil started t))
               (flush ()
                 (when paragraph
                   (separate)
                   (mr-x/review-inbox--insert-filled
                    (mr-x/review-inbox--inline (string-join (nreverse paragraph) " ")) "  " "  ")
                   (setq paragraph nil))))
      (dolist (line (split-string text "\n"))
        (cond
         ((string-match-p "\\`[ \t]*\\(```\\|~~~\\)" line)
          (flush) (unless fence (separate)) (setq fence (not fence)))
         (fence (insert "    " (mr-x/review-inbox--face line 'font-lock-variable-use-face) "\n"))
         ((string-match-p "\\`[ \t]*\\'" line) (flush) (setq blank t))
         ((string-match-p "\\`[ \t]*\\([-*_][ \t]*\\)\\{3,\\}\\'" line) (flush) (setq blank t))
         ;; Each clause reads its match before `flush', which runs
         ;; regexps of its own and replaces the match data.
         ((string-match "\\`[ \t]*#\\{1,6\\}[ \t]+\\(.*?\\)[ \t#]*\\'" line)
          (let ((title (match-string 1 line)))
            (flush) (when started (setq blank t)) (separate)
            (insert "  " (mr-x/review-inbox--face (mr-x/review-inbox--inline title) 'bold) "\n")))
         ((string-match "\\`\\([ \t]*\\)[-*+][ \t]+\\(.*\\)\\'" line)
          (let ((indent (make-string (+ 2 (* 2 (/ (length (match-string 1 line)) 2))) ?\s))
                (text (match-string 2 line)))
            (flush) (separate)
            (let ((marked (mr-x/review-inbox--marker (mr-x/review-inbox--inline text) evidence)))
              (mr-x/review-inbox--insert-filled (cdr marked) (concat indent (car marked) " ")
                                                (concat indent "  ")))))
         ((string-match "\\`\\([ \t]*\\)\\([0-9]+[.)]\\)[ \t]+\\(.*\\)\\'" line)
          (let ((indent (make-string (+ 2 (* 2 (/ (length (match-string 1 line)) 2))) ?\s))
                (number (match-string 2 line))
                (text (match-string 3 line)))
            (flush) (separate)
            (mr-x/review-inbox--insert-filled
             (mr-x/review-inbox--inline text) (concat indent number " ")
             (concat indent (make-string (1+ (length number)) ?\s)))))
         (t (push (string-trim (replace-regexp-in-string "\\`[ \t]*>[ \t]?" "" line)) paragraph))))
      (flush))))

(defun mr-x/review-inbox--sections (text)
  "The markdown TEXT as an alist of (HEADING . BODY), in order.
Text before the first heading has the heading nil."
  (let ((sections nil) (heading nil) (lines nil) (fence nil))
    (cl-flet ((close ()
                (let ((body (string-join (nreverse lines) "\n")))
                  (unless (and (null heading) (string-blank-p body))
                    (push (cons heading body) sections)))))
      (dolist (line (split-string text "\n"))
        (when (string-match-p "\\`[ \t]*\\(```\\|~~~\\)" line) (setq fence (not fence)))
        (if (and (not fence) (string-match "\\`#\\{1,6\\}[ \t]+\\(.*?\\)[ \t#]*\\'" line))
            (progn (close)
                   (setq heading (string-trim (match-string 1 line)) lines nil))
          (push line lines)))
      (close))
    (nreverse sections)))

(defun mr-x/review-inbox--ordered (sections)
  "SECTIONS with the handoff's own sections first, in their order.
The rest follow as they came; text before any heading is called Notes."
  (let ((known (delq nil (mapcar (lambda (name) (assoc-string name sections t))
                                 mr-x/review-inbox--handoff-order))))
    (append known
            (mapcar (lambda (s) (if (car s) s (cons "Notes" (cdr s))))
                    (seq-remove (lambda (s) (memq s known)) sections)))))

(defun mr-x/review-inbox--heading (text)
  "Insert the section heading TEXT."
  (insert (mr-x/review-inbox--face (mr-x/review-inbox--inline text) '(bold font-lock-variable-name-face)) "\n"))

(defun mr-x/review-inbox--handoff (details)
  "The readable handoff in DETAILS: one that parsed, or nil."
  (let ((handoff (plist-get details :handoff)))
    (and (consp handoff) (not (plist-get handoff :error)) handoff)))

(defun mr-x/review-inbox--readiness (details)
  "The readiness text of DETAILS, from `mr-x/pr-readiness--text', or nil."
  (let ((checks (plist-get details :checks))
        (ready (plist-get details :readiness)))
    (cond ((stringp checks) checks)
          ((not (fboundp 'mr-x/pr-readiness--text)) nil)
          ((consp ready) (ignore-errors (mr-x/pr-readiness--text ready)))
          ((and (consp checks) (keywordp (car checks)))
           (ignore-errors (mr-x/pr-readiness--text checks))))))

(defun mr-x/review-inbox--insert-title (item details)
  "Insert ITEM's first line: project, number or range, title, readiness."
  (let ((start (point))
        (readiness (mr-x/review-inbox--readiness details)))
    (insert (string-join
             (delq nil (list (and (plist-get item :project)
                                  (mr-x/review-inbox--face (plist-get item :project) 'font-lock-variable-name-face))
                             (and (diff-haven-inbox--id item)
                                  (mr-x/review-inbox--face (diff-haven-inbox--id item) 'font-lock-property-use-face))))
             " ")
            "  "
            (mr-x/review-inbox--face (or (plist-get item :title) "") '(bold font-lock-variable-use-face)))
    (cond (readiness
           (insert (make-string (max 3 (- 64 (- (point) start))) ?\s) readiness))
          ((memq 'checks (plist-get details :failed))
           (insert (make-string (max 3 (- 64 (- (point) start))) ?\s)
                   (mr-x/review-inbox--face "checks unavailable" 'shadow))))
    (insert "\n")))

(defun mr-x/review-inbox--state (item)
  "ITEM's state for the second line: paused with its place, reviewed, closed."
  (let ((place (plist-get (plist-get item :paused) :place)))
    (string-join (delq nil (list (diff-haven-inbox-rereview-label item)
                                 (cond ((plist-get item :paused)
                                        (if place (format "paused, %s" place) "paused"))
                                       ((plist-get item :finished)
                                        ;; "reviewed, updated since" when the PR
                                        ;; changed after; opening decides by head.
                                        (if (fboundp 'diff-haven-inbox-reviewed)
                                            (diff-haven-inbox-reviewed item)
                                          "reviewed")))
                                 (and (plist-get item :closed) "closed")
                                 (and (fboundp 'diff-haven-queue-label)
                                      (diff-haven-queue-label item))))
                 ", ")))

(defun mr-x/review-inbox--insert-meta (item details)
  "Insert ITEM's second line: branches, age, line counts, files, state."
  (let* ((files (plist-get details :files))
         (age (diff-haven-inbox--age (plist-get item :updated)))
         (state (mr-x/review-inbox--state item))
         (parts (delq nil (list (or (plist-get details :branches) (plist-get item :branches))
                                (and age (concat age " ago"))
                                (diff-haven-inbox--counts (or (plist-get details :added) (plist-get item :added))
                                                          (or (plist-get details :removed) (plist-get item :removed)))
                                (and files (format "%d file%s" (length files) (if (cdr files) "s" "")))
                                (and (not (string-empty-p state)) state)))))
    (when parts
      (insert (mr-x/review-inbox--face (string-join parts " · ") 'font-lock-punctuation-face) "\n"))))

(defun mr-x/review-inbox--status-letter (status)
  "The one-letter mark of a file STATUS symbol."
  (pcase status
    ('added "A") ((or 'removed 'deleted) "D") ('renamed "R") ('copied "C")
    ((or 'modified 'changed 'nil) "M")
    (_ (upcase (substring (format "%s" status) 0 1)))))

(defun mr-x/review-inbox--insert-files (files)
  "Insert the Files section for FILES, when there are any."
  (when files
    (let ((width (min 60 (apply #'max (mapcar (lambda (f) (length (or (plist-get f :path) ""))) files)))))
      (mr-x/review-inbox--heading "Files")
      (dolist (file files)
        (let ((added (or (plist-get file :added) 0))
              (removed (or (plist-get file :removed) 0)))
          (insert "  " (mr-x/review-inbox--face (mr-x/review-inbox--status-letter (plist-get file :status))
                                                'font-lock-function-name-face)
                  " " (string-pad (or (plist-get file :path) "") width)
                  "  " (mr-x/review-inbox--face (format "+%d" added) 'font-lock-function-name-face)
                  " " (mr-x/review-inbox--face (format "−%d" removed) 'font-lock-property-use-face)
                  "\n")))
      (insert "\n"))))

(defun mr-x/review-inbox--insert-story (details)
  "Insert what the author says: the handoff's sections, else the description."
  (let* ((handoff (mr-x/review-inbox--handoff details))
         (text (plist-get handoff :text)))
    (if (and handoff (stringp text) (not (string-blank-p text)))
        (dolist (section (mr-x/review-inbox--ordered (mr-x/review-inbox--sections text)))
          (mr-x/review-inbox--heading (car section))
          (mr-x/review-inbox--insert-markdown (cdr section) (string-equal-ignore-case (car section) "Evidence"))
          (insert "\n"))
      (when-let* ((broken (plist-get (plist-get details :handoff) :error)))
        (insert (mr-x/review-inbox--face (format "The handoff could not be read: %s" broken) 'shadow) "\n\n"))
      (let ((description (plist-get details :description)))
        (mr-x/review-inbox--heading "Description")
        (if (and (stringp description) (not (string-blank-p description)))
            (mr-x/review-inbox--insert-markdown description)
          (insert (mr-x/review-inbox--face "  No description." 'shadow) "\n"))
        (insert "\n")))))

(defun mr-x/review-inbox--insert-counts (details)
  "Insert the walkthrough and discussion line of DETAILS, when it has either."
  (let* ((steps (length (plist-get (mr-x/review-inbox--handoff details) :steps)))
         (comments (plist-get details :discussion-count))
         (parts (delq nil (list (and (> steps 0)
                                     (format "Walkthrough: %d step%s" steps (if (= steps 1) "" "s")))
                                (and (numberp comments)
                                     (format "Discussion: %d comment%s" comments (if (= comments 1) "" "s")))))))
    (when parts
      (insert (string-join parts (mr-x/review-inbox--face "  ·  " 'font-lock-punctuation-face)) "\n\n"))))

(defconst mr-x/review-inbox--saved-keys
  '(("F" diff-haven-inbox-page-finish "finish")
    ("D" diff-haven-inbox-page-delete "delete saved review"))
  "Page keys for an item with a saved review, when the package offers them.")

(defun mr-x/review-inbox--saved-keys (item)
  "The (KEY . LABEL) of the saved-review keys ITEM's page offers."
  (when (or (plist-get item :paused) (plist-get item :finished))
    (delq nil (mapcar (pcase-lambda (`(,key ,command ,label))
                        (and (fboundp command) (cons key label)))
                      mr-x/review-inbox--saved-keys))))

(defun mr-x/review-inbox--insert-keys (item details)
  "Insert the keys line: what ITEM offers, from its state and DETAILS' :actions."
  (insert (string-join
           (mapcar (pcase-lambda (`(,key . ,label))
                     (concat (mr-x/review-inbox--face key '(bold font-lock-function-name-face)) " " label))
                   (append (list (cons "RET" (cond ((plist-get item :paused) "resume")
                                                   ((plist-get item :finished) "reopen")
                                                   (t "review"))))
                           (mapcar (lambda (action) (cons (car action) (nth 1 action)))
                                   (plist-get details :actions))
                           (mr-x/review-inbox--saved-keys item)
                           (and (fboundp 'diff-haven-queue-page-toggle)
                                (list (cons "Q" (if (diff-haven-queue-label item)
                                                    "leave the queue"
                                                  "queue"))))
                           '(("g" . "refresh") ("q" . "quit"))))
           "   ")
          "\n"))

(defun mr-x/review-inbox-page (item details)
  "Insert the handoff-first page of ITEM with DETAILS, nil while loading.
For `diff-haven-inbox-page-function': the title and readiness, then the
handoff's Intent, Decisions and Evidence (the description when there is
no handoff), the files, the walkthrough and discussion counts, and the
keys ITEM offers.  Draws whatever part of DETAILS has arrived: \"Loading…\"
while parts are :pending, and a dim \"checks unavailable\" or \"files
unavailable\" for :failed ones."
  (mr-x/review-inbox--insert-title item details)
  (mr-x/review-inbox--insert-meta item details)
  (insert "\n")
  (cond ((null details) (insert (mr-x/review-inbox--face "  Loading…" 'shadow) "\n\n"))
        ((plist-get details :error)
         (insert (mr-x/review-inbox--face (format "  Could not load the details: %s" (plist-get details :error))
                                          'shadow)
                 "\n\n"))
        (t (mr-x/review-inbox--insert-story details)
           (mr-x/review-inbox--insert-files (plist-get details :files))
           (cond ((plist-get details :files))
                 ((memq 'files (plist-get details :failed))
                  (insert (mr-x/review-inbox--face "  files unavailable" 'shadow) "\n\n"))
                 ((plist-member details :files)
                  (insert (mr-x/review-inbox--face "  no files changed" 'shadow) "\n\n")))
           (when (plist-get details :pending)
             (insert (mr-x/review-inbox--face "  Loading…" 'shadow) "\n\n"))))
  (mr-x/review-inbox--insert-counts details)
  (mr-x/review-inbox--insert-keys item details))

;;;; Page keys

(defconst mr-x/review-inbox-page-action-labels
  '(("a" . "approve") ("m" . "merge") ("c" . "comment") ("x" . "request changes") ("o" . "browser"))
  "The action keys of a page and what each does.")

(defun mr-x/review-inbox--no-action (key item details)
  "Why the page of ITEM, with DETAILS, offers nothing on KEY."
  (let ((label (or (cdr (assoc key mr-x/review-inbox-page-action-labels)) key)))
    (cond ((null details) (format "Still loading; %s %s when the page is drawn" key label))
          ((eq (plist-get item :state) 'local) (format "No %s: this is a local range, not a pull request" label))
          ((plist-get item :closed) (format "No %s: this pull request is closed" label))
          ((plist-get item :orphan) (format "No %s: this pull request is no longer listed" label))
          (t (format "No %s for this item" label)))))

(defun mr-x/review-inbox-page-action (key)
  "Run the page's action on KEY, or say in the echo area that there is none."
  (unless (derived-mode-p 'diff-haven-inbox-page-mode)
    (user-error "Not on a review inbox page"))
  (if-let* ((action (assoc key (plist-get diff-haven-inbox--details :actions))))
      (call-interactively (nth 2 action))
    (message "%s" (mr-x/review-inbox--no-action key diff-haven-inbox--item diff-haven-inbox--details))))

(defun mr-x/review-inbox-page-approve ()
  "Approve this page's pull request."
  (interactive)
  (mr-x/review-inbox-page-action "a"))

(defun mr-x/review-inbox-page-merge ()
  "Merge this page's pull request."
  (interactive)
  (mr-x/review-inbox-page-action "m"))

(defun mr-x/review-inbox-page-comment ()
  "Comment on this page's pull request."
  (interactive)
  (mr-x/review-inbox-page-action "c"))

(defun mr-x/review-inbox-page-request-changes ()
  "Request changes on this page's pull request."
  (interactive)
  (mr-x/review-inbox-page-action "x"))

(defun mr-x/review-inbox-page-browse ()
  "Open this page's pull request in the browser."
  (interactive)
  (mr-x/review-inbox-page-action "o"))

(declare-function evil-define-key* "evil-core")

(defun mr-x/review-inbox-evil-keys ()
  "Bind the inbox page's keys in Evil normal state.
Normal state hides the plain keys of the page's own map, so they are
bound again here; an action key the item does not offer says so instead
of falling through to an editing command."
  (evil-define-key* 'normal diff-haven-inbox-page-mode-map
    (kbd "RET") #'diff-haven-inbox-page-open
    "q" #'diff-haven-inbox-page-quit
    "g" #'diff-haven-inbox-page-refresh
    "a" #'mr-x/review-inbox-page-approve
    "m" #'mr-x/review-inbox-page-merge
    "c" #'mr-x/review-inbox-page-comment
    "x" #'mr-x/review-inbox-page-request-changes
    "o" #'mr-x/review-inbox-page-browse)
  (when (fboundp 'diff-haven-queue-page-toggle)
    (evil-define-key* 'normal diff-haven-inbox-page-mode-map
      "Q" #'diff-haven-queue-page-toggle))
  (pcase-dolist (`(,key ,command ,_label) mr-x/review-inbox--saved-keys)
    (when (fboundp command)
      (evil-define-key* 'normal diff-haven-inbox-page-mode-map key command))))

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
