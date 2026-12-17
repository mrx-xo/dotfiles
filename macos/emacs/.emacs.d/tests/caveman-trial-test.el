;;; caveman-trial-test.el --- Caveman routing contracts -*- lexical-binding: t; -*-
(require 'ert)
(require 'cl-lib)
(defvar agent-shell-openai-codex-environment nil)
(defvar agent-shell-anthropic-claude-environment nil)
(defvar agent-shell-mcp-servers nil)
(load (expand-file-name "../lisp/caveman-trial.el"
                        (file-name-directory load-file-name)) nil t)
(defvar caveman-trial-codex-wrapper)

(defmacro caveman-test--isolated (&rest body)
  `(let* ((caveman-trial-dir (make-temp-file "caveman-test-" t))
          (caveman-trial-codex-wrapper (expand-file-name "wrapper" caveman-trial-dir))
          (caveman-trial--saved nil)
          (agent-shell-anthropic-claude-environment '("CLAUDE_CODE_EXECUTABLE=/claude" "KEEP=claude"))
          (agent-shell-openai-codex-environment '("CODEX_PATH=/codex" "KEEP=codex"))
          (agent-shell-mcp-servers '(((name . "other") (command . "/other")))))
     (unwind-protect
         (progn
           (dolist (name '("bin/caveman-proxy" "bin/caveman-mcp" "start.sh" "wrapper"))
             (let ((file (expand-file-name name caveman-trial-dir)))
               (make-directory (file-name-directory file) t)
               (write-region "#!/bin/sh\nexit 0\n" nil file nil 'silent)
               (set-file-modes file #o700)))
           (cl-letf (((symbol-function 'caveman-trial-proxy-up-p) (lambda () t)))
             ,@body))
       (delete-directory caveman-trial-dir t))))

(ert-deftest caveman-trial-routes-both-and-restores-owned-keys ()
  (caveman-test--isolated
   (let ((claude-before (copy-sequence agent-shell-anthropic-claude-environment))
         (codex-before (copy-sequence agent-shell-openai-codex-environment)))
     (caveman-trial-enable)
     (should (member "ANTHROPIC_BASE_URL=http://127.0.0.1:8787/w/claude"
                     agent-shell-anthropic-claude-environment))
     (should (member "KEEP=claude" agent-shell-anthropic-claude-environment))
     (should (member "CAVEMAN_CODEX_EXECUTABLE=/codex" agent-shell-openai-codex-environment))
     (should (member (concat "CODEX_PATH=" caveman-trial-codex-wrapper)
                     agent-shell-openai-codex-environment))
     (should (member "KEEP=codex" agent-shell-openai-codex-environment))
     (caveman-trial-enable)
     (should (= 1 (cl-count "caveman" agent-shell-mcp-servers
                             :key (lambda (server) (alist-get 'name server)) :test #'equal)))
     (push "LATER=value" agent-shell-openai-codex-environment)
     (push '((name . "later")) agent-shell-mcp-servers)
     (caveman-trial-disable)
     (should (equal claude-before agent-shell-anthropic-claude-environment))
     (should (equal (cons "LATER=value" codex-before) agent-shell-openai-codex-environment))
     (should (equal agent-shell-mcp-servers '(((name . "later")) ((name . "other") (command . "/other")))))
     (should-not (caveman-trial-on-p)))))

(ert-deftest caveman-trial-failed-start-leaves-routing-unchanged ()
  (caveman-test--isolated
   (let ((before (list agent-shell-anthropic-claude-environment
                       agent-shell-openai-codex-environment agent-shell-mcp-servers)))
     (cl-letf (((symbol-function 'caveman-trial-proxy-up-p) (lambda () nil)))
       (should-error (caveman-trial-enable t)))
     (should-not (caveman-trial-on-p))
     (should-not (file-exists-p (expand-file-name "enabled" caveman-trial-dir)))
     (should (equal before (list agent-shell-anthropic-claude-environment
                                agent-shell-openai-codex-environment agent-shell-mcp-servers))))))

(ert-deftest caveman-trial-persistent-choice-is-opt-in ()
  (caveman-test--isolated
   (caveman-trial-initialize)
   (should-not (caveman-trial-on-p))
   (caveman-trial-enable t)
   (should (file-exists-p (expand-file-name "enabled" caveman-trial-dir)))
   (caveman-trial-disable)
   (caveman-trial-initialize)
   (should (caveman-trial-on-p))
   (caveman-trial-disable t)
   (caveman-trial-initialize)
   (should-not (caveman-trial-on-p))))

(ert-deftest caveman-trial-disable-preserves-later-route-edit ()
  (caveman-test--isolated
   (caveman-trial-enable)
   (setq agent-shell-openai-codex-environment '("CODEX_PATH=/later-codex" "KEEP=codex"))
   (caveman-trial-disable)
   (should (equal agent-shell-openai-codex-environment '("CODEX_PATH=/later-codex" "KEEP=codex")))))
