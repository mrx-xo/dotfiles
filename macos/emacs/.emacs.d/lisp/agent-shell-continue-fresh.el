;;; agent-shell-continue-fresh.el --- Review a handoff in a fresh shell -*- lexical-binding: t; -*-

;;; Commentary:
;; Explicit continuation, independent of the old agent's cache. The worker
;; prepares text; only the human sends it. No hard agent-shell require at load
;; time: agent-shell-config.el loads before Elpaca during batch startup.

;;; Code:
(require 'cl-lib)
(require 'json)
(require 'map)
(require 'ring)
(require 'subr-x)

(defgroup agent-shell-continue-fresh nil
  "Continue a task with a reviewed, compact handoff."
  :group 'applications)

(defcustom agent-shell-continue-fresh-helper
  (expand-file-name "~/.dotfiles/macos/scripts/agent-continue-fresh.py")
  "Python helper that prepares continuation drafts."
  :type 'file)

(defvar agent-shell--state)
(defvar agent-shell--transcript-file)
(defvar comint-input-ring)
(defvar comint-last-prompt)
(defvar-local agent-shell-continue-fresh--job nil
  "Current preparation, or the ready target to reuse on another key press.")

(defun agent-shell-continue-fresh--instruction ()
  "Editable input first; otherwise recover the latest cold-blocked prompt."
  (or (when-let* ((input (agent-shell--input)))
        (unless (string-empty-p (string-trim input))
          (substring-no-properties input)))
      (when (and (string-match-p
                  "UserPromptSubmit operation blocked by hook:"
                  (or (ignore-errors (shell-maker-last-output)) ""))
                 (string-match-p
                  "cold-cache guard: this conversation sat idle"
                  (or (ignore-errors (shell-maker-last-output)) ""))
                 (boundp 'comint-input-ring) (ring-p comint-input-ring)
                 (not (ring-empty-p comint-input-ring)))
        (substring-no-properties (ring-ref comint-input-ring 0)))
      ""))

(defun agent-shell-continue-fresh--stamp (file)
  "Modification time and size of FILE, or nil."
  (when-let* ((attrs (file-attributes file)))
    (list (file-attribute-modification-time attrs) (file-attribute-size attrs))))

(defun agent-shell-continue-fresh--current-p (job)
  "Whether JOB still describes its source's idle conversation and input."
  (when-let* ((source (plist-get job :source)) ((buffer-live-p source)))
    (with-current-buffer source
      (and (eq job agent-shell-continue-fresh--job)
           (not (shell-maker-busy))
           (equal (plist-get job :session) (map-nested-elt agent-shell--state '(:session :id)))
           (equal (plist-get job :stamp)
                  (agent-shell-continue-fresh--stamp (plist-get job :transcript)))
           (equal (plist-get job :instruction) (agent-shell-continue-fresh--instruction))))))

(defun agent-shell-continue-fresh--fail (job reason)
  "Report REASON, retaining an already created target for recovery."
  (when (buffer-live-p (plist-get job :source))
    (with-current-buffer (plist-get job :source)
      (when (eq agent-shell-continue-fresh--job job)
        (if (or (plist-get job :mobile-id) (buffer-live-p (plist-get job :target)))
            (setf (plist-get job :phase) 'failed (plist-get job :error) reason)
          (setq agent-shell-continue-fresh--job nil)))))
  (message "Continue fresh: %s. Nothing sent; press SPC c > to retry" reason))

(defun agent-shell-continue-fresh--run-helper (request done)
  "Asynchronously prepare REQUEST; call DONE with a result or error alist."
  (unless (file-readable-p agent-shell-continue-fresh-helper)
    (user-error "Continuation helper is missing: %s" agent-shell-continue-fresh-helper))
  (let* ((output (generate-new-buffer " *continuation worker*"))
         (errors (generate-new-buffer " *continuation worker errors*"))
         (process-connection-type nil)
         (process (make-process
                   :name "continuation-handoff" :buffer output :stderr errors
                   :command (list (or (executable-find "python3") "python3")
                                  agent-shell-continue-fresh-helper)
                   :coding 'utf-8-unix :connection-type 'pipe :noquery t))
         (timer (run-at-time 100 nil
                             (lambda () (when (process-live-p process) (delete-process process))))))
    (set-process-sentinel
     process
     (lambda (proc _event)
       (when (memq (process-status proc) '(exit signal))
         (cancel-timer timer)
         (let ((result
                (condition-case nil
                    (with-current-buffer output
                      (json-parse-string (buffer-string) :object-type 'alist
                                         :null-object nil :false-object nil))
                  (error '((error . "Preparation failed or timed out"))))))
           (unwind-protect
               (funcall done result)
             (when (buffer-live-p output) (kill-buffer output))
             (when (buffer-live-p errors) (kill-buffer errors)))))))
    (process-send-string process (json-encode request))
    (process-send-eof process)
    process))

(defun agent-shell-continue-fresh--ready-p (target)
  "Whether TARGET has an initialized, editable prompt."
  (with-current-buffer target
    (and (map-nested-elt agent-shell--state '(:session :id))
         comint-last-prompt (not (shell-maker-busy)))))

(defun agent-shell-continue-fresh--fill (job tries)
  "Fill JOB's target when ready, waiting at most TRIES quarter-seconds."
  (let ((target (plist-get job :target)))
    (condition-case err
        (cond
         ((not (agent-shell-continue-fresh--current-p job))
          (agent-shell-continue-fresh--fail job "Source changed during preparation; review it before retrying"))
         ((not (buffer-live-p target))
          (agent-shell-continue-fresh--fail job "New conversation was closed"))
         ((agent-shell-continue-fresh--ready-p target)
          ;; Reuse the rig's confirmed settings path with an EMPTY task. It
          ;; cannot send the handoff; insertion below explicitly says no send.
          (syzygy-launch--configure target (plist-get job :settings) "")
          (unless (agent-shell-continue-fresh--current-p job)
            (user-error "Source changed while the new agent was starting"))
          (with-current-buffer target
            (when (agent-shell--input)
              (user-error "New conversation already has input; kept it intact")))
          (if (plist-get job :mobile-id)
              (setf (plist-get job :target-session)
                    (with-current-buffer target (map-nested-elt agent-shell--state '(:session :id))))
            (agent-shell--insert-to-shell-buffer
             :shell-buffer target :text (plist-get job :draft) :submit nil :no-focus t)
            (agent-shell--display-buffer target)
            (with-current-buffer target
              (goto-char (point-max))
              (when-let* ((window (get-buffer-window target t)))
                (set-window-point window (point-max)))))
          (setf (plist-get job :phase) 'ready)
          (message "Continue fresh: draft ready, nothing sent (handoff cost $%.6f)"
                   (or (plist-get job :cost) 0)))
         ((> tries 0)
          (run-at-time 0.25 nil #'agent-shell-continue-fresh--fill job (1- tries)))
         (t (agent-shell-continue-fresh--fail job "New agent did not become ready")))
      (error (agent-shell-continue-fresh--fail job (error-message-string err))))))

(defun agent-shell-continue-fresh--prepared (job result)
  "Receive RESULT for JOB; create one fresh shell only after a valid handoff."
  (condition-case err
      (cond
       ((alist-get 'error result)
        (agent-shell-continue-fresh--fail job (alist-get 'error result)))
       ((not (agent-shell-continue-fresh--current-p job))
        (agent-shell-continue-fresh--fail job "Source changed during preparation"))
       ((not (and (stringp (alist-get 'draft result))
                  (not (string-empty-p (alist-get 'draft result)))))
        (agent-shell-continue-fresh--fail job "Worker returned no draft"))
       (t
        (setf (plist-get job :draft) (alist-get 'draft result)
              (plist-get job :cost) (alist-get 'cost result)
              (plist-get job :phase) 'starting)
        (with-current-buffer (plist-get job :source)
          (setf (plist-get job :target)
                (agent-shell--start :config (plist-get job :config)
                                    :cwd (plist-get job :cwd)
                                    :new-session t :session-strategy 'new :no-focus t)))
        (message "Continue fresh: opening the new agent; draft will stay unsent")
        (agent-shell-continue-fresh--fill job 240)))
    (error (agent-shell-continue-fresh--fail job (error-message-string err)))))

;;;###autoload
(defun agent-shell-continue-fresh (&optional mobile)
  "Prepare a small handoff in a new same-kind agent, leaving it UNSENT.
Use from an idle agent-shell, including after the cold-cache guard blocks.
The old conversation and editable input remain intact. Another press while
preparing reports progress; after completion it returns to the same draft.
With MOBILE, leave the draft for SYZYGY to edit instead of showing it here."
  (interactive)
  (unless (derived-mode-p 'agent-shell-mode)
    (user-error "Use Continue fresh inside the old agent-shell conversation"))
  (when (shell-maker-busy)
    (user-error "This agent is still working; wait for it to finish before continuing fresh"))
  (unless (fboundp 'syzygy-launch--configure) (require 'syzygy-launch))
  (let ((existing agent-shell-continue-fresh--job))
    (cond
     ((and existing (memq (plist-get existing :phase) '(preparing starting)))
      (message "Continue fresh: still %s; another conversation was not created"
               (plist-get existing :phase)))
     ((and existing (eq (not mobile) (not (plist-get existing :mobile-id)))
           (agent-shell-continue-fresh--current-p existing)
           (buffer-live-p (plist-get existing :target)))
      (if (eq (plist-get existing :phase) 'ready)
          (unless mobile (agent-shell--display-buffer (plist-get existing :target)))
        (setf (plist-get existing :phase) 'starting)
        (agent-shell-continue-fresh--fill existing 240)))
     (t
      (unless (and (boundp 'agent-shell--transcript-file)
                   agent-shell--transcript-file (file-readable-p agent-shell--transcript-file))
        (user-error "This conversation has no readable transcript to hand off"))
      (let* ((config (copy-alist (mr-x/agent-shell--clone-config (current-buffer))))
             (settings `((agent . ,(syzygy-launch--config-id config))
                         (model . ,(when-let* ((fn (alist-get :default-model-id config))) (funcall fn)))
                         (mode . ,(when-let* ((fn (alist-get :default-session-mode-id config))) (funcall fn)))
                         (effort . ,(agent-shell--current-thought-level-id (agent-shell--state)))))
             (job (list :source (current-buffer) :phase 'preparing :settings settings
                        :draft nil :cost nil :target nil :error nil :target-session nil
                        :mobile-id (when mobile (format-time-string "%s%N"))
                        :config config :cwd (agent-shell-cwd)
                        :session (map-nested-elt agent-shell--state '(:session :id))
                        :transcript agent-shell--transcript-file
                        :stamp (agent-shell-continue-fresh--stamp agent-shell--transcript-file)
                        :instruction (agent-shell-continue-fresh--instruction))))
        ;; Apply defaults through the confirmed path once the session is ready.
        (setf (alist-get :default-model-id config) nil
              (alist-get :default-session-mode-id config) nil
              (alist-get :default-config-options config) nil)
        (setq agent-shell-continue-fresh--job job)
        (message "Continue fresh: preparing a compact handoff; nothing sent to the old agent")
        (condition-case err
            (agent-shell-continue-fresh--run-helper
             `((transcript . ,(plist-get job :transcript)) (cwd . ,(plist-get job :cwd))
               (instruction . ,(if mobile "" (plist-get job :instruction))))
             (lambda (result) (agent-shell-continue-fresh--prepared job result)))
          (error (agent-shell-continue-fresh--fail job (error-message-string err)))))))))

(defun syzygy-continue-fresh-json (name64 session64 job64)
  "Start or poll a SYZYGY handoff without displaying or submitting it.
NAME64 and SESSION64 identify the exact source. JOB64 is empty to start.
The phone owns its pending instruction, which may differ from Emacs input."
  (require 'syzygy-bridge)
  (syzygy-bridge-encode-json
   (condition-case err
       (let* ((name (syzygy-bridge-decode-base64 name64))
              (session (syzygy-bridge-decode-base64 session64))
              (id (syzygy-bridge-decode-base64 job64))
              (source (syzygy-bridge-session-buffer name)))
         (unless source (user-error "Source chat unavailable"))
         (with-current-buffer source
           (unless (and (derived-mode-p 'agent-shell-mode) session
                        (equal session (map-nested-elt agent-shell--state '(:session :id))))
             (user-error "Source session changed"))
           (unless id (agent-shell-continue-fresh t))
           (let* ((job agent-shell-continue-fresh--job)
                  (mobile-id (plist-get job :mobile-id))
                  (target (plist-get job :target)))
             (unless (and mobile-id (or (not id) (equal id mobile-id)))
               (user-error "Handoff expired. Try again"))
             (when (eq (plist-get job :phase) 'failed)
               (user-error "%s" (plist-get job :error)))
             (unless (agent-shell-continue-fresh--current-p job)
               (user-error "Source chat changed. Try again"))
             (if (not (eq (plist-get job :phase) 'ready))
                 `((job . ,mobile-id))
               (unless (buffer-live-p target) (user-error "Fresh chat was closed"))
               (with-current-buffer target
                 (unless (equal (plist-get job :target-session)
                                (map-nested-elt agent-shell--state '(:session :id)))
                   (user-error "Fresh session changed"))
                 `((bufferName . ,(syzygy-bridge-session-name target))
                   (sessionId . ,(plist-get job :target-session))
                   (draft . ,(plist-get job :draft))))))))
     (error `((error . ,(error-message-string err)))))))

(provide 'agent-shell-continue-fresh)
;;; agent-shell-continue-fresh.el ends here
