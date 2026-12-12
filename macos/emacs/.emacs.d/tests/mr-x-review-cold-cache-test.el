;;; mr-x-review-cold-cache-test.el --- Personal review retry -*- lexical-binding: t; -*-
(require 'ert)
(require 'diff-haven-thread-test)
(require 'diff-haven-thread-agent)
(require 'diff-haven-thread-view)
(require 'mr-x-review-cold-cache nil t)

;; Closest: diff-haven-thread-agent-failure-keeps-the-thread-askable.
;; These exercise the personal cold-cache recovery through the real transport
;; and thread; the only fake is the external agent-shell event connection.
(defvar agent-shell--state nil)
(defvar mr-x-review-cold-cache--pending nil)
(defconst mr-x-cache-test--warning
  "UserPromptSubmit operation blocked by hook:\n[/path/cold-cache-guard-hook.py]: cold-cache guard: this conversation sat idle 90 min, so its cache has expired and this turn would rewrite about 120k tokens. Start a fresh conversation, or send the prompt again to continue here.")

(defmacro mr-x-cache-test--with (&rest body)
  `(diff-haven-thread-test--with s "cold-cache"
     (let* ((agent (generate-new-buffer " *cache-author*"))
            (diff-haven-thread-agent-function (lambda (_) agent))
            (diff-haven-thread-agent--primed nil)
            (mr-x-review-cold-cache--pending nil)
            sent subscribers busy)
       (with-current-buffer agent
         (setq-local agent-shell--state '((:session . ((:id . "original-author"))))))
       (unwind-protect
           (cl-letf (((symbol-function 'agent-shell-initialized-p) (lambda (&rest _) t))
                     ((symbol-function 'shell-maker-busy) (lambda () busy))
                     ((symbol-function 'agent-shell--state) (lambda () agent-shell--state))
                     ((symbol-function 'agent-shell-subscribe-to)
                      (lambda (&rest args) (push args subscribers) args))
                     ((symbol-function 'agent-shell-unsubscribe)
                      (lambda (&rest args) (setq subscribers (delq (plist-get args :subscription) subscribers))))
                     ((symbol-function 'agent-shell--insert-to-shell-buffer)
                      (lambda (&rest args) (push args sent))))
             (cl-labels ((emit (event data)
                           (dolist (sub (copy-sequence subscribers))
                             (when (eq event (plist-get sub :event))
                               (funcall (plist-get sub :on-event) (list :data data))))))
               ,@body))
         (kill-buffer agent)))))

(ert-deftest mr-x-cache-blocked-question-continues-once-with-the-exact-author-and-prompt ()
  (mr-x-cache-test--with
    (let* ((answer (diff-haven-thread-ask s "why this code?"))
           (id (plist-get answer :id))
           (first (car sent)))
      (emit 'agent-message-chunk (list :text-chunk mr-x-cache-test--warning))
      (emit 'turn-complete '(:stop-reason "end_turn"))
      (should (eq (plist-get (diff-haven-thread--entry s id) :state) 'failed))
      (should (= (length sent) 1))
      (with-temp-buffer
        (insert (diff-haven-thread-view-render s 80))
        (goto-char (point-min))
        (search-forward "Continue with author")
        (let ((button (button-at (1- (point)))))
          (should button)
          (button-activate button)
          ;; A stale repeated activation still sends only once.
          (button-activate button)))
      (should (= (length sent) 2))
      (should (eq (plist-get (car sent) :shell-buffer) agent))
      (should (equal (plist-get (car sent) :text) (plist-get first :text)))
      (should (= (length (diff-haven-thread-entries s)) 2))
      (emit 'agent-message-chunk '(:text-chunk "Because it preserves ordering."))
      (emit 'turn-complete '(:stop-reason "end_turn"))
      (should (eq (plist-get (diff-haven-thread--entry s id) :state) 'done))
      (should (equal (plist-get (diff-haven-thread--entry s id) :text) "Because it preserves ordering."))
      (should-not mr-x-review-cold-cache--pending))))

(ert-deftest mr-x-cache-error-event-offers-recovery-but-ordinary-failures-do-not ()
  (mr-x-cache-test--with
    (diff-haven-thread-ask s "why?")
    (emit 'error (list :message mr-x-cache-test--warning))
    (should mr-x-review-cold-cache--pending)
    (should-not (diff-haven-thread-busy-p s)))
  (dolist (message '("network unavailable" "The cold-cache guard: is a cost warning."))
    (mr-x-cache-test--with
      (diff-haven-thread-ask s "why?")
      (emit 'error (list :message message))
      (should-not mr-x-review-cold-cache--pending))))

;; Closest: the continuation case above. A changed session must refuse the
;; saved action, independently of whether normal delivery works.
(ert-deftest mr-x-cache-refuses-busy-replaced-or-closed-authors-and-closed-reviews ()
  (dolist (condition '(busy replaced closed review-closed))
    (mr-x-cache-test--with
      (diff-haven-thread-ask s "why?")
      (emit 'error (list :message mr-x-cache-test--warning))
      (let ((item (car mr-x-review-cold-cache--pending)))
        (pcase condition
          ('busy (setq busy t))
          ('replaced (with-current-buffer agent
                       (setq agent-shell--state '((:session . ((:id . "different")))))))
          ('closed (kill-buffer agent))
          ('review-closed (run-hook-with-args 'diff-haven-session-quit-functions s)))
        (should-error (mr-x-review-cold-cache-continue item) :type 'user-error)
        (should (= (length sent) 1))))))

;; Closest: quick-ask-review-test--streams-exactly. This checks the added
;; button survives the real popup renderer and transitions back to waiting.
(load (expand-file-name "quick-ask-review-test.el" (file-name-directory load-file-name)) nil t)
(ert-deftest mr-x-cache-popup-continues-the-saved-question-without-retyping ()
  (mr-x-cache-test--with
    (let (calls hidden)
      (unwind-protect
          (quick-ask-test--posframes calls hidden
            (add-hook 'diff-haven-thread-changed-functions #'mr-x/quick-ask--on-thread-changed)
            (select-window (diff-haven-session-new-window s))
            (mr-x/quick-ask)
            (with-current-buffer "*quick-ask*"
              (quick-ask-review-test--type "why this code?"))
            (emit 'agent-message-chunk (list :text-chunk mr-x-cache-test--warning))
            (emit 'turn-complete '(:stop-reason "end_turn"))
            (with-current-buffer "*quick-ask*"
              (goto-char (point-min))
              (search-forward "Continue with author")
              (button-activate (button-at (1- (point))))
              (should (eq mr-x/quick-ask--phase 'waiting)))
            (should (= (length sent) 2))
            (emit 'agent-message-chunk '(:text-chunk "Because it preserves ordering."))
            (emit 'turn-complete '(:stop-reason "end_turn"))
            (with-current-buffer "*quick-ask*"
              (should (eq mr-x/quick-ask--phase 'response))
              (should (string-match-p "Because it preserves ordering" (buffer-string)))
              (should-not (string-match-p "Continue with author" (buffer-string)))))
        (when (get-buffer "*quick-ask*") (kill-buffer "*quick-ask*"))))))

(provide 'mr-x-review-cold-cache-test)
