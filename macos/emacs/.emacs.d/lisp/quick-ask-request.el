;;; quick-ask-request.el --- Turn a Quick Ask conversation into work -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'subr-x)
(require 'seq)

(defvar diff-haven-fix-agent-name)

(defvar mr-x/quick-ask--delivering nil
  "Non-nil inside a request submission, including agent startup.")
(defvar-local mr-x/quick-ask--request nil
  "Active request with the original follow-up, source and chosen recipient.")
(defvar-local mr-x/quick-ask--sent-contexts nil
  "Source attachments sent in this box, newest first.")
(defvar mr-x/quick-ask-request-directory
  (expand-file-name "var/quick-ask-requests/" user-emacs-directory)
  "Private queue for requests made outside a review, grouped by project.")

(defvar mr-x/quick-ask-request-map
  (let ((map (make-sparse-keymap)))
    (dolist (key '("s-<return>" "s-RET"))
      (define-key map (kbd key) #'mr-x/quick-ask-request-send))
    (dolist (key '("RET" "<return>" "S-<return>" "S-RET"))
      (define-key map (kbd key) #'newline))
    (dolist (key '("s-<backspace>" "s-DEL"))
      (define-key map (kbd key) #'mr-x/quick-ask-clear-prompt))
    (define-key map (kbd "C-c C-c") #'mr-x/quick-ask-request-queue)
    (define-key map (kbd "C-c C-a") #'mr-x/quick-ask-request-recipient)
    (define-key map (kbd "C-g") #'mr-x/quick-ask-request-cancel)
    (define-key map (kbd "C-c C-q") #'mr-x/quick-ask-hide)
    (define-key map (kbd "C-c C-t") #'mr-x/quick-ask-toggle-placement)
    map)
  "Request bindings for both the answer and the editable prompt.")

(defun mr-x/quick-ask--request-chip (session id)
  "Return the source of answer ID in SESSION."
  (when-let* ((answer (diff-haven-thread--entry session id))
              (question (diff-haven-thread--entry session (plist-get answer :question-id))))
    (car (plist-get question :context))))

(defun mr-x/quick-ask--conversation (session &optional sent-only)
  "Quote this box's turns and their distinct sources.
With SENT-ONLY, exclude attachments pending on an unsent follow-up."
  (let ((sources (when session
                   (delete-dups
                    (cl-loop for turn in mr-x/quick-ask--exchanges
                             when (consp (cdr turn))
                             collect (mr-x/quick-ask--request-chip session (nth 2 turn)))))))
    (substring-no-properties
     (string-join
      (append (when session (list (diff-haven-thread-agent--revision session)))
              (mapcar (lambda (chip) (diff-haven-thread-agent--chip-text session chip))
                      (delq nil sources))
              (unless session
                (or (reverse mr-x/quick-ask--sent-contexts)
                    (unless sent-only
                      (list (mr-x/quick-ask--format-context-preamble)))))
              (cl-loop for turn in mr-x/quick-ask--exchanges
                       collect (format "Q: %s\nA: %s" (car turn)
                                       (mr-x/quick-ask--exchange-answer turn))))
      "\n\n"))))

(defun mr-x/quick-ask--writable-agent-p (buffer)
  "Exclude review agents, hidden question sessions and known read-only modes."
  (and (buffer-live-p buffer)
       (not (diff-haven-thread-agent--registered-p buffer))
       (not (assq buffer diff-haven-thread-agent--owned))
       (not (and mr-x/quick-ask--thread-session
                 (memq buffer (diff-haven-author-agent--owned mr-x/quick-ask--thread-session))))
       (not (memq buffer (hash-table-values mr-x/quick-ask--sessions)))
       (not (member (diff-haven-author-agent--mode-of buffer)
                    '("read-only" "plan" "ask" "readonly")))))

(defun mr-x/quick-ask--request-destination (chat)
  "Show the review agent's display name alongside the actual CHAT."
  (if mr-x/quick-ask--thread-session
      (format "%s (%s)" diff-haven-fix-agent-name chat)
    chat))

(defun mr-x/quick-ask--recipient-name (target)
  (cond ((eq target 'new)
         (concat "To " (mr-x/quick-ask--request-destination "new agent")))
        ((buffer-live-p target)
         (let ((chat (if (featurep 'major-pane) (major-pane--tab-label target) (buffer-name target))))
           (concat "To " (mr-x/quick-ask--request-destination chat))))
        (target "Chat closed")
        (mr-x/quick-ask--thread-session (format "Choose a chat for %s on send" diff-haven-fix-agent-name))
        (t "Choose agent on send")))

(defun mr-x/quick-ask--request-label ()
  "Show the conversation size and immediate destination above the conversation."
  (let ((n (length mr-x/quick-ask--exchanges)))
    (format "%d turn%s attached  /  %s  /  %s"
            n (if (= n 1) "" "s")
            (or (plist-get (plist-get mr-x/quick-ask--request :chip) :label)
                (abbreviate-file-name (mr-x/quick-ask--project-directory default-directory)))
            (mr-x/quick-ask--recipient-name (plist-get mr-x/quick-ask--request :target)))))

(defun mr-x/quick-ask-fix-from-answer ()
  "Compose a change request with this conversation attached."
  (interactive)
  (require 'diff-haven-fix)
  (when mr-x/quick-ask--request (user-error "Already requesting changes"))
  (unless mr-x/quick-ask--exchanges (user-error "Wait for an answer first"))
  (let* ((session mr-x/quick-ask--thread-session)
         (id (or (get-text-property (point) 'diff-haven-answer-id)
                 (seq-some (lambda (turn) (and (consp (cdr turn)) (nth 2 turn)))
                           (reverse mr-x/quick-ask--exchanges))))
         (author (and session (plist-get (diff-haven-author-agent-author session) :buffer))))
    (setq mr-x/quick-ask--request
          (list :answer id :chip (and id (mr-x/quick-ask--request-chip session id))
                :target (and (mr-x/quick-ask--writable-agent-p author) author)
                :conversation (mr-x/quick-ask--conversation session)
                :follow-up (mr-x/quick-ask--input-text)))
    (mr-x/quick-ask--show-exchanges mr-x/quick-ask--exchanges)))

(defun mr-x/quick-ask-request-cancel ()
  "Return to the answer with the previous follow-up intact."
  (interactive)
  (when mr-x/quick-ask--request
    (setq mr-x/quick-ask--typed (plist-get mr-x/quick-ask--request :follow-up)
          mr-x/quick-ask--request nil)
    (mr-x/quick-ask--show-exchanges mr-x/quick-ask--exchanges)))

(defun mr-x/quick-ask--pick-recipient ()
  "Choose an existing coding chat or a fresh project agent."
  (require 'major-pane)
  (let* ((choices (cons (cons "New agent" 'new)
                        (cl-loop for buf in (major-pane--buffer-list)
                                 when (mr-x/quick-ask--writable-agent-p buf)
                                 collect (cons (major-pane--display-name buf) buf))))
         (chosen (completing-read "Send changes to: " choices nil t)))
    (or (cdr (assoc chosen choices)) (user-error "Choose an agent"))))

(defun mr-x/quick-ask-request-recipient ()
  "Change the immediate destination without losing the draft."
  (interactive)
  (let ((target (mr-x/quick-ask--pick-recipient)))
    (setf (plist-get mr-x/quick-ask--request :target) target)
    (setq mr-x/quick-ask--typed (mr-x/quick-ask--input-text))
    (mr-x/quick-ask--show-exchanges mr-x/quick-ask--exchanges)))

(defun mr-x/quick-ask--request-draft ()
  (when mr-x/quick-ask--delivering (user-error "Already sending this request"))
  (unless mr-x/quick-ask--request (user-error "No active change request"))
  (when (and mr-x/quick-ask--thread-session
             (not (eq mr-x/quick-ask--thread-session diff-haven-session--current)))
    (user-error "Review closed. Reopen it before sending"))
  (diff-haven-fix-request
   mr-x/quick-ask--thread-session (plist-get mr-x/quick-ask--request :chip)
   (or (mr-x/quick-ask--input-text) (user-error "Describe the change first"))
   (plist-get mr-x/quick-ask--request :conversation)))

(defun mr-x/quick-ask--request-message (draft)
  (if mr-x/quick-ask--thread-session
      (diff-haven-fix-message nil (list draft))
    (concat "Please implement the following change.\n\n"
            (diff-haven-fix--request-text 1 draft))))

(defun mr-x/quick-ask--recipient-directory ()
  "Prefer the review author's checkout, then the review or source project."
  (let* ((session mr-x/quick-ask--thread-session)
         (cwd (and session (plist-get (diff-haven-author-agent--entry session) :cwd))))
    (file-name-as-directory
     (or (and cwd (file-directory-p cwd) cwd)
         (and session (diff-haven-session-directory session))
         (mr-x/quick-ask--project-directory default-directory)))))

(defun mr-x/quick-ask--new-recipient (&optional directory)
  "Start a regular agent in DIRECTORY or the source project."
  (require 'agent-shell)
  (let* ((default-directory (or directory (mr-x/quick-ask--recipient-directory)))
         (config (or (agent-shell--resolve-preferred-config)
                     (agent-shell-select-config :prompt "Start new agent: ")
                     (user-error "Choose an agent"))))
    (agent-shell--start :config config :cwd default-directory :new-session t :no-focus t)))

(defun mr-x/quick-ask-new-chat ()
  "Open a fresh chat with this box's exchanges attached to the next prompt."
  (interactive)
  (unless (and (derived-mode-p 'mr-x/quick-ask-mode)
               (eq mr-x/quick-ask--phase 'response) mr-x/quick-ask--exchanges)
    (user-error "Use this from a Quick Ask answer"))
  (when mr-x/quick-ask--delivering (user-error "Already starting a chat"))
  (require 'major-pane)
  (require 'agent-shell-refs)
  (require 'diff-haven-thread-view)
  (let* ((mr-x/quick-ask--delivering t)
         (origin (mr-x/quick-ask--recipient-directory))
         (directory (file-name-as-directory (major-pane-launcher--read-dir origin)))
         (count (length mr-x/quick-ask--exchanges))
         (label (format "Quick Ask · %d %s · %s" count
                        (if (= count 1) "exchange" "exchanges")
                        (file-name-nondirectory (directory-file-name origin)))))
    (unless (file-directory-p directory)
      (user-error "No such directory: %s" directory))
    (message "Starting chat in %s…" (abbreviate-file-name directory))
    (let* ((context (mr-x/quick-ask--conversation mr-x/quick-ask--thread-session t))
           (chat (mr-x/quick-ask--new-recipient directory)))
      (unless (buffer-live-p chat) (user-error "New chat failed to open"))
      (with-current-buffer chat
        (push (list :type 'text :source label :preview-label label :text context)
              agent-shell-refs--list)
        (agent-shell-refs--update-input-preview)
        (force-mode-line-update))
      (mr-x/quick-ask-hide)
      (major-pane-goto-conversation chat)
      (mr-x/agent-shell-smart-insert)
      (message "%s attached in %s" label (abbreviate-file-name directory)))))

(defun mr-x/quick-ask--deliver-request (text target &optional session)
  "Submit TEXT once.  Keep the composer or queued file on any failure."
  (when mr-x/quick-ask--delivering (user-error "Already sending a request"))
  (let* ((mr-x/quick-ask--delivering t)
         (choice (or target (mr-x/quick-ask--pick-recipient)))
         (new (eq choice 'new))
         (buffer (if new (mr-x/quick-ask--new-recipient) choice)))
    (unless (buffer-live-p buffer) (user-error "Chat closed. Choose another agent"))
    (unless (diff-haven-thread-agent--initialized-p buffer)
      (message "Starting %s…  C-g cancels" (buffer-name buffer))
      (with-timeout (diff-haven-thread-agent-start-timeout (user-error "Agent startup timed out"))
        (while (and (buffer-live-p buffer) (not (diff-haven-thread-agent--initialized-p buffer)))
          (accept-process-output nil 0.1))))
    (unless (mr-x/quick-ask--writable-agent-p buffer)
      (user-error "Chat closed or read-only. Choose another agent"))
    (when (diff-haven-author-agent--turn-active-p buffer)
      (user-error "Agent busy. Queue this request or choose another agent"))
    (when (with-current-buffer buffer
            (and (derived-mode-p 'agent-shell-mode)
                 (not (string-blank-p (or (agent-shell--input) "")))))
      (user-error "Agent has unsent input. Choose another chat"))
    (when-let* ((why (if session (diff-haven-fix-submit buffer text session)
                       (diff-haven-fix-submit buffer text))))
      (user-error "Request not sent: %s" why))
    (when new
      (run-at-time 0 nil
                   (lambda ()
                     (when (buffer-live-p buffer)
                       (mr-x/agent-shell--display-new buffer)))))
    (buffer-name buffer)))

(defun mr-x/quick-ask-request-send ()
  "Send just this request and leave earlier queued requests untouched."
  (interactive)
  (let* ((draft (mr-x/quick-ask--request-draft))
         (session mr-x/quick-ask--thread-session)
         (name (mr-x/quick-ask--deliver-request
                (mr-x/quick-ask--request-message draft)
                (plist-get mr-x/quick-ask--request :target) session))
         (destination (mr-x/quick-ask--request-destination name)))
    (mr-x/quick-ask-request-cancel)
    (message "Change request sent to %s" destination)
    (when (and session (eq session diff-haven-session--current)
               (plist-get (diff-haven-session-extensions session) :rereview))
      ;; Return focus to the review before asking, outside the child frame.
      (mr-x/quick-ask-hide)
      (when (and (diff-haven-rereview-pause-p session)
                 (eq session diff-haven-session--current))
        (mr-x/quick-ask--dismiss)
        (diff-haven-session-pause)))))

(defun mr-x/quick-ask--queue-directory ()
  (expand-file-name (secure-hash 'sha256 (mr-x/quick-ask--project-directory default-directory))
                    mr-x/quick-ask-request-directory))

(defun mr-x/quick-ask--queued-files ()
  (let ((dir (mr-x/quick-ask--queue-directory)))
    (when (file-directory-p dir)
      (directory-files dir t "\\`request-.*\\.txt\\'"))))

(defun mr-x/quick-ask-request-queue ()
  "Queue for the review author, or save in the project queue outside a review."
  (interactive)
  (let ((draft (mr-x/quick-ask--request-draft))
        (session mr-x/quick-ask--thread-session))
    (if session
        (diff-haven-comment--add session draft)
      (let ((dir (mr-x/quick-ask--queue-directory)))
        (make-directory dir t)
        (make-temp-file (expand-file-name "request-" dir) nil ".txt"
                        (mr-x/quick-ask--request-message draft))))
    (mr-x/quick-ask-request-cancel)
    (if session
        (message "Queued for %s. SPC , X previews the batch" diff-haven-fix-agent-name)
      (message "Queued for this project. M-x mr-x/quick-ask-send-queued sends it"))))

(defun mr-x/quick-ask-send-queued ()
  "Send a saved Quick Ask request from this project to a coding agent."
  (interactive)
  (require 'diff-haven-fix)
  (let* ((files (or (mr-x/quick-ask--queued-files) (user-error "No queued requests for this project")))
         (choices (cl-loop for file in files for i from 1
                           collect (cons (with-temp-buffer
                                           (insert-file-contents file)
                                           (goto-char (point-max))
                                           (search-backward "\nRequested change:\n")
                                           (forward-line)
                                           (format "%d. %s" i (string-trim (thing-at-point 'line t)))) file)))
         (file (if (cdr files)
                   (cdr (assoc (completing-read "Queued change: " choices nil t) choices))
                 (car files)))
         (text (with-temp-buffer (insert-file-contents file) (buffer-string)))
         (name (mr-x/quick-ask--deliver-request text nil)))
    (delete-file file)
    (message "Change request sent to %s" name)))

(provide 'quick-ask-request)
;;; quick-ask-request.el ends here
