;;; agent-shell-continue-fresh-test.el --- Continuation contract -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'ring)
(require 'agent-shell-continue-fresh nil t)

;; Closest: syzygy-rig-mobile-clone-and-label-use-socket-identity covers clone
;; settings. These cover the different prepare/review/submit lifecycle. Only
;; the worker and ACP boundaries are replaced; command state remains real.
(defvar agent-shell--state)
(defvar agent-shell--transcript-file)
(defvar agent-shell-continue-fresh--job)

(defmacro continue-fresh-test--shell (&rest body)
  (declare (indent 0))
  `(let ((source (generate-new-buffer " *continuation source*"))
         (target (generate-new-buffer " *continuation target*"))
         (transcript (make-temp-file "continuation-" nil ".md"))
         callback started submitted pending-input worker-count)
     (unwind-protect
         (with-current-buffer source
           (setq-local major-mode 'agent-shell-mode)
           (setq-local agent-shell--state '((:session . ((:id . "source-session")))))
           (setq-local agent-shell--transcript-file transcript)
           (setq-local default-directory temporary-file-directory)
           (cl-letf (((symbol-function 'agent-shell--input)
                      (lambda () (and (eq (current-buffer) source) pending-input)))
                     ((symbol-function 'shell-maker-last-output) (lambda () ""))
                     ((symbol-function 'shell-maker-busy) (lambda () nil))
                     ((symbol-function 'agent-shell--state) (lambda () agent-shell--state))
                     ((symbol-function 'agent-shell-cwd) (lambda () default-directory))
                     ((symbol-function 'agent-shell--current-thought-level-id) (lambda (_) "high"))
                     ((symbol-function 'syzygy-launch--config-id) (lambda (_) "test-agent"))
                     ((symbol-function 'syzygy-launch--configure)
                      (lambda (_buffer settings task)
                        (should (equal (alist-get 'effort settings) "high"))
                        (should (equal task ""))))
                     ((symbol-function 'mr-x/agent-shell--clone-config)
                      (lambda (_) '((:identifier . test-agent))))
                     ((symbol-function 'agent-shell-continue-fresh--run-helper)
                      (lambda (_request done)
                        (setq worker-count (1+ (or worker-count 0)) callback done)))
                     ((symbol-function 'agent-shell--start)
                      (lambda (&rest args) (push args started) target))
                     ((symbol-function 'agent-shell-continue-fresh--ready-p) (lambda (_) t))
                     ((symbol-function 'mr-x/agent-shell--set-effort-when-ready) #'ignore)
                     ((symbol-function 'agent-shell--display-buffer) #'ignore)
                     ((symbol-function 'agent-shell--insert-to-shell-buffer)
                      (lambda (&rest args)
                        (setq submitted (plist-get args :submit))
                        (with-current-buffer (plist-get args :shell-buffer)
                          (insert (plist-get args :text)))))
                     ((symbol-function 'shell-maker-submit)
                      (lambda (&rest _) (ert-fail "Must never send a prompt"))))
             ,@body))
       (mapc (lambda (b) (when (buffer-live-p b) (kill-buffer b))) (list source target))
       (delete-file transcript))))

(ert-deftest continue-fresh-prepares-once-and-leaves-an-editable-unsent-draft ()
  (continue-fresh-test--shell
    (setq pending-input "commit and push")
    (agent-shell-continue-fresh)
    (agent-shell-continue-fresh)
    (should (= worker-count 1))
    (should-not started)
    (funcall callback '((draft . "Handoff\n\nMy next instruction:\ncommit and push") (cost . 0.001)))
    (should (= (length started) 1))
    (should (plist-get (car started) :new-session))
    (should (equal (plist-get (car started) :cwd) temporary-file-directory))
    (should (equal (alist-get :identifier (plist-get (car started) :config)) 'test-agent))
    (with-current-buffer target
      (should (string-suffix-p "commit and push" (buffer-string)))
      (should (= (point) (point-max)))
      (should-not buffer-read-only))
    (should-not submitted)
    (should (equal pending-input "commit and push"))
    (agent-shell-continue-fresh)
    (should (= worker-count 1))
    (should (= (length started) 1))))

(ert-deftest continue-fresh-preserves-blocked-prompt-but-prefers-new-input ()
  (continue-fresh-test--shell
    (setq-local comint-input-ring (make-ring 3))
    (ring-insert comint-input-ring "go ahead\nwith the approved change")
    (cl-letf (((symbol-function 'shell-maker-last-output)
               (lambda () "UserPromptSubmit operation blocked by hook: cold-cache guard: this conversation sat idle 90 min")))
      (should (equal (agent-shell-continue-fresh--instruction)
                     "go ahead\nwith the approved change"))
      (setq pending-input "review instead")
      (should (equal (agent-shell-continue-fresh--instruction) "review instead")))
    (setq pending-input nil)
    (should (equal (agent-shell-continue-fresh--instruction) ""))))

(ert-deftest continue-fresh-refuses-active-work-and-stale-results ()
  (continue-fresh-test--shell
    (cl-letf (((symbol-function 'shell-maker-busy) (lambda () t)))
      (should-error (agent-shell-continue-fresh) :type 'user-error))
    (should-not worker-count)
    (agent-shell-continue-fresh)
    (with-temp-file transcript (insert "A new turn arrived"))
    (funcall callback '((draft . "stale summary")))
    (should-not started)
    (should-not agent-shell-continue-fresh--job)))

(ert-deftest continue-fresh-failure-allows-retry-without-touching-source ()
  (continue-fresh-test--shell
    (insert "original conversation")
    (agent-shell-continue-fresh)
    (funcall callback '((error . "worker unavailable")))
    (should-not started)
    (should (equal (buffer-string) "original conversation"))
    (should-not agent-shell-continue-fresh--job)
    (agent-shell-continue-fresh)
    (should (= worker-count 2))))

;; Closest: failure-allows-retry above fails before a target exists. This
;; protects recovery after ACP startup/settings failure without a second clone.
(ert-deftest continue-fresh-startup-failure-reuses-its-target ()
  (continue-fresh-test--shell
    (agent-shell-continue-fresh)
    (cl-letf (((symbol-function 'syzygy-launch--configure)
               (lambda (&rest _) (error "settings rejected"))))
      (funcall callback '((draft . "Review this draft"))))
    (should (eq (plist-get agent-shell-continue-fresh--job :phase) 'failed))
    (should (= (length started) 1))
    (agent-shell-continue-fresh)
    (should (= (length started) 1))
    (should (= worker-count 1))
    (with-current-buffer target
      (should (equal (buffer-string) "Review this draft")))))

;; The ordinary prepare-once test inserts into Emacs. A SYZ handoff must
;; instead return the exact socket and unsent draft, even on repeated polls.
(ert-deftest continue-fresh-mobile-returns-draft-without-taking-focus ()
  (continue-fresh-test--shell
    (require 'syzygy-bridge)
    (setq pending-input "unrelated desktop input")
    (with-current-buffer target
      (setq-local agent-shell--state '((:session . ((:id . "fresh-id"))))))
    (cl-letf (((symbol-function 'agent-shell--display-buffer)
               (lambda (_) (ert-fail "Mobile must not display a desktop buffer"))))
      (cl-labels ((request (session &optional job)
                    (json-parse-string
                     (base64-decode-string
                      (syzygy-continue-fresh-json
                       (base64-encode-string (buffer-name source))
                       (base64-encode-string session)
                       (base64-encode-string (or job ""))))
                     :object-type 'alist)))
        (should (alist-get 'error (request "other")))
        (should-not worker-count)
        (let ((id (alist-get 'job (request "source-session"))))
          (should id)
          (should (equal id (alist-get 'job (request "source-session"))))
          (should (alist-get 'error (request "source-session" "stale")))
          (should (= worker-count 1))
          (funcall callback '((draft . "Summary\nMy next instruction:\n")))
          (let ((result (request "source-session" id)))
            (should (equal (alist-get 'bufferName result) (buffer-name target)))
            (should (equal (alist-get 'sessionId result) "fresh-id"))
            (should (equal (alist-get 'draft result) "Summary\nMy next instruction:\n"))
            (should (equal result (request "source-session"))))
          (should (= (length started) 1))
          (should (equal (with-current-buffer target (buffer-string)) ""))
          (should (equal pending-input "unrelated desktop input")))))))

;;; agent-shell-continue-fresh-test.el ends here
