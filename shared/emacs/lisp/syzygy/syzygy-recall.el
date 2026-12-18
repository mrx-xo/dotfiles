;;; syzygy-recall.el --- transcript history API for acp-mobile -*- lexical-binding: t; -*-

;;; Commentary:
;;
;; The phone half of transcript browsing and exact-session resume:
;; acp-mobile's History endpoints eval these JSON bridges over emacsclient.
;; Reads agent-recall's index — the same source as `agent-recall-browse' on
;; the desktop — and refuses agent-shell's normal session/new fallback when
;; an archived session cannot actually be restored.
;;
;; agent-recall is required lazily inside the entry point: this file
;; loads from the syzygy umbrella (agent-shell-config.el), where
;; top-level requires of session-only packages break batch mode.

;;; Code:

(require 'json)
(require 'cl-lib)
(require 'map)
(require 'seq)
(require 'subr-x)
(require 'syzygy-bridge)

(defvar agent-recall--index nil)
(defvar agent-recall-resume-restore-preferences)
(defvar agent-shell--state nil)
(declare-function agent-recall--index-ensure "agent-recall")
(declare-function agent-recall-session-label "agent-recall")
(declare-function agent-recall--read-working-directory "agent-recall" (file))
(declare-function agent-recall--agent-config-for-transcript "agent-recall" (file))
(declare-function agent-recall--find-session-buffer "agent-recall" (session-id))
(declare-function agent-recall--display-buffer "agent-recall" (buffer))
(declare-function agent-recall--start-resume "agent-recall"
                  (session-id &optional transcript-file))
(declare-function agent-recall-catalogue-get "agent-recall" (session-id))
(declare-function agent-recall-catalogue-put "agent-recall" (session-id &rest args))
(declare-function agent-recall-catalogue-remove "agent-recall" (session-id))
(declare-function agent-recall-catalogue-tags "agent-recall")
(declare-function agent-shell-subscribe-to "agent-shell"
                  (&rest args))
(declare-function agent-shell-unsubscribe "agent-shell"
                  (&rest args))

(defvar syzygy-recall--agent-cache (make-hash-table :test 'equal)
  "FILE -> agent name (\"Claude\", \"Codex\", ...) from the transcript header.
Transcripts are append-only, so a header parsed once never changes.")

(defun syzygy-recall-sidecar-label-put (labels session-id label)
  "Record LABEL for SESSION-ID in sidecar hash LABELS.
An empty string is an intentional clear tombstone: it must remain present so
the phone can override an older durable agent-recall label immediately."
  (puthash session-id
           (if (and label (not (string-empty-p label))) label "")
           labels))

(defvar syzygy-recall-resume-timeout 45
  "Seconds of agent silence before a transcript resume is abandoned.
This is a stall watchdog, not a wall clock: every incoming ACP message
(agent-shell stamps `:last-activity-time' on each one) restarts it.  A full
replay of a 49MB Codex rollout took 76s with gaps of up to 12s between
messages, so a flat deadline killed healthy resumes; silence this long means
the agent is gone.  `syzygy-recall-resume-hard-timeout' still caps the total.")

(defvar syzygy-recall-resume-hard-timeout 600
  "Absolute cap in seconds on one transcript resume, however busy the agent.")

(defvar syzygy-recall-resume-result-retention 60
  "Seconds to retain a completed resume result for status polling.")

(defvar syzygy-recall--resume-operations (make-hash-table :test 'equal)
  "Opaque operation token to pending or recently completed resume state.")

(defvar syzygy-recall--resume-sequence 0)
(defvar syzygy-recall--starting-session-id nil)
(defvar syzygy-recall--started-buffer nil)

(defvar major-pane-launch-ejected)
(defvar major-pane-prompt-label-on-start)
(declare-function major-pane-set-buffer-label "major-pane" (buffer label))
(defvar syzygy-recall--starting-entry nil)
(defvar syzygy-recall--independent-operation nil)
(defvar-local syzygy-recall--entry-ready nil)
(defvar-local syzygy-recall--entry-subscription nil)

(defun syzygy-recall--watch-entry (buffer)
  "Watch BUFFER's full initialization for an explicit workspace resume."
  (with-current-buffer buffer
    (unless syzygy-recall--entry-subscription
      (setq syzygy-recall--entry-ready nil
            syzygy-recall--entry-subscription
            (agent-shell-subscribe-to
             :shell-buffer buffer
             :on-event
             (lambda (event)
               (when (buffer-live-p buffer)
                 (with-current-buffer buffer
                   (pcase (map-elt event :event)
                     ('init-finished (setq syzygy-recall--entry-ready t))
                     ('error
                      (setq syzygy-recall--strict-resume-failure
                            (or (map-nested-elt event '(:data :message))
                                "Agent initialization failed"))))))))))))

(defvar-local syzygy-recall--strict-resume-session-id nil
  "Archived session ID this buffer must resume without fallback.")

(defvar-local syzygy-recall--strict-resume-failure nil
  "Failure recorded when agent-shell tries to fall back to session/new.")

(defun syzygy-recall--agent (file)
  "Return the agent name from FILE's transcript header, or \"?\"."
  (or (gethash file syzygy-recall--agent-cache)
      (puthash file
               (with-temp-buffer
                 (insert-file-contents file nil 0 200)
                 (goto-char (point-min))
                 (if (re-search-forward "^\\*\\*Agent:\\*\\* \\(.+\\)$" nil t)
                     (match-string 1)
                   "?"))
               syzygy-recall--agent-cache)))

(defun syzygy-recall--resume-readiness (file entry)
  "Return (RESUMABLE . REASON) for transcript FILE and index ENTRY."
  (let ((session-id (plist-get entry :session-id)))
    (cond
     ((not (file-regular-p file))
      (cons nil "Transcript file is no longer available."))
     ((not (and (stringp session-id) (not (string-empty-p session-id))))
      (cons nil "No session ID was recorded."))
     ((and (fboundp 'agent-recall--find-session-buffer)
           (agent-recall--find-session-buffer session-id))
      (cons t ""))
     ((not (agent-recall--read-working-directory file))
      (cons nil "The recorded working directory is unavailable."))
     ((not (condition-case nil
               (agent-recall--agent-config-for-transcript file)
             (error nil)))
      (cons nil "No matching agent config is available."))
     (t (cons t "")))))

(defun syzygy-recall--buffer-from-display-result (result)
  "Return a live buffer represented by display RESULT, or nil."
  (let ((buffer (cond
                 ((bufferp result) result)
                 ((windowp result) (window-buffer result)))))
    (and (buffer-live-p buffer) buffer)))

(defun syzygy-recall--buffer-session-id (buffer &optional fallback)
  "Return BUFFER's live ACP session ID, or optional FALLBACK."
  (or (and (buffer-live-p buffer)
           (with-current-buffer buffer
             (and (boundp 'agent-shell--state)
                  agent-shell--state
                  (condition-case nil
                      (map-nested-elt agent-shell--state '(:session :id))
                    (error nil)))))
      fallback))

(defun syzygy-recall--buffer-resume-capable-p (buffer)
  "Return non-nil when BUFFER's agent advertised load or resume support."
  (and (buffer-live-p buffer)
       (with-current-buffer buffer
         (and (boundp 'agent-shell--state)
              agent-shell--state
              (or (map-elt agent-shell--state :supports-session-load)
                  (map-elt agent-shell--state :supports-session-resume))))))

(defun syzygy-recall--buffer-resume-failure (buffer)
  "Return BUFFER's strict resume failure, or nil."
  (and (buffer-live-p buffer)
       (buffer-local-value 'syzygy-recall--strict-resume-failure buffer)))

(defun syzygy-recall--arm-buffer (buffer session-id)
  "Require BUFFER to restore SESSION-ID without creating a new session."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq-local syzygy-recall--strict-resume-session-id session-id)
      (setq-local syzygy-recall--strict-resume-failure nil))))

(defun syzygy-recall--arm-strict-resume (&rest args)
  "Arm agent-shell's ARGS shell buffer during a Syzygy resume start.
This advice runs before `agent-shell--handle', while the resume request's
dynamic context is still available and before ACP bootstrapping can fall back."
  (when syzygy-recall--starting-session-id
    (when-let ((buffer (plist-get args :shell-buffer)))
      (setq syzygy-recall--started-buffer buffer)
      (syzygy-recall--arm-buffer buffer
                                 syzygy-recall--starting-session-id)
      (when syzygy-recall--starting-entry
        (syzygy-recall--watch-entry buffer)))))

(defun syzygy-recall--guard-new-session (original &rest args)
  "Call ORIGINAL with ARGS unless this is a strict transcript resume.
agent-shell normally recovers from unsupported or failed restore requests by
issuing `session/new'.  Mobile History promises to resume the exact archived
conversation, so record a terminal failure before that request is sent."
  (let* ((argument-buffer (plist-get args :shell-buffer))
         (state-buffer (and (boundp 'agent-shell--state)
                            agent-shell--state
                            (map-elt agent-shell--state :buffer)))
         (buffer (cond
                  ((buffer-live-p argument-buffer) argument-buffer)
                  ((buffer-live-p state-buffer) state-buffer)
                  ((derived-mode-p 'agent-shell-mode) (current-buffer))))
         (strict-id (and (buffer-live-p buffer)
                         (buffer-local-value
                          'syzygy-recall--strict-resume-session-id buffer))))
    (if (not strict-id)
        (apply original args)
      (with-current-buffer buffer
        (setq syzygy-recall--strict-resume-failure
              (if (syzygy-recall--buffer-resume-capable-p buffer)
                  "The recorded session could not be restored."
                "The agent does not support session resume.")))
      ;; A timed-out external attempt has no fast timer anymore.  Its single
      ;; lifecycle subscription can be retired now that fallback was blocked.
      (syzygy-recall--settle-external-monitors-for-buffer buffer)
      nil)))

(defun syzygy-recall--clear-strict-resume (buffer session-id &optional except-token)
  "Clear SESSION-ID's strict resume state from BUFFER."
  (when (and (buffer-live-p buffer)
             (not (let (other)
                    (maphash (lambda (token operation)
                               (when (and (not (equal token except-token))
                                          (eq (plist-get operation :buffer) buffer)
                                          (equal (plist-get operation :session-id) session-id)
                                          (or (not (plist-get operation :result))
                                              (plist-get operation :monitor-external)))
                                 (setq other t)))
                             syzygy-recall--resume-operations)
                    other))
             (equal (buffer-local-value
                     'syzygy-recall--strict-resume-session-id buffer)
                    session-id))
    (with-current-buffer buffer
      (when syzygy-recall--entry-subscription
        (agent-shell-unsubscribe :subscription syzygy-recall--entry-subscription)
        (setq syzygy-recall--entry-subscription nil))
      (setq syzygy-recall--strict-resume-session-id nil
            syzygy-recall--strict-resume-failure nil))))

(defun syzygy-recall--activity-time (buffer)
  "Return BUFFER's last ACP activity as a float, or nil when unknown."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when-let* ((state (and (boundp 'agent-shell--state) agent-shell--state))
                  (time (condition-case nil
                            (map-elt state :last-activity-time)
                          (error nil))))
        (float-time time)))))

(defun syzygy-recall--shutdown-buffer-agent (buffer)
  "Stop the ACP agent behind BUFFER, whether or not agent-shell finished setup.
agent-shell's own `kill-buffer-hook' cleanup only exists once the shell
finished initializing; a resume abandoned mid-bootstrap left the
acp-multiplex and agent processes running with no buffer to own them."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when-let* ((state (and (boundp 'agent-shell--state) agent-shell--state))
                  (client (condition-case nil (map-elt state :client) (error nil))))
        (when (fboundp 'acp-shutdown)
          (condition-case nil (acp-shutdown :client client) (error nil)))
        (let ((process (condition-case nil (map-elt client :process) (error nil))))
          (when (process-live-p process)
            (delete-process process)))))))

(defun syzygy-recall--kill-failed-resume (buffer)
  "Kill BUFFER without prompting after a failed mobile resume.
The agent process goes first so nothing outlives the buffer."
  (when (buffer-live-p buffer)
    (syzygy-recall--shutdown-buffer-agent buffer)
    (with-current-buffer buffer
      (let ((kill-buffer-query-functions nil))
        (kill-buffer buffer)))))

(defun syzygy-recall--resume-token ()
  "Return a new opaque token for a resume operation."
  (setq syzygy-recall--resume-sequence
        (1+ syzygy-recall--resume-sequence))
  (substring
   (secure-hash 'sha256
                (format "%s:%s:%s:%s"
                        (emacs-pid) syzygy-recall--resume-sequence
                        (float-time) (random most-positive-fixnum)))
   0 32))

(defun syzygy-recall--ready-result (buffer session-id existing)
  "Return a ready JSON alist for BUFFER and SESSION-ID.
EXISTING records whether the operation reused a pre-existing buffer."
  `((ok . t)
    (status . "ready")
    (bufferName . ,(syzygy-bridge-session-name buffer))
    (sessionId . ,session-id)
    (existing . ,(if existing t :false))))

(defun syzygy-recall--failed-result (message)
  "Return a failed JSON alist with MESSAGE."
  `((ok . :false)
    (status . "failed")
    (error . ,message)))

(defun syzygy-recall--pending-result (token operation)
  "Return a pending JSON alist for TOKEN and OPERATION."
  (let ((buffer (plist-get operation :buffer)))
    `((ok . t)
      (status . "pending")
      (operation . ,token)
      (bufferName . ,(syzygy-bridge-session-name buffer))
      (sessionId . ,(plist-get operation :session-id))
      (existing . ,(if (plist-get operation :existing) t :false)))))

(defun syzygy-recall--pending-operation (buffer session-id)
  "Return BUFFER's active or externally monitored SESSION-ID operation."
  (let (found)
    (maphash
     (lambda (token operation)
       (when (and (not found)
                  (eq (plist-get operation :buffer) buffer)
                  (equal (plist-get operation :session-id) session-id)
                  (or (not (plist-get operation :result))
                      (plist-get operation :monitor-external)))
         (setq found (cons token operation))))
     syzygy-recall--resume-operations)
    found))

(defun syzygy-recall--cancel-operation-timer (operation)
  "Cancel OPERATION's polling timer and return the updated plist."
  (when-let ((timer (plist-get operation :timer)))
    (when (timerp timer)
      (cancel-timer timer)))
  (plist-put operation :timer nil))

(defun syzygy-recall--unsubscribe-operation (operation)
  "Remove OPERATION's agent-shell lifecycle subscription and return it."
  (let ((buffer (plist-get operation :buffer))
        (subscription (plist-get operation :lifecycle-subscription)))
    (when (and subscription
               (buffer-live-p buffer)
               (fboundp 'agent-shell-unsubscribe))
      (with-current-buffer buffer
        (condition-case nil
            (agent-shell-unsubscribe :subscription subscription)
          (error nil))))
    (plist-put operation :lifecycle-subscription nil)))

(defun syzygy-recall--install-external-lifecycle (token operation)
  "Install one agent-shell lifecycle subscription for TOKEN's OPERATION."
  (unless (plist-get operation :lifecycle-subscription)
    (let ((buffer (plist-get operation :buffer)))
      (when (and (buffer-live-p buffer)
                 (fboundp 'agent-shell-subscribe-to))
        (setq operation
              (plist-put
               operation :lifecycle-subscription
               (agent-shell-subscribe-to
                :shell-buffer buffer
                :on-event
                (lambda (event)
                  (syzygy-recall--external-lifecycle-event token event))))))))
  operation)

(defun syzygy-recall--forget-operation (token)
  "Forget completed resume operation TOKEN."
  (remhash token syzygy-recall--resume-operations))

(defun syzygy-recall--finish-operation (token operation result
                                              &optional monitor-external)
  "Finish TOKEN's OPERATION with RESULT.
When MONITOR-EXTERNAL is non-nil, retain the strict guard and timer until the
pre-existing buffer eventually settles; Syzygy never kills that buffer."
  (let* ((buffer (plist-get operation :buffer))
         (session-id (plist-get operation :session-id))
         (owned (plist-get operation :owned)))
    (setq operation (plist-put operation :result result))
    (setq operation (plist-put operation :monitor-external monitor-external))
    (setq operation (syzygy-recall--cancel-operation-timer operation))
    (if monitor-external
        (setq operation
              (syzygy-recall--install-external-lifecycle token operation))
      (setq operation (syzygy-recall--unsubscribe-operation operation))
      (syzygy-recall--clear-strict-resume buffer session-id token)
      (when (and owned (not (eq (alist-get 'ok result) t)))
        (syzygy-recall--kill-failed-resume buffer))
      (run-at-time syzygy-recall-resume-result-retention nil
                   #'syzygy-recall--forget-operation token))
    (let ((on-finish (plist-get operation :on-finish)))
      (setq operation (plist-put operation :on-finish nil))
      (puthash token operation syzygy-recall--resume-operations)
      (when on-finish (funcall on-finish result)))
    result))

(defun syzygy-recall--release-external-monitor (token operation)
  "Release TOKEN's strict external OPERATION monitor without killing its buffer."
  (let ((buffer (plist-get operation :buffer))
        (session-id (plist-get operation :session-id)))
    (setq operation (syzygy-recall--cancel-operation-timer operation))
    (setq operation (syzygy-recall--unsubscribe-operation operation))
    (syzygy-recall--clear-strict-resume buffer session-id token)
    (setq operation (plist-put operation :monitor-external nil))
    (puthash token operation syzygy-recall--resume-operations)
    (run-at-time syzygy-recall-resume-result-retention nil
                 #'syzygy-recall--forget-operation token)
    (plist-get operation :result)))

(defun syzygy-recall--advance-external-monitor (token operation)
  "Release TOKEN's strict guard after an external OPERATION settles."
  (let* ((buffer (plist-get operation :buffer))
         (active-id (syzygy-recall--buffer-session-id buffer)))
    (when (or (not (buffer-live-p buffer))
              active-id
              (syzygy-recall--buffer-resume-failure buffer))
      (syzygy-recall--release-external-monitor token operation))
    (plist-get operation :result)))

(defun syzygy-recall--external-lifecycle-event (token event)
  "Settle external operation TOKEN for agent-shell lifecycle EVENT."
  (when-let ((operation (gethash token syzygy-recall--resume-operations)))
    (when (plist-get operation :monitor-external)
      (pcase (map-elt event :event)
        ('init-session
         (syzygy-recall--advance-external-monitor token operation))
        ('clean-up
         (syzygy-recall--release-external-monitor token operation))))))

(defun syzygy-recall--settle-external-monitors-for-buffer (buffer)
  "Settle timed-out external operations guarded in BUFFER."
  (let (matches)
    (maphash
     (lambda (token operation)
       (when (and (eq (plist-get operation :buffer) buffer)
                  (plist-get operation :monitor-external))
         (push (cons token operation) matches)))
     syzygy-recall--resume-operations)
    (dolist (match matches)
      (syzygy-recall--advance-external-monitor (car match) (cdr match)))))

(defun syzygy-recall--advance-operation (token)
  "Advance resume operation TOKEN without blocking Emacs's command loop."
  (when-let ((operation (gethash token syzygy-recall--resume-operations)))
    (if (plist-get operation :result)
        (if (plist-get operation :monitor-external)
            (syzygy-recall--advance-external-monitor token operation)
          (plist-get operation :result))
      (let* ((buffer (plist-get operation :buffer))
             (session-id (plist-get operation :session-id))
             (active-id (syzygy-recall--buffer-session-id buffer))
             (failure (syzygy-recall--buffer-resume-failure buffer))
             (activity (syzygy-recall--activity-time buffer)))
        ;; Any ACP traffic since the last tick restarts the stall clock.
        (when (and activity (not (equal activity (plist-get operation :activity))))
          (setq operation (plist-put operation :activity activity))
          (setq operation (plist-put operation :stall-deadline
                                     (+ (float-time) syzygy-recall-resume-timeout)))
          (puthash token operation syzygy-recall--resume-operations))
        (cond
         ((not (buffer-live-p buffer))
          (syzygy-recall--finish-operation
           token operation
           (syzygy-recall--failed-result
            "The agent session closed before it could resume.")))
         (failure
          (syzygy-recall--finish-operation
           token operation (syzygy-recall--failed-result failure)))
         ((and active-id
               (or (not (equal active-id session-id))
                   (not (syzygy-recall--buffer-resume-capable-p buffer))
                   (and (plist-get operation :agent)
                        (not (syzygy-recall--entry-agent-p
                              buffer (plist-get operation :agent))))))
          (syzygy-recall--finish-operation
           token operation (syzygy-recall--failed-result "The saved agent/session did not resume.")))
         ((and active-id
               (or (not (plist-get operation :require-ready))
                   (and (buffer-local-value 'syzygy-recall--entry-ready buffer)
                        (syzygy-recall--entry-initialized-p buffer))))
          (syzygy-recall--finish-operation
           token operation (syzygy-recall--ready-result
                            buffer session-id (plist-get operation :existing))))
         ((>= (float-time) (plist-get operation :hard-deadline))
          (syzygy-recall--finish-operation
           token operation
           (syzygy-recall--failed-result
            (format "The recorded session did not finish resuming within %ss."
                    syzygy-recall-resume-hard-timeout))
           (not (plist-get operation :owned))))
         ((>= (float-time) (plist-get operation :stall-deadline))
          (syzygy-recall--finish-operation
           token operation
           (syzygy-recall--failed-result
            (format "The agent went silent for %ss while resuming the recorded session."
                    syzygy-recall-resume-timeout))
           (not (plist-get operation :owned))))
         (t (syzygy-recall--pending-result token operation)))))))

(defun syzygy-recall--operation-tick (token)
  "Timer callback that advances TOKEN and converts internal errors to failure."
  (condition-case err
      (syzygy-recall--advance-operation token)
    (error
     (when-let ((operation (gethash token syzygy-recall--resume-operations)))
       (syzygy-recall--finish-operation
        token operation
        (syzygy-recall--failed-result (error-message-string err)))))))

(defun syzygy-recall--register-operation (buffer session-id owned existing)
  "Register BUFFER restoring SESSION-ID and return a pending result.
OWNED means this request created BUFFER.  EXISTING means it attached to one."
  (if-let ((pending (and (not syzygy-recall--independent-operation)
                        (syzygy-recall--pending-operation buffer session-id))))
      (or (plist-get (cdr pending) :result)
          (syzygy-recall--pending-result (car pending) (cdr pending)))
    (unless (equal (buffer-local-value 'syzygy-recall--strict-resume-session-id buffer) session-id)
      (syzygy-recall--arm-buffer buffer session-id))
    (let* ((token (syzygy-recall--resume-token))
           (operation (list :buffer buffer
                            :session-id session-id
                            :owned owned
                            :existing existing
                            :activity (syzygy-recall--activity-time buffer)
                            :stall-deadline (+ (float-time)
                                               syzygy-recall-resume-timeout)
                            :hard-deadline (+ (float-time)
                                              syzygy-recall-resume-hard-timeout))))
      (puthash token operation syzygy-recall--resume-operations)
      (let ((timer (run-at-time 0.1 0.1
                                #'syzygy-recall--operation-tick token)))
        (setq operation (plist-put operation :timer timer))
        (puthash token operation syzygy-recall--resume-operations))
      (syzygy-recall--pending-result token operation))))

(defun syzygy-recall--resume (file)
  "Resume indexed transcript FILE and return its JSON-ready result alist."
  (agent-recall--index-ensure)
  (let ((entry (and (stringp file) (gethash file agent-recall--index))))
    (unless entry
      (error "Transcript is not present in the agent-recall index."))
    (pcase-let ((`(,resumable . ,reason)
                 (syzygy-recall--resume-readiness file entry)))
      (unless resumable (error "%s" reason)))
    (let* ((session-id (plist-get entry :session-id))
           (existing (agent-recall--find-session-buffer session-id))
           (active-id (syzygy-recall--buffer-session-id existing)))
      (cond
       ((and existing (equal active-id session-id))
        (agent-recall--display-buffer existing)
        (syzygy-recall--ready-result existing session-id t))
       ((and existing active-id)
        (error "The recorded session could not be restored."))
       (existing
        (agent-recall--display-buffer existing)
        (syzygy-recall--register-operation existing session-id nil t))
       (t
        (let* ((restore-setting
                (and (boundp 'agent-recall-resume-restore-preferences)
                     agent-recall-resume-restore-preferences))
               (agent-recall-resume-restore-preferences
                (if (eq restore-setting 'ask) t restore-setting))
               (syzygy-recall--starting-session-id session-id)
               (syzygy-recall--started-buffer nil)
               display-result)
          (condition-case err
              (setq display-result
                    (agent-recall--start-resume session-id file))
            ((error quit)
             (when (buffer-live-p syzygy-recall--started-buffer)
               (syzygy-recall--clear-strict-resume
                syzygy-recall--started-buffer session-id)
               (syzygy-recall--kill-failed-resume
                syzygy-recall--started-buffer))
             (signal (car err) (cdr err))))
          (let* ((buffer (or syzygy-recall--started-buffer
                             (syzygy-recall--buffer-from-display-result
                              display-result)
                             (agent-recall--find-session-buffer session-id)))
                 (started-id (syzygy-recall--buffer-session-id buffer)))
            (unless (buffer-live-p buffer)
              (error "The agent session started without a discoverable buffer."))
            ;; Defense in depth for alternative agent-recall display paths;
            ;; the pre-handle advice normally arms this before ACP starts.
            (syzygy-recall--arm-buffer buffer session-id)
            (cond
             ((equal started-id session-id)
              (syzygy-recall--clear-strict-resume buffer session-id)
              (syzygy-recall--ready-result buffer session-id nil))
             (started-id
              (syzygy-recall--clear-strict-resume buffer session-id)
              (syzygy-recall--kill-failed-resume buffer)
              (error "The recorded session could not be restored."))
             (t
              (syzygy-recall--register-operation
               buffer session-id t nil))))))))))

(defun syzygy-recall--entry-agent-p (buffer agent)
  "Whether BUFFER belongs to AGENT, accepting string or symbol identifiers."
  (and (buffer-live-p buffer)
       (equal (format "%s" agent)
              (format "%s" (map-nested-elt
                             (buffer-local-value 'agent-shell--state buffer)
                             '(:agent-config :identifier))))))

(defun syzygy-recall--entry-initialized-p (buffer)
  "Whether BUFFER has a live client and completed agent-shell's init pipeline.
This also recognizes sessions established before this module was loaded."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (let* ((state agent-shell--state)
             (process (map-nested-elt state '(:client :process))))
        (and (processp process) (process-live-p process)
             (map-elt state :initialized)
             (map-nested-elt state '(:session :id))
             (or (not (map-elt state :needs-authentication)) (map-elt state :authenticated))
             (cl-every
              (lambda (pair)
                (let ((fn (map-nested-elt state (list :agent-config (car pair)))))
                  (or (null fn) (not (funcall fn)) (map-elt state (cdr pair)))))
              '((:default-model-id . :set-model) (:default-session-mode-id . :set-session-mode)))
             (not (cl-some (lambda (request)
                             (member (map-elt request :method)
                                     '("initialize" "authenticate" "session/new" "session/load"
                                       "session/resume" "session/fork" "session/set_model" "session/set_mode")))
                           (map-elt state :active-requests))))))))

(defun syzygy-recall-resume-entry (entry on-finish)
  "Resume explicit workspace ENTRY and deliver its verified result to ON-FINISH.
Return a ready or pending result.  Pending results carry an operation token
for cancellation.  Never display a window or consult a transcript index to
infer identity.  Only buffers created by this operation are owned by it."
  (require 'agent-shell-bookmark)
  (let* ((sid (plist-get entry :session-id)) (agent (plist-get entry :agent))
         (cwd (plist-get entry :cwd))
         (existing
          (cl-find-if
           (lambda (b)
             (and (local-variable-p 'agent-shell--state b)
                  (syzygy-recall--entry-agent-p b agent)
                  (or (equal (syzygy-recall--buffer-session-id b) sid)
                      (equal (map-elt (buffer-local-value 'agent-shell--state b)
                                      :resume-session-id) sid))))
           (buffer-list))))
    (unless (and agent (stringp sid) (not (string-empty-p sid))
                 (stringp cwd) (or existing (and (file-directory-p cwd) (not (file-remote-p cwd)))))
      (error "Saved conversation has no valid provider, session or local directory"))
    (if (and existing (equal (syzygy-recall--buffer-session-id existing) sid)
             (syzygy-recall--entry-initialized-p existing)
             (not (syzygy-recall--pending-operation existing sid)))
        (let ((result (syzygy-recall--ready-result existing sid t)))
          (funcall on-finish result)
          result)
      (let* ((syzygy-recall--starting-session-id sid)
             (syzygy-recall--starting-entry entry)
             (syzygy-recall--independent-operation (and existing t))
             (agent-recall-resume-restore-preferences
              (if (eq (bound-and-true-p agent-recall-resume-restore-preferences) 'ask)
                  t (bound-and-true-p agent-recall-resume-restore-preferences)))
             (syzygy-recall--started-buffer nil)
             (buffer existing))
        (condition-case err
            (progn
              (unless buffer
                (let ((major-pane-launch-ejected t)
                      (major-pane-prompt-label-on-start nil))
                  (setq buffer (agent-shell-bookmark--resume sid cwd agent t))))
              (unless (buffer-live-p buffer) (error "Resume returned no live buffer"))
              (syzygy-recall--watch-entry buffer)
              (let* ((result (syzygy-recall--register-operation buffer sid (not existing) (and existing t)))
                     (token (alist-get 'operation result))
                     (operation (gethash token syzygy-recall--resume-operations)))
                (unless operation (error "Resume operation unavailable"))
                (let ((previous (plist-get operation :on-finish)))
                  (setq operation (plist-put operation :on-finish
                                            (if previous
                                                (lambda (r) (funcall previous r) (funcall on-finish r))
                                              on-finish))))
                (setq operation (plist-put operation :agent agent))
                (setq operation (plist-put operation :require-ready t))
                (puthash token operation syzygy-recall--resume-operations)
                result))
          ((error quit)
           (when (and (not existing) (buffer-live-p syzygy-recall--started-buffer))
             (syzygy-recall--clear-strict-resume syzygy-recall--started-buffer sid)
             (syzygy-recall--kill-failed-resume syzygy-recall--started-buffer))
           (signal (car err) (cdr err))))))))

(defun syzygy-recall-cancel-resume (token)
  "Cancel pending operation TOKEN, preserving any pre-existing buffer."
  (when-let ((operation (gethash token syzygy-recall--resume-operations)))
    (unless (plist-get operation :result)
      (syzygy-recall--finish-operation
       token operation (syzygy-recall--failed-result "Resume cancelled")
       (not (plist-get operation :owned))))))

(defun syzygy-recall-resume-json (file-base64)
  "Resume the indexed transcript named by base64 FILE-BASE64.
Return a base64-wrapped JSON result for acp-mobile.  Errors are returned as
structured JSON so the phone can keep the transcript open and explain why."
  (require 'agent-recall)
  (syzygy-bridge-encode-json
   (condition-case err
       (let ((file (decode-coding-string
                    (base64-decode-string file-base64) 'utf-8)))
         (syzygy-recall--resume file))
     ((error quit)
      `((ok . :false)
        (status . "failed")
        (error . ,(error-message-string err)))))))

(defun syzygy-recall-resume-status-json (operation-base64)
  "Return base64-wrapped JSON status for OPERATION-BASE64."
  (syzygy-bridge-encode-json
   (condition-case err
       (let* ((token (decode-coding-string
                      (base64-decode-string operation-base64) 'utf-8))
              (operation (gethash token syzygy-recall--resume-operations)))
         (unless operation
           (error "Resume operation is no longer available."))
         (syzygy-recall--advance-operation token))
     ((error quit)
      (syzygy-recall--failed-result (error-message-string err))))))

(defun syzygy-recall-transcripts-json (&optional limit)
  "Return the newest LIMIT transcripts as base64-wrapped JSON.
LIMIT defaults to 100; zero returns every indexed transcript.
Each element: file, project, timestamp, agent, preview, sessionId, label,
resumable, resumeReason.
Base64 because emacsclient octal-escapes non-ASCII in printed strings
(\\342\\200\\231 for a curly quote) — ASCII armor sidesteps that."
  (require 'agent-recall)
  (agent-recall--index-ensure)
  (let ((entries '()))
    (maphash (lambda (file e)
               (when (file-exists-p file)
                 (push (cons file e) entries)))
             agent-recall--index)
    (setq entries
          (sort entries
                (lambda (a b)
                  (string> (or (plist-get (cdr a) :timestamp) "")
                           (or (plist-get (cdr b) :timestamp) "")))))
    (unless (and limit (zerop limit))
      (setq entries (seq-take entries (or limit 100))))
    (syzygy-bridge-encode-json
     (vconcat
      (mapcar (lambda (fe)
                (let* ((file (car fe))
                       (e (cdr fe))
                       (session-id (or (plist-get e :session-id) ""))
                       (readiness (syzygy-recall--resume-readiness file e))
                       (catalogue (and (syzygy-recall--catalogue-available-p)
                                       (not (string-empty-p session-id))
                                       (agent-recall-catalogue-get session-id))))
                  `((file . ,file)
                    (project . ,(or (plist-get e :project) ""))
                    (timestamp . ,(or (plist-get e :timestamp) ""))
                    (agent . ,(syzygy-recall--agent file))
                    (preview . ,(or (plist-get e :preview) ""))
                    (sessionId . ,session-id)
                    (label . ,(or (agent-recall-session-label session-id) ""))
                    (resumable . ,(if (car readiness) t :false))
                    (resumeReason . ,(cdr readiness))
                    (catalogued . ,(or (alist-get 'catalogued catalogue) ""))
                    (note . ,(or (alist-get 'note catalogue) ""))
                    (tags . ,(vconcat (alist-get 'tags catalogue))))))
              entries)))))

;;;; Catalogue bridges
;;
;; Catalogue = keep a chat on purpose, durably, with a note and tags.  The
;; store is agent-recall's sidecar metadata; these bridges only translate
;; base64 in / base64 JSON out for acp-mobile's /api/catalogue.  A session
;; the index has never seen yields nil, which the Go side maps to 404.

(defun syzygy-recall--session-known-p (session-id)
  "Return non-nil when some indexed transcript carries SESSION-ID."
  (agent-recall--index-ensure)
  (and (stringp session-id)
       (not (string-empty-p session-id))
       (catch 'found
         (maphash (lambda (_file entry)
                    (when (equal (plist-get entry :session-id) session-id)
                      (throw 'found t)))
                  agent-recall--index)
         nil)))

(defun syzygy-recall--catalogue-available-p ()
  "Return non-nil when this machine's agent-recall has the catalogue API.
A stock agent-recall that predates the catalogue lacks all four
functions; History must still list, open and resume there."
  (fboundp 'agent-recall-catalogue-get))

(defun syzygy-recall--require-catalogue ()
  "Signal a `user-error' when this machine has no catalogue."
  (unless (syzygy-recall--catalogue-available-p)
    (user-error "Catalogue is not available on this machine")))

(defun syzygy-recall--catalogue-result (session-id)
  "Return the JSON-ready catalogue state of SESSION-ID.
Without a catalogue every session reads as not catalogued."
  (let* ((available (syzygy-recall--catalogue-available-p))
         (entry (and available (agent-recall-catalogue-get session-id))))
    `((sessionId . ,session-id)
      (catalogued . ,(or (alist-get 'catalogued entry) ""))
      (note . ,(or (alist-get 'note entry) ""))
      (tags . ,(vconcat (alist-get 'tags entry)))
      (allTags . ,(vconcat (and available (agent-recall-catalogue-tags)))))))

(defun syzygy-recall-catalogue-get-json (session-base64)
  "Return the catalogue state of the session named by SESSION-BASE64.
Base64 JSON with sessionId, catalogued, note, tags and allTags, or nil for
an unknown session.  Read-only: the phone asks before drawing its chat
menu entry, so a chat that was never saved must not gain an entry."
  (require 'agent-recall)
  (let ((session-id (syzygy-bridge-decode-base64 session-base64)))
    (when (syzygy-recall--session-known-p session-id)
      (syzygy-bridge-encode-json
       (syzygy-recall--catalogue-result session-id)))))

(defun syzygy-recall-catalogue-json (session-base64 &optional note-base64 tags-base64)
  "Catalogue the session named by SESSION-BASE64 with a note and tags.
NOTE-BASE64 is the note text; TAGS-BASE64 is a JSON array of tag strings.
Return the new state as base64 JSON, or nil for an unknown session."
  (require 'agent-recall)
  (let ((session-id (syzygy-bridge-decode-base64 session-base64)))
    (when (syzygy-recall--session-known-p session-id)
      (let ((note (syzygy-bridge-decode-base64 note-base64))
            (tags (when-let ((json (syzygy-bridge-decode-base64 tags-base64)))
                    (append (json-parse-string json :array-type 'array) nil))))
        (syzygy-recall--require-catalogue)
        (agent-recall-catalogue-put session-id :note note :tags tags)
        (syzygy-bridge-encode-json
         (syzygy-recall--catalogue-result session-id))))))

(defun syzygy-recall-uncatalogue-json (session-base64)
  "Uncatalogue the session named by SESSION-BASE64.
Return the new state as base64 JSON, or nil for an unknown session."
  (require 'agent-recall)
  (let ((session-id (syzygy-bridge-decode-base64 session-base64)))
    (when (syzygy-recall--session-known-p session-id)
      (syzygy-recall--require-catalogue)
      (agent-recall-catalogue-remove session-id)
      (syzygy-bridge-encode-json
       (syzygy-recall--catalogue-result session-id)))))

;;;; Phone pins
;;
;; Pin = an ordering hint that dies with the chat.  The phone's pins live
;; here, in the daemon, as buffer names, so a page reload sees the same
;; set and a killed chat drops out on its own.  Nothing is persisted and
;; nothing is shared with the Mac's major-pane anchoring.

(defvar syzygy-orrery--pins nil
  "Buffer names the phone has pinned, most recent first.")

(defun syzygy-orrery-pins ()
  "Return the live pinned buffer names, dropping killed buffers."
  (setq syzygy-orrery--pins
        (delete-dups
         (delq nil (mapcar (lambda (name)
                            (syzygy-bridge-session-name
                             (syzygy-bridge-session-buffer name)))
                          syzygy-orrery--pins)))))

(defun syzygy-orrery-pin-json (&optional name-base64 action)
  "Pin, unpin, or toggle the buffer named by NAME-BASE64 for the Orrery.
ACTION is \"pin\", \"unpin\" or nil for toggle.  With no NAME-BASE64,
only report.  Return base64 JSON with bufferName, pinned and pins, or nil
when the named buffer is not live."
  (let* ((requested (syzygy-bridge-decode-base64 name-base64))
         (name (syzygy-bridge-session-name
                (syzygy-bridge-session-buffer requested))))
    (cond
     ((null requested)
      (syzygy-bridge-encode-json
       `((pins . ,(vconcat (syzygy-orrery-pins))))))
     ((null name) nil)
     (t
      (let* ((pins (syzygy-orrery-pins))
             (pin (pcase action
                    ("pin" t)
                    ("unpin" nil)
                    (_ (not (member name pins))))))
        (setq syzygy-orrery--pins
              (if pin
                  (cons name (remove name pins))
                (remove name pins)))
        (syzygy-bridge-encode-json
         `((bufferName . ,name)
           (pinned . ,(if pin t :false))
           (pins . ,(vconcat syzygy-orrery--pins)))))))))

;;;; Fork
;;
;; Fork = a new chat that shares this one's history and diverges from
;; here.  One dispatcher, `syzygy-fork--run', serves the desk command
;; `syzygy-fork' (which also shadows `agent-shell-fork', so evil's g F
;; and the manager land here) and the phone's `syzygy-fork-json'.
;;
;; Three cases, decided in this order:
;;
;; 1. No turns yet.  Nothing to share, so fork is a clone: same agent,
;;    model, mode and directory, no session/fork sent.  This also
;;    sidesteps codex-acp, which only writes a thread's rollout after
;;    the first turn and answers session/fork on an empty chat with
;;    "no rollout found".
;;
;; 2. The agent's strategy in `syzygy-fork-strategies':
;;    `native' (the default) hands agent-shell the source id and lets
;;    the new chat's own client send session/fork.  agent-shell 0.84.3+
;;    then resumes the forked id in that same process (xenodium/agent-shell
;;    d6ff761, 6c1462d, for #871 and claude-agent-acp#1110), which is
;;    what both shipped agents need:
;;    - claude-agent-acp 0.71+: the fork reply is the bare id (transcript
;;      forked on disk, no live session).  The follow-up resume makes
;;      it live and brings models and config options.
;;    - codex-acp 1.11 on Codex 0.158+: Codex holds an exclusive
;;      writer lock per open thread (~/.codex/thread-writer-locks), and
;;      codex-acp's post-fork thread/unsubscribe does not release it.
;;      The process that forked owns the fork, so the load has to
;;      happen in that same process.  A load from any other process
;;      fails with "thread <id> already has an active writer" until the
;;      forking process exits (verified by raw JSON-RPC, 2026-10-09).
;;      Same-process fork + load replays the parent history and stays
;;      subscribed, so the first prompt answers.
;;    `resume' is the pre-0.84.3 escape hatch: ask the source chat's
;;    client for the forked id, then start the new chat as a resume of
;;    it in a fresh process.  It still works for an agent whose fork
;;    is a disk-only copy, and it is exactly what breaks on Codex.
;;
;; 3. History but no session/fork advertised: refuse before sending.

(declare-function agent-shell--state "agent-shell")
;; cl-defun with &key: the byte compiler cannot check that arity, so t.
(declare-function agent-shell--start "agent-shell" t)
(declare-function agent-shell--send-request "agent-shell"
                  (&key state client request buffer on-success on-failure sync))
(declare-function agent-shell--resolve-path "agent-shell" (path))
(declare-function agent-shell--mcp-servers "agent-shell")
(declare-function agent-shell-cwd "agent-shell")
(declare-function agent-shell--current-shell "agent-shell")
(declare-function shell-maker-history "shell-maker")
(declare-function mr-x/agent-shell--display-new "agent-shell-config" (shell-buffer))
(declare-function acp-make-session-fork-request "acp"
                  (&key session-id cwd mcp-servers meta))
(declare-function mr-x/agent-shell--clone-config "agent-shell-config" (source))
(declare-function mr-x/agent-spawn--send-when-ready "agent-shell-config"
                  (buf task tries))

(defvar syzygy-fork-timeout 15
  "Seconds to wait for the agent's session/fork reply.
The agent answers in milliseconds; the cap only keeps a dead agent
from wedging the daemon inside a server eval.")

(defun syzygy-fork--chat-buffer (name)
  "Return NAME's live agent-shell buffer, including its startup name."
  (let ((buffer (syzygy-bridge-session-buffer name)))
    (and (buffer-live-p buffer)
         (eq (buffer-local-value 'major-mode buffer) 'agent-shell-mode)
         buffer)))

(defun syzygy-fork--supported-p (buffer)
  "Return non-nil when BUFFER's agent advertised session/fork."
  (and (map-elt (buffer-local-value 'agent-shell--state buffer)
                :supports-session-fork)
       t))

(defun syzygy-fork--session-id (buffer)
  "Return BUFFER's live ACP session id, or nil."
  (map-nested-elt (buffer-local-value 'agent-shell--state buffer)
                  '(:session :id)))

(defun syzygy-fork--request (source)
  "Ask SOURCE's agent to fork its live session; return the new session id.
Blocks for the reply, up to `syzygy-fork-timeout' seconds."
  (with-current-buffer source
    (let* ((state (agent-shell--state))
           (client (map-elt state :client))
           (request (acp-make-session-fork-request
                     :session-id (map-nested-elt state '(:session :id))
                     :cwd (agent-shell--resolve-path (agent-shell-cwd))
                     :mcp-servers (agent-shell--mcp-servers)
                     :meta (map-nested-elt state '(:agent-config :session-meta))))
           (outcome nil))
      (agent-shell--send-request
       :state state
       :client client
       :request request
       :buffer source
       :on-success (lambda (response)
                     (setq outcome (cons 'ok (map-elt response 'sessionId))))
       :on-failure (lambda (acp-error _raw)
                     (setq outcome (cons 'failed acp-error))))
      ;; agent-shell retires the request from :active-requests only when
      ;; a reply lands.  Abandoning the wait (timeout, desk-side C-g)
      ;; must not leave the source chat looking busy forever.
      (unwind-protect
          (let ((deadline (+ (float-time) syzygy-fork-timeout)))
            (while (and (null outcome) (< (float-time) deadline))
              (accept-process-output (map-elt client :process) 0.05)))
        (unless outcome
          (map-put! state :active-requests
                    (seq-remove (lambda (r) (equal r request))
                                (map-elt state :active-requests)))))
      (pcase outcome
        (`(ok . ,(and (pred stringp) id)) id)
        (`(ok . ,_) (error "Fork response missing sessionId"))
        (`(failed . ,acp-error)
         (error "Fork failed: %s" (or (map-nested-elt acp-error '(data details))
                                      (map-elt acp-error 'message)
                                      acp-error)))
        (_ (error "Fork timed out after %s seconds" syzygy-fork-timeout))))))

(defun syzygy-fork--start (source session-id)
  "Start a chat resuming SESSION-ID with SOURCE's agent, model and mode.
The new chat is not displayed: a server eval has no window worth
stealing, and the phone opens it by name."
  (let ((default-directory (buffer-local-value 'default-directory source)))
    (agent-shell--start :config (syzygy-fork--config source)
                        :session-id session-id
                        :new-session t
                        :no-focus t)))

(defun syzygy-fork--label-next (label)
  "Return LABEL with a fork suffix: \"x\" -> \"x fork\" -> \"x fork 2\" -> ..."
  (cond
   ((string-match "\\` *\\(.*?\\) fork \\([0-9]+\\)\\'" label)
    (format "%s fork %d" (match-string 1 label)
            (1+ (string-to-number (match-string 2 label)))))
   ((string-suffix-p " fork" label) (concat label " 2"))
   (t (concat label " fork"))))

(defun syzygy-fork--label (source new)
  "Carry SOURCE's pane label to NEW with a fork suffix, then sync it.
Forking a fork numbers the suffix rather than stacking \"fork fork\"."
  (when (and (boundp 'major-pane--labels) (hash-table-p major-pane--labels)
             (fboundp 'major-pane-set-buffer-label))
    (when-let ((label (gethash source major-pane--labels)))
      (major-pane-set-buffer-label new (syzygy-fork--label-next label))))
  (when (fboundp 'mr-x/agent-spawn--send-when-ready)
    (run-at-time 1 nil #'mr-x/agent-spawn--send-when-ready new "" 60)))

(defvar syzygy-fork-strategies
  '((codex . native)
    (claude-code . native))
  "How each agent forks a chat that has history.
Keys are agent config `:identifier' symbols.  `native' lets the new
chat's own client fork and then resume the fork in-process; `resume'
forks for the id through the source chat's client and starts the chat
as a resume of it.  Unlisted agents use `native'.  Needs agent-shell
0.84.3+, which resumes after a native fork; on an older agent-shell
`syzygy-fork--strategy' downgrades `native' to `resume'.  See the
section comment.")

(defvar syzygy-fork-native-min-agent-shell "0.84.3"
  "First agent-shell that resumes the forked session after a native fork.
Before it, `agent-shell--start' with `:fork-session-id' builds the chat
from the bare session/fork reply and stops: with claude-agent-acp that
chat has no live session, so every request after the fork fails with
\"Internal error\" (seen 2026-10-18 on agent-shell 0.78.2).")

(defvar agent-shell--version)

(defun syzygy-fork--native-resumes-p ()
  "Non-nil when the running agent-shell resumes after a native fork.
Trusts the strategy table when agent-shell is not loaded (unit tests)."
  (or (not (boundp 'agent-shell--version))
      (version<= syzygy-fork-native-min-agent-shell agent-shell--version)))

(defun syzygy-fork--strategy (source)
  "Return the fork strategy symbol for SOURCE's agent.
`native' from `syzygy-fork-strategies' becomes `resume' on an agent-shell
older than `syzygy-fork-native-min-agent-shell'."
  (let ((strategy (or (alist-get (map-nested-elt
                                  (buffer-local-value 'agent-shell--state source)
                                  '(:agent-config :identifier))
                                 syzygy-fork-strategies)
                      'native)))
    (if (and (eq strategy 'native) (not (syzygy-fork--native-resumes-p)))
        'resume
      strategy)))

(defun syzygy-fork--turns (source)
  "Return how many prompts SOURCE has sent, 0 when that cannot be read."
  (or (ignore-errors
        (with-current-buffer source
          (length (shell-maker-history))))
      0))

(defun syzygy-fork--config (source)
  "Return SOURCE's agent config pinned to its live model and mode."
  (if (fboundp 'mr-x/agent-shell--clone-config)
      (mr-x/agent-shell--clone-config source)
    (map-elt (buffer-local-value 'agent-shell--state source) :agent-config)))

(defun syzygy-fork--clone (source)
  "Start a fresh chat with SOURCE's agent, model, mode and directory."
  (let ((default-directory (buffer-local-value 'default-directory source)))
    (agent-shell--start :config (syzygy-fork--config source)
                        :new-session t
                        :no-focus t)))

(defun syzygy-fork--native (source)
  "Let agent-shell fork SOURCE's session and build the chat from the reply."
  (let ((default-directory (buffer-local-value 'default-directory source)))
    (agent-shell--start :config (syzygy-fork--config source)
                        :session-strategy 'new
                        :fork-session-id (syzygy-fork--session-id source)
                        :new-session t
                        :no-focus t)))

(defun syzygy-fork--run (source)
  "Fork SOURCE and return the new chat buffer.
See the section comment for the three cases."
  (unless (syzygy-fork--session-id source)
    (error "No active session to fork"))
  (let ((new (cond
              ((zerop (syzygy-fork--turns source))
               (syzygy-fork--clone source))
              ((not (syzygy-fork--supported-p source))
               (error "Agent does not support session forking"))
              ((eq (syzygy-fork--strategy source) 'native)
               (syzygy-fork--native source))
              (t
               (syzygy-fork--start source (syzygy-fork--request source))))))
    (syzygy-fork--label source new)
    new))

;;;###autoload
(defun syzygy-fork ()
  "Fork the current chat into a new one and show it.
Works from a shell or viewport buffer.  Shadows `agent-shell-fork'
through a remap in the rig config, so every fork entry point takes
the same path as the phone."
  (interactive)
  (let ((source (or (and (fboundp 'agent-shell--current-shell)
                         (agent-shell--current-shell))
                    (current-buffer))))
    (unless (syzygy-fork--chat-buffer (buffer-name source))
      (user-error "Not in an agent-shell chat"))
    (let ((new (syzygy-fork--run source)))
      (if (fboundp 'mr-x/agent-shell--display-new)
          (with-current-buffer source
            (mr-x/agent-shell--display-new new))
        (pop-to-buffer new)))))

(defun syzygy-fork-json (name-base64 &optional probe)
  "Fork the agent-shell chat named by NAME-BASE64 into a new chat.
With PROBE non-nil, only report whether the chat can be forked.
Return base64 JSON: bufferName (the new chat, or the source when
probing), supported, and forkedFrom after a fork; ok is false with an
error string when the fork could not start.  Return nil when the name
is not a live agent-shell chat."
  (when-let ((source (syzygy-fork--chat-buffer
                      (syzygy-bridge-decode-base64 name-base64))))
    (let ((supported (syzygy-fork--supported-p source)))
      (syzygy-bridge-encode-json
       (cond
        (probe
         `((ok . t)
           (bufferName . ,(syzygy-bridge-session-name source))
           (supported . ,(if supported t :false))))
        ((not supported)
         `((ok . :false)
           (bufferName . ,(syzygy-bridge-session-name source))
           (supported . :false)
           (error . "Agent does not support session forking")))
        (t
         (condition-case err
             (let ((new (syzygy-fork--run source)))
               `((ok . t)
                 (bufferName . ,(syzygy-bridge-session-name new))
                 (forkedFrom . ,(syzygy-bridge-session-name source))
                 (supported . t)))
           ((error quit)
            `((ok . :false)
              (bufferName . ,(syzygy-bridge-session-name source))
              (supported . t)
              (error . ,(error-message-string err)))))))))))

;;;; Mac-side strict resume for catalogued chats
;;
;; agent-recall's own resume falls back to a fresh session when the
;; archived one cannot be restored, which is how the old bookmark jump
;; handed back a blank chat.  A catalogued chat was kept on purpose, so
;; its resume goes through the phone's strict path instead: the blank
;; buffer is killed and the reason lands in the echo area.

(defvar syzygy-recall-strict-resume-predicate
  (lambda (session-id _file)
    (and (fboundp 'agent-recall-catalogue-get)
         (agent-recall-catalogue-get session-id)))
  "Function of (SESSION-ID FILE) deciding whether a Mac resume is strict.
Default: catalogued sessions only.")

(defun syzygy-recall--report-resume (result)
  "Echo the settled strict-resume RESULT."
  (pcase (alist-get 'status result)
    ("ready" (message "Resumed %s" (alist-get 'bufferName result)))
    ("failed" (message "Resume refused: %s" (alist-get 'error result)))))

(defun syzygy-recall-resume-strict (file)
  "Resume indexed transcript FILE without agent-shell's new-session fallback.
Same machinery as the phone's History resume; the outcome is reported in
the echo area once it settles.  Return the live buffer when one exists."
  (require 'agent-recall)
  (let ((result (condition-case err
                    (syzygy-recall--resume file)
                  (error (syzygy-recall--failed-result
                          (error-message-string err))))))
    (pcase (alist-get 'status result)
      ("pending"
       (let ((token (alist-get 'operation result)))
         (when-let ((operation (gethash token syzygy-recall--resume-operations)))
           (puthash token
                    (plist-put operation :on-finish #'syzygy-recall--report-resume)
                    syzygy-recall--resume-operations)))
       (message "Resuming %s..." (alist-get 'bufferName result)))
      (_ (syzygy-recall--report-resume result)))
    (and (alist-get 'bufferName result)
         (syzygy-bridge-session-buffer (alist-get 'bufferName result)))))

(defun syzygy-recall--strict-start-resume (original session-id &optional file)
  "Route ORIGINAL (`agent-recall--start-resume') through the strict path.
Applies when FILE is indexed, `syzygy-recall-strict-resume-predicate'
accepts SESSION-ID, and no strict resume is already in flight (the strict
path itself calls ORIGINAL)."
  (if (and file
           (not syzygy-recall--starting-session-id)
           (funcall syzygy-recall-strict-resume-predicate session-id file)
           (progn (agent-recall--index-ensure)
                  (gethash file agent-recall--index)))
      (syzygy-recall-resume-strict file)
    (funcall original session-id file)))

(unless (advice-member-p #'syzygy-recall--strict-start-resume
                         'agent-recall--start-resume)
  (advice-add 'agent-recall--start-resume :around
              #'syzygy-recall--strict-start-resume))

(unless (advice-member-p #'syzygy-recall--arm-strict-resume
                         'agent-shell--handle)
  (advice-add 'agent-shell--handle :before
              #'syzygy-recall--arm-strict-resume))

(unless (advice-member-p #'syzygy-recall--guard-new-session
                         'agent-shell--initiate-new-session)
  (advice-add 'agent-shell--initiate-new-session :around
              #'syzygy-recall--guard-new-session))

(provide 'syzygy-recall)
;;; syzygy-recall.el ends here
