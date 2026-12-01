;;; diff-haven-walkthrough-agent.el --- Ask the project agent for a walkthrough -*- lexical-binding: t; -*-
;;; Commentary:
;; Glue, not core: the per-project Quick Ask agent reads the diff and
;; replies in chat with a fenced json block holding the route.  Emacs
;; extracts and validates it itself, so the hidden agent never needs tool
;; permissions.  Also gives Quick Ask the current step as context.
;;; Code:
(require 'cl-lib)
(require 'subr-x)
(require 'diff-haven-walkthrough)
(require 'diff-haven-handoff)

(declare-function mr-x/quick-ask--ensure-session "agent-shell-config")
(declare-function agent-shell-subscribe-to "agent-shell")
(declare-function agent-shell-unsubscribe "agent-shell")
(declare-function agent-shell--insert-to-shell-buffer "agent-shell")
(declare-function shell-maker-busy "shell-maker")
(declare-function shell-maker-last-output "shell-maker")
(defvar mr-x/quick-ask-context-functions)

(defcustom diff-haven-walkthrough-agent-instructions "~/agent-instructions/walkthrough.md"
  "The walkthrough prompt sent ahead of the diff."
  :type 'file :group 'diff-haven)

(defcustom diff-haven-walkthrough-agent-diff-budget 60000
  "Characters of diff sent to the agent.  Past it, the largest hunks go by header only."
  :type 'natnum :group 'diff-haven)

(defvar diff-haven-walkthrough-agent--last-output nil "The agent's last reply to a walkthrough request.")

(defvar diff-haven-walkthrough-agent-session-function
  (lambda (session) (mr-x/quick-ask--ensure-session (diff-haven-session-directory session)))
  "Function of review SESSION returning the agent shell to request a route from.")

(defvar diff-haven-walkthrough-agent-accepted-functions nil
  "Called with SESSION and producing SHELL when its requested route is accepted.")

(defun diff-haven-walkthrough-agent--diff (session)
  "SESSION's hunks as text, the largest cut to their header past the budget."
  (let (chunks)
    (cl-loop for file across (diff-haven-session-files session)
             do (push (list :text (format "=== %s (%s)" (plist-get file :path) (plist-get file :kind))) chunks)
             (if (not (plist-get file :loaded))
                 (push (list :text "  (text not loaded)") chunks)
               (let ((rows (vconcat (plist-get file :rows))))
                 (dolist (h (plist-get file :hunks))
                   (let ((head (format "@@ -%d,%d +%d,%d @@" (plist-get h :old-start) (plist-get h :old-count)
                                       (plist-get h :new-start) (plist-get h :new-count))))
                     (push (list :head head
                                 :text (concat head "\n"
                                               (or (diff-haven-session--selection-diff
                                                    session (append (cl-subseq rows (plist-get h :start)
                                                                               (min (length rows) (1+ (plist-get h :end))))
                                                                    nil))
                                                   "")))
                           chunks))))))
    (setq chunks (nreverse chunks))
    (let ((total (lambda () (apply #'+ (mapcar (lambda (c) (length (plist-get c :text))) chunks))))
          (done nil))
      ;; Stop with a local flag, not by clobbering the defcustom: every
      ;; hunk chunk may already be cut to its header while the total is
      ;; still over budget (headers plus "not loaded" notices alone can
      ;; exceed a very small budget), and that must not permanently
      ;; disable the budget for later calls.
      (while (and (not done) (> (funcall total) diff-haven-walkthrough-agent-diff-budget))
        (let ((big (car (sort (seq-filter (lambda (c) (and (plist-get c :head)
                                                            (not (plist-get c :cut))))
                                          chunks)
                              (lambda (a b) (> (length (plist-get a :text)) (length (plist-get b :text))))))))
          (if (not big) (setq done t)
            (plist-put big :text (concat (plist-get big :head) "  (hunk body omitted; read the file)"))
            (plist-put big :cut t)))))
    (mapconcat (lambda (c) (plist-get c :text)) chunks "\n")))

(defun diff-haven-walkthrough-agent--prompt (session)
  "The request for SESSION's walkthrough; the agent replies with a json block."
  (let* ((instructions (expand-file-name diff-haven-walkthrough-agent-instructions))
         (recipe (diff-haven-source-recipe (diff-haven-session-source session))))
    (concat
     (if (file-readable-p instructions)
         (with-temp-buffer (insert-file-contents instructions) (buffer-string))
       "Walk me through this change like a senior engineer reviewing it.")
     "\n\n## Deliver it as a walkthrough in my Emacs review viewer\n\n"
     "You may read files in this repository to understand the change, but do not edit any file "
     "and do not run any command.\n"
     "Build a route of 3 to 10 steps in execution order. Reply with exactly one fenced block "
     "tagged json, holding the route, and nothing outside that block that matters:\n\n"
     "```json\n{\"steps\": [{\"path\": \"repo/relative/path\", \"side\": \"new\", \"line_start\": 12, "
     "\"line_end\": 18, \"title\": \"short title\", \"body\": \"1-3 sentences\", "
     "\"question\": \"one review question\"}]}\n```\n\n"
     "side is \"new\" unless the lines exist only on the old side. Line numbers are that side's real file "
     "lines, and each step must include at least one changed line from the hunks below.\n"
     (format "Review: %s\n\n" (diff-haven-source-key recipe))
     "## The diff\n\n"
     (diff-haven-walkthrough-agent--diff session))))

(defun diff-haven-walkthrough-agent--route-json (text)
  "The last valid JSON route object in TEXT, fenced or not, or nil.
agent-shell's markdown rendering can strip a ```json fence out of
`shell-maker-last-output' entirely (replacing it with a decorated block
header) while leaving the JSON text itself intact, so this cannot require
the fence to survive.  Instead it finds every occurrence of a `{' opening
a \"steps\" key, tries the LAST one first, and reads exactly one JSON
value there with `json-parse-buffer': that function stops as soon as it
has read a complete value, so trailing prose after the object is fine.
If the last candidate fails to parse (it was only a prose mention of the
shape, not real JSON), earlier candidates are tried in the same order;
none valid means nil."
  (when text
    (with-temp-buffer
      (insert text)
      (let (positions)
        (goto-char (point-min))
        (while (re-search-forward "{[ \t\n]*\"steps\"" nil t)
          (push (match-beginning 0) positions))
        ;; `positions' now lists matches last-occurring first, so the most
        ;; recent candidate in TEXT is tried before any earlier mention.
        (catch 'found
          (dolist (pos positions)
            (goto-char pos)
            (condition-case nil
                (let ((start (point)))
                  (json-parse-buffer :object-type 'plist :array-type 'list :null-object nil)
                  (throw 'found (buffer-substring-no-properties start (point))))
              (error nil)))
          nil)))))

(defvar diff-haven-walkthrough-agent--pending nil
  "(:request TOKEN :shell SHELL :tokens SUBSCRIPTIONS) while a reply is awaited.")

(defun diff-haven-walkthrough-agent--key (session)
  "The review key of SESSION, or nil when its source has no recipe."
  (when-let ((recipe (diff-haven-source-recipe (diff-haven-session-source session))))
    (diff-haven-source-key recipe)))

(defun diff-haven-walkthrough-agent--target (key request)
  "The live review KEY whose walkthrough still waits on REQUEST, or nil.
Matching by key, not by session object, lets a reply that arrives after a
pause and resume land on the resumed session; matching REQUEST keeps a
stale reply off a walkthrough that has moved on."
  (when-let ((s diff-haven-session--current))
    (and (equal (diff-haven-walkthrough-agent--key s) key)
         (eq (plist-get (diff-haven-session-walkthrough s) :request) request)
         s)))

(defun diff-haven-walkthrough-agent--unsubscribe ()
  "Stop waiting for the agent's reply to a walkthrough request."
  (when-let ((pending diff-haven-walkthrough-agent--pending))
    (setq diff-haven-walkthrough-agent--pending nil)
    (let ((shell (plist-get pending :shell)))
      (when (buffer-live-p shell)
        (with-current-buffer shell
          (dolist (token (plist-get pending :tokens))
            (agent-shell-unsubscribe :subscription token)))))))

(defun diff-haven-walkthrough-agent--no-route (session)
  (setf (diff-haven-session-walkthrough session) (list :status 'no-route))
  (diff-haven-session--notify session))

(defun diff-haven-walkthrough-agent--send (key shell text request corrected)
  "Send TEXT to SHELL for walkthrough REQUEST of review KEY, and await the reply.
The turn ends in `turn-complete', or in `error' when it fails; whichever
comes first drops both subscriptions.  CORRECTED is non-nil when TEXT asks
for a corrected route."
  (diff-haven-walkthrough-agent--unsubscribe)
  (setq diff-haven-walkthrough-agent--pending
        (list :request request :shell shell
              :tokens (list (agent-shell-subscribe-to
                             :shell-buffer shell :event 'turn-complete
                             :on-event (lambda (_event)
                                         (diff-haven-walkthrough-agent--unsubscribe)
                                         (diff-haven-walkthrough-agent--on-reply key shell request corrected)))
                            (agent-shell-subscribe-to
                             :shell-buffer shell :event 'error
                             :on-event (lambda (event)
                                         (diff-haven-walkthrough-agent--unsubscribe)
                                         (diff-haven-walkthrough-agent--on-error key request event))))))
  (agent-shell--insert-to-shell-buffer :shell-buffer shell :text text :submit t :no-focus t))

(defun diff-haven-walkthrough-agent--on-error (key request event)
  "The agent's turn for REQUEST of review KEY failed with EVENT: no route."
  (when-let ((session (diff-haven-walkthrough-agent--target key request)))
    (setq diff-haven-walkthrough-agent--last-output
          (concat (and diff-haven-walkthrough-agent--last-output
                       (concat diff-haven-walkthrough-agent--last-output "\n\n"))
                  "[agent error] The agent's turn failed: "
                  (format "%s" (or (alist-get :message (alist-get :data event)) "no message"))))
    (diff-haven-walkthrough-agent--no-route session)))

(defun diff-haven-walkthrough-agent--apply-route (key shell json-text retries corrected request)
  "Start the walkthrough REQUEST of review KEY from JSON-TEXT.
Does nothing once the live review no longer waits on REQUEST, so a
retry timer outliving a cancel or a new request stops quietly.
RETRIES counts `retry:' attempts already made against this route.
CORRECTED is non-nil once SHELL has already been asked once to fix a
rejected route; a second rejection then gives up rather than asking again.
A signal out of `diff-haven-walkthrough-start-file' is a bug, not a bad route
from the agent, so it never triggers a correction round-trip: it just
reports the failure and gives up."
  (when-let ((session (diff-haven-walkthrough-agent--target key request)))
    (let* ((file (make-temp-file "diff-haven-walkthrough" nil ".json" json-text))
           (result (unwind-protect
                       (condition-case err
                           (diff-haven-walkthrough-start-file file)
                         (error (cons :internal-error (error-message-string err))))
                     (delete-file file))))
      (if (and (consp result) (eq (car result) :internal-error))
          (let ((description (cdr result)))
            (setq diff-haven-walkthrough-agent--last-output
                  (concat diff-haven-walkthrough-agent--last-output "\n\n[internal error] " description))
            (message "[internal error] %s" description)
            (diff-haven-walkthrough-agent--no-route session))
        (let ((report result))
          (cond
           ((string-prefix-p "ok" report)
            (run-hook-with-args 'diff-haven-walkthrough-agent-accepted-functions session shell)
            (when (string-match-p "\n" report) (message "%s" report)))
           ((string-prefix-p "retry:" report)
            (if (< retries 5)
                (run-at-time 3 nil #'diff-haven-walkthrough-agent--apply-route
                             key shell json-text (1+ retries) corrected request)
              (setq diff-haven-walkthrough-agent--last-output
                    (concat diff-haven-walkthrough-agent--last-output "\n" report))
              (diff-haven-walkthrough-agent--no-route session)))
           ((string-prefix-p "error:" report)
            (if corrected
                (diff-haven-walkthrough-agent--no-route session)
              (diff-haven-walkthrough-agent--send
               key shell
               (format "Your walkthrough route was rejected:\n%s\nReply again with only the corrected json block."
                       report)
               request t)))))))))

(defun diff-haven-walkthrough-agent--on-reply (key shell request corrected)
  "Handle SHELL's reply to walkthrough REQUEST of review KEY.
A reply no live review waits on is dropped whole.  CORRECTED is non-nil
when this reply follows a correction request."
  (when-let ((session (diff-haven-walkthrough-agent--target key request)))
    (setq diff-haven-walkthrough-agent--last-output (with-current-buffer shell (shell-maker-last-output)))
    (let ((json-text (diff-haven-walkthrough-agent--route-json diff-haven-walkthrough-agent--last-output)))
      (if (not json-text)
          (diff-haven-walkthrough-agent--no-route session)
        (diff-haven-walkthrough-agent--apply-route key shell json-text 0 corrected request)))))

(defun diff-haven-walkthrough-request ()
  "Ask this project's agent to build a walkthrough of the review.
A busy shell might just be sitting on an unrelated prompt (a stale
permission dialog, a leftover question) rather than genuinely working: offer
to show it instead of a bare error, but never send the request either way,
since the caller has no way to know the busy turn will ever finish."
  (interactive)
  (let* ((session (diff-haven-session--require))
         (shell (funcall diff-haven-walkthrough-agent-session-function session))
         (request (make-symbol "walk")))
    (if (with-current-buffer shell (shell-maker-busy))
        (when (y-or-n-p "The project agent is busy (maybe waiting on a prompt). Show its session? ")
          (pop-to-buffer shell))
      (setq diff-haven-walkthrough-agent--last-output nil)
      (setf (diff-haven-session-walkthrough session) (list :status 'planning :request request))
      (diff-haven-session--notify session)
      (diff-haven-walkthrough-agent--send (diff-haven-walkthrough-agent--key session) shell
                                      (diff-haven-walkthrough-agent--prompt session) request nil)
      (message "Asked the project agent for a walkthrough"))))

(defun diff-haven-walkthrough-show-answer ()
  "Show what the agent said instead of sending a route."
  (interactive)
  (with-current-buffer (get-buffer-create "*review walkthrough answer*")
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert (or diff-haven-walkthrough-agent--last-output "No answer yet."))
      (special-mode))
    (display-buffer (current-buffer))))

(defun diff-haven-walkthrough-agent--author (session)
  "Play SESSION's author route; nil when the agent should build one instead."
  (let ((handoff (diff-haven-handoff-get session)))
    (cond
     ((plist-get handoff :error)
      (message "Author handoff unusable (%s); asking the agent" (plist-get handoff :error))
      nil)
     ((and (plist-get handoff :stale)
           (not (eq (read-key "The author route is for an older commit.  u: use it anyway  other: ask the agent") ?u)))
      nil)
     ;; Only a route the viewer rejects falls back to the agent; files still
     ;; loading are a retry, and the author's route must not be thrown away.
     (t (let ((report (diff-haven-handoff-start session)))
          (message "Author walkthrough: %s"
                   (if (string-prefix-p "retry:" report) "files still loading; press W again" report))
          (not (string-prefix-p "error:" report)))))))

(defun diff-haven-walkthrough-agent-dwim (&optional agent)
  "Request a walkthrough, end the running one, or show why none came back.
An author handoff for this review plays first; with prefix AGENT, or when
it cannot be used, the agent builds a route instead."
  (interactive "P")
  (let* ((session (diff-haven-session--require))
         (w (diff-haven-session-walkthrough session)))
    (cond ((plist-get w :steps)
           (when (y-or-n-p "End this walkthrough? ") (diff-haven-walkthrough-quit)))
          ((eq (plist-get w :status) 'no-route) (diff-haven-walkthrough-show-answer))
          ((eq (plist-get w :status) 'planning)
           (pcase (read-key "The agent is planning a route.  s: show its session  c: cancel planning  other: nothing")
             (?s (pop-to-buffer (plist-get diff-haven-walkthrough-agent--pending :shell)))
             (?c (diff-haven-walkthrough-agent--unsubscribe)
                 (setf (diff-haven-session-walkthrough session) nil)
                 (diff-haven-session--notify session)
                 (message "Walkthrough planning cancelled"))))
          ((and (not agent) (diff-haven-handoff-get session)
                (diff-haven-walkthrough-agent--author session)))
          (t (diff-haven-walkthrough-request)))))

(defun diff-haven-walkthrough-agent--ask-context ()
  "The current walkthrough step as a Quick Ask context item, in review buffers."
  (when-let* ((_ (derived-mode-p 'diff-haven-pane-mode 'diff-haven-panel-mode))
              (s diff-haven-session--current)
              (step (diff-haven-walkthrough--step s)))
    (let* ((file (diff-haven-session-file s (diff-haven-walkthrough--file-index s (plist-get step :path))))
           (rows (vconcat (plist-get file :rows)))
           (hunk (nth (or (diff-haven-walkthrough--hunk-of
                           file (diff-haven-walkthrough--rows file (plist-get step :side)
                                                          (plist-get step :line-start) (plist-get step :line-end)))
                          0)
                      (plist-get file :hunks))))
      (list :type 'walkthrough
            :label (format "step %d: %s" (1+ (plist-get (diff-haven-session-walkthrough s) :index))
                           (plist-get step :title))
            :content (concat (plist-get step :title) "\n" (or (plist-get step :body) "") "\n\n"
                             (or (diff-haven-session--selection-diff
                                  s (append (cl-subseq rows (plist-get hunk :start)
                                                       (min (length rows) (1+ (plist-get hunk :end))))
                                            nil))
                                 ""))))))

(with-eval-after-load 'evil
  (dolist (map (list diff-haven-pane-mode-map diff-haven-panel-mode-map))
    (evil-define-key* 'normal map (kbd "W") #'diff-haven-walkthrough-agent-dwim)))
(dolist (map (list diff-haven-pane-mode-map diff-haven-panel-mode-map))
  (define-key map (kbd "W") #'diff-haven-walkthrough-agent-dwim))

(unless (boundp 'mr-x/quick-ask-context-functions) (setq mr-x/quick-ask-context-functions nil))
(add-hook 'mr-x/quick-ask-context-functions #'diff-haven-walkthrough-agent--ask-context)

(provide 'diff-haven-walkthrough-agent)
;;; diff-haven-walkthrough-agent.el ends here
