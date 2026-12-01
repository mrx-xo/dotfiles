;;; diff-haven-conversation-test.el --- Walkthrough conversation contract -*- lexical-binding: t; -*-
(require 'ert)
(require 'diff-haven-conversation)
(require 'diff-haven-walkthrough-test)

(defmacro diff-haven-conversation-test--with (session &rest body)
  (declare (indent 1))
  `(let ((diff-haven-session-pop-out nil) (diff-haven-panel-pop-out nil)
         (diff-haven-session-pulse nil)
         (diff-haven-conversation--shells (make-hash-table :test #'equal))
         (diff-haven-conversation--visible nil)
         (diff-haven-conversation--visible-buffer nil)
         (diff-haven-conversation--selection nil)
         (diff-haven-conversation--resume-operation nil)
         (diff-haven-conversation--resume-token nil))
     (diff-haven-conversation-mode 1)
     (unwind-protect
         (diff-haven-walk-test--with ,session ,@body)
       (diff-haven-conversation-mode -1))))

(defun diff-haven-conversation-test--shell (id)
  (let ((buffer (generate-new-buffer " *review test agent*")))
    (with-current-buffer buffer
      (setq-local agent-shell--state
                  `((:session . ((:id . ,id))) (:agent-config . ((:identifier . test-agent))))))
    buffer))

(ert-deftest diff-haven-conversation-persists-producer-after-route-end-and-quit ()
  (diff-haven-conversation-test--with s
    (let ((shell (diff-haven-conversation-test--shell "producer")))
      (unwind-protect
          (progn
            (diff-haven-walkthrough-start diff-haven-walk-test--steps)
            (diff-haven-conversation--accepted s shell)
            (let ((identity (diff-haven-conversation--identity shell))
                  (key (diff-haven-source-key (diff-haven-source-recipe (diff-haven-session-source s)))))
              (diff-haven-walkthrough-quit)
              (diff-haven-session-quit)
              (clrhash diff-haven-store--memory)
              (let* ((record (diff-haven-store-load key)) (restored (diff-haven-store-restore record)))
                (should-not (diff-haven-session-walkthrough restored))
                (should (equal identity (plist-get (diff-haven-conversation--data restored) :producer)))
                (should (equal identity (plist-get (diff-haven-conversation--data restored) :session))))))
        (kill-buffer shell)))))

(ert-deftest diff-haven-conversation-live-reuse-and-bottom-window-survive-navigation ()
  (diff-haven-conversation-test--with s
    (diff-haven-panel-open s)
    (let ((shell (diff-haven-conversation-test--shell "producer")))
      (unwind-protect
          (progn
            (diff-haven-walkthrough-start diff-haven-walk-test--steps)
            (diff-haven-conversation--accepted s shell)
            (let ((old (diff-haven-session-old-window s)) (new (diff-haven-session-new-window s)))
              (diff-haven-conversation-continue)
              (should (eq (window-buffer (diff-haven-conversation--window s)) shell))
              (should (>= (window-total-height (diff-haven-conversation--window s)) 6))
              (should (eq old (diff-haven-session-old-window s)))
              (should (eq new (diff-haven-session-new-window s)))
              (let ((edges (window-edges (diff-haven-conversation--window s))))
                (should (<= (car edges) (car (window-edges old))))
                (should (>= (nth 2 edges) (nth 2 (window-edges new))))
                (should (>= (nth 1 edges) (nth 3 (window-edges old)))))
              (diff-haven-walkthrough-next)
              (should (eq shell (window-buffer (diff-haven-conversation--window s))))
              (diff-haven-conversation-hide)
              (should-not (diff-haven-conversation--window s))
              (should (buffer-live-p shell))
              (diff-haven-conversation-continue)
              (should (eq shell (window-buffer (diff-haven-conversation--window s))))
              (should (= (car (window-edges old))
                         (car (window-edges (diff-haven-conversation--window s)))))))
        (kill-buffer shell)))))

