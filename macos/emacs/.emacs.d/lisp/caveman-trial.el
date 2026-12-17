;;; caveman-trial.el --- Local compression for Claude and Codex -*- lexical-binding: t; -*-

;;; Commentary:
;; Requires the separately installed Caveman proxy and retrieval MCP under
;; `caveman-trial-dir'.  Changes affect new agent-shell sessions only.
;; Interactive enable/disable persist the choice in that local directory.
;; No hard require of agent-shell: this also loads before Elpaca activates it.

;;; Code:
(require 'cl-lib)
(require 'seq)
(defvar agent-shell-anthropic-claude-environment)
(defvar agent-shell-openai-codex-environment)
(defvar agent-shell-mcp-servers)

(defvar caveman-trial-dir (expand-file-name "~/.local/share/caveman-trial/"))
(defconst caveman-trial-port 8787)
(defvar caveman-trial-codex-wrapper
  (expand-file-name "../../../scripts/codex-caveman"
                    (file-name-directory (file-truename (or load-file-name buffer-file-name)))))
(defvar caveman-trial--saved nil
  "Environment changes and MCP entry owned by the active trial.")

(defun caveman-trial-proxy-up-p ()
  "Return non-nil when the local proxy accepts connections."
  (condition-case nil
      (let ((process (make-network-process :name "caveman-trial-probe"
                                          :host "127.0.0.1"
                                          :service caveman-trial-port :noquery t)))
        (delete-process process)
        t)
    (error nil)))

(defun caveman-trial-on-p ()
  "Return non-nil when new Claude and Codex sessions use Caveman."
  (and caveman-trial--saved t))

(defun caveman-trial--mcp-server ()
  "Return the recovery server shared by both providers."
  `((name . "caveman")
    (command . ,(expand-file-name "bin/caveman-mcp" caveman-trial-dir))
    (args . [])
    (env . [((name . "CAVEMAN_HOME")
             (value . ,(expand-file-name "home" caveman-trial-dir)))])))

(defun caveman-trial--overlay (symbol entries)
  "Add ENTRIES to SYMBOL's environment and return restoration records."
  (let ((process-environment (copy-sequence (symbol-value symbol))) changes)
    (dolist (entry entries)
      (push (list (car entry)
                  (seq-find (lambda (value) (caveman-trial--entry-p (car entry) value))
                            process-environment)
                  (cdr entry)) changes)
      (setenv (car entry) (cdr entry)))
    (set symbol process-environment)
    (cons symbol changes)))

(defun caveman-trial--entry-p (key entry)
  "Return non-nil when environment ENTRY defines or unsets KEY."
  (or (equal key entry) (string-prefix-p (concat key "=") entry)))

(defun caveman-trial--remember (enabled)
  "Persist ENABLED for future Emacs starts on this installation."
  (let ((marker (expand-file-name "enabled" caveman-trial-dir)))
    (if enabled
        (write-region "enabled\n" nil marker nil 'silent)
      (when (file-exists-p marker) (delete-file marker)))))

(defun caveman-trial-enable (&optional persist)
  "Route new Claude and Codex sessions through Caveman.
With PERSIST (always interactively), remember this for future Emacs starts."
  (interactive (list t))
  (if (caveman-trial-on-p)
      (when persist (caveman-trial--remember t))
    (let* ((server (caveman-trial--mcp-server))
           (existing (seq-find (lambda (entry) (equal (alist-get 'name entry) "caveman"))
                               agent-shell-mcp-servers))
           (codex (let ((process-environment agent-shell-openai-codex-environment))
                    (or (getenv "CODEX_PATH") (executable-find "codex")))))
      (unless (and (listp agent-shell-anthropic-claude-environment)
                   (listp agent-shell-openai-codex-environment) codex)
        (user-error "Caveman needs list-valued provider environments and a Codex executable"))
      (when (and existing (not (equal existing server)))
        (user-error "A different caveman MCP server is already configured"))
      (dolist (file (list caveman-trial-codex-wrapper
                          (expand-file-name "bin/caveman-proxy" caveman-trial-dir)
                          (expand-file-name "bin/caveman-mcp" caveman-trial-dir)
                          (expand-file-name "start.sh" caveman-trial-dir)))
        (unless (file-executable-p file)
          (user-error "Missing Caveman executable: %s" file)))
      (unless (caveman-trial-proxy-up-p)
        (call-process (expand-file-name "start.sh" caveman-trial-dir) nil nil nil))
      (unless (caveman-trial-proxy-up-p)
        (user-error "Caveman proxy is unavailable; see %s"
                    (expand-file-name "proxy.log" caveman-trial-dir)))
      (when persist (caveman-trial--remember t))
      (setq caveman-trial--saved
            (list :environments
                  (list (caveman-trial--overlay
                         'agent-shell-anthropic-claude-environment
                         '(("ANTHROPIC_BASE_URL" . "http://127.0.0.1:8787/w/claude")
                           ("_CLAUDE_CODE_ASSUME_FIRST_PARTY_BASE_URL" . "1")
                           ("ENABLE_TOOL_SEARCH" . "true")))
                        (caveman-trial--overlay
                         'agent-shell-openai-codex-environment
                         `(("CODEX_PATH" . ,caveman-trial-codex-wrapper)
                           ("CAVEMAN_CODEX_EXECUTABLE" . ,codex))))
                  :mcp-added (unless existing server)))
      (unless existing
        (setq agent-shell-mcp-servers (append agent-shell-mcp-servers (list server))))))
  (message "Caveman ON for new Claude and Codex sessions"))

(defun caveman-trial-disable (&optional persist)
  "Restore owned provider settings without erasing later unrelated edits.
With PERSIST (always interactively), also disable future automatic startup."
  (interactive (list t))
  (when persist (caveman-trial--remember nil))
  (dolist (record (plist-get caveman-trial--saved :environments))
    (let ((process-environment (copy-sequence (symbol-value (car record)))))
      (dolist (change (cdr record))
        (when (equal (getenv (nth 0 change)) (nth 2 change))
          (setq process-environment
                (mapcan (lambda (entry)
                          (if (caveman-trial--entry-p (nth 0 change) entry)
                              (when (nth 1 change) (list (nth 1 change)))
                            (list entry)))
                        process-environment))))
      (set (car record) process-environment)))
  (when-let* ((server (plist-get caveman-trial--saved :mcp-added)))
    (setq agent-shell-mcp-servers (remove server agent-shell-mcp-servers)))
  (setq caveman-trial--saved nil)
  (message "Caveman OFF for new sessions; running sessions are unchanged"))

(defun caveman-trial-toggle ()
  "Toggle and persist Caveman routing for new Claude and Codex sessions."
  (interactive)
  (if (caveman-trial-on-p) (caveman-trial-disable t) (caveman-trial-enable t)))

(defun caveman-trial-initialize ()
  "Restore this installation's opt-in, warning without breaking Emacs startup."
  (when (file-exists-p (expand-file-name "enabled" caveman-trial-dir))
    (condition-case error-data
        (caveman-trial-enable)
      (error (display-warning 'caveman-trial (error-message-string error-data))))))

(defun caveman-trial-stats ()
  "Show aggregate proxy statistics, including Claude and Codex."
  (interactive)
  (let ((process-environment (copy-sequence process-environment)))
    (setenv "CAVEMAN_HOME" (expand-file-name "home" caveman-trial-dir))
    (with-output-to-temp-buffer "*caveman-stats*"
      (call-process (expand-file-name "bin/caveman-proxy" caveman-trial-dir)
                    nil standard-output nil "stats"))))

(provide 'caveman-trial)
;;; caveman-trial.el ends here
