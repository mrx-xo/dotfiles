;;; diff-haven-walkthrough-agent-test.el --- Asking the project agent for a route -*- lexical-binding: t; -*-
(require 'ert)
(require 'diff-haven-walkthrough-agent)
(require 'diff-haven-walkthrough-test)

(ert-deftest diff-haven-walkthrough-agent-prompt-has-contract-and-diff ()
  (diff-haven-walk-test--with s
    (let ((prompt (diff-haven-walkthrough-agent--prompt s)))
      (should (string-match-p "```json" prompt))
      (should (string-match-p "line_start" prompt))
      (should (string-match-p "=== a.el" prompt))
      (should (string-match-p "\\+ THREE" prompt))
      (should-not (string-match-p "emacsclient" prompt)))))

(ert-deftest diff-haven-walkthrough-agent-prompt-respects-budget ()
  (diff-haven-walk-test--with s
    (let* ((diff-haven-walkthrough-agent-diff-budget 10)
           (prompt (diff-haven-walkthrough-agent--prompt s)))
      (should (string-match-p "hunk body omitted" prompt)))))

(ert-deftest diff-haven-walkthrough-agent-route-json-picks-last-block ()
  (should (equal (string-trim
                  (diff-haven-walkthrough-agent--route-json
                   (concat "some prose\n```json\n{\"a\": 1}\n```\n"
                           "more prose\n```json\n{\"steps\": []}\n```\ntrailing")))
                 "{\"steps\": []}"))
  (should-not (diff-haven-walkthrough-agent--route-json "no fence here")))

(ert-deftest diff-haven-walkthrough-agent-route-json-keeps-embedded-backticks ()
  ;; A step body quoting code in backticks must not truncate the block: the
  ;; closing fence has to start a line, and this ``` sits mid-line.
  (let* ((json (concat "{\"steps\": [{\"path\": \"a.el\", \"line_start\": 3, \"line_end\": 3, "
                       "\"title\": \"Three\", \"body\": \"use ```x``` here\"}]}"))
         (text (concat "prose\n```json\n" json "\n```\ntrailing")))
    (should (equal (string-trim (diff-haven-walkthrough-agent--route-json text)) json))))

(ert-deftest diff-haven-walkthrough-agent-route-json-unfenced ()
  ;; agent-shell's markdown rendering can strip the ```json fence from
  ;; `shell-maker-last-output' even though the JSON text itself arrives
  ;; intact, so a bare object with no fence at all must still be found.
  (let* ((json "{\"steps\": [{\"path\": \"a.el\", \"line_start\": 3, \"line_end\": 3, \"title\": \"Three\"}]}")
         (text (concat "Here is the route.\n" json "\nHope that helps!")))
    (should (equal (diff-haven-walkthrough-agent--route-json text) json))))

(ert-deftest diff-haven-walkthrough-agent-route-json-skips-earlier-mention ()
  ;; A prose mention of the shape, before the real route, must not win:
  ;; the last valid JSON object found is the one that counts.
  (let* ((json "{\"steps\": [{\"path\": \"a.el\", \"line_start\": 3, \"line_end\": 3, \"title\": \"Three\"}]}")
         (text (concat "The shape looks like {\"steps\": ...} with one entry per step.\n"
                       "Here is the real route:\n" json "\nDone.")))
    (should (equal (diff-haven-walkthrough-agent--route-json text) json))))

(defmacro diff-haven-walk-agent-test--stubbed (&rest body)
  "Run BODY with agent-shell stubbed.
`reply' is the agent's last output; `handlers' holds (TOKEN EVENT FUNCTION)
per subscription, newest first; `unsubscribed' and `sent' record the calls."
  (declare (indent 0))
  `(let (reply handlers unsubscribed sent (counter 0))
     (cl-letf (((symbol-function 'mr-x/quick-ask--ensure-session) (lambda (_dir) (current-buffer)))
               ((symbol-function 'shell-maker-busy) (lambda () nil))
               ((symbol-function 'shell-maker-last-output) (lambda () reply))
               ((symbol-function 'agent-shell-subscribe-to)
                (lambda (&rest args)
                  (push (list (cl-incf counter) (plist-get args :event) (plist-get args :on-event)) handlers)
                  counter))
               ((symbol-function 'agent-shell-unsubscribe)
                (lambda (&rest args) (push (plist-get args :subscription) unsubscribed)))
               ((symbol-function 'agent-shell--insert-to-shell-buffer)
                (lambda (&rest args) (push (plist-get args :text) sent))))
       ,@body)))

(defun diff-haven-walk-agent-test--handler (handlers event)
  "The newest subscription to EVENT in HANDLERS, as a function."
  (nth 2 (seq-find (lambda (h) (eq (nth 1 h) event)) handlers)))

(defun diff-haven-walk-agent-test--fire (handlers event &optional data)
  (funcall (or (diff-haven-walk-agent-test--handler handlers event)
               (error "No subscription to %s" event))
           (append (and data (list (cons :data data))) (list (cons :event event)))))

(defconst diff-haven-walk-agent-test--route
  (concat "Sure thing, here is the route.\n\n```json\n"
          "{\"steps\": [{\"path\": \"a.el\", \"line_start\": 3, \"line_end\": 3, \"title\": \"Three\"}]}"
          "\n```\n"))

(ert-deftest diff-haven-walkthrough-agent-request-round-trip ()
  (diff-haven-walk-test--with s
    (diff-haven-panel-open s)
    (diff-haven-walk-agent-test--stubbed
      (setq reply "Here is my answer.")
      (diff-haven-walkthrough-request)
      (should (eq (plist-get (diff-haven-session-walkthrough s) :status) 'planning))
      (should (string-match-p "```json" (car sent)))
      ;; The agent's reply carries no route: no route.
      (diff-haven-walk-agent-test--fire handlers 'turn-complete)
      (should (eq (plist-get (diff-haven-session-walkthrough s) :status) 'no-route))
      (should (equal diff-haven-walkthrough-agent--last-output "Here is my answer.")))))

(ert-deftest diff-haven-walkthrough-agent-request-applies-reply-route ()
  (diff-haven-walk-test--with s
    (diff-haven-panel-open s)
    (diff-haven-walk-agent-test--stubbed
      (setq reply diff-haven-walk-agent-test--route)
      (diff-haven-walkthrough-request)
      (diff-haven-walk-agent-test--fire handlers 'turn-complete)
      (should (= (length (plist-get (diff-haven-session-walkthrough s) :steps)) 1))
      (should (= (plist-get (diff-haven-session-walkthrough s) :index) 0)))))

(ert-deftest diff-haven-walkthrough-agent-request-asks-once-to-correct ()
  (diff-haven-walk-test--with s
    (diff-haven-panel-open s)
    (diff-haven-walk-agent-test--stubbed
      (setq reply (concat "```json\n{\"steps\": [{\"path\": \"a.el\", \"line_start\": 7, "
                          "\"line_end\": 7, \"title\": \"Unchanged\"}]}\n```\n"))
      (diff-haven-walkthrough-request)
      ;; First reply: the only step is rejected, so the agent gets one
      ;; chance to fix it. `sent' also holds the initial request prompt
      ;; from `diff-haven-walkthrough-request' above, so count only the
      ;; follow-up corrections.
      (diff-haven-walk-agent-test--fire handlers 'turn-complete)
      (should (= (length (seq-filter (lambda (s) (string-match-p "rejected" s)) sent)) 1))
      (should (eq (plist-get (diff-haven-session-walkthrough s) :status) 'planning))
      ;; The correction waits on both events too, like the request.
      (should (diff-haven-walk-agent-test--handler handlers 'error))
      ;; Second reply: same bad route. No further correction is asked for.
      (diff-haven-walk-agent-test--fire handlers 'turn-complete)
      (should (eq (plist-get (diff-haven-session-walkthrough s) :status) 'no-route))
      (should (= (length (seq-filter (lambda (s) (string-match-p "rejected" s)) sent)) 1)))))

(ert-deftest diff-haven-walkthrough-agent-internal-error-is-not-a-correction ()
  ;; A bug inside diff-haven-walkthrough-start (validation, navigation,
  ;; rendering) is not a bad route from the agent: it must not trigger a
  ;; "fix your JSON" round-trip, just a plain failure report.
  (diff-haven-walk-test--with s
    (diff-haven-panel-open s)
    (diff-haven-walk-agent-test--stubbed
      (setq reply diff-haven-walk-agent-test--route)
      (cl-letf (((symbol-function 'diff-haven-walkthrough-start) (lambda (&rest _) (error "boom"))))
        (diff-haven-walkthrough-request)
        (diff-haven-walk-agent-test--fire handlers 'turn-complete)
        (should (eq (plist-get (diff-haven-session-walkthrough s) :status) 'no-route))
        ;; Only the original request prompt was sent; no correction follow-up.
        (should (= (length sent) 1))
        (should (string-match-p "boom" diff-haven-walkthrough-agent--last-output))))))

(ert-deftest diff-haven-walkthrough-agent-error-event-ends-planning ()
  ;; agent-shell emits `error', not `turn-complete', when a turn fails.
  ;; Without handling it the panel sticks on "Planning route...".
  (diff-haven-walk-test--with s
    (diff-haven-panel-open s)
    (let ((diff-haven-walkthrough-agent--last-output nil))
      (diff-haven-walk-agent-test--stubbed
        (diff-haven-walkthrough-request)
        (diff-haven-walk-agent-test--fire handlers 'error '((:code . 529) (:message . "Overloaded")))
        (should (eq (plist-get (diff-haven-session-walkthrough s) :status) 'no-route))
        (should (string-match-p "Overloaded" diff-haven-walkthrough-agent--last-output))
        ;; Both subscriptions are gone, so the next turn cannot fire either.
        (should (equal (sort (copy-sequence unsubscribed) #'<)
                       (sort (mapcar #'car handlers) #'<)))))))

(ert-deftest diff-haven-walkthrough-agent-stale-reply-keeps-live-route ()
  ;; A leftover subscription firing on a later turn must not write
  ;; no-route over a walkthrough that no longer waits on it.
  (diff-haven-walk-test--with s
    (diff-haven-panel-open s)
    (diff-haven-walk-agent-test--stubbed
      (setq reply "Unrelated Quick Ask answer.")
      (diff-haven-walkthrough-request)
      (let ((stale (diff-haven-walk-agent-test--handler handlers 'turn-complete)))
        (diff-haven-walkthrough-start diff-haven-walk-test--steps)
        (funcall stale '((:event . turn-complete)))
        (should (= (length (plist-get (diff-haven-session-walkthrough s) :steps)) 3))))))

(ert-deftest diff-haven-walkthrough-agent-reply-after-resume-lands-on-resumed-session ()
  (diff-haven-walk-test--with s
    (diff-haven-panel-open s)
    (diff-haven-walk-agent-test--stubbed
      (setq reply diff-haven-walk-agent-test--route)
      (diff-haven-walkthrough-request)
      (diff-haven-session-pause)
      (let ((r (diff-haven-session-resume)))
        (should-not (eq r s))
        (should (eq (plist-get (diff-haven-session-walkthrough r) :status) 'planning))
        (diff-haven-walk-agent-test--fire handlers 'turn-complete)
        (should (= (length (plist-get (diff-haven-session-walkthrough r) :steps)) 1))))))

(ert-deftest diff-haven-walkthrough-agent-reply-without-waiting-session-is-dropped ()
  ;; The review quit, then opened again: the new session never asked, so the
  ;; old request's reply is dropped whole, its text included.
  (diff-haven-walk-test--with s
    (diff-haven-panel-open s)
    (let ((diff-haven-walkthrough-agent--last-output nil))
      (diff-haven-walk-agent-test--stubbed
        (setq reply diff-haven-walk-agent-test--route)
        (diff-haven-walkthrough-request)
        (diff-haven-session-quit)
        (let ((again (diff-haven-session-start (diff-haven-walk-test--source))))
          (diff-haven-walk-agent-test--fire handlers 'turn-complete)
          (should-not (diff-haven-session-walkthrough again))
          (should-not diff-haven-walkthrough-agent--last-output))))))

(ert-deftest diff-haven-walkthrough-agent-retry-stops-when-request-is-gone ()
  (diff-haven-walk-test--with s
    (diff-haven-panel-open s)
    (diff-haven-walk-agent-test--stubbed
      (setq reply diff-haven-walk-agent-test--route)
      (let ((starts 0) timers)
        (cl-letf (((symbol-function 'diff-haven-walkthrough-start-file)
                   (lambda (_file) (cl-incf starts) "retry: loading a.el; run the same command again"))
                  ((symbol-function 'run-at-time)
                   (lambda (_time _repeat fn &rest args) (push (cons fn args) timers))))
          (diff-haven-walkthrough-request)
          (diff-haven-walk-agent-test--fire handlers 'turn-complete)
          (should (= starts 1))
          (should (= (length timers) 1))
          ;; The request is cancelled before the retry runs: it must not
          ;; try again, or write anything over the walkthrough.
          (setf (diff-haven-session-walkthrough s) nil)
          (apply (car (car timers)) (cdr (car timers)))
          (should (= starts 1))
          (should-not (diff-haven-session-walkthrough s)))))))

(ert-deftest diff-haven-walkthrough-agent-dwim-while-planning ()
  (diff-haven-walk-test--with s
    (diff-haven-panel-open s)
    (diff-haven-walk-agent-test--stubbed
      (let (key shown)
        (cl-letf (((symbol-function 'read-key) (lambda (&rest _) key))
                  ((symbol-function 'y-or-n-p) (lambda (&rest _) nil))
                  ((symbol-function 'pop-to-buffer) (lambda (&rest _) (setq shown t))))
          (diff-haven-walkthrough-request)
          ;; Any other key: nothing.
          (setq key ?x)
          (diff-haven-walkthrough-agent-dwim)
          (should (eq (plist-get (diff-haven-session-walkthrough s) :status) 'planning))
          (should-not shown)
          ;; s: show the agent's session, keep planning.
          (setq key ?s)
          (diff-haven-walkthrough-agent-dwim)
          (should shown)
          (should (eq (plist-get (diff-haven-session-walkthrough s) :status) 'planning))
          ;; c: cancel planning, and stop listening for the reply.
          (setq key ?c)
          (diff-haven-walkthrough-agent-dwim)
          (should-not (diff-haven-session-walkthrough s))
          (should (equal (sort (copy-sequence unsubscribed) #'<)
                         (sort (mapcar #'car handlers) #'<))))))))

(ert-deftest diff-haven-walkthrough-agent-request-busy-does-not-send ()
  ;; A busy shell might just be waiting on an unrelated prompt; offer to
  ;; show it instead of a bare error, but never send the request either way.
  (diff-haven-walk-test--with _s
    (let (sent shown (asked 0))
      (cl-letf (((symbol-function 'mr-x/quick-ask--ensure-session) (lambda (_dir) (current-buffer)))
                ((symbol-function 'shell-maker-busy) (lambda () t))
                ((symbol-function 'y-or-n-p) (lambda (_prompt) (cl-incf asked) nil))
                ((symbol-function 'pop-to-buffer) (lambda (&rest _) (setq shown t)))
                ((symbol-function 'agent-shell--insert-to-shell-buffer)
                 (lambda (&rest args) (setq sent (plist-get args :text)))))
        (diff-haven-walkthrough-request)
        (should (= asked 1))
        (should-not shown)
        (should-not sent)))))

(ert-deftest diff-haven-walkthrough-agent-ask-context-carries-step ()
  (diff-haven-walk-test--with s
    (diff-haven-walkthrough-start diff-haven-walk-test--steps)
    (with-current-buffer (diff-haven-session-new-buffer s)
      (let ((item (diff-haven-walkthrough-agent--ask-context)))
        (should (eq (plist-get item :type) 'walkthrough))
        (should (string-match-p "step 1: Three" (plist-get item :label)))
        (should (string-match-p "\\+ THREE" (plist-get item :content)))))))
