;;; syzygy-busy-submit-test.el --- Busy submit guard contract -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(defvar syzygy-busy-submit-test--calls nil)

(cl-defun agent-shell--busy-submit (&key prompt override)
  "Record a busy submit without invoking an ACP client."
  (push (list :prompt prompt :override override)
        syzygy-busy-submit-test--calls)
  :submitted)

(add-to-list 'load-path (file-name-directory (or load-file-name buffer-file-name)))
(require 'syzygy-resync)
(require 'syzygy-live)

(ert-deftest syzygy-busy-submit-resync-lock-blocks-router ()
  "Removing the busy-submit resync advice must let this test fail."
  (with-temp-buffer
    (let ((syzygy-busy-submit-test--calls nil))
      (setq-local syzygy-resync--behind 1)
      (setq-local syzygy-live-mode nil)
      (should-error (agent-shell--busy-submit :prompt "locked")
                    :type 'user-error)
      (should-not syzygy-busy-submit-test--calls))))

(ert-deftest syzygy-busy-submit-resync-unlocked-forwards-keywords ()
  "The resync advice must preserve the router's keyword arguments."
  (with-temp-buffer
    (let ((syzygy-busy-submit-test--calls nil))
      (setq-local syzygy-resync--behind 0)
      (setq-local syzygy-live-mode nil)
      (should (eq (agent-shell--busy-submit :prompt "ready" :override t)
                  :submitted))
      (should (equal syzygy-busy-submit-test--calls
                     '((:prompt "ready" :override t)))))))

(ert-deftest syzygy-busy-submit-live-stream-blocks-router ()
  "Removing the busy-submit live advice must let this test fail."
  (with-temp-buffer
    (let ((syzygy-busy-submit-test--calls nil))
      (setq-local syzygy-resync--behind 0)
      (setq-local syzygy-live-mode t)
      (setq-local syzygy-live--last-rx (float-time))
      (should-error (agent-shell--busy-submit :prompt "overlap")
                    :type 'user-error)
      (should-not syzygy-busy-submit-test--calls))))

(ert-deftest syzygy-busy-submit-live-idle-forwards-prompt ()
  "The live advice must pass a prompt after the streaming guard expires."
  (with-temp-buffer
    (let ((syzygy-busy-submit-test--calls nil))
      (setq-local syzygy-resync--behind 0)
      (setq-local syzygy-live-mode t)
      (setq-local syzygy-live--last-rx (- (float-time) 3.0))
      (should (eq (agent-shell--busy-submit :prompt "after-stream")
                  :submitted))
      (should (equal syzygy-busy-submit-test--calls
                     '((:prompt "after-stream" :override nil)))))))

;; No closer case exists: the tests above cover the submit guard, not the
;; live-prompt predicate advice.
(ert-deftest syzygy-live-prompt-fix-tolerates-missing-prompt ()
  "A live buffer with no prompt yet must defer to the stock predicate.
`agent-shell--live-input-prompt-p' is called with a nil
`comint-last-prompt' from timers; signalling there repeats
`wrong-type-argument markerp nil' on every tick."
  (with-temp-buffer
    (setq-local syzygy-live-mode t)
    (let ((orig (lambda (prompt) (if prompt :orig-detached :orig-nil))))
      (should (eq (syzygy-live--live-prompt-fix orig nil) :orig-nil))
      (should (eq (syzygy-live--live-prompt-fix
                   orig (cons (make-marker) (make-marker)))
                  :orig-detached)))))

(defun syzygy-busy-submit-test--notification (kind)
  "Return a minimal ACP notification whose update has KIND."
  `((method . "session/update")
    (params . ((update . ((sessionUpdate . ,kind)
                          (content . ((text . "phone prompt")))))))))

(defun syzygy-busy-submit-test--state (buffer)
  "Return a mutable agent-shell state for BUFFER."
  (let ((state (make-hash-table :test #'eq)))
    (puthash :buffer buffer state)
    state))

(ert-deftest syzygy-live-idle-session-info-does-not-arm-submit-guard ()
  "An unconditional last-rx update must make this test fail."
  (with-temp-buffer
    (let ((state (syzygy-busy-submit-test--state (current-buffer))))
      (setq-local syzygy-live-mode t)
      (setq-local syzygy-live--last-rx nil)
      (setq-local syzygy-live--remote-turn-active nil)
      (cl-letf (((symbol-function 'agent-shell--active-requests-p)
                 (lambda (_) nil)))
        (syzygy-live--on-notification
         (lambda (&rest _) :passed)
         :state state
         :acp-notification
         (syzygy-busy-submit-test--notification "session_info_update")))
      (should-not syzygy-live--last-rx))))

(ert-deftest syzygy-live-out-of-turn-user-chunk-arms-submit-guard ()
  "A phone prompt must timestamp the live submit guard."
  (with-temp-buffer
    (let ((state (syzygy-busy-submit-test--state (current-buffer))))
      (setq-local syzygy-live-mode t)
      (setq-local syzygy-live--last-rx nil)
      (setq-local syzygy-live--remote-turn-active nil)
      (cl-letf (((symbol-function 'agent-shell--active-requests-p)
                 (lambda (_) nil))
                ((symbol-function 'agent-shell--update-fragment)
                 (lambda (&rest _) nil))
                ((symbol-function 'syzygy-live--apply-phone-bar)
                 (lambda (&rest _) nil))
                ((symbol-function 'syzygy-live--sync-prompt-mark)
                 (lambda () nil)))
        (syzygy-live--on-notification
         (lambda (&rest _) :passed)
         :state state
         :acp-notification
         (syzygy-busy-submit-test--notification "user_message_chunk")))
      (should (numberp syzygy-live--last-rx)))))

(ert-deftest syzygy-live-active-remote-turn-chunk-arms-submit-guard ()
  "Any update during a known phone turn must refresh the guard timestamp."
  (with-temp-buffer
    (let ((state (syzygy-busy-submit-test--state (current-buffer))))
      (setq-local syzygy-live-mode t)
      (setq-local syzygy-live--last-rx nil)
      (setq-local syzygy-live--remote-turn-active t)
      (cl-letf (((symbol-function 'agent-shell--active-requests-p)
                 (lambda (_) nil)))
        (syzygy-live--on-notification
         (lambda (&rest _) :passed)
         :state state
         :acp-notification
         (syzygy-busy-submit-test--notification "session_info_update")))
      (should (numberp syzygy-live--last-rx)))))

(ert-deftest syzygy-live-phone-bar-styles-body-like-a-typed-prompt ()
  "A phone prompt's body carries the bar and the sent-input face.
Only the body: the label line keeps its own face."
  (with-temp-buffer
    (insert (propertize "DAEMON\n" 'agent-shell-ui-state
                        '((:qualified-id . "out-of-turn-phone-turn-1"))))
    (let ((body-start (point)))
      (insert "sent from the phone\n")
      (let ((body-end (point)))
        (cl-letf (((symbol-function 'agent-shell-ui--block-range)
                   (lambda (&rest _) `((:start . 1) (:end . ,body-end))))
                  ((symbol-function
                    'agent-shell-ui--nearest-range-matching-property)
                   (lambda (&rest _)
                     `((:start . ,body-start) (:end . ,body-end)))))
          (syzygy-live--apply-phone-bar "out-of-turn" "phone-turn-1"))
        (should (eq (get-text-property body-start 'font-lock-face)
                    'comint-highlight-input))
        (should (get-text-property body-start 'line-prefix))
        (should-not (get-text-property (point-min) 'font-lock-face))))))

(ert-deftest syzygy-live-phone-turn-starts-lists-each-phone-turn-once ()
  "Each phone turn is reported once, at its label, in buffer order.
Agent replies streamed during a phone turn share the namespace and are
not turns."
  (with-temp-buffer
    (cl-flet ((block (text id)
                (prog1 (point)
                  (insert (propertize text 'agent-shell-ui-state
                                      `((:qualified-id . ,id)))))))
      (insert "typed prompt\n")
      (let* ((first (block "DAEMON\n" "out-of-turn-phone-turn-1"))
             (_ (block "first phone prompt\n" "out-of-turn-phone-turn-1"))
             (_ (block "reply\n" "out-of-turn-7-agent_message_chunk"))
             (second (block "DAEMON\n" "out-of-turn-phone-turn-2")))
        (should (equal (syzygy-live-phone-turn-starts)
                       (list first second)))))))

(provide 'syzygy-busy-submit-test)
;;; syzygy-busy-submit-test.el ends here
