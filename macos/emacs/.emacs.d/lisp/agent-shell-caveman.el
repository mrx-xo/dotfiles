;;; agent-shell-caveman.el --- Local compression for Claude and Codex -*- lexical-binding: t; -*-

;;; Commentary:
;; Requires the separately installed Caveman proxy and retrieval MCP under
;; `agent-shell-caveman-dir'.  Changes affect new agent-shell sessions only.
;; Interactive enable/disable persist the choice in that local directory.
;; Codex refuses to resume a chat on a provider other than the one that
;; created it, so a resumed Codex session gets the route its rollout records,
;; whatever the current setting is.
;; No hard require of agent-shell: this also loads before Elpaca activates it.

;;; Code:
(require 'cl-lib)
(require 'seq)
(require 'map)
(defvar agent-shell--state)
(defvar agent-shell-anthropic-claude-environment)
(defvar agent-shell-openai-codex-environment)
(defvar agent-shell-mcp-servers)

(defvar agent-shell-caveman-dir (expand-file-name "~/.local/share/caveman/"))
(defconst agent-shell-caveman-port 8787)
(defvar agent-shell-caveman-codex-wrapper
  (expand-file-name "../../../scripts/codex-caveman"
                    (file-name-directory (file-truename (or load-file-name buffer-file-name)))))
(defvar agent-shell-caveman-codex-sessions-dir (expand-file-name "~/.codex/sessions/")
  "Where Codex keeps one rollout file per chat.")
(defvar agent-shell-caveman--saved nil
  "Environment changes and MCP entry owned by the active routing.")

(defun agent-shell-caveman-proxy-up-p ()
  "Return non-nil when the local proxy accepts connections."
  (condition-case nil
      (let ((process (make-network-process :name "agent-shell-caveman-probe"
                                          :host "127.0.0.1"
                                          :service agent-shell-caveman-port :noquery t)))
        (delete-process process)
        t)
    (error nil)))

(defun agent-shell-caveman-on-p ()
  "Return non-nil when new Claude and Codex sessions use Caveman."
  (and agent-shell-caveman--saved t))

(defun agent-shell-caveman--mcp-server ()
  "Return the recovery server shared by both providers."
  `((name . "caveman")
    (command . ,(expand-file-name "bin/caveman-mcp" agent-shell-caveman-dir))
    (args . [])
    (env . [((name . "CAVEMAN_HOME")
             (value . ,(expand-file-name "home" agent-shell-caveman-dir)))])))

(defun agent-shell-caveman--overlaid (environment entries)
  "Return (NEW-ENVIRONMENT . CHANGES) for ENVIRONMENT with ENTRIES added.
CHANGES are the restoration records `agent-shell-caveman--restored' reads."
  (let ((process-environment (copy-sequence environment)) changes)
    (dolist (entry entries)
      (push (list (car entry)
                  (seq-find (lambda (value) (agent-shell-caveman--entry-p (car entry) value))
                            process-environment)
                  (cdr entry)) changes)
      (setenv (car entry) (cdr entry)))
    (cons process-environment changes)))

(defun agent-shell-caveman--overlay (symbol entries)
  "Add ENTRIES to SYMBOL's environment and return restoration records."
  (let ((overlaid (agent-shell-caveman--overlaid (symbol-value symbol) entries)))
    (set symbol (car overlaid))
    (cons symbol (cdr overlaid))))

(defun agent-shell-caveman--restored (environment changes)
  "Return ENVIRONMENT with CHANGES undone, keeping keys edited since."
  (let ((process-environment (copy-sequence environment)))
    (dolist (change changes)
      (when (equal (getenv (nth 0 change)) (nth 2 change))
        (setq process-environment
              (mapcan (lambda (entry)
                        (if (agent-shell-caveman--entry-p (nth 0 change) entry)
                            (when (nth 1 change) (list (nth 1 change)))
                          (list entry)))
                      process-environment))))
    process-environment))

(defun agent-shell-caveman--codex-entries (codex)
  "Environment entries that send the CODEX executable through the proxy."
  `(("CODEX_PATH" . ,agent-shell-caveman-codex-wrapper)
    ("CAVEMAN_CODEX_EXECUTABLE" . ,codex)))

