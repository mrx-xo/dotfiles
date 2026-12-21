;;; agent-shell-caveman-test.el --- Caveman routing contracts -*- lexical-binding: t; -*-
(require 'ert)
(require 'cl-lib)
(defvar agent-shell-openai-codex-environment nil)
(defvar agent-shell-anthropic-claude-environment nil)
(defvar agent-shell-mcp-servers nil)
(load (expand-file-name "../lisp/agent-shell-caveman.el"
                        (file-name-directory load-file-name)) nil t)
(defvar agent-shell-caveman-codex-wrapper)

(defmacro caveman-test--isolated (&rest body)
  `(let* ((agent-shell-caveman-dir (make-temp-file "caveman-test-" t))
          (agent-shell-caveman-codex-wrapper (expand-file-name "wrapper" agent-shell-caveman-dir))
          (agent-shell-caveman--saved nil)
          (agent-shell-anthropic-claude-environment '("CLAUDE_CODE_EXECUTABLE=/claude" "KEEP=claude"))
          (agent-shell-openai-codex-environment '("CODEX_PATH=/codex" "KEEP=codex"))
          (agent-shell-mcp-servers '(((name . "other") (command . "/other")))))
     (unwind-protect
         (progn
           (dolist (name '("bin/caveman-proxy" "bin/caveman-mcp" "start.sh" "wrapper"))
             (let ((file (expand-file-name name agent-shell-caveman-dir)))
               (make-directory (file-name-directory file) t)
               (write-region "#!/bin/sh\nexit 0\n" nil file nil 'silent)
               (set-file-modes file #o700)))
           (cl-letf (((symbol-function 'agent-shell-caveman-proxy-up-p) (lambda () t)))
             ,@body))
       (delete-directory agent-shell-caveman-dir t))))

(ert-deftest agent-shell-caveman-routes-both-and-restores-owned-keys ()
  (caveman-test--isolated
   (let ((claude-before (copy-sequence agent-shell-anthropic-claude-environment))
         (codex-before (copy-sequence agent-shell-openai-codex-environment)))
     (agent-shell-caveman-enable)
     (should (member "ANTHROPIC_BASE_URL=http://127.0.0.1:8787/w/claude"
                     agent-shell-anthropic-claude-environment))
     (should (member "KEEP=claude" agent-shell-anthropic-claude-environment))
     (should (member "CAVEMAN_CODEX_EXECUTABLE=/codex" agent-shell-openai-codex-environment))
     (should (member (concat "CODEX_PATH=" agent-shell-caveman-codex-wrapper)
                     agent-shell-openai-codex-environment))
     (should (member "KEEP=codex" agent-shell-openai-codex-environment))
     (agent-shell-caveman-enable)
     (should (= 1 (cl-count "caveman" agent-shell-mcp-servers
                             :key (lambda (server) (alist-get 'name server)) :test #'equal)))
     (push "LATER=value" agent-shell-openai-codex-environment)
     (push '((name . "later")) agent-shell-mcp-servers)
     (agent-shell-caveman-disable)
     (should (equal claude-before agent-shell-anthropic-claude-environment))
     (should (equal (cons "LATER=value" codex-before) agent-shell-openai-codex-environment))
     (should (equal agent-shell-mcp-servers '(((name . "later")) ((name . "other") (command . "/other")))))
     (should-not (agent-shell-caveman-on-p)))))

(ert-deftest agent-shell-caveman-failed-start-leaves-routing-unchanged ()
  (caveman-test--isolated
   (let ((before (list agent-shell-anthropic-claude-environment
                       agent-shell-openai-codex-environment agent-shell-mcp-servers)))
     (cl-letf (((symbol-function 'agent-shell-caveman-proxy-up-p) (lambda () nil)))
       (should-error (agent-shell-caveman-enable t)))
     (should-not (agent-shell-caveman-on-p))
     (should-not (file-exists-p (expand-file-name "enabled" agent-shell-caveman-dir)))
     (should (equal before (list agent-shell-anthropic-claude-environment
                                agent-shell-openai-codex-environment agent-shell-mcp-servers))))))

(ert-deftest agent-shell-caveman-persistent-choice-is-opt-in ()
  (caveman-test--isolated
   (agent-shell-caveman-initialize)
   (should-not (agent-shell-caveman-on-p))
   (agent-shell-caveman-enable t)
   (should (file-exists-p (expand-file-name "enabled" agent-shell-caveman-dir)))
   (agent-shell-caveman-disable)
   (agent-shell-caveman-initialize)
   (should (agent-shell-caveman-on-p))
   (agent-shell-caveman-disable t)
   (agent-shell-caveman-initialize)
   (should-not (agent-shell-caveman-on-p))))

(ert-deftest agent-shell-caveman-disable-preserves-later-route-edit ()
  (caveman-test--isolated
   (agent-shell-caveman-enable)
   (setq agent-shell-openai-codex-environment '("CODEX_PATH=/later-codex" "KEEP=codex"))
   (agent-shell-caveman-disable)
   (should (equal agent-shell-openai-codex-environment '("CODEX_PATH=/later-codex" "KEEP=codex")))))

(ert-deftest agent-shell-caveman-resumed-codex-chat-keeps-its-recorded-provider ()
  "Closest case: `agent-shell-caveman-routes-both-and-restores-owned-keys'.
That one covers the global route; this covers the per-chat route a resume
picks, which fails separately (Codex rejects the chat, new chats still work)."
  (caveman-test--isolated
   (let* ((agent-shell-caveman-codex-sessions-dir
           (expand-file-name "sessions/" agent-shell-caveman-dir))
          (day (expand-file-name "2026/12/12/" agent-shell-caveman-codex-sessions-dir))
          (unrouted (copy-sequence agent-shell-openai-codex-environment))
          (routed nil))
     (make-directory day t)
     (dolist (chat '(("direct" . "openai") ("proxied" . "caveman")))
       (write-region
        (format "{\"type\":\"session_meta\",\"payload\":{\"id\":\"%s\",\"model_provider\":\"%s\"}}\n{\"type\":\"turn\"}\n"
                (car chat) (cdr chat))
        nil (expand-file-name (format "rollout-2026-12-12T20-19-15-%s.jsonl" (car chat)) day)
        nil 'silent))
     (cl-flet ((environment-for (session-id)
                 (with-temp-buffer
                   (setq-local agent-shell--state (list (cons :resume-session-id session-id)))
                   (agent-shell-caveman--codex-client-for-session
                    (lambda (&rest _) agent-shell-openai-codex-environment)
                    :buffer (current-buffer)))))
       (should (equal unrouted (environment-for "direct")))
       (should (equal unrouted agent-shell-openai-codex-environment))
       (agent-shell-caveman-enable)
       (setq routed (copy-sequence agent-shell-openai-codex-environment))
       (should (equal unrouted (environment-for "direct")))
       (should (equal routed (environment-for "proxied")))
       (should (equal routed (environment-for nil)))
       (should (equal routed (environment-for "never-recorded")))
       (should (equal routed agent-shell-openai-codex-environment))
       (agent-shell-caveman-disable)
       (should (equal unrouted (environment-for "direct")))
       (should (equal (sort (copy-sequence routed) #'string<)
                      (sort (environment-for "proxied") #'string<)))))))