(ert-deftest diff-haven-conversation-two-reviews-do-not-borrow-project-agent ()
  (diff-haven-conversation-test--with s
    (let ((other (make-diff-haven-session :source (diff-haven-walk-test--source)))
          created)
      (setf (diff-haven-source-recipe (diff-haven-session-source other)) '(:kind fake :id "other"))
      (cl-letf (((symbol-function 'diff-haven-conversation--new-shell)
                 (lambda (session)
                   (let ((shell (generate-new-buffer " *review isolated*")))
                     (push shell created)
                     (puthash (diff-haven-conversation--key session) shell diff-haven-conversation--shells)
                     shell))))
        (unwind-protect
            (let ((first (diff-haven-conversation--ensure-shell s))
                  (second (diff-haven-conversation--ensure-shell other)))
              (should-not (eq first second))
              (should (eq first (diff-haven-conversation--ensure-shell s)))
              (should (eq second (diff-haven-conversation--ensure-shell other))))
          (mapc #'kill-buffer created))))))

(ert-deftest diff-haven-conversation-unlinked-route-does-not-guess-producer ()
  (diff-haven-conversation-test--with s
    (let ((shell (diff-haven-conversation-test--shell "unrelated")) offered)
      (unwind-protect
          (progn
            (diff-haven-walkthrough-start diff-haven-walk-test--steps)
            (puthash (diff-haven-conversation--key s) shell diff-haven-conversation--shells)
            (cl-letf (((symbol-function 'diff-haven-conversation--fallback)
                       (lambda (_session reason) (setq offered reason))))
              (diff-haven-conversation-continue)
              (should (string-match-p "No agent session" offered))
              (should-not (plist-get (diff-haven-conversation--data s) :session))))
        (kill-buffer shell)))))

(ert-deftest diff-haven-conversation-new-external-route-does-not-inherit-old-producer ()
  (diff-haven-conversation-test--with s
    (let ((shell (diff-haven-conversation-test--shell "producer")))
      (unwind-protect
          (progn
            (diff-haven-walkthrough-start diff-haven-walk-test--steps)
            (diff-haven-conversation--accepted s shell)
            (diff-haven-walkthrough-start diff-haven-walk-test--steps)
            (should-not (plist-get (diff-haven-conversation--data s) :producer))
            (should (equal "producer"
                           (plist-get (plist-get (car (plist-get (diff-haven-conversation--data s) :history))
                                                :producer) :session-id))))
        (kill-buffer shell)))))

(ert-deftest diff-haven-conversation-resume-rejects-new-session-fallback ()
  (diff-haven-conversation-test--with s
    (let ((wrong (diff-haven-conversation-test--shell "different")) offered)
      (unwind-protect
          (progn
            (diff-haven-walkthrough-start diff-haven-walk-test--steps)
            (let ((identity (plist-put (diff-haven-conversation--identity wrong) :session-id "original")))
              (diff-haven-conversation--put s (plist-put (diff-haven-conversation--data s) :session identity)))
            (cl-letf (((symbol-function 'require)
                       (let ((original (symbol-function 'require)))
                         (lambda (feature &rest rest)
                           (unless (eq feature 'syzygy-recall) (apply original feature rest)))))
                      ((symbol-function 'syzygy-recall-resume-entry)
                       (lambda (_entry callback)
                         (funcall callback `((ok . t) (bufferName . ,(buffer-name wrong))))))
                      ((symbol-function 'diff-haven-conversation--fallback)
                       (lambda (_session reason) (setq offered reason))))
              (diff-haven-conversation-continue)
              (should (string-match-p "identity did not match" offered))))
        (kill-buffer wrong)))))

(ert-deftest diff-haven-conversation-late-resume-does-not-reopen-closed-review ()
  (diff-haven-conversation-test--with s
    (let (callback shown)
      (diff-haven-walkthrough-start diff-haven-walk-test--steps)
      (diff-haven-conversation--put s
       (plist-put (diff-haven-conversation--data s) :session
                  (list :agent 'test :session-id "original" :machine (diff-haven-conversation--machine))))
      (cl-letf (((symbol-function 'require)
                 (let ((original (symbol-function 'require)))
                   (lambda (feature &rest rest)
                     (unless (eq feature 'syzygy-recall) (apply original feature rest)))))
                ((symbol-function 'syzygy-recall-resume-entry)
                 (lambda (_entry fn) (setq callback fn) nil))
                ((symbol-function 'diff-haven-conversation--fallback)
                 (lambda (&rest _) (setq shown t))))
        (diff-haven-conversation-continue)
        (diff-haven-session-quit)
        (funcall callback '((ok . nil) (error . "missing")))
        (should-not shown)))))

(ert-deftest diff-haven-conversation-prompt-carries-step-selection-and-snapshot ()
  (diff-haven-conversation-test--with s
    (let ((shell (diff-haven-conversation-test--shell "producer")))
      (unwind-protect
          (progn
            (diff-haven-walkthrough-start diff-haven-walk-test--steps)
            (diff-haven-conversation--accepted s shell)
            (diff-haven-conversation-continue)
            (setq diff-haven-conversation--selection
                  (list :key (diff-haven-conversation--key s) :path "a.el" :side 'old
                        :selection '(:start 3 :end 3 :text "3" :diff "- 3\n+ THREE")))
            (let ((prompt (plist-get (diff-haven-conversation--prompt-args
                                     (list :shell-buffer shell :prompt "Why?")) :prompt)))
              (should (string-match-p "Why?" prompt))
              (should (string-match-p "a.el:3-3 (old)" prompt))
              (should (string-match-p "step 1" prompt))
              (should (string-match-p "Snapshot:" prompt))
              (should (string-match-p (regexp-quote "- 3\n+ THREE") prompt)))
            (diff-haven-walkthrough-next)
            (should-not diff-haven-conversation--selection)
            (should (string-match-p "b.el:2-2 (new)"
                                    (plist-get (diff-haven-conversation--context s) :label))))
        (kill-buffer shell)))))

(ert-deftest diff-haven-conversation-refresh-keeps-chat-and-marks-old-route-stale ()
  (diff-haven-conversation-test--with s
    (let ((shell (diff-haven-conversation-test--shell "producer"))
          (diff-haven-store-refresh-functions
           (list (cons 'fake (lambda (_recipe _record)
                              (diff-haven-session-start (diff-haven-walk-test--source)))))))
      (unwind-protect
          (progn
            (diff-haven-walkthrough-start diff-haven-walk-test--steps)
            (diff-haven-conversation--accepted s shell)
            (let ((fresh (diff-haven-session-refresh)))
              (should (plist-get (diff-haven-conversation--data fresh) :stale))
              (should-not (diff-haven-session-walkthrough fresh))
              (should (equal "producer" (plist-get (plist-get (diff-haven-conversation--data fresh) :session)
                                                    :session-id)))
              (diff-haven-conversation-continue)
              (should (eq shell (window-buffer (diff-haven-conversation--window fresh))))))
        (kill-buffer shell)))))

(ert-deftest diff-haven-conversation-card-and-menu-expose-action ()
  (diff-haven-conversation-test--with s
    (require 'diff-haven-hydra)
    (diff-haven-walkthrough-start diff-haven-walk-test--steps)
    (with-current-buffer (diff-haven-session-new-buffer s)
      (goto-char (point-min))
      (search-forward "Continue conversation")
      (should (eq (lookup-key (get-text-property (1- (point)) 'keymap) (kbd "RET"))
                  #'diff-haven-conversation-continue)))
    (should (eq (lookup-key hydra-diff-haven/keymap (kbd "C"))
                'hydra-diff-haven/diff-haven-conversation-continue-and-exit))))

(ert-deftest diff-haven-conversation-replacement-initializes-after-pause ()
  (diff-haven-conversation-test--with s
    (let ((shell (generate-new-buffer " *replacement test*")) callback)
      (unwind-protect
          (progn
            (diff-haven-walkthrough-start diff-haven-walk-test--steps)
            (cl-letf (((symbol-function 'diff-haven-conversation--new-shell) (lambda (_) shell))
                      ((symbol-function 'agent-shell-subscribe-to)
                       (lambda (&rest args) (setq callback (plist-get args :on-event)))))
              (diff-haven-conversation-start-replacement))
            (let ((key (diff-haven-source-key (diff-haven-source-recipe (diff-haven-session-source s)))))
              (diff-haven-session-pause)
              (with-current-buffer shell
                (setq-local agent-shell--state
                            '((:session . ((:id . "replacement"))) (:agent-config . ((:identifier . test-agent))))))
              (funcall callback nil)
              (clrhash diff-haven-store--memory)
              (let* ((restored (diff-haven-store-restore (diff-haven-store-load key)))
                     (data (diff-haven-conversation--data restored)))
                (should (equal "replacement" (plist-get (plist-get data :session) :session-id)))
                (should (eq 'replacement (plist-get data :relationship)))
                (should (string-match-p "replacement agent" (plist-get data :seed)))
                (diff-haven-conversation-continue)
                (should (string-match-p "Saved walkthrough and evidence"
                                       (plist-get (diff-haven-conversation--prompt-args
                                                   (list :shell-buffer shell :prompt "Why?")) :prompt))))))
        (kill-buffer shell)))))

(ert-deftest diff-haven-conversation-hide-cancels-owned-recovery ()
  (diff-haven-conversation-test--with _s
    (let ((diff-haven-conversation--resume-token 'viewer)
          (diff-haven-conversation--resume-operation 'owned-operation) cancelled)
      (cl-letf (((symbol-function 'syzygy-recall-cancel-resume)
                 (lambda (token) (setq cancelled token))))
        (diff-haven-conversation-hide)
        (should (eq cancelled 'owned-operation))
        (should-not diff-haven-conversation--resume-token)
        (should-not diff-haven-conversation--resume-operation)))))

(ert-deftest diff-haven-conversation-ended-route-sends-current-hunk ()
  (diff-haven-conversation-test--with s
    (diff-haven-walkthrough-start diff-haven-walk-test--steps)
    (diff-haven-walkthrough-quit)
    (should (string-match-p "THREE" (plist-get (diff-haven-conversation--context s) :text)))))

(ert-deftest diff-haven-conversation-failed-refresh-saves-latest-state ()
  (diff-haven-conversation-test--with s
    (let ((diff-haven-store-refresh-functions
           '((fake . (lambda (&rest _) (error "offline")))))
          (key (diff-haven-source-key (diff-haven-source-recipe (diff-haven-session-source s)))))
      (diff-haven-session-show 1)
      (should-error (diff-haven-session-refresh))
      (clrhash diff-haven-store--memory)
      (should (equal "b.el" (plist-get (diff-haven-store-load key) :current-path))))))

(ert-deftest diff-haven-conversation-forge-hosts-have-distinct-persistent-keys ()
  (should-not (equal (diff-haven-source-key '(:kind forgejo :host "https://one.example" :owner "o" :repo "r" :number 1))
                     (diff-haven-source-key '(:kind forgejo :host "https://two.example" :owner "o" :repo "r" :number 1)))))

(ert-deftest diff-haven-conversation-legacy-forge-record-is-upgraded-with-backup ()
  (diff-haven-conversation-test--with s
    (let* ((recipe '(:kind forgejo :host "https://one.example" :owner "o" :repo "r" :number 1))
           (record (diff-haven-store-record s))
           (old-key "forgejo:o/r#1")
           (new-key (diff-haven-source-key recipe)))
      (setq record (plist-put record :key old-key))
      (setq record (plist-put record :recipe recipe))
      (diff-haven-store--write record)
      (diff-haven-session-quit)
      (diff-haven-store-restore record)
      (should (equal new-key (plist-get (diff-haven-store-load new-key) :key)))
      (should-not (diff-haven-store-load old-key))
      (should (directory-files diff-haven-store-directory nil "legacy-")))))

(provide 'diff-haven-conversation-test)