(defun agent-shell-caveman--codex-executable (environment)
  "The Codex executable ENVIRONMENT would run, or nil."
  (let ((process-environment environment))
    (or (getenv "CODEX_PATH") (executable-find "codex"))))

(defun agent-shell-caveman--entry-p (key entry)
  "Return non-nil when environment ENTRY defines or unsets KEY."
  (or (equal key entry) (string-prefix-p (concat key "=") entry)))

(defun agent-shell-caveman--remember (enabled)
  "Persist ENABLED for future Emacs starts on this installation."
  (let ((marker (expand-file-name "enabled" agent-shell-caveman-dir)))
    (if enabled
        (write-region "enabled\n" nil marker nil 'silent)
      (when (file-exists-p marker) (delete-file marker)))))

(defun agent-shell-caveman-enable (&optional persist)
  "Route new Claude and Codex sessions through Caveman.
With PERSIST (always interactively), remember this for future Emacs starts."
  (interactive (list t))
  (if (agent-shell-caveman-on-p)
      (when persist (agent-shell-caveman--remember t))
    (let* ((server (agent-shell-caveman--mcp-server))
           (existing (seq-find (lambda (entry) (equal (alist-get 'name entry) "caveman"))
                               agent-shell-mcp-servers))
           (codex (agent-shell-caveman--codex-executable agent-shell-openai-codex-environment)))
      (unless (and (listp agent-shell-anthropic-claude-environment)
                   (listp agent-shell-openai-codex-environment) codex)
        (user-error "Caveman needs list-valued provider environments and a Codex executable"))
      (when (and existing (not (equal existing server)))
        (user-error "A different caveman MCP server is already configured"))
      (dolist (file (list agent-shell-caveman-codex-wrapper
                          (expand-file-name "bin/caveman-proxy" agent-shell-caveman-dir)
                          (expand-file-name "bin/caveman-mcp" agent-shell-caveman-dir)
                          (expand-file-name "start.sh" agent-shell-caveman-dir)))
        (unless (file-executable-p file)
          (user-error "Missing Caveman executable: %s" file)))
      (unless (agent-shell-caveman-proxy-up-p)
        (call-process (expand-file-name "start.sh" agent-shell-caveman-dir) nil nil nil))
      (unless (agent-shell-caveman-proxy-up-p)
        (user-error "Caveman proxy is unavailable; see %s"
                    (expand-file-name "proxy.log" agent-shell-caveman-dir)))
      (when persist (agent-shell-caveman--remember t))
      (setq agent-shell-caveman--saved
            (list :environments
                  (list (agent-shell-caveman--overlay
                         'agent-shell-anthropic-claude-environment
                         '(("ANTHROPIC_BASE_URL" . "http://127.0.0.1:8787/w/claude")
                           ("_CLAUDE_CODE_ASSUME_FIRST_PARTY_BASE_URL" . "1")
                           ("ENABLE_TOOL_SEARCH" . "true")))
                        (agent-shell-caveman--overlay
                         'agent-shell-openai-codex-environment
                         (agent-shell-caveman--codex-entries codex)))
                  :mcp-added (unless existing server)))
      (unless existing
        (setq agent-shell-mcp-servers (append agent-shell-mcp-servers (list server))))))
  (message "Caveman ON for new Claude and Codex sessions"))

(defun agent-shell-caveman-disable (&optional persist)
  "Restore owned provider settings without erasing later unrelated edits.
With PERSIST (always interactively), also disable future automatic startup."
  (interactive (list t))
  (when persist (agent-shell-caveman--remember nil))
  (dolist (record (plist-get agent-shell-caveman--saved :environments))
    (set (car record) (agent-shell-caveman--restored (symbol-value (car record)) (cdr record))))
  (when-let* ((server (plist-get agent-shell-caveman--saved :mcp-added)))
    (setq agent-shell-mcp-servers (remove server agent-shell-mcp-servers)))
  (setq agent-shell-caveman--saved nil)
  (message "Caveman OFF for new sessions; running sessions are unchanged"))

(defun agent-shell-caveman-toggle ()
  "Toggle and persist Caveman routing for new Claude and Codex sessions."
  (interactive)
  (if (agent-shell-caveman-on-p) (agent-shell-caveman-disable t) (agent-shell-caveman-enable t)))

(defun agent-shell-caveman-codex-session-provider (session-id)
  "Model provider Codex recorded when it created SESSION-ID, or nil if unknown."
  (when-let* (((stringp session-id))
              ((file-directory-p agent-shell-caveman-codex-sessions-dir))
              (rollout (car (directory-files-recursively
                             agent-shell-caveman-codex-sessions-dir
                             (concat "\\`rollout-.*" (regexp-quote session-id) "\\.jsonl\\'")))))
    (with-temp-buffer
      ;; The first line is the session header; it can run to tens of kilobytes.
      (insert-file-contents rollout nil 0 (* 1024 1024))
      (condition-case nil
          (let ((header (json-parse-string
                         (buffer-substring (point-min) (line-end-position))
                         :object-type 'alist)))
            (or (alist-get 'model_provider (alist-get 'payload header))
                (alist-get 'model_provider header)))
        (error nil)))))

(defun agent-shell-caveman--codex-resume-environment (session-id)
  "Codex environment matching the provider that created SESSION-ID.
A chat created on the proxy resumes on the proxy and any other recorded
provider resumes without it; an unknown session keeps the current route."
  (let* ((provider (agent-shell-caveman-codex-session-provider session-id))
         (routed (and provider (equal provider "caveman")))
         (environment agent-shell-openai-codex-environment))
    (cond
     ((or (null provider) (eq routed (agent-shell-caveman-on-p))) environment)
     (routed
      (let ((codex (agent-shell-caveman--codex-executable environment)))
        (if (and codex (file-executable-p agent-shell-caveman-codex-wrapper)
                 (agent-shell-caveman-proxy-up-p))
            (car (agent-shell-caveman--overlaid
                  environment (agent-shell-caveman--codex-entries codex)))
          environment)))
     (t (agent-shell-caveman--restored
         environment
         (cdr (assq 'agent-shell-openai-codex-environment
                    (plist-get agent-shell-caveman--saved :environments))))))))

(defun agent-shell-caveman--codex-client-for-session (make-client &rest arguments)
  "Around advice: call MAKE-CLIENT with the route its resumed session needs."
  (let* ((buffer (plist-get arguments :buffer))
         (session-id (and (buffer-live-p buffer)
                          (map-elt (buffer-local-value 'agent-shell--state buffer)
                                   :resume-session-id)))
         (agent-shell-openai-codex-environment
          (if session-id
              (agent-shell-caveman--codex-resume-environment session-id)
            agent-shell-openai-codex-environment)))
    (apply make-client arguments)))

(advice-add 'agent-shell-openai-make-codex-client :around
            #'agent-shell-caveman--codex-client-for-session)

(defun agent-shell-caveman-initialize ()
  "Restore this installation's opt-in, warning without breaking Emacs startup."
  (when (file-exists-p (expand-file-name "enabled" agent-shell-caveman-dir))
    (condition-case error-data
        (agent-shell-caveman-enable)
      (error (display-warning 'agent-shell-caveman (error-message-string error-data))))))

(defun agent-shell-caveman-stats ()
  "Show aggregate proxy statistics, including Claude and Codex."
  (interactive)
  (let ((process-environment (copy-sequence process-environment)))
    (setenv "CAVEMAN_HOME" (expand-file-name "home" agent-shell-caveman-dir))
    (with-output-to-temp-buffer "*caveman-stats*"
      (call-process (expand-file-name "bin/caveman-proxy" agent-shell-caveman-dir)
                    nil standard-output nil "stats"))))

(provide 'agent-shell-caveman)
;;; agent-shell-caveman.el ends here
