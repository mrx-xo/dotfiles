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
  "Run BODY with HOSTS as `forgejo-hosts' and no remembered completeness.
Every host has an invented token, and auth-source is never read."
  (declare (indent 1))
  `(let ((forgejo-hosts (mapcar #'list ,hosts))
         (mr-x/review-inbox--forgejo-complete nil))
     (cl-letf (((symbol-function 'forgejo--hosts-token) (lambda (_host) "invented-token"))
               ((symbol-function 'forgejo--auth-source-token) #'ignore))
       ,@body)))

(defvar review-inbox-test--held nil
  "Search calls kept by `review-inbox-test--search-stub'.
Each is (HOST PAGE CALLBACK ERRORBACK).")

(defun review-inbox-test--search-stub (pages &optional record)
  "A `forgejo-api-get' answering the search by host and page from PAGES.
PAGES maps a host to its pages, in order; a page is (ROWS . HEADERS),
\(:error MESSAGE), or `later', which keeps the call in
`review-inbox-test--held' to be answered by `review-inbox-test--release'.
RECORD, when given, is called with (HOST ENDPOINT PARAMS) of each call.
The real `forgejo-api-get-paged' drives it, page by page."
  (lambda (host endpoint params callback &rest args)
    (when record (funcall record (list host endpoint params)))
    (let* ((number (string-to-number (or (cdr (assoc "page" params)) "1")))
           (answer (nth (1- number) (cdr (assoc host pages)))))
      (cond ((eq answer 'later)
             (setq review-inbox-test--held
                   (append review-inbox-test--held
                           (list (list host number callback (plist-get args :error-callback))))))
            ((eq (car answer) :error)
             (funcall (plist-get args :error-callback) (list :message (cadr answer))))
            (t (funcall callback (car answer) (cdr answer)))))))

(defun review-inbox-test--release (host page answer)
  "Answer the held search call of HOST's PAGE with ANSWER, as in the stub."
  (let ((call (seq-find (lambda (c) (and (equal (car c) host) (= (nth 1 c) page))) review-inbox-test--held)))
    (setq review-inbox-test--held (delq call review-inbox-test--held))
    (if (eq (car answer) :error)
        (funcall (nth 3 call) (list :message (cadr answer)))
      (funcall (nth 2 call) (car answer) (cdr answer)))))

(defun review-inbox-test--numbered (from to)
  "Search rows for pull requests FROM to TO of owner/repo, made from the fixture."
  (let ((row (car (review-inbox-test--rows))))
    (cl-loop for n from from to to
             collect (cons (cons 'number n) (assq-delete-all 'number (copy-sequence row))))))

(defun review-inbox-test--numbers (answer)
  "The numbers of the pull request items in ANSWER, without error items."
  (mapcar (lambda (i) (plist-get i :number)) (seq-remove (lambda (i) (plist-get i :error)) answer)))

(defun review-inbox-test--recipe (host)
  "A Forgejo recipe on HOST."
  (list :kind 'forgejo :host host :owner "owner" :repo "repo" :number 99))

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
                     (parse-iso8601-time-string (alist-get 'updated_at row))))
      ;; The same row marked draft reads as a draft, not as waiting.
      (let* ((pr (copy-alist (alist-get 'pull_request row)))
             (draft (cons (cons 'pull_request (cons '(draft . t) pr)) row)))
        (should (eq (plist-get (mr-x/review-inbox--forgejo-item review-inbox-test--host draft) :state)
                    'draft))))))

(ert-deftest review-inbox-forgejo-list-publishes-each-host-as-it-arrives ()
  ;; A slow host never hides a fast one: the first answer already has the
  ;; fast host's rows; the slow host's come in a later answer.
  (review-inbox-test--with-hosts (list review-inbox-test--host review-inbox-test--other)
    (let* ((calls nil) (answers nil) (review-inbox-test--held nil)
           (rows (review-inbox-test--rows)))
      (cl-letf (((symbol-function 'forgejo-api-get)
                 (review-inbox-test--search-stub
                  `((,review-inbox-test--host later)
                    (,review-inbox-test--other (,(review-inbox-test--numbered 31 32) :total-count 2)))
                  (lambda (call) (push call calls)))))
        (mr-x/review-inbox-forgejo-list (lambda (answer) (push answer answers)))
        (should answers)
        (should (equal (review-inbox-test--numbers (car answers)) '(31 32)))
        (should-not (mr-x/review-inbox--forgejo-covers (review-inbox-test--recipe review-inbox-test--host)))
        (should (mr-x/review-inbox--forgejo-covers (review-inbox-test--recipe review-inbox-test--other)))
        (review-inbox-test--release review-inbox-test--host 1 (cons rows '(:total-count 2)))
        (should (equal (sort (review-inbox-test--numbers (car answers)) #'<)
                       (sort (append (mapcar (lambda (r) (alist-get 'number r)) rows) '(31 32)) #'<)))
        (should (mr-x/review-inbox--forgejo-covers (review-inbox-test--recipe review-inbox-test--host))))
      (should (= (length calls) 2))
      (dolist (call calls)
        (should (equal (nth 1 call) "repos/issues/search"))
        (should (equal (cdr (assoc "type" (nth 2 call))) "pulls"))
        (should (equal (cdr (assoc "state" (nth 2 call))) "open"))
        (should (equal (cdr (assoc "limit" (nth 2 call))) "50"))
        (should (equal (cdr (assoc "page" (nth 2 call))) "1"))))))

(ert-deftest review-inbox-forgejo-list-keeps-a-failure-to-its-host ()
  (review-inbox-test--with-hosts (list review-inbox-test--host review-inbox-test--other)
    (let* ((answers nil)
           (rows (review-inbox-test--rows)))
      (cl-letf (((symbol-function 'forgejo-api-get)
                 (review-inbox-test--search-stub
                  `((,review-inbox-test--host (,rows :total-count 2))
                    (,review-inbox-test--other (:error "HTTP 500 Internal Server Error"))))))
        (mr-x/review-inbox-forgejo-list (lambda (answer) (push answer answers))))
      (let* ((answer (car answers))
             (errors (seq-filter (lambda (i) (plist-get i :error)) answer))
             (items (seq-remove (lambda (i) (plist-get i :error)) answer)))
        (should (= (length items) 2))
        (should (equal (mapcar (lambda (i) (plist-get i :project)) items) '("repo" "tools")))
        (should (= (length errors) 1))
        (should (string-match-p "HTTP 500" (plist-get (car errors) :error)))
        (should (string-match-p (regexp-quote review-inbox-test--other) (plist-get (car errors) :error)))
        (should (eq (plist-get (car errors) :provider) 'forgejo)))
      ;; Only the host that answered completely covers its pull requests.
      (should (mr-x/review-inbox--forgejo-covers (review-inbox-test--recipe review-inbox-test--host)))
      (should-not (mr-x/review-inbox--forgejo-covers (review-inbox-test--recipe review-inbox-test--other))))))

(ert-deftest review-inbox-forgejo-list-reads-every-page ()
  (review-inbox-test--with-hosts (list review-inbox-test--host)
    (let ((answers nil) (review-inbox-test--held nil)
          (total '(:total-count 120)))
      (cl-letf (((symbol-function 'forgejo-api-get)
                 (review-inbox-test--search-stub `((,review-inbox-test--host later later later)))))
        (mr-x/review-inbox-forgejo-list (lambda (answer) (push answer answers)))
        ;; Three pages: rows add up, and the host covers only after the last.
        (review-inbox-test--release review-inbox-test--host 1 (cons (review-inbox-test--numbered 1 50) total))
        (should (equal (review-inbox-test--numbers (car answers)) (number-sequence 1 50)))
        (should-not (mr-x/review-inbox--forgejo-covers (review-inbox-test--recipe review-inbox-test--host)))
        (review-inbox-test--release review-inbox-test--host 2 (cons (review-inbox-test--numbered 51 100) total))
        (should (equal (review-inbox-test--numbers (car answers)) (number-sequence 1 100)))
        (should-not (mr-x/review-inbox--forgejo-covers (review-inbox-test--recipe review-inbox-test--host)))
        (review-inbox-test--release review-inbox-test--host 3 (cons (review-inbox-test--numbered 101 120) total))
        (should (equal (review-inbox-test--numbers (car answers)) (number-sequence 1 120)))
        (should-not (seq-some (lambda (i) (plist-get i :error)) (car answers)))
        (should (mr-x/review-inbox--forgejo-covers (review-inbox-test--recipe review-inbox-test--host)))))
    ;; A failure on page two keeps page one's rows, says so, and covers nothing.
    (let ((answers nil))
      (cl-letf (((symbol-function 'forgejo-api-get)
                 (review-inbox-test--search-stub
                  `((,review-inbox-test--host (,(review-inbox-test--numbered 1 50) :total-count 120)
                                              (:error "HTTP 502 Bad Gateway"))))))
        (mr-x/review-inbox-forgejo-list (lambda (answer) (push answer answers))))
      (should (equal (review-inbox-test--numbers (car answers)) (number-sequence 1 50)))
      (should (string-match-p "HTTP 502" (plist-get (seq-find (lambda (i) (plist-get i :error)) (car answers))
                                                    :error)))
      (should-not (mr-x/review-inbox--forgejo-covers (review-inbox-test--recipe review-inbox-test--host))))))

;; Closest: review-inbox-forgejo-list-reads-every-page, one listing paging;
;; here a cancelled listing's search ends after a newer one started.
(ert-deftest review-inbox-forgejo-late-answer-cannot-vouch-for-a-newer-listing ()
  (review-inbox-test--with-hosts (list review-inbox-test--host review-inbox-test--other)
    (let ((first nil) (second nil) (review-inbox-test--held nil)
          (rows (review-inbox-test--numbered 1 3))
          (done '(:total-count 3)))
      (cl-letf (((symbol-function 'forgejo-api-get)
                 (review-inbox-test--search-stub
                  `((,review-inbox-test--host later) (,review-inbox-test--other later)))))
        ;; SPC i, C-g: the first listing's searches stay in flight.
        (mr-x/review-inbox-forgejo-list (lambda (answer) (push answer first)))
        ;; SPC i again.
        (mr-x/review-inbox-forgejo-list (lambda (answer) (push answer second)))
        ;; The first listing's search of the other host ends, complete.
        (review-inbox-test--release review-inbox-test--other 1 (cons rows done))
        (should-not first)
        (should-not (mr-x/review-inbox--forgejo-covers (review-inbox-test--recipe review-inbox-test--other)))
        ;; The second listing publishes after its first host alone.
        (review-inbox-test--release review-inbox-test--host 1 (cons rows done))
        (review-inbox-test--release review-inbox-test--host 1 (cons rows done))
        (should-not first)
        (should (equal (review-inbox-test--numbers (car second)) '(1 2 3)))
        (should (mr-x/review-inbox--forgejo-covers (review-inbox-test--recipe review-inbox-test--host)))
        (should-not (mr-x/review-inbox--forgejo-covers (review-inbox-test--recipe review-inbox-test--other)))
        ;; Its own search of the other host ending is what makes it cover.
        (review-inbox-test--release review-inbox-test--other 1 (cons rows done))
        (should (mr-x/review-inbox--forgejo-covers (review-inbox-test--recipe review-inbox-test--other)))
        (should-not first)))))

(ert-deftest review-inbox-forgejo-covers-only-complete-answers-of-known-hosts ()
  (review-inbox-test--with-hosts (list review-inbox-test--host review-inbox-test--other)
    (let* ((row (car (review-inbox-test--rows)))
           (full (make-list 50 row))
           (recipe (lambda (host) (list :kind 'forgejo :host host :owner "owner" :repo "repo" :number 99))))
      (cl-letf (((symbol-function 'forgejo-api-get)
                 (review-inbox-test--search-stub
                  `((,review-inbox-test--host (,full :total-count nil))
                    (,review-inbox-test--other ((,row) :total-count 12))))))
        (mr-x/review-inbox-forgejo-list #'ignore))
      ;; A full last page without a total, or fewer rows than the total,
      ;; may hide open pull requests.
      (should-not (mr-x/review-inbox--forgejo-covers (funcall recipe review-inbox-test--host)))
      (should-not (mr-x/review-inbox--forgejo-covers (funcall recipe review-inbox-test--other)))
      (cl-letf (((symbol-function 'forgejo-api-get)
                 (review-inbox-test--search-stub
                  `((,review-inbox-test--host ((,row) :total-count nil))
                    (,review-inbox-test--other ((,row) :total-count 1))))))
        (mr-x/review-inbox-forgejo-list #'ignore))
      (should (mr-x/review-inbox--forgejo-covers (funcall recipe review-inbox-test--host)))
      (should (mr-x/review-inbox--forgejo-covers (funcall recipe (concat review-inbox-test--other "/"))))
      (should-not (mr-x/review-inbox--forgejo-covers (funcall recipe "https://unknown.example.test")))
      (should-not (mr-x/review-inbox--forgejo-covers
                   (list :kind 'github :owner "owner" :name "repo" :number 99))))))

;; Closest: review-inbox-forgejo-list-keeps-a-failure-to-its-host, where a
;; host is asked and fails; a host without a token is never asked at all.
(ert-deftest review-inbox-forgejo-list-skips-a-host-without-a-token ()
  (review-inbox-test--with-hosts (list review-inbox-test--host review-inbox-test--other)
    (let ((calls nil) (answers nil)
          (forgejo-token nil)
          (forgejo-token-use-auth-source t)
          (rows (review-inbox-test--rows)))
      ;; Complete before its token went: it must not cover anything now.
      (setf (alist-get review-inbox-test--other mr-x/review-inbox--forgejo-complete nil nil #'equal) t)
      (cl-letf (((symbol-function 'forgejo--hosts-token)
                 (lambda (host) (and (equal host review-inbox-test--host) "invented-token")))
                ((symbol-function 'forgejo--auth-source-token) #'ignore)
                ((symbol-function 'y-or-n-p) (lambda (prompt) (ert-fail (format "Asked: %s" prompt))))
                ((symbol-function 'forgejo-api-get)
                 (review-inbox-test--search-stub
                  `((,review-inbox-test--host (,rows :total-count 2)))
                  (lambda (call) (push call calls)))))
        (mr-x/review-inbox-forgejo-list (lambda (answer) (push answer answers)))
        (should (equal (mapcar #'car calls) (list review-inbox-test--host)))
        (should (= (length (car answers)) 2))
        (should-not (seq-some (lambda (i) (plist-get i :error)) (car answers)))
        (should (mr-x/review-inbox--forgejo-covers (review-inbox-test--recipe review-inbox-test--host)))
        (should-not (mr-x/review-inbox--forgejo-covers (review-inbox-test--recipe review-inbox-test--other)))
        ;; No host with a token: one empty answer, no request.
        (setq calls nil answers nil)
        (cl-letf (((symbol-function 'forgejo--hosts-token) #'ignore))
          (mr-x/review-inbox-forgejo-list (lambda (answer) (push answer answers))))
        (should-not calls)
        (should (equal answers '(nil)))))))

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
        (should (equal (plist-get first :pending) '(checks files)))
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
                         (:path "tool-test.el" :status added :added 2 :removed 1))))
        ;; Complete: nothing pending, nothing failed; only the last answer.
        (should-not (plist-member last :pending))
        (should-not (plist-member last :failed))
        (dolist (answer (butlast answers)) (should (plist-get answer :pending)))))))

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
        (should (= (plist-get (car answers) :discussion-count) 2))
        ;; Neither part has answered: both still pending.
        (should (equal (plist-get (car answers) :pending) '(checks files)))))))

(ert-deftest review-inbox-details-failed-parts-are-named ()
  (let ((mr-x/review-inbox--files-cache (make-hash-table :test #'equal))
        (item (review-inbox-test--item 3)))
    ;; Readiness answers (:error ...), the file list fails: each failure is
    ;; answered as it happens, and the last answer names both.
    (review-inbox-test--with-fetches nil nil
      (let* ((answers (review-inbox-test--details item))
             (last (car (last answers))))
        (should (equal (mapcar (lambda (a) (plist-get a :pending)) answers)
                       '((checks files) (checks files) (files) nil)))
        (should (equal (plist-get (nth 2 answers) :failed) '(checks)))
        (should (equal (plist-get last :failed) '(checks files)))
        (should-not (plist-get last :checks))
        (should-not (plist-get last :files))
        (should (equal (plist-get last :description) "Fresh body."))))
    ;; A fetch that signals is a failed part too.
    (cl-letf (((symbol-function 'mr-x/pr-readiness-fetch-recipe) (lambda (&rest _) (error "Boom")))
              ((symbol-function 'forgejo-api-get-all) (lambda (&rest _) (error "Boom"))))
      (let ((last (car (last (review-inbox-test--details item)))))
        (should (plist-get last :actions))
        (should (equal (plist-get last :failed) '(checks files)))
        (should-not (plist-member last :pending))))))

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

;; Closest: review-inbox-details-failed-parts-are-named, where the file
;; list request fails; here no request can be made, or it answers empty.
(ert-deftest review-inbox-files-without-a-pull-request-recipe-fail-at-once ()
  (let ((mr-x/review-inbox--files-cache (make-hash-table :test #'equal)))
    (dolist (item (list (list :provider 'forgejo :key "k1" :title "No recipe")
                        (list :provider 'forgejo :key "k2" :title "Local"
                              :recipe '(:kind git-range :directory "/tmp/x/" :range "main...dev"))))
      (let ((got 'none))
        (mr-x/review-inbox--fetch-files item (lambda (files) (setq got files)))
        (should (eq got 'failed)))
      (cl-letf (((symbol-function 'mr-x/pr-readiness-fetch-recipe) #'ignore))
        (let ((last (car (last (review-inbox-test--details item)))))
          (should (equal (plist-get last :pending) '(checks)))
          (should (equal (plist-get last :failed) '(files)))
          (let ((text (review-inbox-test--page item last)))
            (should (string-search "files unavailable" text))))))))

(ert-deftest review-inbox-files-empty-list-is-no-files-changed ()
  (let ((mr-x/review-inbox--files-cache (make-hash-table :test #'equal))
        (item (review-inbox-test--item 3))
        (fetches 0))
    (cl-letf (((symbol-function 'mr-x/pr-readiness-fetch-recipe)
               (lambda (_recipe callback) (funcall callback review-inbox-test--ready nil)))
              ((symbol-function 'forgejo-api-get-all)
               (lambda (_host _endpoint _params callback)
                 (cl-incf fetches)
                 (funcall callback nil '(:total-count 0)))))
      (let* ((last (car (last (review-inbox-test--details item))))
             (text (review-inbox-test--page item last)))
        (should (plist-member last :files))
        (should-not (plist-get last :files))
        (should-not (plist-member last :failed))
        (should (string-search "no files changed" text))
        (should-not (string-search "files unavailable" text))
        (should-not (string-search "Loading" text)))
      ;; An empty list is an answer, kept like any other.
      (review-inbox-test--details item)
      (should (= fetches 1)))))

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

;; The cases above run actions in a scratch buffer; this one in real
;; pages, two pull requests with one project and number on two hosts.
(ert-deftest review-inbox-page-actions-follow-the-shown-item ()
  (let* ((recipe (lambda (host) (list :kind 'forgejo :host host :owner "owner" :repo "tools" :number 7)))
         (item (lambda (host title)
                 (list :provider 'forgejo :key (diff-haven-changeset-key (funcall recipe host))
                       :project "tools" :title title :number 7 :state 'waiting
                       :recipe (funcall recipe host))))
         (a (funcall item review-inbox-test--host "First"))
         (b (funcall item review-inbox-test--other "Second"))
         (diff-haven-providers
          (list (list 'forgejo :details (lambda (i callback)
                                          (funcall callback (list :description "Text."
                                                                  :actions (mr-x/review-inbox--actions i)))))))
         (diff-haven-inbox-page-function #'mr-x/review-inbox-page)
         (diff-haven-inbox--details-cache (make-hash-table :test #'equal))
         (timers nil) (acted nil) (said nil) (loading t)
         (page-a nil) (page-b nil)
         (run-at-time (symbol-function 'run-at-time)))
    ;; Only the retry is held back: a page's mode hooks start timers of
    ;; their own under the full configuration (`global-auto-revert-mode').
    (cl-letf (((symbol-function 'run-at-time)
               (lambda (time repeat function &rest args)
                 (if (eq function 'mr-x/pr-run-retrying)
                     (progn (push (cons function args) timers) nil)
                   (apply run-at-time time repeat function args))))
              ((symbol-function 'mr-x/pr-approve)
               (lambda ()
                 (if loading
                     (user-error "PR details are loading; run the action again when they appear")
                   (push (plist-get (mr-x/pr-context t) :host) acted))))
              ((symbol-function 'message)
               (lambda (format &rest args) (push (apply #'format-message format args) said))))
      (cl-flet ((approve (page)
                  (with-current-buffer page
                    (funcall (nth 2 (assoc "a" (plist-get (diff-haven-inbox-page-details) :actions))))))
                (fire () (let ((timer (pop timers))) (apply (car timer) (cdr timer)))))
        (unwind-protect
            (progn
              (setq page-a (diff-haven-inbox--page a))
              ;; The action waits for the PR view: a retry is scheduled.
              (approve page-a)
              (should (= (length timers) 1))
              ;; The retry carries the frame that asked: a timer runs with
              ;; whatever frame is selected then, and a compose prompt
              ;; opened on another terminal's frame locks every other one.
              (should (eq (car (last (car timers))) (selected-frame)))
              (setq page-b (diff-haven-inbox--page b))
              (should-not (eq page-a page-b))
              ;; Each page answers with what it shows; nothing stays behind.
              (with-current-buffer page-b
                (should (equal (plist-get (mr-x/pr-context t) :host) review-inbox-test--other)))
              (with-current-buffer page-a
                (should (equal (plist-get (mr-x/pr-context t) :host) review-inbox-test--host))
                (should-not mr-x/pr-recipe))
              ;; The retry acts on A, never on B.
              (setq loading nil)
              (fire)
              (should (equal acted (list review-inbox-test--host)))
              ;; A retry whose page no longer shows A says so and does nothing.
              (setq loading t acted nil)
              (approve page-a)
              (setq loading nil)
              (cl-letf (((symbol-function 'diff-haven-inbox-page-item) (lambda (&optional _buffer) b)))
                (fire))
              (should-not acted)
              (should (string-match-p "no longer shows First" (car said)))
              ;; And one whose page was closed.
              (setq loading t)
              (approve page-a)
              (kill-buffer page-a)
              (setq loading nil)
              (fire)
              (should-not acted)
              (should (string-match-p "closed" (car said))))
          (dolist (page (list page-a page-b))
            (when (buffer-live-p page) (kill-buffer page))))))))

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
          (should-not (plist-member last :pending))
          (should-not (plist-member last :failed))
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
`forge--pull' is stubbed: `pulls' holds (REPO . CALLBACK) of each pull started,
`pulled-in' the `default-directory' of each."
  (declare (indent 0))
  `(let* ((dir (file-name-as-directory (make-temp-file "inbox-github" t)))
          (other (file-name-as-directory (make-temp-file "inbox-plain" t)))
          (diff-haven-inbox-directories (list dir other))
          (mr-x/review-inbox--github-listed nil)
          (mr-x/review-inbox--github-hidden nil)
          (mr-x/review-inbox--github-pulled nil)
          (mr-x/review-inbox--github-fresh nil)
          (mr-x/review-inbox--github-callback nil)
          (pulls nil)
          (pulled-in nil)
          (repo (forge-github-repository :id "repo-id" :forge "github.com"
                                         :githost "github.com" :apihost "api.github.com"
                                         :owner "owner" :name "repo"))
          (pr (forge-pullreq :id "pr-id" :repository "repo-id" :number 5
                             :title "Count the widgets" :state 'open :author "owner" :draft-p nil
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
                   ;; The repository is the user's own, so all of it is listed.
                   ((symbol-function 'mr-x/review-inbox--github-user)
                    (lambda (_r) "owner"))
                   ((symbol-function 'mr-x/review-inbox--github-reviewers) #'ignore)
                   ((symbol-function 'forge--pull)
                    (lambda (r &optional callback _since)
                      (push (cons r callback) pulls)
                      (push default-directory pulled-in))))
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
    ;; The same pull request marked draft reads as a draft.
    (eieio-oset pr 'draft-p t)
    (should (eq (plist-get (car (car (mr-x/review-inbox--github-read))) :state) 'draft))
    (eieio-oset pr 'draft-p nil)
    ;; Read from the database only: nothing is known closed yet.
    (should-not (mr-x/review-inbox--github-covers
                 (list :kind 'github :directory dir :owner "owner" :name "repo" :number 9)))
    ;; After the background pull of the repository completes, it covers.
    (funcall (cdr (car pulls)) repo)
    (should (mr-x/review-inbox--github-covers
             (list :kind 'github :directory dir :owner "owner" :name "repo" :number 9)))
    (should-not (mr-x/review-inbox--github-covers
                 (list :kind 'github :directory dir :owner "owner" :name "elsewhere" :number 9)))
    (should-not (mr-x/review-inbox--github-covers
                 (list :kind 'forgejo :host review-inbox-test--host :owner "owner" :repo "repo" :number 9)))))

;; New, beside `review-inbox-github-items-from-forge-database': that one
;; fixes the shape of an item of the user's own repository; this one is which
;; pull requests of somebody else's repository are the user's to review, and
;; that a hidden one is never taken for closed.
(ert-deftest review-inbox-github-foreign-repository-lists-only-the-users-pull-requests ()
  (review-inbox-test--with-github
    (let* ((mine (forge-pullreq :id "pr-mine" :repository "repo-id" :number 6
                                :title "Mine" :state 'open :body "b" :draft-p nil :author "Me"
                                :updated "2026-12-02T12:00:00Z"))
           (asked (forge-pullreq :id "pr-asked" :repository "repo-id" :number 7
                                 :title "Asked of me" :state 'open :body "b" :draft-p nil :author "stranger"
                                 :updated "2026-12-02T12:00:00Z"))
           (theirs (forge-pullreq :id "pr-theirs" :repository "repo-id" :number 8
                                  :title "Theirs" :state 'open :body "b" :draft-p nil :author "stranger"
                                  :updated "2026-12-02T12:00:00Z"))
           (user "me"))
      (cl-letf (((symbol-function 'mr-x/review-inbox--github-open-pullreqs)
                 (lambda (_r) (list mine asked theirs)))
                ((symbol-function 'mr-x/review-inbox--github-user) (lambda (_r) user))
                ((symbol-function 'mr-x/review-inbox--github-reviewers)
                 (lambda (p) (and (eq p asked) (list "someone" "ME")))))
        (should (equal (mapcar (lambda (i) (plist-get i :number)) (review-inbox-test--github-answer))
                       '(6 7)))
        ;; Once the pull completed, a closed number is covered, the hidden one is not.
        (funcall (cdr (car pulls)) repo)
        (should (mr-x/review-inbox--github-covers
                 (list :kind 'github :directory dir :owner "owner" :name "repo" :number 9)))
        (should-not (mr-x/review-inbox--github-covers
                     (list :kind 'github :directory dir :owner "owner" :name "repo" :number 8)))
        ;; Without a known GitHub user nothing is hidden.
        (setq user nil)
        (should (equal (mapcar (lambda (i) (plist-get i :number)) (review-inbox-test--github-answer))
                       '(6 7 8)))))))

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
      ;; The pull runs in the repository's own clone.
      (should (equal pulled-in (list dir)))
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

;; Closest: review-inbox-github-pulls-in-the-background-and-answers-again,
;; one listing.  A pull started by an earlier listing completes after a
;; newer listing read the database: the newer one is answered again, from
;; the database as pulled, and the earlier one not at all.
(ert-deftest review-inbox-github-late-pull-answers-the-newer-listing ()
  (review-inbox-test--with-github
    (let ((first nil) (second nil) (deadline (+ (float-time) 2)))
      (mr-x/review-inbox-github-list (lambda (a) (push a first)))
      (while (and (null first) (< (float-time) deadline)) (accept-process-output nil 0.01))
      (mr-x/review-inbox-github-list (lambda (a) (push a second)))
      (while (and (null second) (< (float-time) deadline)) (accept-process-output nil 0.01))
      ;; Within the interval: only the first listing pulled.
      (should (= (length pulls) 1))
      (should (= (length first) 1))
      (should (= (length second) 1))
      (funcall (cdr (car pulls)) repo)
      (should (= (length first) 1))
      (should (= (length second) 2))
      (should (mr-x/review-inbox--github-covers
               (list :kind 'github :directory dir :owner "owner" :name "repo" :number 9))))))

;;;; The page

(defconst review-inbox-test--handoff-body
  (concat "Adds the wait.\n\n<details><summary>Review handoff</summary>\n\n"
          "## Intent\nWait for the lock instead of failing. Before: a **second** run failed at once.\n\n"
          "## Decisions\n- Poll every `100ms`, not a file watch: simpler\n"
          "- Give up after [ten seconds](https://example.test/doc)\n\n"
          "## Evidence\n- Tested: `make test`, 42 tests pass\n- Not verified: a network share\n\n"
          "<!-- review-handoff v1 head=1234567890abcdef\n"
          "{\"steps\":[{\"path\":\"tool.el\",\"side\":\"new\",\"line_start\":3,\"line_end\":3,\"title\":\"The wait\",\"body\":\"Why.\"},"
          "{\"path\":\"tool.el\",\"side\":\"new\",\"line_start\":9,\"line_end\":9,\"title\":\"Give up\",\"body\":\"Why.\"}]}\n"
          "-->\n</details>\n")
  "A pull request body with a handoff, the way agent-pr writes it.")

(defun review-inbox-test--pr-item ()
  "A waiting Forgejo pull request item of invented names."
  (let ((recipe (list :kind 'forgejo :host review-inbox-test--host :owner "owner" :repo "tools" :number 7)))
    (list :provider 'forgejo :key (diff-haven-changeset-key recipe) :project "tools"
          :title "Teach the tool to wait" :number 7 :state 'waiting :recipe recipe
          :updated (time-subtract (current-time) 7200) :added 12 :removed 3)))

(defun review-inbox-test--local-item ()
  "A local range item, as the package's git provider lists it."
  (list :provider 'git :key "git-range:/tmp/tools:main..abc1234" :project "tools"
        :title "Teach the tool to wait" :range "main..abc1234" :state 'local))

(defun review-inbox-test--page-details (&rest more)
  "Details of the handoff pull request, all parts arrived, with MORE in front."
  (let ((item (review-inbox-test--pr-item)))
    (append more
            (mr-x/review-inbox--body-details review-inbox-test--handoff-body)
            (list :discussion-count 2 :branches "feature → main"
                  :checks (mr-x/pr-readiness--text review-inbox-test--ready)
                  :readiness review-inbox-test--ready
                  :files '((:path "tool.el" :status modified :added 10 :removed 2)
                           (:path "tool-test.el" :status added :added 2 :removed 1))
                  :actions (mr-x/review-inbox--actions item)))))

(defun review-inbox-test--page (item details)
  "The text of ITEM's page drawn with DETAILS."
  (with-temp-buffer
    (mr-x/review-inbox-page item details)
    (buffer-substring-no-properties (point-min) (point-max))))

(defun review-inbox-test--lines (text)
  "TEXT's lines, trimmed."
  (mapcar #'string-trim (split-string text "\n")))

(defun review-inbox-test--keys-line (text)
  "The keys line of the page TEXT: the one offering RET."
  (seq-find (lambda (line) (string-prefix-p "RET " line)) (review-inbox-test--lines text)))

(defun review-inbox-test--no-markdown (text)
  "Assert that TEXT carries no markdown or HTML markers."
  (dolist (line (review-inbox-test--lines text))
    (should-not (string-prefix-p "#" line)))
  (dolist (marker '("**" "`" "<details" "<summary" "<!--" "-->" "](" "review-handoff"))
    (should-not (string-search marker text))))

(ert-deftest review-inbox-page-handoff-first ()
  (let* ((text (review-inbox-test--page (review-inbox-test--pr-item) (review-inbox-test--page-details)))
         (lines (review-inbox-test--lines text))
         (order (mapcar (lambda (heading) (cl-position heading lines :test #'equal))
                        '("Intent" "Decisions" "Evidence" "Files")))
         (walk (cl-position-if (lambda (l) (string-prefix-p "Walkthrough: 2 steps" l)) lines))
         (keys (cl-position-if (lambda (l) (string-prefix-p "RET " l)) lines)))
    (should (cl-every #'integerp order))
    (should (equal order (sort (copy-sequence order) #'<)))
    (should (and walk keys (< (car (last order)) walk keys)))
    (should (string-search "Discussion: 2 comments" (nth walk lines)))
    ;; The handoff reads as text.
    (should (string-search "Wait for the lock instead of failing" text))
    (should (member "› Poll every 100ms, not a file watch: simpler" lines))
    (should (member "› Give up after ten seconds" lines))
    (should (member "✓ make test, 42 tests pass" lines))
    (should (member "✗ a network share" lines))
    (should (seq-find (lambda (l) (string-match-p "^M +tool\\.el +\\+10 −2$" l)) lines))
    (should (seq-find (lambda (l) (string-match-p "^A +tool-test\\.el +\\+2 −1$" l)) lines))
    ;; The description is the raw body: not shown beside a handoff.
    (should-not (string-search "Adds the wait" text))
    (review-inbox-test--no-markdown text)
    (should (equal (nth keys lines)
                   "RET review   a approve   m merge   c comment   x request changes   o browser   Q queue   g refresh   q quit"))))

(ert-deftest review-inbox-inline-keeps-code-and-angle-brackets ()
  ;; Handoffs are about code: generics, globs, dunder names and comparisons
  ;; stay as written; only markup that pairs up, or a known tag, goes.
  (pcase-dolist (`(,markdown . ,text)
                 '(("Returns `Result<T, E>` now" . "Returns Result<T, E> now")
                   ("Globs `*.el` and `*.org` match" . "Globs *.el and *.org match")
                   ("keep `**kwargs` and `__init__` here" . "keep **kwargs and __init__ here")
                   ("see <https://example.test/x>" . "see https://example.test/x")
                   ("when n<limit and m>0" . "when n<limit and m>0")
                   ("a lone * star, a snake_case_name and 2 * 3 * 4" . "a lone * star, a snake_case_name and 2 * 3 * 4")
                   ("a **bold** and *soft* word, a [link](https://example.test/y)"
                    . "a bold and soft word, a link")
                   ("<details><summary>More</summary>" . "More")
                   ("see lisp/*.el and lib/*.org" . "see lisp/*.el and lib/*.org")
                   ("path/__init__.py and __init__.py" . "path/__init__.py and __init__.py")
                   ("a **bold** word." . "a bold word.")
                   ("(*soft*) and \"**loud**\"" . "(soft) and \"loud\"")
                   ("foo(*args, **kw)" . "foo(*args, **kw)")
                   ("*.el, then *.org" . "*.el, then *.org")
                   ("snake_case_names and a_b_c" . "snake_case_names and a_b_c")
                   ;; Bold prose before a code span: nothing repeated.
                   ("a **bold** word, then `code` here" . "a bold word, then code here")
                   ("**Note:** run `make` and *then* `make test`." . "Note: run make and then make test.")))
    (should (equal (substring-no-properties (mr-x/review-inbox--inline markdown)) text)))
  ;; A code span keeps its code face.
  (let ((text (mr-x/review-inbox--inline "keep `**kwargs` here")))
    (should (memq 'font-lock-variable-use-face
                  (ensure-list (get-text-property (string-search "**" text) 'face text))))))

;; `--inline' above covers one line; this covers the block drawing around
;; it, where a paragraph is flushed between reading a line's match and
;; using it.
(ert-deftest review-inbox-markdown-paragraph-then-list-or-heading ()
  (pcase-dolist (`(,markdown . ,text)
                 '(("Some **bold** prose.\n- Next item" . "  Some bold prose.\n  › Next item\n")
                   ("Before **bold**.\n## Why\nAfter." . "  Before bold.\n\n  Why\n  After.\n")
                   ("Plain *soft* text.\n1. First `step`" . "  Plain soft text.\n  1. First step\n")
                   ("A **bold** start, then `code` here.\n- *one*" . "  A bold start, then code here.\n  › one\n")))
    (should (equal (with-temp-buffer
                     (mr-x/review-inbox--insert-markdown markdown)
                     (buffer-substring-no-properties (point-min) (point-max)))
                   text))))

(ert-deftest review-inbox-page-looks-right-at-every-stage ()
  (let ((item (review-inbox-test--pr-item)))
    ;; Before the provider answers.
    (let ((text (review-inbox-test--page item nil)))
      (should (string-search "tools #7" (car (split-string text "\n"))))
      (should (string-search "Loading" text))
      (should (review-inbox-test--keys-line text)))
    ;; The first answer: the listed row, checks and files still coming.
    (let* ((text (review-inbox-test--page
                  item (append (mr-x/review-inbox--body-details review-inbox-test--handoff-body)
                               (list :actions (mr-x/review-inbox--actions item)
                                     :pending '(checks files)))))
           (lines (review-inbox-test--lines text)))
      (should (member "Intent" lines))
      (should-not (member "Files" lines))
      (should (member "Loading…" lines))
      (should-not (string-search "unavailable" text))
      (should-not (string-search "mergeable" text))
      (should (member "Walkthrough: 2 steps" lines))
      (review-inbox-test--no-markdown text))
    ;; Everything arrived: no loading line.
    (should-not (string-search "Loading" (review-inbox-test--page item (review-inbox-test--page-details))))
    ;; Both parts failed: said, dimly, and nothing is loading.
    (let* ((text (review-inbox-test--page
                  item (append (mr-x/review-inbox--body-details review-inbox-test--handoff-body)
                               (list :actions (mr-x/review-inbox--actions item)
                                     :failed '(checks files)))))
           (lines (review-inbox-test--lines text)))
      (should (string-suffix-p "checks unavailable" (car lines)))
      (should (member "files unavailable" lines))
      (should-not (member "Files" lines))
      (should-not (string-search "Loading" text))
      (should (eq (get-text-property 0 'face (with-temp-buffer
                                                (mr-x/review-inbox-page
                                                 item (list :failed '(files) :description "x"))
                                                (goto-char (point-min))
                                                (search-forward "files unavailable")
                                                (buffer-substring (match-beginning 0) (point))))
                  'shadow)))))

(ert-deftest review-inbox-page-without-handoff-shows-the-description ()
  (let* ((item (review-inbox-test--pr-item))
         (text (review-inbox-test--page
                item (list :description "Reads the **widget** list.\n\n## Why\n- one\n- `two`"
                           :files '((:path "tool.el" :status modified :added 1 :removed 0))
                           :actions (mr-x/review-inbox--actions item))))
         (lines (review-inbox-test--lines text))
         (description (cl-position "Description" lines :test #'equal)))
    (should-not (member "Intent" lines))
    (should (and description (< description (cl-position "Files" lines :test #'equal))))
    (should (member "Reads the widget list." lines))
    (should (member "Why" lines))
    (should (member "› two" lines))
    (should-not (seq-find (lambda (l) (string-prefix-p "Walkthrough" l)) lines))
    (review-inbox-test--no-markdown text)))

(ert-deftest review-inbox-page-keys-follow-the-item ()
  ;; A paused pull request: its place, and RET resumes.
  (let* ((item (append (list :paused (list :record nil :place "step 4 of 9"))
                       (review-inbox-test--pr-item)))
         (text (review-inbox-test--page item (review-inbox-test--page-details))))
    (should (string-search "paused, step 4 of 9" text))
    (should (string-prefix-p "RET resume   a approve" (review-inbox-test--keys-line text)))
    (setf (plist-get (plist-get item :paused) :record) '(:extensions (:rereview (:state ready))))
    (should (string-search "Ready for re-review" (review-inbox-test--page item (review-inbox-test--page-details)))))
  ;; A local range: no pull request actions.
  (let* ((item (review-inbox-test--local-item))
         (text (review-inbox-test--page
                item (list :description "Teach the tool to wait"
                           :files '((:path "tool.el" :status modified :added 1 :removed 0))
                           :handoff nil)))
         (keys (review-inbox-test--keys-line text)))
    (should (string-search "main..abc1234" (car (split-string text "\n"))))
    (should (equal keys "RET review   Q queue   g refresh   q quit"))
    (should-not (string-search "approve" text))
    (should-not (string-search "merge" text))
    ;; Queued: the second line says where, and the key takes it out again.
    (let ((diff-haven-queue--items (list item)))
      (let ((queued (review-inbox-test--page item (list :description "Teach the tool to wait"))))
        (should (string-search "queued 1 of 1" queued))
        (should (equal (review-inbox-test--keys-line queued)
                       "RET review   Q leave the queue   g refresh   q quit"))))))

;; Closest: review-inbox-page-keys-follow-the-item; a finished review and
;; the saved-review keys are a separate state of the page.
(ert-deftest review-inbox-page-reviewed-and-saved-review-keys ()
  (let* ((finished (append (list :finished (list :record nil)) (review-inbox-test--pr-item)))
         (text (review-inbox-test--page finished (review-inbox-test--page-details)))
         (keys (review-inbox-test--keys-line text)))
    (should (string-search "reviewed" text))
    (should-not (string-search "paused" text))
    (should (string-prefix-p "RET reopen" keys))
    (should (string-search "F finish   D delete saved review   Q queue   g refresh   q quit" keys)))
  ;; The pull request changed after the review was saved: said on the page.
  (let* ((finished (append (list :finished (list :record (list :paused-at 1700000000.0)))
                           (plist-put (review-inbox-test--pr-item) :updated 1800000000.0)))
         (text (review-inbox-test--page finished (review-inbox-test--page-details))))
    (should (string-search "reviewed, updated since" text)))
  (let* ((paused (append (list :paused (list :record nil :place "step 4 of 9")) (review-inbox-test--pr-item)))
         (keys (review-inbox-test--keys-line
                (review-inbox-test--page paused (review-inbox-test--page-details)))))
    (should (string-search "F finish" keys))
    (should (string-search "D delete saved review" keys)))
  ;; Nothing saved: no such keys.
  (let ((keys (review-inbox-test--keys-line
               (review-inbox-test--page (review-inbox-test--pr-item) (review-inbox-test--page-details)))))
    (should-not (string-search "finish" keys))))

(ert-deftest review-inbox-page-first-line-has-the-readiness ()
  (let* ((item (review-inbox-test--pr-item))
         (ready-text (mr-x/pr-readiness--text review-inbox-test--ready))
         (first (car (split-string (review-inbox-test--page item (review-inbox-test--page-details)) "\n"))))
    (should (string-match-p "^tools #7  Teach the tool to wait +" first))
    (should (string-suffix-p ready-text first)))
  ;; A readiness plist alone is turned into the same text.
  (let* ((item (review-inbox-test--pr-item))
         (first (car (split-string (review-inbox-test--page
                                    item (list :readiness review-inbox-test--ready :actions nil))
                                   "\n"))))
    (should (string-suffix-p (mr-x/pr-readiness--text review-inbox-test--ready) first))))

(ert-deftest review-inbox-known-projects-from-projectile ()
  (cl-letf (((symbol-function 'projectile-known-projects) nil))
    (should-not (mr-x/review-inbox-known-projects)))
  (cl-letf (((symbol-function 'projectile-known-projects) (lambda () '("~/a/" "~/b/"))))
    (should (equal (mr-x/review-inbox-known-projects) '("~/a/" "~/b/")))))

;;;; Page keys under Evil

(defmacro review-inbox-test--with-page (item details &rest body)
  "Run BODY in ITEM's page, in Evil normal state, its provider answering DETAILS."
  (declare (indent 2))
  `(let ((diff-haven-providers (list (list (plist-get ,item :provider)
                                           :details (lambda (_item callback) (funcall callback ,details)))))
         (diff-haven-inbox-page-function #'mr-x/review-inbox-page)
         (diff-haven-inbox--details-cache (make-hash-table :test #'equal)))
     (require 'evil)
     (mr-x/review-inbox-evil-keys)
     (let ((buffer (diff-haven-inbox--page ,item)))
       (unwind-protect
           (with-current-buffer buffer
             (evil-local-mode 1)
             (evil-normal-state)
             ,@body)
         (kill-buffer buffer)))))

(ert-deftest review-inbox-page-keys-under-evil ()
  (let ((item (review-inbox-test--local-item)))
    (review-inbox-test--with-page item (list :description "Teach the tool to wait" :files nil)
      (pcase-dolist (`(,key . ,command)
                     '(("RET" . diff-haven-inbox-page-open) ("q" . diff-haven-inbox-page-quit)
                       ("g" . diff-haven-inbox-page-refresh) ("a" . mr-x/review-inbox-page-approve)
                       ("m" . mr-x/review-inbox-page-merge) ("c" . mr-x/review-inbox-page-comment)
                       ("x" . mr-x/review-inbox-page-request-changes)
                       ("o" . mr-x/review-inbox-page-browse)
                       ("F" . diff-haven-inbox-page-finish) ("D" . diff-haven-inbox-page-delete)
                       ("Q" . diff-haven-queue-page-toggle)))
        (should (eq (key-binding (kbd key)) command)))
      ;; An action the item does not offer says so and changes nothing.
      (let ((text (buffer-string)) (said nil))
        (cl-letf (((symbol-function 'message)
                   (lambda (format &rest args) (setq said (apply #'format-message format args)))))
          (call-interactively (key-binding (kbd "a"))))
        (should (string-match-p "approve" said))
        (should (string-match-p "local" said))
        (should (equal (buffer-string) text))
        (should (evil-normal-state-p)))))
  ;; An action the item offers runs its command.
  (let* ((item (review-inbox-test--pr-item))
         (ran nil)
         (details (list :actions (list (list "a" "approve" (lambda () (interactive) (setq ran 'approve)))
                                       (list "o" "browser" (lambda () (interactive) (setq ran 'browser)))))))
    (review-inbox-test--with-page item details
      (call-interactively (key-binding (kbd "a")))
      (should (eq ran 'approve))
      (call-interactively (key-binding (kbd "o")))
      (should (eq ran 'browser)))))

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
