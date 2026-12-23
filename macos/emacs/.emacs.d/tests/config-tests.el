;;; config-tests.el --- ERT smoke tests for Emacs configuration -*- lexical-binding: t; -*-

;;; Commentary:
;;
;; Smoke tests that verify the config loads correctly and critical
;; packages, keybindings, custom functions, and lisp packages are available.
;;
;; Run with:
;;   emacs --batch -l ~/.emacs.d/init.el \
;;         -l ~/.emacs.d/tests/config-tests.el \
;;         -f ert-run-tests-batch-and-exit
;;
;; Or use the alias:  etest

;;; Code:

(require 'ert)

;; ---------------------------------------------------------------------------
;; Batch-mode Elpaca synchronization
;; ---------------------------------------------------------------------------
;; In batch mode, after-init-hook doesn't fire automatically.
;; We need to process Elpaca queues so packages actually install/load.

(when noninteractive
  (when (fboundp 'elpaca-process-queues)
    (elpaca-process-queues))
  (when (fboundp 'elpaca-wait)
    (elpaca-wait)))

;; ═══════════════════════════════════════════════════════════════════════════
;; Tier 1 — "Does it boot?"
;; Core packages that should be loaded eagerly after init.
;; ═══════════════════════════════════════════════════════════════════════════

(ert-deftest config-test-evil-loaded ()
  "Evil mode and evil-collection should be loaded."
  (should (featurep 'evil))
  (should (featurep 'evil-collection)))

(ert-deftest config-test-general-loaded ()
  "General.el leader key system should be loaded."
  (should (featurep 'general)))

(ert-deftest config-test-vertico-consult-loaded ()
  "Vertico and Consult completion framework should be loaded."
  (should (featurep 'vertico))
  (should (featurep 'orderless))
  (should (featurep 'marginalia))
  (should (fboundp 'consult-line))
  (should (fboundp 'embark-act)))

;; Closest existing: config-test-agent-recall-embark-resume-keeps-picker,
;; which covers quit behaviour, not which target s-r finds.
(ert-deftest config-test-embark-insert-point-target ()
  "An empty insert cursor is an Embark target with insert actions."
  (require 'embark)
  (cl-flet ((types () (mapcar (lambda (x) (plist-get x :type)) (embark--targets))))
    ;; Empty buffer stands in for an empty agent-shell prompt.
    (with-temp-buffer
      (evil-local-mode 1)
      (evil-insert-state)
      (should (equal (types) '(insert-point)))
      (evil-normal-state)
      (should-not (memq 'insert-point (types))))
    ;; A word at point keeps its normal targets and gets no insert menu.
    (with-temp-buffer
      (evil-local-mode 1)
      (insert "foo")
      (evil-insert-state)
      (should (memq 'identifier (types)))
      (should-not (memq 'insert-point (types)))))
  (should (eq (keymap-lookup mr-x/embark-insert-point-map "f")
              #'mr-x/embark-insert-file-path)))

(ert-deftest config-test-agent-recall-embark-resume-keeps-picker ()
  "Agent Recall resume should keep its picker while other actions still quit."
  (require 'embark)
  (let ((embark--toggle-quit nil))
    (should-not (embark--quit-p #'agent-recall-embark-resume))
    (should (embark--quit-p #'find-file))))

(ert-deftest config-test-bookmark-annotator-installed ()
  "Custom bookmark annotator (URL fallback for bookmark+) should be registered."
  (should (fboundp 'mr-x/marginalia-annotate-bookmark))
  (should (eq (car (alist-get 'bookmark marginalia-annotators))
              'mr-x/marginalia-annotate-bookmark)))

(ert-deftest config-test-projectile-loaded ()
  "Projectile project management should be loaded."
  (should (featurep 'projectile)))

(ert-deftest config-test-which-key-loaded ()
  "Which-key should be loaded for keybinding discoverability."
  (should (featurep 'which-key)))

(ert-deftest config-test-doom-modeline-loaded ()
  "Doom modeline should be loaded."
  (should (featurep 'doom-modeline)))

(ert-deftest config-test-doom-themes-loaded ()
  "Doom themes should be loaded."
  (should (featurep 'doom-themes)))

(ert-deftest config-test-org-loaded ()
  "Org mode should be loaded."
  (should (featurep 'org)))

(ert-deftest config-test-flycheck-available ()
  "Flycheck should be available."
  (should (fboundp 'flycheck-mode)))

(ert-deftest config-test-corfu-loaded ()
  "Corfu completion should be loaded."
  (should (featurep 'corfu)))

(ert-deftest config-test-perspective-loaded ()
  "Perspective workspace management should be loaded."
  (should (featurep 'perspective)))

(ert-deftest config-test-evil-snipe-loaded ()
  "Evil-snipe should be loaded."
  (should (featurep 'evil-snipe)))

(ert-deftest config-test-persistent-scratch-loaded ()
  "Persistent scratch should be loaded."
  (should (featurep 'persistent-scratch)))

(ert-deftest config-test-yasnippet-available ()
  "Yasnippet should be available."
  (should (fboundp 'yas-minor-mode)))

(ert-deftest config-test-treesit-auto-loaded ()
  "Treesit-auto should be loaded for tree-sitter grammar management."
  (should (featurep 'treesit-auto)))

(ert-deftest config-test-bm-loaded ()
  "BM (visible bookmarks) should be loaded."
  (should (featurep 'bm)))

(ert-deftest config-test-evil-nerd-commenter-available ()
  "Evil-nerd-commenter should be available."
  (should (fboundp 'evilnc-comment-or-uncomment-lines)))

(ert-deftest config-test-posframe-available ()
  "Posframe should be available for child-frame popups."
  (should (fboundp 'posframe-show)))

(ert-deftest config-test-hydra-loaded ()
  "Hydra should be loaded for transient key menus."
  (should (featurep 'hydra)))

(ert-deftest config-test-mode-hydras-defined ()
  "Per-mode hydras dispatched by `mr-x/mode-hydra' should be defined."
  (should (fboundp 'mr-x/mode-hydra))
  (dolist (body '(hydra-dired/body hydra-ibuffer/body hydra-info/body
                  hydra-ediff/body hydra-music-assistant/body
                  hydra-window/body hydra-zoom/body))
    (should (fboundp body))))

(ert-deftest config-test-music-assistant-mode-hydra-controls ()
  "The Music Assistant mode hydra should expose every dashboard control."
  (should (boundp 'hydra-music-assistant/heads))
  (dolist (binding
           '(("SPC" . music-assistant-play-pause)
             ("p" . music-assistant-previous)
             ("n" . music-assistant-next)
             ("h" . music-assistant-seek-backward)
             ("l" . music-assistant-seek-forward)
             ("-" . music-assistant-volume-down)
             ("+" . music-assistant-volume-up)
             ("=" . music-assistant-volume-up)
             ("j" . music-assistant-queue-next)
             ("k" . music-assistant-queue-previous)
             ("RET" . music-assistant-play-selected)
             ("s" . music-assistant-search)
             ("P" . music-assistant-choose-player)
             ("g" . music-assistant-refresh)
             ("?" . describe-mode)
             ("q" . music-assistant-quit)))
    (should (eq (cadr (assoc (car binding)
                             hydra-music-assistant/heads))
                (cdr binding)))))

;; Separate from the Music Assistant tests: different hydra and mode,
;; and the heads mirror the list's own C-c keys.
(ert-deftest config-test-park-list-mode-hydra ()
  "SPC , in the parked-questions list opens `hydra-park' with its actions."
  (should (boundp 'hydra-park/heads))
  (dolist (binding '(("h" . syzygy-park-list-ask-here)
                     ("f" . syzygy-park-list-ask-fork)
                     ("H" . syzygy-park-list-ask-all-here)
                     ("F" . syzygy-park-list-ask-all-fork)
                     ("d" . syzygy-park-list-drop)
                     ("g" . syzygy-park-list-revert)
                     ("q" . nil)))
    (should (equal (cadr (assoc (car binding) hydra-park/heads))
                   (cdr binding))))
  (require 'syzygy-park)
  (let ((hydra-curr-body-fn nil))
    (with-temp-buffer
      (syzygy-park-list-mode)
      (unwind-protect
          (progn
            (mr-x/mode-hydra)
            (should (eq hydra-curr-body-fn 'hydra-park/body)))
        (hydra-keyboard-quit)))))

(ert-deftest config-test-mode-hydra-dispatches-music-assistant ()
  "SPC comma should open Music Assistant controls in its dashboard."
  (require 'music-assistant)
  (should (fboundp 'hydra-music-assistant/body))
  (let ((hydra-curr-body-fn nil))
    (unwind-protect
        (with-temp-buffer
          (music-assistant-mode)
          (mr-x/mode-hydra)
          (should (eq hydra-curr-body-fn
                      'hydra-music-assistant/body)))
      (hydra-keyboard-quit))))

(ert-deftest config-test-project-commands ()
  "Per-project named commands: function defined, dir-locals var safe,
and bound on RET in `projectile-command-map'."
  (should (fboundp 'mr-x/project-command))
  (should (funcall (get 'mr-x/project-commands 'safe-local-variable) '()))
  (should (require 'projectile nil t))
  (should (eq (lookup-key projectile-command-map (kbd "RET"))
              'mr-x/project-command)))

;; Deferred packages — test that autoloads registered the commands,
;; even though the library isn't loaded yet.

(ert-deftest config-test-magit-available ()
  "Magit commands should be autoloaded (deferred package)."
  (should (fboundp 'magit-status)))

(ert-deftest config-test-lsp-available ()
  "LSP mode commands should be autoloaded (deferred package)."
  (should (fboundp 'lsp))
  (should (fboundp 'lsp-deferred)))

(ert-deftest config-test-vterm-available ()
  "Vterm should be available."
  (should (fboundp 'vterm)))

(ert-deftest config-test-pdf-tools-available ()
  "PDF-tools should be available."
  (should (fboundp 'pdf-view-mode)))

(ert-deftest config-test-deadgrep-available ()
  "Deadgrep search should be available."
  (should (fboundp 'deadgrep)))

(ert-deftest config-test-devdocs-available ()
  "Devdocs should be available."
  (should (fboundp 'devdocs-lookup)))

;; ═══════════════════════════════════════════════════════════════════════════
;; Tier 2 — "Are my keybindings intact?"
;; Verify SPC leader map and key groups exist.
;; ═══════════════════════════════════════════════════════════════════════════

(defun config-test--leader-map ()
  "Return the SPC leader keymap from the general override map for normal state."
  (when (and (boundp 'general-override-mode-map)
             (fboundp 'evil-get-auxiliary-keymap))
    (let ((aux (evil-get-auxiliary-keymap general-override-mode-map 'normal)))
      (and aux (lookup-key aux (kbd "SPC"))))))

(ert-deftest config-test-leader-key-exists ()
  "SPC should be bound to a keymap in evil normal state."
  (let ((leader-map (config-test--leader-map)))
    (should leader-map)
    (should (keymapp leader-map))))

(ert-deftest config-test-leader-key-groups ()
  "Core leader key groups should be bound under SPC."
  (let ((leader-map (config-test--leader-map)))
    (should leader-map)
    ;; Each of these should resolve to something (a command or sub-keymap)
    (should (lookup-key leader-map (kbd "a")))   ; Agenda
    (should (lookup-key leader-map (kbd "b")))   ; Buffer
    (should (lookup-key leader-map (kbd "c")))   ; Agent Shell
    (should (lookup-key leader-map (kbd "d")))   ; Dired
    (should (lookup-key leader-map (kbd "e")))   ; Edit config
    (should (lookup-key leader-map (kbd "f")))   ; Find link
    (should (lookup-key leader-map (kbd "g")))   ; Git
    (should (lookup-key leader-map (kbd "p")))   ; Projectile
    (should (lookup-key leader-map (kbd "s")))   ; Surf/streaming
    (should (lookup-key leader-map (kbd "v")))   ; Vterm
    (should (lookup-key leader-map (kbd "w")))   ; Window
    (should (lookup-key leader-map (kbd "x")))   ; Perspectives
    (should (lookup-key leader-map (kbd "P")))   ; Project Dashboard
    (should (lookup-key leader-map (kbd "o")))   ; OS commands
    (should (lookup-key leader-map (kbd "y")))   ; Yank
    (should (lookup-key leader-map (kbd "$")))   ; Finances (ledger)
    (should (lookup-key leader-map (kbd "r")))   ; Reading (books)
    (should (lookup-key leader-map (kbd ";")))   ; LSP
    (should (lookup-key leader-map (kbd "m")))   ; Bookmarks
    (should (lookup-key leader-map (kbd "W")))   ; Window hydra
    (should (lookup-key leader-map (kbd "t")))))  ; Test environment

(ert-deftest config-test-killing-labeled-chat-keeps-stored-label ()
  "Killing a labeled agent-shell buffer must not erase the stored label.
`major-pane--unregister-conversation' runs first on the kill hook and
drops the label from the hash; the agent-recall capture that follows
used to read nil there and delete the label from the sidecar store."
  (require 'agent-recall)
  (require 'major-pane)
  (let* ((dir (make-temp-file "config-test-label-" t))
         (agent-recall-metadata-file (expand-file-name "metadata.el" dir))
         (agent-recall--metadata nil)
         (agent-recall--metadata-loaded-p nil)
         (major-pane--state (major-pane--make-state))
         (sid "cccccccc-0000-0000-0000-000000000009")
         (buf (generate-new-buffer "config-test-labeled-chat")))
    (unwind-protect
        (progn
          (with-current-buffer buf
            (setq-local agent-shell--state `((:session . ((:id . ,sid)))))
            ;; Register directly: the eligibility check wants a real
            ;; agent-shell buffer, and only the list membership matters here.
            (setf (major-pane-state-conversations major-pane--state) (list buf))
            (puthash buf "KEEP ME" major-pane--labels)
            ;; Same order as a live agent-shell buffer.
            (add-hook 'kill-buffer-hook #'major-pane--unregister-conversation nil t)
            (add-hook 'kill-buffer-hook #'agent-recall--session-metadata-capture t t)
            ;; A turn-complete style capture stores the label first.
            (agent-recall--session-metadata-capture))
          (should (equal "KEEP ME" (agent-recall-metadata-get sid 'label)))
          (let ((kill-buffer-query-functions nil))
            (kill-buffer buf))
          (should (equal "KEEP ME" (agent-recall-metadata-get sid 'label))))
      (when (buffer-live-p buf)
        (let ((kill-buffer-query-functions nil)) (kill-buffer buf)))
      (delete-directory dir t))))

(ert-deftest config-test-catalogue-leader-keys ()
  "Catalogue keys resolve: SPC c k saves, SPC c K and SPC m a browse.
SPC m a used to be the bookmark jump, which could hand back a blank chat;
a regression here would silently bring that back."
  (let ((leader-map (config-test--leader-map)))
    (should leader-map)
    (should (eq 'agent-recall-catalogue (lookup-key leader-map (kbd "c k"))))
    (should (eq 'agent-recall-catalogue-browse (lookup-key leader-map (kbd "c K"))))
    ;; SPC m a is defined with a bare `general-define-key' (no override
    ;; map), so it lives in evil's normal-state map, not the leader map.
    (should (eq 'agent-recall-catalogue-browse
                (lookup-key evil-normal-state-map (kbd "SPC m a"))))))

;; ═══════════════════════════════════════════════════════════════════════════
;; Tier 3 — "Are my custom functions defined?"
;; ═══════════════════════════════════════════════════════════════════════════

;; ── Monitor Mode ───────────────────────────────────────────────────────────

(ert-deftest config-test-mr-x-mon-functions ()
  "Monitor-mode commands should be defined and the script should exist."
  (should (fboundp 'mr-x/mon))
  (should (fboundp 'mr-x/mon-toggle-romulus))
  (should (fboundp 'mr-x/mon-toggle-remus))
  (should (fboundp 'mr-x/mon-status))
  (should (file-executable-p (expand-file-name mr-x/mon-script))))

;; ── Agent Shell ────────────────────────────────────────────────────────────

(ert-deftest config-test-mr-x-agent-shell-functions ()
  "Critical agent-shell custom functions should be defined."
  (should (fboundp 'agent-shell-caveman-initialize))
  (should (file-executable-p agent-shell-caveman-codex-wrapper))
  (should (fboundp 'mr-x/agent-shell-toggle))
  (should (fboundp 'mr-x/agent-shell-new-smart))
  (should (fboundp 'mr-x/agent-shell-clone))
  (should (fboundp 'agent-shell-continue-fresh))
  (should (fboundp 'mr-x/agent-shell-roaming))
  (should (fboundp 'mr-x/agent-shell-in-project))
  (should (fboundp 'mr-x/focus-ai-window)))

(ert-deftest config-test-main-frame-lifecycle-loaded ()
  "Main-frame registration and AI focus must load independently of agent-shell."
  (should (featurep 'mr-x-frames))
  (should (boundp 'mr-x/main-frame))
  (should (boundp 'major-pane-home-frame))
  (should (memq #'mr-x/register-frame after-make-frame-functions))
  (should (memq #'mr-x/main-frame-deleted delete-frame-functions))
  (should (eq (symbol-file 'mr-x/focus-ai-window 'defun)
              (symbol-file 'mr-x/register-frame 'defun))))

(ert-deftest config-test-agent-shell-auto-scroll-narrowed ()
  "Internal narrowing must not ask redisplay to measure the chat window."
  (require 'shell-maker)
  (with-temp-buffer
    (setq-local major-mode 'agent-shell-mode)
    (insert "History\nAgent> draft")
    (narrow-to-region 1 9)
    (goto-char (point-max))
    (let ((bounds (cons (point-min) (point-max)))
          (saved-point (point))
          (calls 0))
      (cl-letf (((symbol-function 'get-buffer-window-list)
                 (lambda (&rest _) (list (selected-window))))
                ((symbol-function 'pos-visible-in-window-p)
                 (lambda (&rest _) (cl-incf calls) t)))
        (should-not (shell-maker--should-auto-scroll-p))
        (should (zerop calls)))
      (should (equal bounds (cons (point-min) (point-max))))
      (should (= saved-point (point))))))

(ert-deftest config-test-agent-shell-auto-scroll-wide ()
  "A widened chat still follows a visible end, but not point in scrollback."
  (require 'shell-maker)
  (with-temp-buffer
    (setq-local major-mode 'agent-shell-mode)
    (insert "History\nAgent> draft")
    (let ((calls 0))
      (cl-letf (((symbol-function 'get-buffer-window-list)
                 (lambda (&rest _) (list (selected-window))))
                ((symbol-function 'pos-visible-in-window-p)
                 (lambda (&rest _)
                   (should-not (buffer-narrowed-p))
                   (cl-incf calls)
                   t)))
        (should (shell-maker--should-auto-scroll-p))
        (should (= calls 1))
        (goto-char (point-min))
        (should-not (shell-maker--should-auto-scroll-p))
        (should (= calls 1))))))

(ert-deftest config-test-agent-shell-auto-scroll-other-modes ()
  "The narrowed-chat guard must not change other shell-maker users."
  (require 'shell-maker)
  (with-temp-buffer
    (insert "First\nSecond\n")
    (narrow-to-region 1 7)
    (goto-char (point-max))
    (let ((calls 0))
      (cl-letf (((symbol-function 'get-buffer-window-list)
                 (lambda (&rest _) (list (selected-window))))
                ((symbol-function 'pos-visible-in-window-p)
                 (lambda (&rest _) (cl-incf calls) t)))
        (should (shell-maker--should-auto-scroll-p))
        (should (= calls 1))))))

(ert-deftest config-test-agent-shell-auto-scroll-preserves-draft ()
  "A streamed insert above the narrowed prompt preserves draft and point."
  (require 'agent-shell)
  (with-temp-buffer
    (setq-local major-mode 'agent-shell-mode)
    (insert "History\nAgent> draft")
    (let* ((prompt-start (copy-marker 9))
           (comint-last-prompt (cons prompt-start (copy-marker 16)))
           (comint-last-output-start (copy-marker 1))
           (comint-use-prompt-regexp nil)
           (calls 0))
      (unwind-protect
          (progn
            (cl-letf (((symbol-function 'get-buffer-window-list)
                       (lambda (&rest _) (list (selected-window))))
                      ((symbol-function 'pos-visible-in-window-p)
                       (lambda (&rest _) (cl-incf calls) t)))
              (agent-shell--with-buffer-narrowed-to prompt-start
                (shell-maker-with-auto-scroll-edit
                 (insert "Streamed\n"))))
            (should (zerop calls))
            (should-not (buffer-narrowed-p))
            (should (eobp))
            (should (equal (buffer-substring-no-properties
                            prompt-start (point-max))
                           "Agent> draft"))
            (should (equal (buffer-substring-no-properties 1 prompt-start)
                           "History\nStreamed\n")))
        (set-marker (car comint-last-prompt) nil)
        (set-marker (cdr comint-last-prompt) nil)
        (set-marker comint-last-output-start nil)))))

(ert-deftest config-test-agent-shell-typing-redraw-hooks-advised ()
  "Typing and visual-selection redraws must lift internal hook narrowing."
  (require 'corfu)
  (require 'evil)
  (dolist (hook '(corfu--post-command evil-visual-post-command))
    (should (advice-member-p #'mr-x/agent-shell--redisplay-without-command-narrowing
                             hook))))

(ert-deftest config-test-agent-shell-typing-corfu-redraw-wide ()
  "Corfu must see the full chat under Emacs's labeled command-hook restriction."
  (require 'corfu)
  (with-temp-buffer
    (setq-local major-mode 'agent-shell-mode)
    (insert "History\nAgent> draft")
    (let ((full (cons (point-min) (point-max))) seen)
      (with-restriction 5 19 :label 'long-line-optimizations-in-command-hooks
        (cl-letf (((symbol-function 'corfu--continue-p) (lambda () t))
                  ((symbol-function 'corfu--exhibit)
                   (lambda () (setq seen (cons (point-min) (point-max))))))
          (corfu--post-command))
        (should (equal seen full))
        (should (equal (cons (point-min) (point-max)) '(5 . 19)))))))

(ert-deftest config-test-agent-shell-typing-redraw-keeps-manual-narrowing ()
  "Lifting the core hook restriction must preserve the user's outer narrowing."
  (with-temp-buffer
    (setq-local major-mode 'agent-shell-mode)
    (insert "History\nAgent> draft")
    (narrow-to-region 3 20)
    (with-restriction 5 19 :label 'long-line-optimizations-in-command-hooks
      (should (equal
               (mr-x/agent-shell--redisplay-without-command-narrowing
                (lambda (value) (list value (point-min) (point-max))) 'result)
               '(result 3 20)))
      (should (equal (cons (point-min) (point-max)) '(5 . 19))))
    (should (equal (cons (point-min) (point-max)) '(3 . 20)))))

(ert-deftest config-test-agent-shell-typing-redraw-other-modes ()
  "Non-chat buffers must retain their internal command-hook restriction."
  (with-temp-buffer
    (insert "History\nAgent> draft")
    (with-restriction 5 19 :label 'long-line-optimizations-in-command-hooks
      (should (equal
               (mr-x/agent-shell--redisplay-without-command-narrowing
                (lambda () (cons (point-min) (point-max))))
               '(5 . 19))))))

(ert-deftest config-test-agent-shell-typing-line-numbers-full-width ()
  "Gutter width must use the full transcript even inside a core restriction."
  (with-temp-buffer
    (insert (make-string 10000 ?\n) "Agent> draft")
    (let ((display-line-numbers-type 'visual))
      (with-restriction 9000 9001 :label 'long-line-optimizations-in-command-hooks
        (mr-x/agent-shell-stable-line-numbers)
        (should (bound-and-true-p display-line-numbers-mode))
        (should (eq display-line-numbers 'visual))
        (should (>= display-line-numbers-width 5))
        (should display-line-numbers-widen)
        (should display-line-numbers-grow-only)
        (should (local-variable-p 'display-line-numbers-grow-only))
        (should (memq #'display-line-numbers-update-width pre-command-hook))
        (should (equal (cons (point-min) (point-max)) '(9000 . 9001)))))))

(ert-deftest config-test-agent-shell-typing-line-numbers-keeps-settings ()
  "Stabilizing a live chat must preserve its numbering style and larger gutter."
  (with-temp-buffer
    (insert "Agent> draft")
    (setq-local display-line-numbers 'relative
                display-line-numbers-width 7)
    (mr-x/agent-shell-stable-line-numbers)
    (should (eq display-line-numbers 'relative))
    (should (= display-line-numbers-width 7))))

(ert-deftest config-test-opencode-command ()
  "OpenCode is discoverable on the phone when the multiplex is installed."
  (require 'agent-shell-opencode)
  (should (equal agent-shell-opencode-acp-command
                 (append (when (executable-find "acp-multiplex") '("acp-multiplex"))
                         (list (expand-file-name "~/.opencode/bin/opencode") "acp"))))
  (should (file-executable-p (expand-file-name "~/.opencode/bin/opencode"))))

(ert-deftest config-test-opencode-glm-flash-preset ()
  "The rig exposes pinned GLM Flash through OpenCode's bypass agent.
The agent is defined in ~/.config/opencode/opencode.json with every
permission set to allow, the OpenCode analogue of bypassPermissions."
  (let ((preset (assq ?g mr-x/agent-shell-presets)))
    (should preset)
    (should (equal (cdr preset)
                   '("GLM 5.3 Flash · Full"
                     "openrouter/z-ai/glm-5.3-flash"
                     "bypass"
                     agent-shell-opencode-make-agent-config)))))

(ert-deftest config-test-mobile-preset-launch-confirms-before-submitting ()
  "Legacy phone presets must use the same confirmation gate as New Chat."
  (with-temp-buffer
    (let ((buffer (current-buffer)) confirmed
          (mr-x/agent-shell-presets '((?z "Test" "sol" "agent" nil "high"))))
      (cl-letf (((symbol-function 'mr-x/agent-shell--config-with)
                 (lambda (&rest _) '((:identifier . codex)
                                     (:default-model-id . (lambda () "sol"))
                                     (:default-session-mode-id . (lambda () "agent")))))
                ((symbol-function 'agent-shell--start)
                 (lambda (&rest args)
                   (should-not (map-elt (plist-get args :config) :default-model-id))
                   (should-not (map-elt (plist-get args :config) :default-session-mode-id))
                   buffer))
                ((symbol-function 'syzygy-launch--configure)
                 (lambda (buf settings task) (setq confirmed (list buf settings task))))
                ((symbol-function 'mr-x/agent-label-sync) #'ignore)
                ((symbol-function 'run-at-time) (lambda (&rest _) (ert-fail "Unconfirmed deferred prompt"))))
        (mr-x/agent-shell-spawn-for-mobile temporary-file-directory "" "First prompt" "z")
        (should (equal confirmed
                       (list buffer '((agent . "codex") (model . "sol")
                                      (mode . "agent") (effort . "high")) "First prompt")))))))

(ert-deftest config-test-agent-preset-labels-use-canonical-names ()
  "Preset labels use family-first model versions and shared permission names."
  (should
   (equal (mapcar (lambda (preset) (cons (car preset) (nth 1 preset)))
                  mr-x/agent-shell-presets)
          '((?f . "Fable 5.2 · Full")
            (?o . "Opus 5.5 · Full")
            (?s . "Sonnet 5.5 · Accept edits")
            (?p . "Opus 5.5 · Plan")
            (?a . "Astra 6 · Full")
            (?c . "Sol 6.1 · Full")
            (?x . "Sol 6.1 Max · Full")
            (?O . "Luna 6 · Build")
            (?g . "GLM 5.3 Flash · Full")
            (?d . "DeepSeek Chat · Accept edits")))))

(ert-deftest config-test-preset-prompt-lists-every-key-by-vendor ()
  "The preset picker shows one row per vendor and every preset key."
  (let* ((mr-x/agent-shell-codex-accounts
          '(("main" . nil) ("B" . "~/.codex-b")))
         (prompt (mr-x/agent-shell--preset-prompt "Preset: ")))
    (dolist (preset mr-x/agent-shell-presets)
      (should (string-match-p (concat "\\(^\\| \\)" (regexp-quote (string (car preset))) " ")
                              prompt)))
    (should (string-suffix-p "Preset: " prompt))
    (should (= (1+ (length (seq-uniq (mapcar #'mr-x/agent-shell--preset-vendor
                                              mr-x/agent-shell-presets))))
               (length (split-string prompt "\n"))))
    (should (string-match-p "asks account" prompt)))
  (let ((mr-x/agent-shell-codex-accounts '(("main" . nil))))
    (should-not (string-match-p "asks account"
                                (mr-x/agent-shell--preset-prompt "Preset: "))))
  (should (eq (mr-x/agent-shell--preset-vendor (assq ?f mr-x/agent-shell-presets)) 'claude))
  (should (eq (mr-x/agent-shell--preset-vendor (assq ?a mr-x/agent-shell-presets)) 'codex))
  (should (eq (mr-x/agent-shell--preset-vendor (assq ?g mr-x/agent-shell-presets)) 'opencode))
  (should (eq (mr-x/agent-shell--preset-vendor (assq ?d mr-x/agent-shell-presets)) 'deepseek))
  (dolist (mode '("bypassPermissions" "agent-full-access" "bypass"))
    (should (equal (mr-x/agent-shell--preset-mode-word mode) "full")))
  (should (equal (mr-x/agent-shell--preset-mode-word "acceptEdits") "accept edits"))
  (should (equal (mr-x/agent-shell--preset-mode-word "agent") "auto"))
  (should (equal (mr-x/agent-shell--preset-mode-word "read-only") "ask"))
  (should (equal (mr-x/agent-shell--preset-mode-word "default") "manual")))

(ert-deftest config-test-codex-account-main-leaves-config-alone ()
  "The first Codex account has no CODEX_HOME and must not copy the config."
  (require 'agent-shell-openai)
  (let ((config (agent-shell-openai-make-codex-config)))
    (should (eq (mr-x/agent-shell--config-for-codex-account
                 config (car mr-x/agent-shell-codex-accounts))
                config))))

(ert-deftest config-test-codex-account-b-sets-codex-home ()
  "Account B runs codex-acp with CODEX_HOME=~/.codex-b and a named buffer."
  (require 'agent-shell-openai)
  (let* ((seen nil)
         (account '("B" . "~/.codex-b"))
         (config (mr-x/agent-shell--config-for-codex-account
                  (agent-shell-openai-make-codex-config) account)))
    (should (equal (alist-get :buffer-name config) "Codex B"))
    (should (equal (alist-get :mode-line-name config) "Codex B"))
    (cl-letf (((symbol-function 'agent-shell--make-acp-client)
               (lambda (&rest args) (setq seen args) 'client)))
      (should (eq (funcall (alist-get :client-maker config) (current-buffer))
                  'client)))
    (should (member (concat "CODEX_HOME=" (expand-file-name "~/.codex-b"))
                    (plist-get seen :environment-variables)))
    (should (equal (plist-get seen :command)
                   (car agent-shell-openai-codex-acp-command)))))

(ert-deftest config-test-codex-account-resume-from-transcript-header ()
  "A \"Codex B\" transcript resumes on account B; others fall through."
  (require 'agent-shell-openai)
  (let ((header nil)
        (mr-x/agent-shell-codex-accounts
         '(("main" . nil) ("B" . "~/.codex-b"))))
    (cl-letf (((symbol-function 'agent-recall--read-agent-name)
               (lambda (_file) header)))
      (setq header "Codex B")
      (let ((config (mr-x/agent-shell--codex-account-config-for-transcript "x")))
        (should (equal (alist-get :buffer-name config) "Codex B")))
      (dolist (h '("Codex" "Codex main" "Claude Code" "Codex nope" nil))
        (setq header h)
        (should-not (mr-x/agent-shell--codex-account-config-for-transcript "x"))))))

(ert-deftest config-test-codex-account-prompt-only-for-codex-presets ()
  "Only Codex presets ask for an account, and only when there are several.
One account returns unasked; with two, RET picks the first, 2 the second."
  (should (mr-x/agent-shell--codex-preset-p (assq ?c mr-x/agent-shell-presets)))
  (should-not (mr-x/agent-shell--codex-preset-p (assq ?f mr-x/agent-shell-presets)))
  (should-not (assq ?B mr-x/agent-shell-presets))
  (let ((mr-x/agent-shell-codex-accounts '(("main" . nil))))
    (cl-letf (((symbol-function 'read-char-choice)
               (lambda (&rest _) (error "Must not prompt with one account"))))
      (should (equal (car (mr-x/agent-shell--read-codex-account)) "main"))))
  (let ((mr-x/agent-shell-codex-accounts
         '(("main" . nil) ("B" . "~/.codex-b"))))
    (cl-letf (((symbol-function 'read-char-choice) (lambda (&rest _) ?\r)))
      (should (equal (car (mr-x/agent-shell--read-codex-account)) "main")))
    (cl-letf (((symbol-function 'read-char-choice) (lambda (&rest _) ?2)))
      (should (equal (car (mr-x/agent-shell--read-codex-account)) "B")))))

(ert-deftest config-test-agent-shell-clone-reuses-current-model-in-fresh-session ()
  "Clone starts a fresh shell with the source provider, model, and directory."
  (let* ((source-config
          '((:identifier . codex)
            (:default-model-id . (lambda () "old-default"))))
         (source-state
          `((:agent-config . ,source-config)
            (:config-options
             . (((:id . "model")
                 (:category . "model")
                 (:current-value . "gpt-current"))))))
         captured-directory
         captured-args)
    (with-temp-buffer
      (setq-local major-mode 'agent-shell-mode)
      (setq-local default-directory "/tmp/clone-source/")
      (setq-local agent-shell--state source-state)
      (cl-letf (((symbol-function 'agent-shell--start)
                 (lambda (&rest args)
                   (setq captured-directory default-directory
                         captured-args args)
                   'spawned-shell)))
        (should (eq (mr-x/agent-shell-clone) 'spawned-shell))))
    (let ((clone-config (plist-get captured-args :config)))
      (should (equal captured-directory "/tmp/clone-source/"))
      (should (eq (plist-get captured-args :new-session) t))
      (should-not (plist-member captured-args :fork-session-id))
      (should (eq (map-elt clone-config :identifier) 'codex))
      (should-not (eq clone-config source-config))
      (should (equal (funcall (map-elt clone-config :default-model-id))
                     "gpt-current"))
      (should (equal (funcall (map-elt source-config :default-model-id))
                     "old-default")))))

(ert-deftest config-test-agent-shell-clone-is-a-local-slash-command ()
  "The local /clone command resolves to the clone implementation."
  (should (eq (cdr (assoc "clone" mr-x/agent-shell-local-commands))
              'mr-x/agent-shell-clone)))

(ert-deftest config-test-agent-shell-busy-local-command-stays-local ()
  "A local slash command submitted mid-turn must not reach the agent."
  (with-temp-buffer
    (setq-local major-mode 'agent-shell-mode)
    (setq-local syzygy-resync--behind 0)
    (setq-local syzygy-live-mode nil)
    (setq-local agent-shell-refs--list '("Reference text"))
    (let* ((ran nil)
           (handler (lambda () (setq ran t)))
           (mr-x/agent-shell-local-commands
            (list (cons "clear" handler)))
           (agent-shell-busy-submit-default-function
            (lambda (prompt)
              (ert-fail (format "Local command reached router: %s" prompt)))))
      (agent-shell--busy-submit :prompt "/clear")
      (should ran)
      (should (equal agent-shell-refs--list '("Reference text"))))))

(ert-deftest config-test-agent-shell-inbox ()
  "Phone-screenshot inbox package should be loaded with its entry points."
  (should (featurep 'agent-shell-inbox))
  (should (fboundp 'agent-shell-inbox-arm))
  (should (fboundp 'agent-shell-inbox-disarm))
  (should (fboundp 'agent-shell-inbox-armed-p)))

(ert-deftest config-test-agent-shell-notify-integration ()
  "Agent attention should own notifications through the Shadow module."
  (should (featurep 'agent-shell-notify))
  (should (eq agent-shell-attention-notify-function
              #'mr-x/agent-shell-notify)))

(ert-deftest config-test-agent-shell-push-integration ()
  "Phone push module loads, is off by default, and hooks attention events."
  (should (featurep 'agent-shell-push))
  (should-not (default-value 'agent-shell-push-mode))
  (should (advice-member-p #'agent-shell-push--on-success
                           'agent-shell-attention--handle-success))
  (should (advice-member-p #'agent-shell-push--on-failure
                           'agent-shell-attention--handle-failure))
  (should (advice-member-p #'agent-shell-push--on-event
                           'agent-shell-attention--handle-event))
  ;; Phone-initiated turns end with a synthetic turn_complete notification
  ;; from acp-multiplex, never a turn-complete attention event.
  (should (advice-member-p #'agent-shell-push--on-notification
                           'agent-shell--on-notification))
  (should (eq (lookup-key (config-test--leader-map) (kbd "c N"))
              'agent-shell-push-mode)))

(ert-deftest config-test-agent-shell-macext-notifications-disabled ()
  "Macext must not duplicate notifications owned by agent-shell-attention."
  (require 'agent-shell-macext)
  (should (boundp 'agent-shell-macext-notifications))
  (should-not agent-shell-macext-notifications)
  (should-not agent-shell-macext-notify-current-buffer))

(ert-deftest config-test-agent-terminal ()
  "Agent terminal observer package should be loaded with its entry points."
  (should (featurep 'agent-terminal))
  (should (fboundp 'agent-terminal--ingest))
  (should (fboundp 'agent-terminal-clear))
  (should (fboundp 'mr-x/agent-terminal))
  ;; Phase 2 — tmux interception entry points
  (should (fboundp 'mr-x/agent-tmux-toggle))
  (should (fboundp 'mr-x/agent-terminal-attach))
  (should (fboundp 'mr-x/agent-terminal-live))
  (should (fboundp 'agent-terminal-tmux-enabled-p))
  ;; Phase 3 — ACP terminal channel shims
  (should (fboundp 'agent-terminal--acp-add-capability))
  (should (fboundp 'agent-terminal--acp-transform-update))
  (should (fboundp 'agent-terminal--acp-transform-notification)))

(ert-deftest config-test-agent-terminal-acp-transform ()
  "Terminal-channel updates should rewrite to console blocks agent-shell renders.
Payload shapes live-probed from claude-agent-acp 0.54.1 (2026-07-25)."
  ;; Data update: _meta.terminal_output, no content key -> block injected
  (let ((update (json-parse-string
                 "{\"_meta\":{\"terminal_output\":{\"terminal_id\":\"t1\",\"data\":\"hello\"}},\"toolCallId\":\"t1\",\"sessionUpdate\":\"tool_call_update\"}"
                 :object-type 'alist :null-object nil :false-object nil)))
    (agent-terminal--acp-transform-update update)
    (should (string-match-p "```console\nhello\n```"
                            (map-nested-elt (aref (map-elt update 'content) 0)
                                            '(content text)))))
  ;; Completed failure: terminal item + rawOutput + nonzero exit -> block + badge
  (let ((update (json-parse-string
                 "{\"sessionUpdate\":\"tool_call_update\",\"status\":\"failed\",\"rawOutput\":\"boom\",\"content\":[{\"type\":\"terminal\",\"terminalId\":\"t1\"}],\"_meta\":{\"terminal_exit\":{\"terminal_id\":\"t1\",\"exit_code\":3,\"signal\":null}}}"
                 :object-type 'alist :null-object nil :false-object nil)))
    (agent-terminal--acp-transform-update update)
    (let ((text (map-nested-elt (aref (map-elt update 'content) 0) '(content text))))
      (should (string-match-p "boom" text))
      (should (string-match-p "✗ exit 3" text))))
  ;; Placeholder tool_call -> terminal item dropped, nothing invented
  (let ((update (json-parse-string
                 "{\"sessionUpdate\":\"tool_call\",\"status\":\"pending\",\"content\":[{\"type\":\"terminal\",\"terminalId\":\"t1\"}],\"_meta\":{\"terminal_info\":{\"terminal_id\":\"t1\"}}}"
                 :object-type 'alist :null-object nil :false-object nil)))
    (agent-terminal--acp-transform-update update)
    (let ((c (map-elt update 'content)))
      (should (or (null c) (= 0 (length c)))))))

(ert-deftest config-test-agent-terminal-ingest-roundtrip ()
  "A hook-shaped payload should land in the observer buffer; bad input is swallowed."
  (let ((agent-terminal-buffer-name " *agent-terminal-test*")
        (agent-terminal--last-session nil))
    (unwind-protect
        (progn
          (should (agent-terminal--ingest
                   (base64-encode-string
                    (encode-coding-string
                     (json-serialize '(:phase "pre" :session "test1234-abcd"
                                       :cwd "/tmp" :command "echo hi"
                                       :description "Test" :output ""
                                       :interrupted :false))
                     'utf-8)
                    t)))
          (should-not (agent-terminal--ingest "!!!not-base64"))
          (with-current-buffer (agent-terminal--buffer)
            (should (string-match-p "echo hi" (buffer-string)))
            (should (string-match-p "test1234" (buffer-string)))))
      (kill-buffer " *agent-terminal-test*"))))

(ert-deftest config-test-mr-x-agent-shell-input-functions ()
  "Agent shell input helpers should be defined."
  (should (fboundp 'mr-x/agent-shell-smart-insert))
  (should (fboundp 'mr-x/agent-shell-smart-append))
  (should (fboundp 'mr-x/agent-shell-smart-paste))
  (should (fboundp 'mr-x/agent-shell-clear-prompt))
  (should (fboundp 'mr-x/agent-shell-send-region-no-switch)))

(ert-deftest config-test-mr-x-agent-shell-permission-functions ()
  "Agent shell permission handling should be defined."
  (should (fboundp 'mr-x/agent-shell-allow))
  (should (fboundp 'mr-x/agent-shell-deny))
  (should (fboundp 'mr-x/agent-shell-allow-always))
  (should (fboundp 'mr-x/respond-to-permission))
  (should (fboundp 'mr-x/permission-format-line)))

(ert-deftest config-test-mr-x-agent-shell-diff-functions ()
  "Agent shell diff viewing should be defined."
  (should (fboundp 'mr-x/agent-shell-view-diff))
  (should (fboundp 'mr-x/agent-shell-diff-clean-exit))
  (should (fboundp 'mr-x/fontify-diff-with-language)))

(ert-deftest config-test-mr-x-agent-shell-context-functions ()
  "Agent shell context management should be defined."
  (should (fboundp 'mr-x/agent-shell-clear-context))
  (should (fboundp 'mr-x/agent-shell-set-mode-direct)))

;; ── Quick Ask (LLM) ───────────────────────────────────────────────────────

(ert-deftest config-test-mr-x-quick-ask-functions ()
  "Quick Ask LLM interface should be defined."
  (should (fboundp 'mr-x/quick-ask))
  (should (fboundp 'mr-x/quick-ask--submit))
  (should (fboundp 'mr-x/quick-ask--cancel))
  (should (fboundp 'mr-x/quick-ask--attach-file))
  (should (fboundp 'mr-x/quick-ask--attach-buffer))
  (should (fboundp 'mr-x/quick-ask--attach-region))
  (should (fboundp 'mr-x/quick-ask--detach-all))
  (should (fboundp 'mr-x/quick-ask--last-response)))

;; ── Bash Watcher ───────────────────────────────────────────────────────────

(ert-deftest config-test-mr-x-bash-watcher-functions ()
  "Bash watcher should be defined."
  (should (fboundp 'mr-x/bash-watcher-log))
  (should (fboundp 'mr-x/bash-watcher-toggle)))

;; ── Development / Terminal ─────────────────────────────────────────────────

(ert-deftest config-test-mr-x-dev-functions ()
  "Development environment functions should be defined."
  (should (fboundp 'mr-x/spawn-dev-environment))
  (should (fboundp 'mr-x/spawn-project-terminal-frame))
  (should (fboundp 'mr-x/test-environment))
  (should (fboundp 'mr-x/restart-dev-environment))
  (should (fboundp 'mr-x/clear-and-restart-dev-environment)))

(ert-deftest config-test-mr-x-vterm-functions ()
  "Vterm helper functions should be defined."
  (should (fboundp 'mr-x/vterm-popup))
  (should (fboundp 'mr-x/vterm-in-dir))
  (should (fboundp 'mr-x/vterm-run))
  (should (fboundp 'mr-x/vterm-buffer))
  (should (fboundp 'mr-x/vterm-frame))
  (should (fboundp 'mr-x/vterm-restart)))

(defvar diff-haven-session-pop-out)
(defvar diff-haven-panel-pop-out)

(ert-deftest config-test-review-popup-preserves-footer-and-diff ()
  "Help must not inherit the review footer's one-line window."
  (require 'diff-haven-panel)
  (save-window-excursion
    (let* ((diff-haven-session-pop-out nil)
           (diff-haven-panel-pop-out nil)
           ;; This is about the strip's one-line window, so keep it shown.
           (diff-haven-panel-hints 'always)
           (session (diff-haven-session-start
                     (make-diff-haven-changeset
                      :name "popup-test" :title "Popup test" :range-label "old -> new"
                      :files (lambda () (list (list :path "test.el" :kind 'modified)))
                      :text (lambda (_file side callback)
                              (funcall callback (if (eq side 'old) "old\n" "new\n"))))))
           (help (generate-new-buffer "*Help*"))
           (messages (generate-new-buffer "*Warnings*")))
      (unwind-protect
          (progn
            (diff-haven-panel-open session)
            (dolist (buffer (list help messages))
              (with-current-buffer buffer
                (help-mode)
                (let ((inhibit-read-only t))
                  (insert (make-string 40 ?\n)))))
            (let* ((footer (get-buffer-window "*review hints*"))
                   (old (get-buffer-window (diff-haven-session-old-buffer session)))
                   (new (get-buffer-window (diff-haven-session-new-buffer session)))
                   (edges (list (window-edges old) (window-edges new)))
                   (popup (display-buffer help)))
              (should-not (eq popup footer))
              (should (> (window-body-height popup) 2))
              (should (eq (selected-window) popup))
              (should (eq (window-buffer footer) (get-buffer "*review hints*")))
              (should (= (nth 0 (window-edges popup)) (nth 0 (window-edges old))))
              (should (= (nth 2 (window-edges popup)) (nth 2 (window-edges new))))
              (should (<= (nth 3 (window-edges popup)) (nth 1 (window-edges footer))))
              (diff-haven-panel--show-hints session)
              (should (eq (window-buffer popup) help))
              (select-window new)
              (should (eq popup (display-buffer messages)))
              (should (eq (selected-window) popup))
              (should (eq (window-buffer old) (diff-haven-session-old-buffer session)))
              (should (eq (window-buffer new) (diff-haven-session-new-buffer session)))
              (quit-window nil popup)
              (should-not (window-live-p popup))
              (should (equal edges (list (window-edges old) (window-edges new))))))
        (diff-haven-session-quit)
        (kill-buffer help)
        (kill-buffer messages)))))

(ert-deftest config-test-popup-outside-review-keeps-side-window ()
  "The review exception must not change ordinary popup placement."
  (save-window-excursion
    (let ((buffer (generate-new-buffer "*Help*")))
      (unwind-protect
          (progn
            (with-current-buffer buffer
              (help-mode)
              (let ((inhibit-read-only t)) (insert (make-string 40 ?\n))))
            (let ((window (display-buffer buffer)))
              (should (eq (window-parameter window 'window-side) 'bottom))
              (should (> (window-body-height window) 2))
              (quit-window nil window)))
        (kill-buffer buffer)))))

(ert-deftest config-test-popup-placement-policy ()
  "Popup placement lives in display-buffer-alist; popper only tracks.
Popper must NOT control display, the popup rule must be present, and a
'raised buffer must escape the rule (mr-x/vterm-buffer relies on it)."
  (should (null popper-display-control))
  (should (fboundp 'mr-x/popup-buffer-p))
  (should (fboundp 'mr-x/popup-window-height))
  (let ((rule (assq 'mr-x/popup-buffer-p display-buffer-alist)))
    (should rule)
    (should (memq 'mr-x/display-popup (cadr rule)))
    (should (equal '(side . bottom) (assq 'side (cddr rule)))))
  ;; membership: vterm names in, raised buffers out, mdox names out
  (let ((buf (generate-new-buffer "*vterm-policy-test*")))
    (unwind-protect
        (progn
          (should (mr-x/popup-buffer-p buf))
          (with-current-buffer buf
            (setq-local popper-popup-status 'raised))
          (should-not (mr-x/popup-buffer-p buf)))
      (kill-buffer buf)))
  (let ((buf (generate-new-buffer "node--Mdox-thing")))
    (unwind-protect
        (should-not (mr-x/popup-buffer-p buf))
      (kill-buffer buf))))

;; ── Org / Agenda ───────────────────────────────────────────────────────────

(ert-deftest config-test-mr-x-org-agenda-core ()
  "Core org-agenda custom functions should be defined."
  (should (fboundp 'mr-x/org-mode-setup))
  (should (fboundp 'mr-x/fix-org-mode-buffers))
  (should (fboundp 'mr-x/agenda-refresh-all))
  (should (fboundp 'mr-x/agenda-redo-preserving-position))
  (should (fboundp 'mr-x/agenda-auto-refresh)))

(ert-deftest config-test-mr-x-org-agenda-styling ()
  "Agenda styling functions should be defined."
  (should (fboundp 'mr-x/style-org-agenda))
  (should (fboundp 'mr-x/style-routine-entries))
  (should (fboundp 'mr-x/style-timed-todo-entries))
  (should (fboundp 'mr-x/style-agenda-entries))
  (should (fboundp 'mr-x/style-habit-entries))
  (should (fboundp 'mr-x/style-agenda-separators))
  (should (fboundp 'mr-x/agenda-strike-through-done))
  (should (fboundp 'mr-x/agenda-prettify-priorities))
  (should (fboundp 'mr-x/agenda-style-section-headers)))

(ert-deftest config-test-mr-x-org-agenda-skip ()
  "Agenda skip functions should be defined."
  (should (fboundp 'mr-x/agenda-skip-habits))
  (should (fboundp 'mr-x/agenda-skip-non-habits))
  (should (fboundp 'mr-x/agenda-skip-untimed))
  (should (fboundp 'mr-x/agenda-skip-timed))
  (should (fboundp 'mr-x/agenda-skip-routines))
  (should (fboundp 'mr-x/agenda-skip-if-deadline)))

(ert-deftest config-test-mr-x-org-agenda-views ()
  "Agenda view dispatch functions should be defined."
  (should (fboundp 'mr-x/org-agenda-day))
  (should (fboundp 'mr-x/org-agenda-custom))
  (should (fboundp 'mr-x/org-agenda-dashboard))
  (should (fboundp 'mr-x/org-agenda-focus))
  (should (fboundp 'mr-x/org-agenda-full)))

(ert-deftest config-test-mr-x-org-agenda-navigation ()
  "Agenda section navigation functions should be defined."
  (should (fboundp 'mr-x/agenda-next-section))
  (should (fboundp 'mr-x/agenda-prev-section))
  (should (fboundp 'mr-x/agenda-next-header))
  (should (fboundp 'mr-x/agenda-prev-header)))

;; ── Mdox / Documentation ──────────────────────────────────────────────────

(ert-deftest config-test-mr-x-mdox-functions ()
  "Mdox documentation functions should be defined."
  (should (fboundp 'mr-x/mdox-view))
  (should (fboundp 'mr-x/mdox-search))
  (should (fboundp 'mr-x/mdox-new))
  (should (fboundp 'mr-x/mdox-next-heading))
  (should (fboundp 'mr-x/mdox-prev-heading))
  (should (fboundp 'mr-x/view-shortcuts))
  (should (fboundp 'mr-x/search-shortcuts)))

;; ── Org-roam ───────────────────────────────────────────────────────────────

(ert-deftest config-test-org-roam-functions ()
  "Org-roam custom functions should be defined."
  (should (fboundp 'my/org-roam-find-project))
  (should (fboundp 'my/org-roam-capture-inbox))
  (should (fboundp 'my/org-roam-capture-task))
  (should (fboundp 'my/org-roam-filter-by-tag))
  (should (fboundp 'my/org-roam-list-notes-by-tag))
  (should (fboundp 'my/org-roam-copy-todo-to-today)))

;; ── Reading / Books ────────────────────────────────────────────────────────

(ert-deftest config-test-mr-x-reading-functions ()
  "Book reading functions should be defined."
  (should (fboundp 'mr-x/book-new))
  (should (fboundp 'mr-x/book-open-pdf))
  (should (fboundp 'mr-x/book-open-notes))
  (should (fboundp 'mr-x/book-update-progress))
  (should (fboundp 'mr-x/book-mark-finished))
  (should (fboundp 'mr-x/select-reading-book)))

;; ── UI / Display / Window ──────────────────────────────────────────────────

(ert-deftest config-test-mr-x-ui-functions ()
  "UI and display functions should be defined."
  (should (fboundp 'mr-x/set-font-faces))
  (should (fboundp 'mr-x/org-babel-tangle-config))
  (should (fboundp 'mr-x/new-scratch))
  (should (fboundp 'mr-x/global-scratch))
  (should (fboundp 'mr-x/escape-quit))
  (should (fboundp 'mr-x/rotate-windows))
  (should (fboundp 'mr-x/visual-bell))
  (should (fboundp 'mr-x/copy-last-message)))

;; ── Session State ──────────────────────────────────────────────────────────

(ert-deftest config-test-mr-x-session-functions ()
  "Session save/restore functions should be defined."
  (should (fboundp 'mr-x/save-session-state))
  (should (fboundp 'mr-x/restore-session-state))
  (should (fboundp 'mr-x/session-state-summary)))

(defmacro config-test--with-session-files (&rest body)
  "Run BODY with the session layout and convo files in a temp directory."
  (declare (indent 0))
  `(let* ((dir (make-temp-file "session-test-" t))
          (mr-x/session-file (expand-file-name "session-state.el" dir))
          (mr-x/session-workspace-file (expand-file-name "session-workspace.el" dir))
          (mr-x/crash-workspace-current nil)
          (mr-x/session-restore-result nil)
          (mr-x/session-restore-operation nil))
     (unwind-protect (progn ,@body)
       (delete-directory dir t))))

(ert-deftest config-test-session-restore-resumes-saved-convos-by-default ()
  "The restart restore hands the saved convo list over, so convos not shown
in any window come back too; LAYOUT-ONLY hands over none."
  (config-test--with-session-files
    (let ((convos (list (list :session-id "sid-a" :cwd "/tmp/" :agent 'claude-code)
                        (list :session-id "sid-b" :cwd "/tmp/" :agent 'codex)))
          calls)
      (mr-x/crash-capture--write mr-x/session-file nil)
      (mr-x/crash-capture--write mr-x/session-workspace-file convos)
      (cl-letf (((symbol-function 'mr-x/crash-restore-legacy-session) (lambda (s) s))
                ((symbol-function 'mr-x/crash-workspace-start)
                 (lambda (_owner workspace &rest _) (push workspace calls) 'op)))
        (mr-x/restore-session-state)
        (mr-x/restore-session-state t))
      (should (equal (nreverse calls) (list convos nil))))))

(ert-deftest config-test-session-restore-without-convo-file-is-layout-only ()
  "A layout saved before the convo file existed still restores."
  (config-test--with-session-files
    (let (calls)
      (mr-x/crash-capture--write mr-x/session-file nil)
      (cl-letf (((symbol-function 'mr-x/crash-restore-legacy-session) (lambda (s) s))
                ((symbol-function 'mr-x/crash-workspace-start)
                 (lambda (_owner workspace &rest _) (push workspace calls) 'op)))
        (mr-x/restore-session-state))
      (should (equal calls (list nil))))))

(ert-deftest config-test-session-capture-saves-convos-with-layout ()
  "Each capture writes the convo list next to the frame layout."
  (config-test--with-session-files
    (let ((entries (list (list :session-id "sid-a" :cwd "/tmp/" :agent 'claude-code)))
          (mr-x/session-capture-last nil)
          (mr-x/crash-runtime--identity nil))
      (cl-letf (((symbol-function 'mr-x/--session-frames) (lambda () nil))
                ((symbol-function 'mr-x/--session-save-legacy-placement) #'ignore))
        (mr-x/session-capture entries))
      (should (equal (mr-x/crash-capture--read mr-x/session-workspace-file) entries)))))

(ert-deftest config-test-session-restore-report-names-failures ()
  (should (equal (mr-x/--session-restore-report '(:status restored))
                 "Session restore: restored"))
  (should (equal (mr-x/--session-restore-report
                  '(:status restored :failed ((:label "TV") (:buffer-name "Codex B Agent @ x"))))
                 "Session restore: restored, 2 failed: TV, Codex B Agent @ x")))

(ert-deftest config-test-codex-session-resolves-to-owning-account ()
  "A Codex convo resumes under the account whose sessions/ holds its rollout."
  (let* ((home (make-temp-file "codex-b-" t))
         (day (expand-file-name "sessions/2026/11/11" home))
         (mr-x/agent-shell-codex-accounts (list (cons "main" nil) (cons "B" home))))
    (unwind-protect
        (progn
          (make-directory day t)
          (write-region "" nil (expand-file-name "rollout-2026-11-11T16-00-57-sid-b.jsonl" day))
          (should (equal (car (mr-x/agent-shell--codex-account-for-session "sid-b")) "B"))
          (should-not (mr-x/agent-shell--codex-account-for-session "sid-main"))
          (should-not (mr-x/agent-shell--codex-account-for-session "")))
      (delete-directory home t))))

;; ── Sketchybar ─────────────────────────────────────────────────────────────

(ert-deftest config-test-mr-x-sketchybar-functions ()
  "Sketchybar integration functions should be defined."
  (should (fboundp 'mr-x/sketchybar-update-persp))
  (should (fboundp 'mr-x/sketchybar-hide-persp))
  (should (fboundp 'mr-x/sketchybar-update-clock))
  (should (fboundp 'mr-x/sketchybar-clock-start-tick))
  (should (fboundp 'mr-x/sketchybar-clock-stop-tick)))

;; ── Git ────────────────────────────────────────────────────────────────────

(ert-deftest config-test-mr-x-git-functions ()
  "Git helper functions should be defined."
  (should (fboundp 'mr-x/magit-status-side-window)))

;; ── Surf (web browsing) ───────────────────────────────────────────────────

(ert-deftest config-test-mr-x-surf-functions ()
  "Web browsing functions should be defined."
  (should (fboundp 'mr-x/surf-web))
  (should (fboundp 'mr-x/surf-web-other-window))
  (should (fboundp 'mr-x/surf-link-at-point))
  (should (fboundp 'mr-x/surf-url-other-window)))

(ert-deftest config-test-music-assistant-native-integration ()
  "The native Music Assistant dashboard should be fully integrated."
  (require 'music-assistant)
  (should (featurep 'music-assistant-client))
  (should (featurep 'websocket))
  (with-temp-buffer
    (music-assistant-mode)
    (should (derived-mode-p 'special-mode)))
  (should (commandp 'music-assistant))
  (should (eq (lookup-key music-assistant-mode-map (kbd "SPC"))
              #'music-assistant-play-pause))
  (should (eq (lookup-key music-assistant-mode-map (kbd "s"))
              #'music-assistant-search))
  (should (eq (lookup-key music-assistant-mode-map (kbd "P"))
              #'music-assistant-choose-player))
  (should (equal music-assistant-server-url
                 "http://192.168.1.143:8095"))
  (should (equal music-assistant-default-player-name "MrX.local"))
  (should (= music-assistant-artwork-size 256))
  (should (memq 'music-assistant-last-player-id
                savehist-additional-variables)))

;; ── TRAMP / Remote ─────────────────────────────────────────────────────────

(ert-deftest config-test-mr-x-tramp-functions ()
  "TRAMP advice functions should be defined."
  (should (fboundp 'mr-x/tramp-windows-pipe-a))
  (should (fboundp 'mr-x/projectile-ignore-remote-a)))

;; ── Ledger / Finances ──────────────────────────────────────────────────────

(ert-deftest config-test-my-ledger-functions ()
  "Ledger finance functions should be defined."
  (should (fboundp 'my/ledger-current-year-file))
  (should (fboundp 'my/ledger-save))
  (should (fboundp 'my/ledger-quick-add))
  (should (fboundp 'my/ledger-report-balance))
  (should (fboundp 'my/ledger-report-expenses))
  (should (fboundp 'my/ledger-report-net-worth)))

;; ── Deadgrep ───────────────────────────────────────────────────────────────

(ert-deftest config-test-mr-x-deadgrep-functions ()
  "Deadgrep navigation helpers should be defined (deferred via use-package)."
  ;; deadgrep is deferred — functions only exist after it loads.
  ;; In batch mode just verify the base command is autoloaded.
  (should (fboundp 'deadgrep)))

;; ── Leader definer ─────────────────────────────────────────────────────────

(ert-deftest config-test-leader-definer-exists ()
  "The mr-x/leader-def definer should be defined."
  (should (fboundp 'mr-x/leader-def)))

;; ═══════════════════════════════════════════════════════════════════════════
;; Tier 4 — "Are my custom lisp packages loaded?"
;; Verify features provided by lisp/ packages.
;; ═══════════════════════════════════════════════════════════════════════════

(ert-deftest config-test-org-habit-flex-loaded ()
  "org-habit-flex should be loaded and activated."
  (should (featurep 'org-habit-flex))
  (should (fboundp 'org-habit-flex-activate))
  (should (fboundp 'org-habit-flex-deactivate))
  (should (fboundp 'org-habit-flex-parse-weekdays)))

(ert-deftest config-test-trakt-sync-loaded ()
  "trakt-sync should be loaded."
  (should (featurep 'trakt-sync))
  (should (fboundp 'trakt-sync))
  (should (fboundp 'trakt-sync-watchlist))
  (should (fboundp 'log-watched)))

(ert-deftest config-test-mr-x-popup-loaded ()
  "mr-x-popup should be loaded."
  (should (featurep 'mr-x-popup))
  (should (fboundp 'mr-x/popup-prompt))
  (dolist (preset '(mr-x/ask mr-x/select mr-x/select-or-input mr-x/confirm))
    (should (fboundp preset))))

(ert-deftest config-test-point-stack-available ()
  "point-stack commands should be autoloaded (deferred via :bind)."
  (should (fboundp 'point-stack-pop))
  (should (fboundp 'point-stack-forward-stack-pop)))

(ert-deftest config-test-agent-shell-refs-loaded ()
  "agent-shell-refs should be loaded."
  (should (featurep 'agent-shell-refs))
  (should (fboundp 'agent-shell-refs-capture))
  (should (fboundp 'agent-shell-refs-clear))
  (should (fboundp 'agent-shell-refs-remove))
  (should (fboundp 'agent-shell-refs-preview)))

(ert-deftest config-test-agent-shell-refs-numbered ()
  "Refs are numbered in the send block and reply commands exist."
  (should (fboundp 'agent-shell-refs-insert-marker))
  (should (fboundp 'mr-x/agent-shell-refs-reply-and-go))
  (should (fboundp 'mr-x/agent-shell-refs-reply-1))
  (should (fboundp 'mr-x/agent-shell-refs-reply-9))
  ;; Capture order = ref number: last-pushed list entry is Ref 1
  (should (equal (agent-shell-refs--format-for-send
                  (list '(:type quote :text "second")
                        '(:type quote :text "first")))
                 (concat "<referenced-context>\n"
                         "Ref 1:\n> first\n\n"
                         "Ref 2:\n> second\n"
                         "</referenced-context>\n\n"))))

(ert-deftest config-test-agent-shell-busy-refs-prepend-and-consume ()
  "A successful mid-turn submit sends attached refs exactly once."
  (with-temp-buffer
    (setq-local major-mode 'agent-shell-mode)
    (setq-local syzygy-resync--behind 0)
    (setq-local syzygy-live-mode nil)
    (setq-local agent-shell-refs--list '("Reference text"))
    (let* ((expected
            (concat "<referenced-context>\n"
                    "Ref 1:\n> Reference text\n"
                    "</referenced-context>\n\n"
                    "Please use ref 1"))
           (agent-shell-busy-submit-override-function #'identity))
      (should (equal (agent-shell--busy-submit
                      :prompt "Please use ref 1" :override t)
                     expected))
      (should-not agent-shell-refs--list))))

(ert-deftest config-test-agent-shell-busy-refs-survive-router-error ()
  "A rejected mid-turn submit keeps attached refs for the next attempt."
  (with-temp-buffer
    (setq-local major-mode 'agent-shell-mode)
    (setq-local syzygy-resync--behind 0)
    (setq-local syzygy-live-mode nil)
    (setq-local agent-shell-refs--list '("Reference text"))
    (let* ((expected
            (concat "<referenced-context>\n"
                    "Ref 1:\n> Reference text\n"
                    "</referenced-context>\n\n"
                    "Try again"))
           (agent-shell-busy-submit-default-function
            (lambda (prompt) (signal 'user-error (list prompt))))
           (err (should-error (agent-shell--busy-submit :prompt "Try again")
                              :type 'user-error)))
      (should (equal (cadr err) expected))
      (should (equal agent-shell-refs--list '("Reference text"))))))

(ert-deftest config-test-project-dashboard-loaded ()
  "project-dashboard should be loaded."
  (should (featurep 'project-dashboard))
  (should (fboundp 'project-dashboard-open))
  (should (fboundp 'project-dashboard-refresh)))

;; ═══════════════════════════════════════════════════════════════════════════
;; Tier 5 — Functional tests for pure utility functions
;; Tests that exercise actual logic, not just existence.
;; ═══════════════════════════════════════════════════════════════════════════

(ert-deftest config-test-quick-ask-markdown ()
  "Quick Ask uses the chat renderer and retains copyable Markdown."
  (with-temp-buffer
    (insert "Use **shared**.")
    (mr-x/quick-ask--render-markdown)
    (should (equal (buffer-string) "Use shared."))
    (should (equal (agent-shell-markdown-reconstruct (point-min) (point-max))
                   "Use **shared**."))))

(ert-deftest config-test-agent-shell-refs-truncate ()
  "agent-shell-refs--truncate should truncate long strings with ellipsis."
  (should (equal (agent-shell-refs--truncate "short" 10) "short"))
  (should (equal (agent-shell-refs--truncate "a very long string" 10) "a very lo…")))

(ert-deftest config-test-org-habit-flex-parse-weekdays ()
  "org-habit-flex-parse-weekdays should parse space-separated day numbers."
  (should (equal (org-habit-flex-parse-weekdays "1 3 5") '(1 3 5)))
  (should (equal (org-habit-flex-parse-weekdays "6 7") '(6 7)))
  (should-not (org-habit-flex-parse-weekdays nil))
  (should-not (org-habit-flex-parse-weekdays "")))

(ert-deftest config-test-sketchybar-persp-name ()
  "mr-x/sketchybar-persp-name-for-title should clean perspective names."
  (let ((result (mr-x/sketchybar-persp-name-for-title "some-project")))
    (should (stringp result))))

(ert-deftest config-test-agenda-color-helper ()
  "Palette system: mr-x/color + mr-x/frame-profile defined, palettes bound.
`mr-x/color' resolves a semantic name against a profile's palette; an
explicit profile arg must win over the frame default."
  (should (fboundp 'mr-x/color))
  (should (fboundp 'mr-x/frame-profile))
  (should (boundp 'mr-x/palettes))
  (should (assq 'dark mr-x/palettes))
  (should (assq 'eink mr-x/palettes))
  ;; explicit profile resolves from the right palette
  (should (equal (mr-x/color 'gold 'dark) "#fabd2f"))
  (should (equal (mr-x/color 'gold 'eink) "#000000"))
  ;; frame-profile falls back to display type for untagged frames
  (should (memq (mr-x/frame-profile) '(dark eink))))

(ert-deftest config-test-markdown-mermaid-normalizes-pandoc-html ()
  "Pandoc Mermaid fences must become elements Mermaid.js can discover."
  (require 'markdown-mode)
  (should (fboundp 'mr-x/markdown-normalize-pandoc-mermaid-html))
  (let* ((input
          (concat
           "<h1>Diagram</h1>\n"
           "<pre class=\"mermaid\"><code>flowchart LR</code></pre>\n"
           "<pre id=\"diagram\" class=\"mermaid\" data-kind=\"flow\">\n"
           "  <code class='sourceCode' data-extra=\"yes\">A --&gt; B</code></pre>\n"
           "<pre class='sourceCode mermaid extra'><code data-n=\"1\">C</code></pre>\n"
           "<pre><code class=\"elisp\">(+ 1 2)</code></pre>"))
         (expected
          (concat
           "<h1>Diagram</h1>\n"
           "<pre><code class=\"mermaid\">flowchart LR</code></pre>\n"
           "<pre id=\"diagram\" data-kind=\"flow\">\n"
           "  <code class='sourceCode mermaid' data-extra=\"yes\">A --&gt; B</code></pre>\n"
           "<pre class='sourceCode extra'><code data-n=\"1\" class=\"mermaid\">C</code></pre>\n"
           "<pre><code class=\"elisp\">(+ 1 2)</code></pre>")))
    (should (equal (mr-x/markdown-normalize-pandoc-mermaid-html input)
                   expected))
    ;; A live-preview refresh can pass an already-normalized file through
    ;; again, so the compatibility transform must be idempotent.
    (should (equal (mr-x/markdown-normalize-pandoc-mermaid-html expected)
                   expected))))

(ert-deftest config-test-markdown-mermaid-file-preserves-encoding ()
  "Normalizing generated HTML must retain its UTF-8 bytes and CRLF endings."
  (require 'markdown-mode)
  (let* ((file (make-temp-file "markdown-mermaid-" nil ".html"))
         (input (concat "<p>café</p>\n"
                        "<pre class=\"mermaid\"><code>A</code></pre>\n"))
         (expected (concat "<p>café</p>\n"
                           "<pre><code class=\"mermaid\">A</code></pre>\n")))
    (unwind-protect
        (progn
          (let ((coding-system-for-write 'utf-8-dos))
            (with-temp-file file
              (insert input)))
          (mr-x/markdown-normalize-pandoc-mermaid-file file)
          (with-temp-buffer
            (set-buffer-multibyte nil)
            (insert-file-contents-literally file)
            (should (equal (buffer-string)
                           (encode-coding-string expected 'utf-8-dos)))))
      (delete-file file))))

(ert-deftest config-test-markdown-mermaid-header-is-customizable ()
  "Generated Mermaid config must expose the approved editable defaults."
  (require 'markdown-mode)
  (should (fboundp 'mr-x/markdown-mermaid-header-html))
  (let ((mr-x/markdown-mermaid-look "classic")
        (mr-x/markdown-mermaid-font-family "Iosevka, monospace"))
    (let ((header (mr-x/markdown-mermaid-header-html)))
      (should (string-match-p "\\\"theme\\\":\\\"base\\\"" header))
      (should (string-match-p "\\\"look\\\":\\\"classic\\\"" header))
      (should (string-match-p "Iosevka, monospace" header))
      (should (string-match-p "#282828" header))
      (should (string-match-p "cluster-label" header))
      ;; Mermaid documents `initialize' as a once-per-page operation.  Replace
      ;; markdown-xwidget's small initializer instead of appending a second one.
      (with-temp-buffer
        (insert header)
        (should (= (how-many "mermaid\\.initialize(" (point-min) (point-max))
                   1)))))
  ;; Preserve markdown-xwidget's existing theme knob; `base' remains the
  ;; configured default, but a deliberate package-level override still works.
  (let ((mr-x/markdown-mermaid-theme "forest"))
    (should (string-match-p
             "\\\"theme\\\":\\\"forest\\\""
             (mr-x/markdown-mermaid-header-html))))
  ;; Rebuilding Mermaid config must not drop transcript DOM behavior.
  (should (string-match-p "transcript-meta"
                          (mr-x/markdown-preview-header-html t))))

(ert-deftest config-test-markdown-mermaid-toggle-refreshes-preview ()
  "The Mermaid look key must toggle and immediately refresh a live preview."
  (require 'markdown-mode)
  (should (fboundp 'mr-x/markdown-mermaid-toggle-look))
  (require 'markdown-mode)
  (should (eq (keymap-lookup markdown-mode-map "C-c C-c m")
              'mr-x/markdown-mermaid-toggle-look))
  (let ((mr-x/markdown-mermaid-look "classic")
        (mr-x/markdown-portal-preview-mode t)
        (markdown-xhtml-header-content "stale")
        (refreshes 0))
    (cl-letf (((symbol-function 'markdown-live-preview-export)
               (lambda () (cl-incf refreshes))))
      (mr-x/markdown-mermaid-toggle-look)
      (should (equal mr-x/markdown-mermaid-look "handDrawn"))
      (should (= refreshes 1))
      (should (string-match-p "\\\"look\\\":\\\"handDrawn\\\""
                              markdown-xhtml-header-content))
      (mr-x/markdown-mermaid-toggle-look)
      (should (equal mr-x/markdown-mermaid-look "classic"))
      (should (= refreshes 2))))
  ;; Interactive invocation requests persistence without touching Custom in
  ;; this test process.
  (let ((mr-x/markdown-mermaid-look "classic")
        (mr-x/markdown-portal-preview-mode nil)
        persisted)
    (cl-letf (((symbol-function 'customize-save-variable)
               (lambda (variable value)
                 (setq persisted (cons variable value))
                 (set variable value))))
      (mr-x/markdown-mermaid-toggle-look t))
    (should (equal persisted
                   '(mr-x/markdown-mermaid-look . "handDrawn")))
    (should (equal mr-x/markdown-mermaid-look "handDrawn"))))

(ert-deftest config-test-markdown-mermaid-layout-caps-inline-preview ()
  "Inline Mermaid stays moderate while full-viewport mode remains optional."
  (require 'markdown-mode)
  (should (fboundp 'mr-x/markdown-mermaid-layout-style))
  (let ((mr-x/markdown-mermaid-full-width nil)
        (mr-x/markdown-mermaid-gutter 24)
        (mr-x/markdown-mermaid-inline-max-width 1100))
    (let ((header (mr-x/markdown-preview-header-html)))
      (should (string-match-p "id=\"mr-x-mermaid-layout\"" header))
      ;; markdown-xwidget's header says `margin: 0 auto', but GitHub's more
      ;; specific `.markdown-body { margin: 0; }' wins after that class is
      ;; attached.  The layout style must restore the intended centering.
      (should (string-match-p
               (regexp-quote "body.markdown-body {")
               header))
      (should (string-match-p
               (regexp-quote "margin-left: auto !important;")
               header))
      (should (string-match-p
               (regexp-quote "margin-right: auto !important;")
               header))
      (should (string-match-p
               (regexp-quote
                "width: min(1100px, calc(100vw - 48px)) !important;")
               header))
      (should (string-match-p
               (regexp-quote
                (concat "margin-left: calc(50% - min(550px, "
                        "calc(50vw - 24px))) !important;"))
               header))
      (should (string-match-p
               (regexp-quote "pre > code.mermaid > svg")
               header))))
  ;; Full-bleed remains available as a deliberate Customize override.
  (let ((mr-x/markdown-mermaid-full-width t)
        (mr-x/markdown-mermaid-gutter 24))
    (let ((header (mr-x/markdown-preview-header-html)))
      (should (string-match-p
               (regexp-quote "width: calc(100vw - 48px) !important;")
               header))
      (should (string-match-p
               (regexp-quote
                "margin-left: calc(50% - 50vw + 24px) !important;")
               header)))))

(ert-deftest config-test-markdown-mermaid-viewer-is-in-generated-page ()
  "Generated previews must carry the diagram viewer and Portal window action."
  (require 'markdown-mode)
  (should (fboundp 'mr-x/markdown-mermaid-viewer-script))
  (let ((header (mr-x/markdown-preview-header-html)))
    (with-temp-buffer
      (insert header)
      (should (= (how-many "id=\"mr-x-mermaid-viewer-script\""
                           (point-min) (point-max))
                 1)))
    (should (string-match-p "portal-view" header))
    (should (string-match-p "window.open" header))
    (should (string-match-p "mr-x-mermaid-view=" header))))

(ert-deftest config-test-markdown-mermaid-exports-one-diagram-page ()
  "An agent fence must export through the rig's themed Mermaid preview."
  (require 'markdown-mode)
  (let ((directory (make-temp-file "agent-mermaid-export-" t))
        output)
    (unwind-protect
        (let ((mr-x/markdown-preview-directory directory))
          (setq output
                (mr-x/markdown-mermaid-export-source
                 "flowchart LR\n  A --> B"))
          (should (file-exists-p output))
          (should (equal (file-name-directory output)
                         (file-name-as-directory directory)))
          (with-temp-buffer
            (insert-file-contents output)
            (should (search-forward
                     "<code class=\"mermaid\">flowchart LR" nil t))
            (should (search-forward "A --&gt; B" nil t))
            (goto-char (point-min))
            (should (search-forward
                     "id=\"mr-x-mermaid-viewer-script\"" nil t))))
      (delete-directory directory t))))

(ert-deftest config-test-agent-shell-mermaid-pop-out-launches-portal ()
  "A selected agent diagram must open directly in a Portal inspector."
  (require 'markdown-mode)
  (let ((directory (make-temp-file "agent-mermaid-pop-out-" t))
        launch
        output)
    (unwind-protect
        (let ((mr-x/markdown-preview-directory directory))
          (cl-letf (((symbol-function 'portal-open-url)
                     (lambda (uri)
                       (setq launch uri))))
            (setq output
                  (mr-x/markdown-mermaid-pop-out
                   "flowchart TD\n  Start --> Finish")))
          (should (file-exists-p output))
          (should (equal launch
                         (concat (browse-url-file-url output) "#mr-x-mermaid-view=0"))))
      (delete-directory directory t))))

(ert-deftest config-test-markdown-portal-preview-file ()
  "Generated HTML is normalized before Portal opens it, returning its buffer."
  (require 'markdown-mode)
  (let ((file (make-temp-file "portal-preview-" nil ".html"))
        (preview (generate-new-buffer " *portal-preview-test*")))
    (unwind-protect
        (progn
          (with-temp-file file (insert "<pre class=\"mermaid\"><code>A</code></pre>"))
          ;; Stub only native display, retaining the actual HTML transform.
          (cl-letf (((symbol-function 'portal-render-html)
                     (lambda (path)
                       (should (equal path file))
                       (with-temp-buffer
                         (insert-file-contents path)
                         (should (search-forward "<code class=\"mermaid\">" nil t)))
                       (set-buffer preview))))
            (save-current-buffer
              (should (eq (mr-x/markdown-portal-preview-file file) preview)))))
      (kill-buffer preview)
      (delete-file file))))

(ert-deftest config-test-markdown-portal-preview-restores-settings ()
  "Preview configuration is buffer-local and restored when disabled."
  (require 'markdown-mode)
  (with-temp-buffer
    (markdown-mode)
    (setq-local markdown-css-paths '("original.css"))
    (let ((before (default-value 'markdown-live-preview-window-function)))
      (cl-letf (((symbol-function 'markdown-live-preview-mode) #'ignore))
        (mr-x/markdown-portal-preview-mode 1)
        (should (eq markdown-live-preview-window-function #'mr-x/markdown-portal-preview-file))
        (should-not markdown-live-preview-delete-export)
        (should (eq before (default-value 'markdown-live-preview-window-function)))
        ;; The exporter changes buffers while building the header.  Exercise
        ;; that boundary so buffer-local settings cannot drop the scripts.
        (insert "# Preview\n\n```mermaid\nflowchart LR\n  A --> B\n```\n")
        (let ((output (markdown-standalone " *portal-header-test*")))
          (unwind-protect
              (with-current-buffer output
                (goto-char (point-min))
                (should (search-forward "mermaid.initialize(" nil t))
                (should (search-forward "id=\"mr-x-mermaid-viewer-script\"" nil t)))
            (kill-buffer output)))
        (mr-x/markdown-portal-preview-mode -1)
        (should (equal markdown-css-paths '("original.css")))
        (should-not (local-variable-p 'markdown-live-preview-window-function))))))

(ert-deftest config-test-markdown-portal-preview-replaces-source-window ()
  "Opening a Markdown preview replaces its source without changing other windows."
  (require 'markdown-mode)
  (let ((source (generate-new-buffer " *markdown-source-test*"))
        (preview (generate-new-buffer " *markdown-preview-test*"))
        (neighbor (generate-new-buffer " *markdown-neighbor-test*")))
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (switch-to-buffer source)
          (let* ((source-window (selected-window))
                 (neighbor-window (split-window-below))
                 (markdown-live-preview-delete-export nil)
                 (markdown-split-window-direction 'any)
                 (markdown-live-preview-window-function
                  (lambda (_file)
                    (switch-to-buffer preview)
                    preview)))
            (set-window-buffer neighbor-window neighbor)
            (set-window-dedicated-p neighbor-window 'soft)
            (with-current-buffer preview
              (setq major-mode 'portal-web-mode))
            (with-current-buffer source
              (setq-local mr-x/markdown-portal-preview-mode t))
            ;; Keep the real export/display lifecycle; only HTML generation
            ;; and native WebKit rendering are unavailable in batch Emacs.
            (cl-letf (((symbol-function 'markdown-live-preview-get-filename)
                       (lambda () "/nonexistent/markdown-preview-test.html"))
                      ((symbol-function 'markdown-export) #'identity))
              (markdown-live-preview-mode 1))
            (should (eq (window-buffer source-window) preview))
            (should (eq (selected-window) source-window))
            (should (= (length (window-list)) 2))
            (should (eq (window-buffer neighbor-window) neighbor))
            (should (eq (window-dedicated-p neighbor-window) 'soft))
            (should (buffer-live-p source))
            (should (eq (buffer-local-value
                         'markdown-live-preview-source-buffer preview)
                        source))))
      (dolist (buffer (list preview source neighbor))
        (when (buffer-live-p buffer)
          (with-current-buffer buffer
            (setq-local kill-buffer-hook nil))
          (kill-buffer buffer))))))

(ert-deftest config-test-org-todo-keywords-use-named-faces ()
  "Org TODO keywords must resolve to faces that frames can override."
  (should (equal org-modern-todo-faces mr-x/todo-faces))
  (dolist (entry '(("TODO" . mr-x/org-todo-todo-face)
                   ("NEXT" . mr-x/org-todo-next-face)
                   ("WAIT" . mr-x/org-todo-wait-face)
                   ("DONE" . mr-x/org-todo-done-face)
                   ("CANC" . mr-x/org-todo-cancelled-face)))
    (should (facep (cdr entry)))
    (should (eq (org-get-todo-face (car entry)) (cdr entry)))))

(ert-deftest config-test-calliope-org-todo-faces-are-monochrome ()
  "Calliope TODO states must use the approved E Ink hierarchy."
  ;; Creating a disposable tty frame is unsupported in batch mode, so spy at
  ;; the mutation boundary and verify the real styling function's full output.
  (let ((frame (selected-frame))
        face-calls
        frame-parameter-calls)
    (cl-letf (((symbol-function 'mr-x/frame-profile)
               (lambda (&optional _frame) 'eink))
              ((symbol-function 'set-frame-parameter)
               (lambda (target parameter value)
                 (push (list target parameter value) frame-parameter-calls)))
              ((symbol-function 'set-face-attribute)
               (lambda (face target &rest attributes)
                 (push (list face target attributes) face-calls))))
      (mr-x/eink-tty-faces frame))
    (should (member (list frame 'menu-bar-lines 0) frame-parameter-calls))
    (dolist (entry
             '((mr-x/org-todo-todo-face
                (:foreground "#000000" :background "#ffffff"
                 :weight bold :strike-through nil))
               (mr-x/org-todo-next-face
                (:foreground "#ffffff" :background "#000000"
                 :weight bold :strike-through nil))
               (mr-x/org-todo-wait-face
                (:foreground "#000000" :background "#d0d0d0"
                 :weight bold :strike-through nil))
               (mr-x/org-todo-done-face
                (:foreground "#767676" :background "#ffffff"
                 :weight normal :strike-through t))
               (mr-x/org-todo-cancelled-face
                (:foreground "#767676" :background "#ffffff"
                 :weight normal :strike-through t))))
      (let ((call (assq (car entry) face-calls)))
        (should call)
        (should (eq (cadr call) frame))
        (should (equal (caddr call) (cadr entry)))))))

(ert-deftest config-test-eink-faces-cover-existing-frames ()
  "E Ink styling must cover reloads and standalone initial frames."
  (let ((calliope-frame 'calliope-frame)
        (daemon-frame 'daemon-frame)
        applied)
    ;; A daemon reload must restyle an existing tagged Calliope frame without
    ;; touching Emacs's untagged daemon pseudo-frame.
    (cl-letf (((symbol-function 'daemonp) (lambda () t))
              ((symbol-function 'frame-list)
               (lambda () (list calliope-frame daemon-frame)))
              ((symbol-function 'frame-parameter)
               (lambda (frame parameter)
                 (and (eq parameter 'device)
                      (eq frame calliope-frame)
                      'calliope)))
              ((symbol-function 'mr-x/eink-tty-faces)
               (lambda (frame) (push frame applied))))
      (mr-x/apply-eink-faces-to-existing-frames))
    (should (equal applied (list calliope-frame)))
    ;; A non-daemon startup has no after-make-frame event for its initial
    ;; frame, so pass every existing frame through the profile-gated styler.
    (setq applied nil)
    (cl-letf (((symbol-function 'daemonp) (lambda () nil))
              ((symbol-function 'frame-list)
               (lambda () (list daemon-frame calliope-frame)))
              ((symbol-function 'mr-x/eink-tty-faces)
               (lambda (frame) (push frame applied))))
      (mr-x/apply-eink-faces-to-existing-frames))
    (should (equal applied (list calliope-frame daemon-frame)))))

(ert-deftest config-test-tty-client-frame-never-claims-main ()
  "A tty client (CALLIOPE's emx) must not be decorated as the main frame.
The sole-GUI-frame check counts only graphic frames, so a tty client
arriving while one GUI frame was up took the MAIN branch: dark background
on the e-ink and `major-pane-home-frame' moved onto the tablet.  Batch's
selected frame is non-graphic, i.e. exactly that tty client."
  (let ((gui-frame 'gui-frame)
        (home-before (bound-and-true-p major-pane-home-frame))
        params)
    (unwind-protect
        (progn
          (cl-letf (((symbol-function 'frame-list)
                     (lambda () (list gui-frame (selected-frame))))
                    ((symbol-function 'display-graphic-p)
                     (lambda (&optional frame) (eq frame gui-frame)))
                    ((symbol-function 'set-frame-parameter)
                     (lambda (frame param value)
                       (push (list frame param value) params))))
            (mr-x/decorate-secondary-frame))
          (should-not params)
          (should (eq (bound-and-true-p major-pane-home-frame) home-before)))
      (when (boundp 'major-pane-home-frame)
        (setq major-pane-home-frame home-before)))))

(ert-deftest config-test-point-stack-push-pop ()
  "point-stack should push and pop positions in a temp buffer."
  ;; Force-load point-stack since it's deferred via :bind
  (require 'point-stack nil t)
  (when (fboundp 'point-stack-push)
    (with-temp-buffer
      (insert "line one\nline two\nline three\n")
      (goto-char (point-min))
      (point-stack-push)
      (goto-char (point-max))
      (point-stack-pop)
      (should (= (point) (point-min))))))

;; ═══════════════════════════════════════════════════════════════════════════
;; Tier 6 — "Did evil-collection clobber my keybindings?"
;; These catch the real breakage: load-order issues and keybinding overrides.
;; ═══════════════════════════════════════════════════════════════════════════

(defun config-test--evil-key (map state key)
  "Look up KEY in evil STATE auxiliary keymap of MAP."
  (when (and (boundp 'evil-mode) (keymapp map))
    (let ((aux (evil-get-auxiliary-keymap map state)))
      (and aux (lookup-key aux (kbd key))))))

;; ── vterm: evil-collection must NOT touch these ────────────────────────────

(ert-deftest config-test-vterm-evil-collection-disabled ()
  "vterm must be removed from evil-collection-mode-list."
  (should-not (memq 'vterm evil-collection-mode-list)))

(ert-deftest config-test-vterm-insert-keys-not-clobbered ()
  "vterm insert-state C-* keys must send to terminal, not evil commands."
  (require 'vterm nil t)
  (require 'multi-vterm nil t)
  (dolist (key '("C-e" "C-f" "C-a" "C-b" "C-w" "C-u" "C-d"
                 "C-n" "C-p" "C-r" "C-t" "C-g" "C-c"))
    (let ((bound (config-test--evil-key vterm-mode-map 'insert key)))
      (should (eq bound 'vterm--self-insert)))))

(ert-deftest config-test-vterm-normal-keys ()
  "vterm normal-state comma keys and i/o should be correct."
  (require 'vterm nil t)
  (require 'multi-vterm nil t)
  (should (eq (config-test--evil-key vterm-mode-map 'normal ",c") 'multi-vterm))
  (should (eq (config-test--evil-key vterm-mode-map 'normal ",n") 'multi-vterm-next))
  (should (eq (config-test--evil-key vterm-mode-map 'normal ",p") 'multi-vterm-prev))
  (should (eq (config-test--evil-key vterm-mode-map 'normal "i") 'evil-insert-resume))
  (should (eq (config-test--evil-key vterm-mode-map 'normal "o") 'evil-insert-resume)))

;; ── dired: Y must survive evil-collection ──────────────────────────────────

(ert-deftest config-test-dired-keybindings ()
  "Dired h/l/Y must be our bindings, not evil-collection defaults."
  (should (eq (config-test--evil-key dired-mode-map 'normal "h") 'dired-up-directory))
  (should (eq (config-test--evil-key dired-mode-map 'normal "l") 'dired-find-file))
  (should (eq (config-test--evil-key dired-mode-map 'normal "Y") 'dired-copy-filename-as-kill)))

;; ── org-mode: keys must survive evil-org / evil-collection ─────────────────

(ert-deftest config-test-org-evil-keys ()
  "Org-mode s-return and M-return must be our heading commands in both states."
  (should (eq (config-test--evil-key org-mode-map 'normal "s-<return>")
              'org-insert-heading-respect-content))
  (should (eq (config-test--evil-key org-mode-map 'insert "s-<return>")
              'org-insert-heading-respect-content))
  (should (eq (config-test--evil-key org-mode-map 'normal "M-<return>")
              'org-meta-return))
  (should (eq (config-test--evil-key org-mode-map 'insert "M-<return>")
              'org-meta-return)))

;; ── agent-shell: smart keys and permission digits ──────────────────────────

(ert-deftest config-test-agent-shell-normal-keys ()
  "agent-shell normal-state i/a/o/p must be our smart commands."
  (should (eq (config-test--evil-key agent-shell-mode-map 'normal "i")
              'mr-x/agent-shell-smart-insert))
  (should (eq (config-test--evil-key agent-shell-mode-map 'normal "a")
              'mr-x/agent-shell-smart-append))
  (should (eq (config-test--evil-key agent-shell-mode-map 'normal "p")
              'mr-x/agent-shell-smart-paste)))

(ert-deftest config-test-agent-shell-permission-keys ()
  "agent-shell permission actions live on the macro pad (F13-F16); queue variable must exist.
Evil-normal 1/2/3 digit binds were retired in the F-key migration."
  (should (boundp 'mr-x/pending-permissions-queue))
  (should (eq (lookup-key agent-shell-mode-map (kbd "<f13>"))
              'mr-x/agent-shell-allow))
  (should (eq (lookup-key agent-shell-mode-map (kbd "<f14>"))
              'mr-x/agent-shell-deny))
  (should (eq (lookup-key agent-shell-mode-map (kbd "<f15>"))
              'mr-x/agent-shell-allow-always))
  (should (eq (lookup-key agent-shell-mode-map (kbd "<f16>"))
              'mr-x/agent-shell-view-diff)))

;; ── SPC c (Agent Shell leader subtree) ─────────────────────────────────────

(defun config-test--leader-key (keys)
  "Look up KEYS under the SPC leader map."
  (let ((leader-map (config-test--leader-map)))
    (and leader-map (lookup-key leader-map (kbd keys)))))

(ert-deftest config-test-link-hint-always-labels-single-target ()
  "SPC f labels links and sends web URLs to Chrome only for this command."
  (should (eq (config-test--leader-key "f")
              'mr-x/link-hint-open-link))
  (let ((observed 'not-called)
        (browse-url-handlers nil)
        (browse-url-browser-function #'portal-open-url)
        chrome-urls portal-urls emacs-urls chrome-program)
    (cl-letf (((symbol-function 'link-hint-open-link)
               (lambda ()
                 (interactive)
                 (setq observed avy-single-candidate-jump)
                 (browse-url "https://example.com")
                 (browse-url "http://example.org")
                 ;; A local page is a web page; any other file is not.
                 (browse-url "file:///tmp/page.html")
                 (browse-url "file:///tmp/notes.txt")))
              ((symbol-function 'browse-url-chrome)
               (lambda (url &rest _)
                 (setq chrome-program browse-url-chrome-program)
                 (push url chrome-urls)))
              ((symbol-function 'browse-url-emacs)
               (lambda (url &rest _) (push url emacs-urls)))
              ((symbol-function 'portal-open-url)
               (lambda (url &rest _) (push url portal-urls))))
      (call-interactively #'mr-x/link-hint-open-link)
      (should-not portal-urls)
      (should-not browse-url-handlers)
      (browse-url "https://example.net"))
    (should (null observed))
    (should (equal (nreverse chrome-urls)
                   '("https://example.com" "http://example.org"
                     "file:///tmp/page.html")))
    (should (equal emacs-urls '("file:///tmp/notes.txt")))
    (should (equal chrome-program
                   "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"))
    (should (equal portal-urls '("https://example.net")))))

(ert-deftest config-test-link-hint-open-with-asks-for-destination ()
  "SPC F picks a link, then asks where to open it.
Closest existing case: `config-test-link-hint-renders-local-html-pages'.
That one covers the fixed routing of SPC f; this covers a destination the
user chooses, which no fixed route can assert."
  (require 'link-hint)
  (should (eq (config-test--leader-key "F") 'mr-x/link-hint-open-link-with))
  (should (eq (config-test--leader-key "I") 'mr-x/insert-file-at-point))
  (let* ((dir (file-name-as-directory (make-temp-file "spc-F-pages" t)))
         (page (expand-file-name "gallery.html" dir))
         (page-url (concat "file://" page))
         sinks target key)
    (unwind-protect
        (progn
          (with-temp-file page (insert "<html><body>one</body></html>"))
          (put 'config-test-with-link :open (lambda (arg) (push (list 'opener arg) sinks)))
          (cl-letf (((symbol-function 'link-hint-open-link)
                     (lambda ()
                       (interactive)
                       (link-hint--action
                        :open (list :pos (point) :win (selected-window)
                                    :type 'config-test-with-link
                                    :args target))))
                    ((symbol-function 'read-multiple-choice)
                     (lambda (_prompt choices &rest _)
                       (should (equal (mapcar #'car choices) '(?c ?p ?e ?y)))
                       (assq key choices)))
                    ((symbol-function 'browse-url-chrome)
                     (lambda (url &rest _) (push (list 'chrome url) sinks)))
                    ((symbol-function 'portal-open-url)
                     (lambda (url &rest _) (push (list 'portal url) sinks)))
                    ((symbol-function 'eww-browse-url)
                     (lambda (url &rest _) (push (list 'eww url) sinks)))
                    ((symbol-function 'find-file)
                     (lambda (file &rest _) (push (list 'find-file file) sinks)))
                    ((symbol-function 'kill-new)
                     (lambda (text &rest _) (push (list 'copy text) sinks))))
            (with-temp-buffer
              (set-window-buffer (selected-window) (current-buffer))
              (setq default-directory dir)
              (let ((link-hint-message nil)
                    (inhibit-message t)
                    (ref (concat page ":1")))
                (dolist (case `(("https://example.com/a" ?c (chrome "https://example.com/a"))
                                ("https://example.com/a" ?p (portal "https://example.com/a"))
                                ("https://example.com/a" ?e (eww "https://example.com/a"))
                                ("https://example.com/a" ?y (copy "https://example.com/a"))
                                ("https://github.com/team/project/pull/11" ?c
                                 (chrome "https://github.com/team/project/pull/11"))
                                ("http://localhost:8795/#show=one&view=phone" ?p
                                 (portal "http://localhost:8795/#show=one&view=phone"))
                                (,page ?c (chrome ,page-url))
                                (,page ?p (portal ,page-url))
                                (,page ?e (find-file ,page))
                                (,page ?y (copy ,page))
                                ;; A source reference keeps its own opener.
                                (,ref ?e (opener ,ref))))
                  (setq target (nth 0 case) key (nth 1 case) sinks nil)
                  (call-interactively #'mr-x/link-hint-open-link-with)
                  (ert-info ((format "target %s key %c" target key))
                    (should (equal sinks (list (nth 2 case))))))
                ;; Neither a page nor a file: say so, open nothing.
                (setq target (concat page ":1") key ?c sinks nil)
                (should-error (call-interactively #'mr-x/link-hint-open-link-with)
                              :type 'user-error)
                (should-not sinks)))))
      (put 'config-test-with-link :open nil)
      (delete-directory dir t))))

(ert-deftest config-test-link-hint-renders-local-html-pages ()
  "SPC f opens a link to a local HTML page rendered, not as source.
Closest existing case: `config-test-link-hint-always-labels-single-target'.
It replaces `link-hint-open-link' whole, so it only sees links that already
arrive as URLs.  A path link never reaches `browse-url'; its opener visits
the file, which is the failure this guards."
  (require 'link-hint)
  (let* ((dir (file-name-as-directory (make-temp-file "spc-f-pages" t)))
         (page (expand-file-name "gallery.html" dir))
         (source (expand-file-name "notes.el" dir))
         chrome-urls opened target)
    (unwind-protect
        (progn
          (with-temp-file page (insert "<html><body>one\ntwo</body></html>"))
          (with-temp-file source (insert ";; notes"))
          (put 'config-test-page-link :open (lambda (arg) (push arg opened)))
          (cl-letf (((symbol-function 'link-hint-open-link)
                     (lambda ()
                       (interactive)
                       (link-hint--action
                        :open (list :pos (point) :win (selected-window)
                                    :type 'config-test-page-link
                                    :args target))))
                    ((symbol-function 'browse-url-chrome)
                     (lambda (url &rest _) (push url chrome-urls))))
            (with-temp-buffer
              (set-window-buffer (selected-window) (current-buffer))
              (setq default-directory dir)
              (let ((link-hint-message nil))
                (dolist (case `((,page chrome)
                                ("gallery.html" chrome)
                                (,(concat "file:" page) chrome)
                                (,(concat "file://" page) chrome)
                                ;; A line makes it a source reference.
                                (,(concat page ":2") opener)
                                (,(concat page "#L2") opener)
                                (,source opener)
                                (,(expand-file-name "missing.html" dir) opener)))
                  (setq target (car case) chrome-urls nil opened nil)
                  (call-interactively #'mr-x/link-hint-open-link)
                  (ert-info ((format "target %s" target))
                    (pcase (cadr case)
                      ('chrome
                       (should (equal chrome-urls (list (concat "file://" page))))
                       (should-not opened))
                      ('opener
                       (should-not chrome-urls)
                       (should (equal opened (list target)))))))
                ;; Outside SPC f a link keeps its own opener.
                (setq target page chrome-urls nil opened nil)
                (call-interactively #'link-hint-open-link)
                (should-not chrome-urls)
                (should (equal opened (list page)))))))
      (put 'config-test-page-link :open nil)
      (delete-directory dir t))))

(ert-deftest config-test-link-hint-routes-pr-links-to-review ()
  "PR hints bypass their browser opener, including rendered agent labels.
Closest case: `config-test-link-hint-renders-local-html-pages'; PR dispatch
has different destinations and must preserve copy and explicit open-with."
  (require 'link-hint)
  (require 'pr-workflow)
  (let ((forgejo-hosts '(("https://forge.example/")))
        (link-hint-message nil)
        (url "https://forge.example/team/project/pulls/7/files#diff-1")
        target action opened reviewed)
    (unwind-protect
        (progn
          (put 'config-test-pr-link :open (lambda (arg) (push arg opened)))
          (put 'config-test-pr-link :copy (lambda (arg) (push arg opened)))
          (cl-letf (((symbol-function 'link-hint-open-link)
                     (lambda ()
                       (interactive)
                       (link-hint--action
                        action (list :pos (point) :win (selected-window)
                                     :type 'config-test-pr-link :args target))))
                    ((symbol-function 'mr-x/pr-review-open)
                     (lambda (arg) (push arg reviewed))))
            (dolist (case `((,url t)
                            ("https://github.com/team/project/pull/11" t)
                            ("https://forge.example/team/project/issues/7" nil)
                            ("https://example.org/team/project/pulls/7" nil)))
              (setq target (car case) action :open opened nil reviewed nil)
              (call-interactively #'mr-x/link-hint-open-link)
              (should (equal reviewed (and (cadr case) (list target))))
              (should (equal opened (unless (cadr case) (list target)))))
            ;; A rendered-label parser must yield the destination, not its label.
            (put 'config-test-pr-link :parse (lambda (_args _action) url))
            (setq target "Casa PR" action :open opened nil reviewed nil)
            (call-interactively #'mr-x/link-hint-open-link)
            (should (equal reviewed (list url)))
            (should-not opened)
            (put 'config-test-pr-link :parse nil)
            (setq target url action :copy reviewed nil opened nil)
            (call-interactively #'mr-x/link-hint-open-link)
            (should-not reviewed)
            (should (equal opened (list url)))
            (setq action :open opened nil)
            (call-interactively #'link-hint-open-link)
            (should-not reviewed)
            (should (equal opened (list url)))))
      (dolist (property '(:open :copy :parse))
        (put 'config-test-pr-link property nil)))))

(ert-deftest config-test-link-hint-routes-stage-before-browser ()
  "Closest: `config-test-link-hint-routes-pr-links-to-review'.
Stage must reach its native visit helper and inspection errors must never
fall through to the ordinary browser opener."
  (require 'link-hint)
  (require 'stage-links)
  (let ((link-hint-message nil)
        (target "http://127.0.0.1:8795/#show=one&view=phone")
        opened visited)
    (unwind-protect
        (progn
          (put 'config-test-stage-link :open (lambda (arg) (push arg opened)))
          (cl-letf (((symbol-function 'link-hint-open-link)
                     (lambda ()
                       (interactive)
                       (link-hint--action :open
                        (list :pos (point) :win (selected-window)
                              :type 'config-test-stage-link :args target))))
                    ((symbol-function 'mr-x/stage-link-p) (lambda (url) (equal url target)))
                    ((symbol-function 'mr-x/stage-visit) (lambda (url) (push url visited))))
            (call-interactively #'mr-x/link-hint-open-link)
            (should (equal visited (list target)))
            (should-not opened)
            (setq visited nil)
            (cl-letf (((symbol-function 'mr-x/stage-link-p)
                       (lambda (_) (user-error "Inspection failed"))))
              (should-error (call-interactively #'mr-x/link-hint-open-link) :type 'user-error))
            (should-not opened)
            (should-not visited)))
      (put 'config-test-stage-link :open nil))))

(ert-deftest config-test-new-chat-launchers-ask-for-a-name ()
  "Every keyboard command that starts a new chat turns on the name prompt."
  (dolist (launcher '(mr-x/agent-shell-new-smart
                      mr-x/agent-shell-clone
                      mr-x/agent-shell-start-preset
                      mr-x/agent-shell-preset-in-project
                      mr-x/agent-shell-sol
                      mr-x/agent-shell-roaming
                      major-pane-new-chat
                      major-pane-launcher--new
                      major-pane-launcher--new-preset
                      agent-shell-manager-new))
    (ert-info ((symbol-name launcher))
      (should (advice-member-p 'mr-x/major-pane-launch-with-name-prompt
                               launcher)))))

(ert-deftest config-test-leader-agent-shell-subtree ()
  "SPC c subtree: core agent-shell commands must resolve correctly."
  (should (eq (config-test--leader-key "c c") 'mr-x/agent-shell-new-smart))
  (should (eq (config-test--leader-key "c n") 'mr-x/agent-shell-clone))
  (should (eq (config-test--leader-key "c >") 'agent-shell-continue-fresh))
  (should (eq (config-test--leader-key "c C") 'mr-x/agent-shell-preset-in-project))
  (should (eq (config-test--leader-key "c x") 'mr-x/agent-shell-sol))
  (should (eq (config-test--leader-key "c P") 'mr-x/agent-shell-start-preset))
  (should (eq (config-test--leader-key "c t") 'mr-x/agent-shell-toggle))
  (should (eq (config-test--leader-key "c w") 'mr-x/focus-ai-window))
  (should (eq (config-test--leader-key "c i") 'agent-shell-interrupt))
  ;; Recall moved c a -> c / (refs/context c x -> c a lives in the global
  ;; normal-state map, not this override leader map, so it isn't checked here).
  (should (eq (config-test--leader-key "c / s c") 'agent-recall-consult-search)))

(ert-deftest config-test-leader-agent-shell-send ()
  "SPC c send commands must resolve correctly."
  (should (eq (config-test--leader-key "c p") 'mr-x/agent-shell-apply-preset))
  (should (eq (config-test--leader-key "c r") 'mr-x/agent-send-region-no-switch))
  (should (eq (config-test--leader-key "c R")
              'mr-x/agent-shell-refs-capture-pick-and-go))
  (should (eq (config-test--leader-key "c f") 'mr-x/agent-send-file))
  (should (eq (config-test--leader-key "c s s") 'mr-x/agent-send-screenshot))
  (should (eq (config-test--leader-key "c s w") 'mr-x/agent-send-window-screenshot))
  (should (eq (config-test--leader-key "c s c") 'mr-x/agent-send-clipboard-image))
  (dolist (n '(1 2 3 4 5))
    (should (eq (config-test--leader-key (format "c s %d" n))
                (intern (format "mr-x/agent-send-screen-%d" n)))))
  (should (eq (config-test--leader-key "c d") 'agent-shell-send-dwim)))

(ert-deftest config-test-leader-agent-shell-permissions ()
  "SPC c 1/2/3/0 permission shortcuts must be correct."
  (should (eq (config-test--leader-key "c 1") 'mr-x/agent-shell-allow))
  (should (eq (config-test--leader-key "c 2") 'mr-x/agent-shell-deny))
  (should (eq (config-test--leader-key "c 3") 'mr-x/agent-shell-allow-always))
  (should (eq (config-test--leader-key "c 0") 'mr-x/agent-shell-view-diff)))

;; ── SPC other subtrees ─────────────────────────────────────────────────────

(ert-deftest config-test-leader-agenda-keys ()
  "SPC a agenda dispatch keys must resolve correctly."
  (should (eq (config-test--leader-key "a a") 'org-agenda))
  (should (eq (config-test--leader-key "a d") 'mr-x/org-agenda-dashboard))
  (should (eq (config-test--leader-key "a f") 'mr-x/org-agenda-focus))
  (should (eq (config-test--leader-key "a v") 'mr-x/org-agenda-full)))

(ert-deftest config-test-leader-music-assistant-key ()
  "SPC s m should open the native Music Assistant dashboard."
  (should
   (eq (config-test--leader-key "s m")
       'music-assistant)))

(ert-deftest config-test-leader-music-assistant-controls ()
  "SPC M should expose direct Music Assistant dashboard controls."
  (dolist (binding
           '(("M SPC" . music-assistant-play-pause)
             ("M o" . music-assistant)
             ("M p" . music-assistant-previous)
             ("M n" . music-assistant-next)
             ("M h" . music-assistant-seek-backward)
             ("M l" . music-assistant-seek-forward)
             ("M -" . music-assistant-volume-down)
             ("M +" . music-assistant-volume-up)
             ("M =" . music-assistant-volume-up)
             ("M j" . music-assistant-queue-next)
             ("M k" . music-assistant-queue-previous)
             ("M RET" . music-assistant-play-selected)
             ("M s" . music-assistant-search)
             ("M P" . music-assistant-choose-player)
             ("M g" . music-assistant-refresh)
             ("M ?" . describe-mode)
             ("M q" . music-assistant-quit)))
    (should (eq (config-test--leader-key (car binding))
                (cdr binding)))))

(ert-deftest config-test-leader-git-keys ()
  "SPC g git keys must resolve correctly."
  (should (eq (config-test--leader-key "g g") 'magit-status))
  (should (eq (config-test--leader-key "g G") 'mr-x/magit-status-side-window)))

(ert-deftest config-test-leader-pr-commands ()
  "PR and review entry points must work before Magit has been opened."
  (dolist (binding '(("g r" . mr-x/review)
                     ("g R" . mr-x/pr-list)))
    (should (eq (config-test--leader-key (car binding)) (cdr binding)))
    (should (commandp (cdr binding))))
  (should-not (config-test--leader-key "g v"))
  (should-not (config-test--leader-key "g M"))
  (should (commandp 'mr-x/pr-review-session))
  (should (commandp 'mr-x/review-git-range))
  ;; Load first: loading would redefine the stubbed picker below.
  (require 'pr-workflow)
  (let (opened)
    (cl-letf (((symbol-function 'mr-x/review-git-range)
               (lambda () (interactive) (setq opened 'range))))
      (with-temp-buffer
        (let ((default-directory temporary-file-directory))
          (call-interactively (config-test--leader-key "g r")))))
    (should (eq opened 'range))))

(ert-deftest config-test-review-agents-enabled-with-workflow ()
  "Loading the PR workflow enables the review chat's agents without changing frame placement."
  (require 'pr-workflow)
  ;; The bottom conversation window is gone; the chat is the thread.
  (should-not (featurep 'diff-haven-conversation))
  (should (featurep 'diff-haven-thread-agent))
  (should diff-haven-thread-agent-mode)
  (should diff-haven-author-agent-mode)
  (should (eq diff-haven-walkthrough-agent-session-function #'diff-haven-author-agent-thread-agent))
  (should diff-haven-session-pop-out)
  (should diff-haven-panel-pop-out))

(ert-deftest config-test-mode-hydra-dispatches-pr-buffers ()
  "SPC , in a PR diff opens the PR hydra."
  (let (opened)
    (cl-letf (((symbol-function 'hydra-pr/body) (lambda () (setq opened t))))
      (with-temp-buffer
        (setq-local forgejo-diff--pr-number 7)
        (mr-x/mode-hydra)))
    (should opened)))

(ert-deftest config-test-major-pane-workspace-loaded ()
  "The open-convo snapshot module is loaded, its mode is on, and SPC c / w
resumes from it."
  (should (featurep 'major-pane-workspace))
  (should (bound-and-true-p major-pane-workspace-mode))
  (should (memq #'major-pane-workspace--flush kill-emacs-hook))
  (should (eq (config-test--leader-key "c / w") 'major-pane-workspace-resume)))

(ert-deftest config-test-leader-pane-keys ()
  "SPC & pane keys must resolve correctly."
  (should (eq (config-test--leader-key "& n") 'major-pane-new-chat))
  (should (eq (config-test--leader-key "& N") 'major-pane-new-ejected-chat))
  (should (eq (config-test--leader-key "& l") 'major-pane-set-label))
  (should (eq (config-test--leader-key "& b") 'major-pane-capture-buffer))
  (should (eq (config-test--leader-key "& h") 'major-pane-set-home-frame))
  (should (eq (config-test--leader-key "& m") 'major-pane-set-placement))
  (should (eq (config-test--leader-key "& k") 'major-pane-close-conversation))
  (should (eq (config-test--leader-key "& K") 'major-pane-close-all-conversations))
  (should (eq (config-test--leader-key "& e") 'major-pane-eject-conversation))
  (should (eq (config-test--leader-key "& a") 'major-pane-adopt-conversation)))

;; ═══════════════════════════════════════════════════════════════════════════
;; Tier 7 — "Are critical variables bound?"
;; Load-order regressions: variables that must exist before other code runs.
;; ═══════════════════════════════════════════════════════════════════════════

(ert-deftest config-test-load-order-variables ()
  "Variables that other code depends on must be bound after init."
  (should (boundp 'mr-x/pending-permissions-queue))
  (should (boundp 'mr-x/escape-hook))
  (should (boundp 'mr-x/palettes))
  (should (boundp 'mr-x/agenda-separator)))

(ert-deftest config-test-agent-shell-markdown-customizations ()
  "In-place renderer customizations register once agent-shell-markdown loads."
  (require 'agent-shell-markdown nil t)
  (if (featurep 'agent-shell-markdown)
      (progn
        (should (boundp 'mr-x/agent-shell-lang-file-alist))
        (should (fboundp 'mr-x/agent-shell-code-block-icon))
        (should (fboundp 'mr-x/agent-shell-restyle-code-labels))
        (should (advice-member-p 'mr-x/agent-shell-restyle-code-labels
                                 'agent-shell-markdown-replace-markup))
        (should (advice-member-p 'mr-x/agent-shell-highlight-code-rainbow
                                 'agent-shell-markdown--highlight-code)))
    (ert-skip "agent-shell-markdown not loadable in batch")))

(ert-deftest config-test-agent-shell-mermaid-label-carries-source ()
  "Rendered Mermaid labels must expose their source only to SPC f."
  (require 'agent-shell-markdown)
  (let ((rendered
         (agent-shell-markdown-convert
          (concat "```mermaid\nflowchart LR\n  A --> B\n```\n\n"
                  "```python\nprint('plain code')\n```"))))
    (with-temp-buffer
      (insert rendered)
      (goto-char (point-min))
      (search-forward "mermaid")
      (should (equal (get-text-property
                      (1- (point)) 'mr-x/agent-shell-mermaid-source)
                     "flowchart LR\n  A --> B"))
      (search-forward "python")
      (should-not (get-text-property
                   (1- (point)) 'mr-x/agent-shell-mermaid-source)))))

(ert-deftest config-test-agent-shell-command-at-point-block ()
  "Inside a rendered fenced block, pick the whole body and drop `$ ' prompts."
  (require 'agent-shell-markdown)
  (with-temp-buffer
    (insert "before\n"
            (agent-shell-markdown-convert
             "```bash\n$ brew install foo\n$ foo --init\n```")
            "\nafter")
    (goto-char (point-min))
    (search-forward "--init")
    (should (equal (mr-x/agent-shell-command-at-point)
                   "brew install foo\nfoo --init"))))

(ert-deftest config-test-agent-shell-command-at-point-line ()
  "Outside any block, fall back to the trimmed current line."
  (with-temp-buffer
    (insert "one\n   $ ls -la   \nthree")
    (goto-char (point-min))
    (forward-line 1)
    (should (equal (mr-x/agent-shell-command-at-point) "ls -la"))))

(ert-deftest config-test-agent-shell-command-at-point-region ()
  "An active region wins over block and line."
  (with-temp-buffer
    (insert "echo a\necho b\necho c")
    (transient-mark-mode 1)
    (goto-char (point-min))
    (push-mark (line-end-position 2) t t)
    (goto-char (point-min))
    (should (equal (mr-x/agent-shell-command-at-point) "echo a\necho b"))))

(ert-deftest config-test-agent-shell-command-at-point-empty ()
  "A blank line is a user error, not an empty paste."
  (with-temp-buffer
    (insert "\n\n")
    (goto-char (point-min))
    (should-error (mr-x/agent-shell-command-at-point) :type 'user-error)))

(ert-deftest config-test-evil-collection-exclusions ()
  "Modes we manually bind must be excluded from evil-collection."
  (should-not (memq 'vterm evil-collection-mode-list)))

(ert-deftest config-test-vertico-directory-bindings ()
  "vertico-directory must own RET/DEL in the minibuffer for file completion."
  (should (fboundp 'vertico-directory-enter))
  (should (eq (keymap-lookup vertico-map "RET") 'vertico-directory-enter))
  (should (eq (keymap-lookup vertico-map "DEL") 'vertico-directory-delete-char))
  ;; use-package :hook appends "-hook" — that suffixed name is the real var.
  (should (memq 'vertico-directory-tidy rfn-eshadow-update-overlay-hook)))

(ert-deftest config-test-major-pane-display-routing ()
  "Agent conversations must route into the major-pane via display-buffer-alist.
Covers all display paths and ALL agent types (Claude, Goose, ...)."
  (should (fboundp 'major-pane-display-buffer-action))
  (should (fboundp 'mr-x/agent-pane-buffer-p))
  (let ((entry (assoc 'mr-x/agent-pane-buffer-p display-buffer-alist)))
    (should entry)
    (should (memq 'major-pane-display-buffer-action (cadr entry))))
  ;; the name fallback must cover every agent type's naming convention
  (dolist (name '("Claude Agent @ proj" "Goose Agent @ proj"))
    (should (with-temp-buffer
              (rename-buffer name t)
              (mr-x/agent-pane-buffer-p (buffer-name) nil)))))

(ert-deftest config-test-major-pane-active-anchor-rail-is-outer-left-edge ()
  "An active anchored tab must not paint yellow outside its orange rail.
The normal active-tab separator remains yellow on the right; only the
separator immediately before the active tab's six-pixel anchor rail stays
dark, making that rail the outer left boundary."
  (require 'major-pane)
  (let* ((left (generate-new-buffer " *major-pane-left-anchor-test*"))
         (active (generate-new-buffer " *major-pane-active-anchor-test*"))
         (right (generate-new-buffer " *major-pane-right-tab-test*"))
         (major-pane--state
          (major-pane--make-state
           :mode 'hidden
           :conversations (list left active right)
           :active active))
         (major-pane--anchored (list left active))
         (major-pane--ping-set nil)
         (major-pane-tab-divider nil))
    (unwind-protect
        (let* ((tabs (major-pane--render-tabs))
               (rails (cl-loop for i below (length tabs)
                               when (equal (get-text-property i 'display tabs)
                                           '(space :width (6)))
                               collect i))
               (active-rail (cadr rails))
               (right-separator
                (cl-loop for i from (1+ active-rail) below (length tabs)
                         when (equal (get-text-property i 'display tabs)
                                     '(space :width (2)))
                         return i)))
          (should (= (length rails) 2))
          (should (eq (get-text-property (1- active-rail) 'face tabs)
                      'major-pane-tab-separator))
          (should (eq (get-text-property right-separator 'face tabs)
                      'major-pane-tab-separator-active)))
      (mapc #'kill-buffer (list left active right)))))

(ert-deftest config-test-major-pane-spinner ()
  "Busy-tab spinner: machinery defined, styles well-formed, no arith-error.
Every style must be a non-empty list of strings — an empty frame list
divides by zero inside the header-line `:eval', which makes Emacs
drop the entire tab row."
  (require 'major-pane)   ; deferred in batch — only autoloads exist until required
  (should (fboundp 'major-pane--spinner-sync))
  (should (fboundp 'major-pane--spinner-tick))
  (should (commandp 'major-pane-spinner-style))
  (dolist (style major-pane-spinner-styles)
    (should (consp (cdr style)))
    (dolist (frame (cdr style))
      (should (stringp frame))))
  ;; frames var must point at one of the named styles
  (should (rassoc major-pane-spinner-frames major-pane-spinner-styles))
  ;; robustness: empty frame list must yield "" rather than signal
  (let ((major-pane-spinner-frames nil))
    (should (equal "" (major-pane--spinner-frame))))
  ;; no busy tabs at test time → timer must not be running
  (major-pane--spinner-sync)
  (should (null major-pane--spinner-timer)))

(ert-deftest config-test-major-pane-mode-words-cover-agent-vocabulary ()
  "Every agent's unguarded mode id must map to an alert word.
The banner once keyed on display names and missed OpenCode's lowercase
`bypass', painting an unguarded chat in the calm face.  Ids observed
from live `:config-options' of Claude, Codex and OpenCode."
  (require 'major-pane)
  (dolist (id '("bypassPermissions" "agent-full-access" "bypass"))
    (should (member (major-pane-mode-word id) major-pane-alert-mode-words)))
  (dolist (id '("default" "acceptEdits" "plan" "auto" "read-only" "agent" "build"))
    (should-not (member (major-pane-mode-word id) major-pane-alert-mode-words)))
  (should (equal "ask" (major-pane-mode-word "read-only")))
  (should (equal "build" (major-pane-mode-word "build"))))

(ert-deftest config-test-agent-shell-mode-keys-use-words ()
  "SPC c m keys resolve words, so they work on every agent, not just Claude."
  (should (fboundp 'mr-x/agent-shell--preset-mode-word))
  (should (equal "full" (mr-x/agent-shell--preset-mode-word "bypass")))
  (should (equal "full" (mr-x/agent-shell--preset-mode-word "agent-full-access"))))

(ert-deftest config-test-major-pane-ping-keeps-computed-pixel-size ()
  "Done ping must opt out of Emacs' implicit high-DPI image scaling.
`major-pane--ping-build' already computes its canvas in frame pixels;
letting `svg-image' scale it again makes the ping oversized and breaks
its vertical clearance inside boxed tabs."
  (require 'major-pane)
  (let ((image (major-pane--ping-build 0)))
    (should (equal (image-property image :scale) 1))))

(ert-deftest config-test-major-pane-ping-bridges-inactive-done-underline ()
  "The ping SVG must replace the underline hidden by its display cell.
Emacs does not paint a face underline beneath a character replaced by
an image, and its decoration pass covers the SVG's last logical row.
The image therefore paints the penultimate row while the face moves its
underline up one pixel to meet it."
  (require 'major-pane)
  (require 'dom)
  (require 'xml)
  (cl-letf (((symbol-function 'frame-char-height)
             (lambda (&optional _frame) 30)))
    (let* ((image (major-pane--ping-build 0))
           (svg (with-temp-buffer
                  (insert (image-property image :data))
                  (car (xml-parse-region (point-min) (point-max)))))
           (bridge (car (dom-by-tag svg 'rect))))
      (should (equal (dom-attr svg 'width) "18"))
      (should (equal (dom-attr svg 'height) "30"))
      (should bridge)
      (should (equal (dom-attr bridge 'x) "0"))
      (should (equal (dom-attr bridge 'y) "28"))
      (should (equal (dom-attr bridge 'width) "18"))
      (should (equal (dom-attr bridge 'height) "1"))
      (should (equal (dom-attr bridge 'fill) "#b8bb26")))))

(ert-deftest config-test-major-pane-ping-keeps-valid-canvas-with-tiny-frame-metrics ()
  "Batch-mode frame metrics must not produce a negative bridge position."
  (require 'major-pane)
  (require 'dom)
  (require 'xml)
  (cl-letf (((symbol-function 'frame-char-height)
             (lambda (&optional _frame) 1)))
    (let* ((image (major-pane--ping-build 0))
           (svg (with-temp-buffer
                  (insert (image-property image :data))
                  (car (xml-parse-region (point-min) (point-max)))))
           (bridge (car (dom-by-tag svg 'rect))))
      (should (equal (dom-attr svg 'height) "8"))
      (should (equal (dom-attr bridge 'y) "6")))))

(ert-deftest config-test-major-pane-ping-raises-only-its-own-underline ()
  "Only a displayed ping moves the done underline to its bridge row."
  (require 'major-pane)
  (let ((buf (generate-new-buffer " *major-pane-ping-underline-test*"))
        (major-pane--ping-cache (make-hash-table :test 'equal))
        (major-pane--spinner-index 0)
        (major-pane--anchored nil))
    (unwind-protect
        (progn
          (with-current-buffer buf
            (setq major-pane--tab-attention 'done))
          ;; The base/recent done style retains its original bottom position.
          (should (equal (plist-get
                          (face-attribute 'major-pane-tab-attention-done
                                          :underline nil t)
                          :position)
                         0))
          (cl-letf (((symbol-function 'frame-char-height)
                     (lambda (&optional _frame) 30)))
            (let* ((major-pane--ping-set (list buf))
                   (fresh (major-pane--render-tab buf nil))
                   (image-pos (cl-loop for i below (length fresh)
                                       for display = (get-text-property
                                                      i 'display fresh)
                                       when (and (listp display)
                                                 (eq (car display) 'image))
                                       return i))
                   (fresh-face-prop (get-text-property image-pos 'face fresh))
                   (fresh-face (and (consp fresh-face-prop)
                                    (car fresh-face-prop)))
                   (recent (let ((major-pane--ping-set nil))
                             (major-pane--render-tab buf nil))))
              (should fresh-face)
              (should (equal (plist-get (plist-get fresh-face :underline)
                                        :position)
                             1))
              (should (eq (get-text-property 0 'face recent)
                          'major-pane-tab-attention-done)))))
      (kill-buffer buf))))

(ert-deftest config-test-major-pane-ping-hover-bridges-done-underline ()
  "Hovering a pinging done tab must preserve its green underline bridge."
  (require 'major-pane)
  (let ((buf (generate-new-buffer " *major-pane-ping-hover-test*"))
        (major-pane--ping-cache (make-hash-table :test 'equal))
        (major-pane--spinner-index 0)
        (major-pane--anchored nil))
    (unwind-protect
        (progn
          (with-current-buffer buf
            (setq major-pane--tab-attention 'done))
          (let ((major-pane--ping-set (list buf)))
            (cl-letf (((symbol-function 'frame-char-height)
                       (lambda (&optional _frame) 30)))
              (let* ((tab (major-pane--render-tab buf nil))
                     (image-pos (cl-loop for i below (length tab)
                                         for display = (get-text-property
                                                        i 'display tab)
                                         when (and (listp display)
                                                   (eq (car display) 'image))
                                         return i))
                     (hover (get-text-property image-pos 'mouse-face tab))
                     (underline (and (listp hover)
                                     (plist-get hover :underline))))
                (should (listp hover))
                (should (eq (plist-get hover :inherit)
                            'major-pane-tab-hover-done))
                (should (equal (plist-get underline :color) "#b8bb26"))
                (should (equal (plist-get underline :position) 1))))))
      (kill-buffer buf))))

(ert-deftest config-test-major-pane-anchored-ping-hover-bridges-anchor-underline ()
  "Hovering an anchored ping must preserve its orange underline bridge."
  (require 'major-pane)
  (let* ((buf (generate-new-buffer " *major-pane-anchor-hover-test*"))
         (major-pane--ping-cache (make-hash-table :test 'equal))
         (major-pane--spinner-index 0)
         (major-pane--anchored (list buf)))
    (unwind-protect
        (progn
          (with-current-buffer buf
            (setq major-pane--tab-attention 'done))
          (let ((major-pane--ping-set (list buf)))
            (cl-letf (((symbol-function 'frame-char-height)
                       (lambda (&optional _frame) 30)))
              (let* ((tab (major-pane--render-tab buf nil))
                     (image-pos (cl-loop for i below (length tab)
                                         for display = (get-text-property
                                                        i 'display tab)
                                         when (and (listp display)
                                                   (eq (car display) 'image))
                                         return i))
                     (hover (get-text-property image-pos 'mouse-face tab))
                     (underline (and (listp hover)
                                     (plist-get hover :underline))))
                (should (listp hover))
                (should (eq (plist-get hover :inherit)
                            'major-pane-tab-hover-done))
                (should (equal (plist-get underline :color) "#fe8019"))
                (should (equal (plist-get underline :position) 1))))))
      (kill-buffer buf))))

(ert-deftest config-test-major-pane-active-ping-does-not-paint-done-underline ()
  "An active done tab keeps its yellow box and must not gain a green edge."
  (require 'major-pane)
  (require 'dom)
  (require 'xml)
  (let ((buf (generate-new-buffer " *major-pane-active-ping-test*"))
        (major-pane--ping-cache (make-hash-table :test 'equal))
        (major-pane--spinner-index 0)
        (major-pane--anchored nil))
    (unwind-protect
        (progn
          (with-current-buffer buf
            (setq major-pane--tab-attention 'done))
          (let ((major-pane--ping-set (list buf)))
            (cl-letf (((symbol-function 'frame-char-height)
                       (lambda (&optional _frame) 30)))
              (let* ((tab (major-pane--render-tab buf t))
                     (image (cl-loop for i below (length tab)
                                     for display = (get-text-property i 'display tab)
                                     when (and (listp display)
                                               (eq (car display) 'image))
                                     return display))
                     (svg (with-temp-buffer
                            (insert (image-property image :data))
                            (car (xml-parse-region (point-min) (point-max))))))
                (should image)
                (should (equal (dom-attr svg 'height) "30"))
                (should-not (dom-by-tag svg 'rect))))))
      (kill-buffer buf))))

(ert-deftest config-test-major-pane-anchored-ping-bridges-anchor-underline ()
  "An anchored ping must bridge its orange underline, not the done green."
  (require 'major-pane)
  (require 'dom)
  (require 'xml)
  (let* ((buf (generate-new-buffer " *major-pane-anchor-ping-test*"))
         (major-pane--ping-cache (make-hash-table :test 'equal))
         (major-pane--spinner-index 0)
         (major-pane--anchored (list buf)))
    (unwind-protect
        (progn
          (with-current-buffer buf
            (setq major-pane--tab-attention 'done))
          (let ((major-pane--ping-set (list buf)))
            (cl-letf (((symbol-function 'frame-char-height)
                       (lambda (&optional _frame) 30)))
              (let* ((tab (major-pane--render-tab buf nil))
                     (image (cl-loop for i below (length tab)
                                     for display = (get-text-property i 'display tab)
                                     when (and (listp display)
                                               (eq (car display) 'image))
                                     return display))
                     (svg (with-temp-buffer
                            (insert (image-property image :data))
                            (car (xml-parse-region (point-min) (point-max)))))
                     (bridge (car (dom-by-tag svg 'rect)))
                     (image-pos (cl-loop for i below (length tab)
                                         for display = (get-text-property
                                                        i 'display tab)
                                         when (and (listp display)
                                                   (eq (car display) 'image))
                                         return i))
                     (anchor-face (car (get-text-property image-pos 'face tab))))
                (should image)
                (should bridge)
                (should (equal (dom-attr bridge 'y) "28"))
                (should (equal (dom-attr bridge 'fill) "#fe8019"))
                (should (equal (plist-get (plist-get anchor-face :underline)
                                          :position)
                               1))))))
      (kill-buffer buf))))

(ert-deftest config-test-major-pane-ping-busts-legacy-image-cache ()
  "A hot reload must not reuse images built by cache version 1."
  (require 'major-pane)
  (let ((major-pane--ping-cache (make-hash-table :test 'equal))
        (major-pane-ping-size 0.6)
        (major-pane-ping-margin 0.15)
        (major-pane-done-ping-color "#d3869b"))
    ;; Version 1 was the immediately preceding complete cache key: it had
    ;; explicit image scaling, but not the full-height underline bridge.
    (puthash (list 1 0 (frame-char-height) 0.6 0.15 "#d3869b")
             'version-1-short-canvas-image
             major-pane--ping-cache)
    (let ((image (major-pane--ping-image 0)))
      (should-not (eq image 'version-1-short-canvas-image))
      (should (equal (image-property image :scale) 1)))))

;; ═══════════════════════════════════════════════════════════════════════════
;; Tangle freshness — init.el must match a fresh tangle of emacs.org
;; ═══════════════════════════════════════════════════════════════════════════

(ert-deftest config-test-tangled-output-in-sync ()
  "init.el and agent-shell-config.el must match a fresh tangle of emacs.org.
Catches edits to emacs.org made outside Emacs (scripts, agents, git merges)
where the after-save auto-tangle hook never fired.  Works by copying
emacs.org into a temp dir, tangling there (targets are relative, so output
lands in the temp dir), and hashing fresh vs live output.

Tangles IN-PROCESS on purpose: this suite runs under `-l init.el', so the
Org doing the tangling is Elpaca's — the same one the daemon's auto-tangle
hook and `tangle-emacs-org.sh' use, and therefore the one that generated
the checked-in files.  Do NOT switch this to a `--batch -Q' subprocess:
built-in Org 9.7 strips leading indentation from indented src blocks where
Elpaca's 10.0-pre preserves it, so a -Q tangle disagrees with every file
this repo has ever checked in (that swap happened in be5bb48 on 2026-09-02
and inverted the canon until it was reverted)."
  (require 'org)
  (let* ((src (expand-file-name "emacs.org" user-emacs-directory))
         (tmpdir (make-temp-file "tangle-sync-" t))
         (tmp-org (expand-file-name "emacs.org" tmpdir)))
    (unwind-protect
        (progn
          (copy-file src tmp-org)
          (let ((org-confirm-babel-evaluate nil))
            (org-babel-tangle-file tmp-org))
          (dolist (file '("init.el" "agent-shell-config.el"))
            (ert-info ((format "%s is stale — re-tangle emacs.org (C-c C-v t)" file))
              (let ((fresh (expand-file-name file tmpdir))
                    (live (expand-file-name file user-emacs-directory)))
                (should (file-exists-p fresh))
                (should (file-exists-p live))
                (cl-flet ((sha256 (f)
                            (with-temp-buffer
                              (insert-file-contents-literally f)
                              (secure-hash 'sha256 (current-buffer)))))
                  (should (string= (sha256 fresh) (sha256 live))))))))
      (delete-directory tmpdir t))))

;; ═══════════════════════════════════════════════════════════════════════════
;; Byte-compile freshness — no stale .elc anywhere in the config
;; ═══════════════════════════════════════════════════════════════════════════

(ert-deftest config-test-load-prefer-newer ()
  "early-init.el must turn on load-prefer-newer so stale .elc files can
never shadow edited .el sources.  Batch runs skip early-init (it's only
part of normal startup), so load it here and check the var it sets."
  (load (expand-file-name "early-init" user-emacs-directory) nil t)
  (should load-prefer-newer))

(ert-deftest config-test-no-stale-elc ()
  "No .elc may be older than its .el source.
Scans elpaca/builds (where .el files are SYMLINKS into sources/ — editing
a package repo silently strands the neighboring .elc), plus lisp/ and the
config root.  Stale .elc = the code you're debugging isn't the code
running.  Fix: M-x elpaca-rebuild <pkg>, or delete the .elc."
  (let (stale)
    (dolist (dir (list (expand-file-name "elpaca/builds" user-emacs-directory)
                       (expand-file-name "lisp" user-emacs-directory)
                       user-emacs-directory))
      (when (file-directory-p dir)
        (dolist (elc (if (string= dir user-emacs-directory)
                         ;; root: don't recurse (would rescan builds/ + elpaca repos)
                         (directory-files dir t "\\.elc\\'")
                       (directory-files-recursively dir "\\.elc\\'")))
          (let ((el (file-truename (substring elc 0 -1)))) ; resolve symlink → repo source
            (when (and (file-exists-p el)
                       (file-newer-than-file-p el elc))
              (push (file-relative-name elc user-emacs-directory) stale))))))
    (should-not stale)))

;; ═══════════════════════════════════════════════════════════════════════════
;; Crash recovery — session snapshots + SPC R review screen
;; ═══════════════════════════════════════════════════════════════════════════

(ert-deftest config-test-crash-recovery-defined ()
  "Crash review commands exist and the legacy checker is gone."
  (should (fboundp 'mr-x/crash-recovery))
  (should (fboundp 'mr-x/crash-restore))
  (should (fboundp 'mr-x/crash-open-log))
  (should (fboundp 'mr-x/crash-discard))
  (should (fboundp 'mr-x/crash-pending-p))
  (should (fboundp 'mr-x/crash-pending-count))
  (should (fboundp 'mr-x/session-autosave))
  (should (fboundp 'mr-x/--crash-store))
  (should (boundp 'mr-x/yabai-state-file))
  (should-not (fboundp 'mr-x/--crash-check))
  (should-not (fboundp 'mr-x/--write-clean-exit-marker))
  (should-not (boundp 'mr-x/clean-exit-file))
  (should-not (boundp 'mr-x/crash-state-dir)))

(ert-deftest config-test-crash-review-reads-bundle-store-then-legacy ()
  "SPC R reviews pending bundles first, the legacy flat snapshot last, and
discard advances to the next one.  Runs in a throwaway init directory."
  (let* ((user-emacs-directory (file-name-as-directory (make-temp-file "crash-review-" t)))
         (runs (expand-file-name "var/crash-recovery/runs/" user-emacs-directory)))
    (unwind-protect
        (progn
          (make-directory runs t)
          (should-not (mr-x/crash-pending-p))
          (should (= 0 (mr-x/crash-pending-count)))
          (make-directory (mr-x/--crash-store) t)
          (mr-x/crash-capture--write
           (expand-file-name "session-state.el" (mr-x/--crash-store))
           '((:width 80 :height 24 :window-tree (:type leaf :buffer "*scratch*"))))
          (should (eq 'legacy (plist-get (mr-x/--crash-info) :kind)))
          (should (= 1 (mr-x/crash-pending-count)))
          (let ((run (mr-x/crash-run-create runs "sandbox" user-emacs-directory)))
            (mr-x/crash-run-initialized run 4242)
            (mr-x/crash-diagnostics--append run "fixture record REVIEW-TAG\n")
            (mr-x/crash-bundle-process user-emacs-directory "sandbox"))
          (let ((info (mr-x/--crash-info)))
            (should (eq 'bundle (plist-get info :kind)))
            (should (eq 'review-only (plist-get info :phase)))
            (should (= 2 (mr-x/crash-pending-count)))
            (should (string-match-p "REVIEW-TAG" (mr-x/--crash-section)))
            (should (string-match-p "1 more pending" (mr-x/--crash-section))))
          (cl-letf (((symbol-function 'mr-x/crash-recovery) #'ignore)
                    ((symbol-function 'mr-x/--crash-clear-splash) #'ignore))
            (mr-x/crash-discard)
            (should (eq 'legacy (plist-get (mr-x/--crash-info) :kind)))
            (mr-x/crash-discard)
            (should-not (mr-x/crash-pending-p))))
      (delete-directory user-emacs-directory t))))

(ert-deftest config-test-session-frames-get-stable-unique-restore-keys ()
  "Each captured frame carries a restore key that is stable across calls.
The key is stored as a frame parameter so reconstruction can reapply it."
  (should (fboundp 'mr-x/--session-frame-key))
  (let* ((frame (selected-frame))
         (key (mr-x/--session-frame-key frame)))
    (should (stringp key))
    (should (string-match-p "\\`frame-[[:alnum:]]+\\'" key))
    (should (equal key (mr-x/--session-frame-key frame)))
    (should (equal key (frame-parameter frame 'mr-x/restore-key)))))

(ert-deftest config-test-session-eligibility-excludes-terminal-and-child-frames ()
  "Only visible top-level graphical frames are captured; batch has none."
  (should (fboundp 'mr-x/--session-frame-eligible-p))
  (should-not (mr-x/--session-frame-eligible-p (selected-frame)))
  (should-not (mr-x/--session-eligible-frames))
  (should-not (mr-x/--session-frames)))

(ert-deftest config-test-crash-recovery-daemon-only ()
  "Batch runs must not write crash markers or start the autosave timer.
If this fires in batch, the (daemonp) guard around the wiring was lost —
which would make every test run pollute crash detection state."
  (unless (daemonp)
    (should-not mr-x/session-autosave-timer)))

(ert-deftest config-test-lights-available ()
  "The lights dashboard command should be autoloaded."
  (should (fboundp 'lights)))

(ert-deftest config-test-buffer-pane-marker ()
  "Pane-membership marker should be advised onto buffer completion metadata."
  (should (fboundp 'mr-x/buffer-pane-prefix))
  (should (fboundp 'mr-x/buffer-pane-affixation))
  (should (advice-member-p 'mr-x/buffer-pane--metadata-get
                           'completion-metadata-get)))

(ert-deftest config-test-syzygy-resync ()
  "Phone-turn desync guard should be loaded with both advices installed.
The send block must sit on `shell-maker-submit' (pre-commit), NOT on
`agent-shell--handle' — blocking there wedges the buffer busy with a
committed-but-never-sent prompt."
  (should (fboundp 'syzygy-resync-buffer))
  (should (fboundp 'syzygy-resync--bounce-insert))
  (should (advice-member-p 'syzygy-resync--guard-submit 'shell-maker-submit))
  (should-not (advice-member-p 'syzygy-resync--guard 'agent-shell--handle))
  (should (advice-member-p 'syzygy-resync--flag
                           'agent-shell--make-out-of-session-turn-notification-body)))

(ert-deftest config-test-syzygy-resync-blocks-direct-prompt-commands ()
  "A locked shell refuses direct queue and steer commands."
  (let ((shell (generate-new-buffer " *syzygy-locked-shell*"))
        (calls nil))
    (unwind-protect
        (progn
          (with-current-buffer shell
            (setq-local major-mode 'agent-shell-mode)
            (setq-local syzygy-resync--behind 1)
            (setq-local syzygy-live-mode nil)
            (setq-local agent-shell--state
                        '((:session . ((:id . "test"))))))
          (cl-letf (((symbol-function 'agent-shell--shell-buffer)
                     (lambda (&rest _) shell))
                    ((symbol-function 'shell-maker-busy)
                     (lambda (&rest _) t))
                    ((symbol-function 'agent-shell-steering-supported-p)
                     (lambda () t))
                    ((symbol-function 'agent-shell-status)
                     (lambda (&rest _) 'working))
                    ((symbol-function 'agent-shell--prompt-queue-enqueue)
                     (lambda (&rest _) (push :queued calls)))
                    ((symbol-function 'agent-shell-experimental--send-steering)
                     (lambda (&rest _) (push :steered calls))))
            (should-error (agent-shell-prompt-queue "queued")
                          :type 'user-error)
            (should-error (agent-shell-prompt-steer "steered")
                          :type 'user-error)
            (should-not calls)))
      (kill-buffer shell))))

(ert-deftest config-test-syzygy-live-blocks-direct-prompt-commands ()
  "A streaming phone turn refuses direct queue and steer commands."
  (let ((shell (generate-new-buffer " *syzygy-live-shell*"))
        (calls nil))
    (unwind-protect
        (progn
          (with-current-buffer shell
            (setq-local major-mode 'agent-shell-mode)
            (setq-local syzygy-resync--behind 0)
            (setq-local syzygy-live-mode t)
            (setq-local syzygy-live--last-rx (float-time))
            (setq-local agent-shell--state
                        '((:session . ((:id . "test"))))))
          (cl-letf (((symbol-function 'agent-shell--shell-buffer)
                     (lambda (&rest _) shell))
                    ((symbol-function 'shell-maker-busy)
                     (lambda (&rest _) t))
                    ((symbol-function 'agent-shell-steering-supported-p)
                     (lambda () t))
                    ((symbol-function 'agent-shell-status)
                     (lambda (&rest _) 'working))
                    ((symbol-function 'agent-shell--prompt-queue-enqueue)
                     (lambda (&rest _) (push :queued calls)))
                    ((symbol-function 'agent-shell-experimental--send-steering)
                     (lambda (&rest _) (push :steered calls))))
            (should-error (agent-shell-prompt-queue "queued")
                          :type 'user-error)
            (should-error (agent-shell-prompt-steer "steered")
                          :type 'user-error)
            (should-not calls)))
      (kill-buffer shell))))

(ert-deftest config-test-syzygy-package ()
  "The syzygy umbrella loads all three modules with their entry points.
Live mode's phone-prompt claim must sit on `agent-shell--on-notification',
and the handoff script the resume command shells out to must exist."
  (should (featurep 'syzygy))
  (should (fboundp 'syzygy-live-mode))
  (should (advice-member-p 'syzygy-live--on-notification
                           'agent-shell--on-notification))
  (should (advice-member-p 'syzygy-live--guard-submit 'shell-maker-submit))
  (should (fboundp 'syzygy-resume-handoff))
  (should (file-exists-p syzygy-handoff-script)))

(ert-deftest config-test-coding-prompt-trap ()
  "Raw-bytes-only coding prompts must auto-answer utf-8, others still ask.
The blocking \"Select coding system\" prompt stalled the daemon during
phone turns (acp-mobile); the trap answers for pure raw-byte text and
falls through to the interactive prompt for anything else."
  (should (advice-member-p 'mr-x/coding-prompt-trap
                           'select-safe-coding-system-interactively))
  ;; Raw bytes only -> auto-answer utf-8, orig never called.
  (should (eq 'utf-8
              (mr-x/coding-prompt-trap
               (lambda (&rest _) 'prompted)
               (concat "x " (string-to-multibyte (unibyte-string #xe2 #x80 #x94)))
               nil nil '(utf-8) nil 'raw-text)))
  ;; No raw bytes -> defer to the interactive prompt.
  (should (eq 'prompted
              (mr-x/coding-prompt-trap
               (lambda (&rest _) 'prompted)
               "clean text" nil nil '(utf-8) nil 'raw-text))))

(ert-deftest config-test-agent-shell-transcript-coding ()
  "Transcript appends must carry an explicit utf-8 write coding.
agent-shell's `write-region' has no coding binding; one undecoded byte
in a streamed chunk pops the blocking coding-system prompt mid-turn."
  (should (fboundp 'mr-x/agent-shell--transcript-utf8))
  (should (advice-member-p 'mr-x/agent-shell--transcript-utf8
                           'agent-shell--append-transcript)))

(ert-deftest config-test-org-tidy-guards ()
  "org-tidy marks must stay clamped to their drawer, and orphans must be swept.
Upstream, `org-element-end' counts an element's trailing blank lines, so the
last drawer in a buffer yields an overlay reaching `point-max'; headings added
below it then stop rendering at all. `org-tidy-overlays' is also a
`defvar-local', so `kill-all-local-variables' (revert-buffer, re-running the
major mode) strands overlays that `org-tidy-untidy-buffer' can never reach.
Together these hid 106 lines of roaming/notes/homelab.org."
  (should (fboundp 'mr-x/org-tidy-sweep-orphans))
  (should (fboundp 'mr-x/org-tidy-clamp-overlays))
  (should (advice-member-p 'mr-x/org-tidy-sweep-orphans 'org-tidy-buffer))
  (should (advice-member-p 'mr-x/org-tidy-clamp-overlays 'org-tidy-buffer))
  (with-temp-buffer
    ;; Trailing blank lines are the trigger: they land inside the last
    ;; drawer's `org-element-end'.
    (insert "* One\n:LOGBOOK:\n- a note\n:END:\n"
            "* Last\n:LOGBOOK:\n- another\n:END:\n\n\n")
    (let ((org-mode-hook nil)) (org-mode))
    (org-tidy-mode 1)
    (let ((ovs (seq-filter (lambda (o) (stringp (overlay-get o 'display)))
                           (overlays-in (point-min) (point-max)))))
      ;; One mark per drawer, and none of them runs to the end of the buffer.
      (should (= 2 (length ovs)))
      (should-not (seq-some (lambda (o) (= (overlay-end o) (point-max))) ovs))
      ;; Each mark stops on its own :END: line.
      (dolist (o ovs)
        (should (equal ":END:"
                       (save-excursion
                         (goto-char (overlay-end o))
                         (buffer-substring-no-properties
                          (line-beginning-position) (line-end-position)))))))
    ;; An untracked mark overlay is swept on the next tidy.
    (let ((orphan (make-overlay (point-min) (point-max))))
      (overlay-put orphan 'display
                   (format " %s" org-tidy-properties-inline-symbol))
      (org-tidy-buffer)
      (should-not (overlay-buffer orphan)))))

;;; org-caldav (ARCA PIM Phase 2)

(ert-deftest config-test-arca-caldav-configured ()
  "org-caldav is configured for ARCA's two collections and nothing else."
  (should (fboundp 'mr-x/arca-caldav-sync))
  ;; The address is read from ~/.config/org-caldav/url, never written here.
  (should (equal org-caldav-url
                 (or (mr-x/arca-caldav-url) "https://unconfigured.invalid/caldav")))
  (should (string-suffix-p "/remote.php/dav/calendars/marx"
                           (or (mr-x/arca-caldav-url) "/remote.php/dav/calendars/marx")))
  (should (equal (mapcar (lambda (c) (plist-get c :calendar-id)) org-caldav-calendars)
                 '("marx" "marx-tasks")))
  (let ((tasks (cadr org-caldav-calendars)))
    (should (eq (plist-get tasks :caldav-sync-todo) t))
    (should (eq (plist-get tasks :icalendar-include-todo) 'all))
    (should (equal (plist-get tasks :files) '("~/roaming/notes/arca-tasks.org"))))
  (should (eq org-caldav-delete-org-entries 'ask))
  (should (eq org-caldav-delete-calendar-entries 'ask))
  ;; no-littering relocates the state dir under var/; per machine is the point.
  (should (string-prefix-p (expand-file-name "var/" user-emacs-directory)
                           (expand-file-name org-caldav-save-directory))))

(ert-deftest config-test-arca-caldav-guard-blocks-other-machines ()
  "On any machine but mrx the sync wrapper is a no-op and never calls org-caldav-sync."
  (let ((called nil))
    (cl-letf (((symbol-function 'mr-x/machine-id) (lambda () "mrx2"))
              ((symbol-function 'org-caldav-sync) (lambda () (setq called t))))
      (should-not (mr-x/arca-caldav-sync))
      (should-not called)
      (should-not (mr-x/arca-caldav-enable-timer)))))

(ert-deftest config-test-arca-caldav-guard-passes-on-mrx ()
  "In the main daemon on mrx the wrapper calls org-caldav-sync, when the sync is kept in the daemon."
  (dolist (daemon '("server" t))
    (let ((called nil) (mr-x/arca-caldav-in-daemon t))
      (cl-letf (((symbol-function 'mr-x/machine-id) (lambda () "mrx"))
                ((symbol-function 'daemonp) (lambda () daemon))
                ((symbol-function 'mr-x/arca-caldav-url) (lambda () "https://example.invalid/dav"))
                ((symbol-function 'org-caldav-sync) (lambda () (setq called t))))
        (should (mr-x/arca-caldav-sync))
        (should called)))))

(ert-deftest config-test-arca-caldav-guard-blocks-sandbox-on-mrx ()
  "The sandbox daemon runs on mrx too, and must never sync."
  (dolist (daemon '("sandbox" nil))
    (let ((called nil))
      (cl-letf (((symbol-function 'mr-x/machine-id) (lambda () "mrx"))
                ((symbol-function 'daemonp) (lambda () daemon))
                ((symbol-function 'mr-x/arca-caldav-url) (lambda () "https://example.invalid/dav"))
                ((symbol-function 'org-caldav-sync) (lambda () (setq called t))))
        (should-not (mr-x/arca-caldav-sync))
        (should-not called)
        (should-not (mr-x/arca-caldav-enable-timer))))))

(ert-deftest config-test-arca-caldav-idle-sync-never-prompts ()
  "The idle sync resumes, skips deletions, and turns a prompt into an error."
  (let (seen)
    (cl-letf (((symbol-function 'mr-x/arca-caldav--refresh-buffers) (lambda () nil))
              ((symbol-function 'mr-x/arca-caldav-sync)
               (lambda ()
                 (setq seen (list org-caldav-resume-aborted
                                  org-caldav-delete-org-entries
                                  org-caldav-delete-calendar-entries
                                  (condition-case nil (progn (y-or-n-p "Resume? ") 'asked)
                                    (error 'refused))
                                  (condition-case nil
                                      (progn (ask-user-about-lock "f" "someone") 'asked)
                                    (error 'refused))
                                  ;; A popup parks the timer in a recursive
                                  ;; edit, which keeps the overrides above in
                                  ;; force for the whole daemon.
                                  (condition-case nil
                                      (progn (mr-x/select "q" '("a")) 'asked)
                                    (error 'refused))
                                  ;; The old entry point lands on the same
                                  ;; container, so it is refused too.
                                  (condition-case nil
                                      (progn (with-no-warnings
                                               (mr-x/popup-prompt "q" "d" '("a")))
                                             'asked)
                                    (error 'refused))
                                  ;; A task ticked off in ARCA arrives through
                                  ;; `org-todo'; its next-action hook must stay
                                  ;; quiet rather than abort the sync.
                                  (with-temp-buffer
                                    (org-mode)
                                    (insert "* Proj\n** TODO a\n** TODO b\n")
                                    (goto-char (point-min))
                                    (forward-line 1)
                                    (let ((org-state "DONE"))
                                      (condition-case nil
                                          (progn (mr-x/prompt-for-next-action) 'quiet)
                                        (error 'refused)))))))))
      (mr-x/arca-caldav-idle-sync))
    (should (equal seen '(always never never refused refused refused refused quiet)))
    (should (eq org-caldav-resume-aborted 'ask))))

(ert-deftest config-test-arca-caldav-nudge-deletes-only-named-headings ()
  "A nudged sync answers org-caldav's delete question by the heading's ID."
  (with-temp-buffer
    (org-mode)
    (insert "* TODO Gone\n:PROPERTIES:\n:ID: AB-12\n:END:\n")
    (goto-char (point-min))
    (let ((mr-x/arca-caldav--remove-ids '("ab-12")))
      (should (eq t (mr-x/arca-caldav--answer-prompt "Delete this entry locally? ")))
      ;; Any other question is still refused, as on the plain idle sync.
      (should-error (mr-x/arca-caldav--answer-prompt "Last sync seems to have been aborted. Resume? ")))
    (let ((mr-x/arca-caldav--remove-ids '("OTHER")))
      (should-not (mr-x/arca-caldav--answer-prompt "Delete this entry locally? ")))
    (let ((mr-x/arca-caldav--remove-ids nil))
      (should-error (mr-x/arca-caldav--answer-prompt "Delete this entry locally? ")))))

(ert-deftest config-test-arca-task-edits-are-wired-to-the-sync ()
  "Casa's task edits apply only in the syncing daemon and name removals to the helper."
  (should (featurep 'arca-task))
  (should (eq arca-task-enabled-function #'mr-x/arca-caldav-on-sync-machine-p))
  (should (eq arca-task-removed-function #'mr-x/arca-sync-kick))
  (should (memq 'mr-x/prompt-for-next-action arca-task-silenced-functions))
  (should (equal (expand-file-name arca-task-file) (expand-file-name "~/roaming/notes/arca-tasks.org"))))

(ert-deftest config-test-arca-sync-apply-takes-the-helpers-copy ()
  "The daemon swaps a pulled copy into its buffer, keeping point on its heading."
  (let* ((dir (file-name-as-directory (make-temp-file "arca-apply" t)))
         (mr-x/arca-sync-directory (expand-file-name "sync/" dir))
         (real (expand-file-name "tasks.org" dir))
         (work (expand-file-name "work/tasks.org" mr-x/arca-sync-directory))
         (other (expand-file-name "elsewhere.org" dir))
         buffer)
    (unwind-protect
        (cl-letf (((symbol-function 'mr-x/arca-caldav--files) (lambda () (list real))))
          (make-directory (file-name-directory work) t)
          (with-temp-file real (insert "* TODO One\n* TODO Two\n"))
          (with-temp-file work (insert "* TODO New from the phone\n* TODO One\n* TODO Two\n"))
          (with-temp-file other (insert "* TODO New from the phone\n"))
          (setq buffer (find-file-noselect real))
          (with-current-buffer buffer (goto-char (point-min)) (search-forward "Two"))
          (let ((md5 (mr-x/arca-sync--md5 real)))
            (should (mr-x/arca-sync-clean-p))
            ;; Refused: not the file the helper copied, a copy from outside
            ;; the helper's directory, a file that is not synced.
            (should-not (mr-x/arca-sync-apply work real "0123"))
            (should-not (mr-x/arca-sync-apply other real md5))
            (should-not (mr-x/arca-sync-apply work other (mr-x/arca-sync--md5 other)))
            ;; Refused: unsaved edits. Nothing of them is lost.
            (with-current-buffer buffer (save-excursion (goto-char (point-max)) (insert "typing")))
            (should-not (mr-x/arca-sync-clean-p))
            (should-not (mr-x/arca-sync-apply work real md5))
            (should (string-suffix-p "typing" (with-current-buffer buffer (buffer-string))))
            (with-current-buffer buffer (set-buffer-modified-p nil) (revert-buffer t t))
            (with-current-buffer buffer (goto-char (point-min)) (search-forward "Two"))
            ;; Applied.
            (should (eq t (mr-x/arca-sync-apply work real md5)))
            (should (equal (mr-x/arca-sync--md5 real) (mr-x/arca-sync--md5 work)))
            (with-current-buffer buffer
              (should-not (buffer-modified-p))
              (should (looking-back "TODO Two" (line-beginning-position))))
            ;; With no buffer open the file is simply replaced.
            (kill-buffer buffer)
            (with-temp-file work (insert "* TODO Later\n"))
            (should (mr-x/arca-sync-apply work real (mr-x/arca-sync--md5 real)))
            (should (equal (mr-x/arca-sync--md5 real) (mr-x/arca-sync--md5 work)))))
      (when (buffer-live-p buffer) (with-current-buffer buffer (set-buffer-modified-p nil)) (kill-buffer buffer))
      (delete-directory dir t))))

(ert-deftest config-test-arca-sync-kick-names-removals-and-touches-the-trigger ()
  "A kick appends well-formed IDs for the helper and touches its trigger file."
  (let* ((mr-x/arca-sync-directory (file-name-as-directory (make-temp-file "arca-kick" t)))
         (ids (expand-file-name "remove-ids" mr-x/arca-sync-directory))
         (slurp (lambda (f) (with-temp-buffer (insert-file-contents f) (buffer-string)))))
    (unwind-protect
        (progn
          (should (mr-x/arca-sync-kick))
          (should (file-exists-p (expand-file-name "kick" mr-x/arca-sync-directory)))
          (should-not (file-exists-p ids))
          (mr-x/arca-sync-kick '("AB-12" "bad id" 7 "x@y.z"))
          (mr-x/arca-sync-kick '("C"))
          (should (equal (funcall slurp ids) "AB-12\nx@y.z\nC\n")))
      (delete-directory mr-x/arca-sync-directory t))))

(ert-deftest config-test-arca-sync-runs-outside-the-daemon-by-default ()
  "With the sync out of the daemon, the command and the nudge only kick the helper."
  (should-not (default-value 'mr-x/arca-caldav-in-daemon))
  (let ((mr-x/arca-caldav-in-daemon nil) (kicks nil) (synced nil)
        (mr-x/arca-caldav-nudge-ids nil) (mr-x/arca-caldav-nudge-timer nil))
    (cl-letf (((symbol-function 'mr-x/arca-caldav-on-sync-machine-p) (lambda () t))
              ((symbol-function 'mr-x/arca-sync-kick) (lambda (&optional ids) (push ids kicks) t))
              ((symbol-function 'org-caldav-sync) (lambda () (setq synced t)))
              ((symbol-function 'run-with-idle-timer) (lambda (&rest _) (error "no timer may be made"))))
      (should (mr-x/arca-caldav-sync))
      (should (mr-x/arca-caldav-nudge '("A")))
      (should-not (mr-x/arca-caldav-enable-timer))
      (should (equal kicks '(("A") nil)))
      (should-not synced)
      (should-not mr-x/arca-caldav-nudge-timer))
    ;; Off the sync machine nothing is kicked.
    (cl-letf (((symbol-function 'mr-x/arca-caldav-on-sync-machine-p) (lambda () nil))
              ((symbol-function 'mr-x/arca-sync-kick) (lambda (&rest _) (error "must not kick"))))
      (should-not (mr-x/arca-caldav-sync))
      (should-not (mr-x/arca-caldav-nudge '("A"))))))

(ert-deftest config-test-arca-caldav-nudge-syncs-once-with-the-collected-ids ()
  "Kept in the daemon: several nudges make one idle timer; its sync may delete exactly their IDs."
  (let ((mr-x/arca-caldav-nudge-ids nil) (mr-x/arca-caldav-nudge-timer nil)
        (mr-x/arca-caldav-in-daemon t)
        (timers 0) (seen 'unset) (mode nil))
    (cl-letf (((symbol-function 'mr-x/arca-caldav-on-sync-machine-p) (lambda () t))
              ((symbol-function 'run-with-idle-timer)
               (lambda (secs repeat fn &rest _)
                 (should (equal (list secs repeat fn) (list 1 nil #'mr-x/arca-caldav-nudged-sync)))
                 (setq timers (1+ timers))
                 (timer-create)))
              ((symbol-function 'mr-x/arca-caldav--refresh-buffers) #'ignore)
              ((symbol-function 'mr-x/arca-caldav-sync)
               (lambda (&rest _) (setq seen mr-x/arca-caldav--remove-ids
                                       mode org-caldav-delete-org-entries))))
      (should (mr-x/arca-caldav-nudge '("A")))
      (should (mr-x/arca-caldav-nudge '("B" "A")))
      (should (mr-x/arca-caldav-nudge))
      (should (= timers 1))
      (mr-x/arca-caldav-nudged-sync)
      (should (equal (sort (copy-sequence seen) #'string<) '("A" "B")))
      (should (eq mode 'ask))
      (should-not mr-x/arca-caldav-nudge-ids)
      (should-not mr-x/arca-caldav-nudge-timer)
      ;; With nothing to remove, deletions stay off, as on the idle sync.
      (mr-x/arca-caldav-nudge)
      (mr-x/arca-caldav-nudged-sync)
      (should (eq mode 'never))
      (should-not seen))
    ;; Off the sync machine a nudge does nothing.
    (cl-letf (((symbol-function 'mr-x/arca-caldav-on-sync-machine-p) (lambda () nil)))
      (should-not (mr-x/arca-caldav-nudge '("A")))
      (should-not mr-x/arca-caldav-nudge-ids))))

(ert-deftest config-test-arca-caldav-idle-sync-skips-on-conflict ()
  "Unsaved edits in a file changed on disk skip the idle sync."
  (let ((called nil))
    (cl-letf (((symbol-function 'mr-x/arca-caldav--refresh-buffers)
               (lambda () (list "/tmp/arca-tasks.org")))
              ((symbol-function 'mr-x/arca-caldav-sync) (lambda () (setq called t))))
      (mr-x/arca-caldav-idle-sync)
      (should-not called))))

(ert-deftest config-test-arca-caldav-refresh-reverts-stale-buffer ()
  "A clean buffer whose file changed on disk is reverted; a dirty one is reported."
  (let* ((f (make-temp-file "arca-" nil ".org" "* TODO a\n"))
         (org-caldav-calendars `((:calendar-id "t" :files (,f)))))
    (unwind-protect
        (let ((b (find-file-noselect f)))
          (with-temp-file f (insert "* DONE a\n"))
          (set-file-times f (time-add nil 5))
          (should-not (mr-x/arca-caldav--refresh-buffers))
          (should (string= (with-current-buffer b (buffer-string)) "* DONE a\n"))
          (with-current-buffer b (insert "x"))
          (with-temp-file f (insert "* TODO b\n"))
          (set-file-times f (time-add nil 10))
          (should (equal (mr-x/arca-caldav--refresh-buffers) (list f)))
          (with-current-buffer b (set-buffer-modified-p nil))
          (kill-buffer b))
      (delete-file f))))

(ert-deftest config-test-arca-caldav-no-url-file-means-no-sync ()
  "Without ~/.config/org-caldav/url the wrapper is a no-op even on mrx."
  (let ((called nil))
    (cl-letf (((symbol-function 'mr-x/machine-id) (lambda () "mrx"))
              ((symbol-function 'mr-x/arca-caldav-url) (lambda () nil))
              ((symbol-function 'org-caldav-sync) (lambda () (setq called t))))
      (should-not (mr-x/arca-caldav-sync))
      (should-not called))))

(ert-deftest config-test-arca-caldav-completed-status-wins ()
  "A VTODO with STATUS:COMPLETED reads as 100 percent even if PERCENT-COMPLETE says 0."
  (let ((done '((summary . "x") (percent-complete . "0") (status . "COMPLETED")))
        (open '((summary . "y") (percent-complete . "0") (status . "NEEDS-ACTION"))))
    (should (equal (alist-get 'percent-complete (mr-x/arca-caldav--completed-wins done)) "100"))
    (should (equal (alist-get 'summary (mr-x/arca-caldav--completed-wins done)) "x"))
    (should (eq (mr-x/arca-caldav--completed-wins open) open))))

;;; config-tests.el ends here

(ert-deftest config-test-deactivate-mark-drops-local-nil-transient-mark-mode ()
  "A mouse selection made while evil visual block had the mode off stores
`(only . nil)'; deactivating it must not leave a buffer-local nil behind."
  (with-temp-buffer
    (insert "text")
    (setq-local transient-mark-mode '(only))
    (set-mark (point-min))
    (activate-mark)
    (should (region-active-p))
    (deactivate-mark)
    (should-not (and (local-variable-p 'transient-mark-mode)
                     (null transient-mark-mode)))))

(ert-deftest config-test-evil-visual-entry-drops-local-nil-transient-mark-mode ()
  "Entering visual state in a poisoned buffer repairs it so the region counts."
  (with-temp-buffer
    (insert "one\ntwo\n")
    (evil-local-mode 1)
    (setq-local transient-mark-mode nil)
    (goto-char (point-min))
    (evil-visual-line)
    (should (region-active-p))))

(ert-deftest config-test-hyper-emacs-layer ()
  "Every Iris v3 Emacs-layer letter is bound; c m v w replay their SPC menu.
The firmware sends HYPR(<letter>), so an unbound letter is a dead key."
  (dolist (pair '(("i" . consult-imenu) ("b" . consult-buffer)
                  ("g" . magit-status) ("s" . consult-line)
                  ("r" . consult-recent-file) ("p" . projectile-find-file)
                  ("o" . ace-window) ("d" . dired-jump)
                  ("q" . mr-x/quick-ask) ("x" . execute-extended-command)))
    (should (eq (global-key-binding (kbd (concat "H-" (car pair)))) (cdr pair))))
  (dolist (letter '("c" "m" "v" "w"))
    (let ((cmd (global-key-binding (kbd (concat "H-" letter))))
          (unread-command-events nil))
      (should (commandp cmd))
      (funcall cmd)
      (should (equal unread-command-events
                     (listify-key-sequence (kbd (concat "C-SPC " letter))))))))

(ert-deftest config-test-syzygy-loads-from-shared ()
  "SYZYGY lives in the shared tree (spec 6.6)."
  (should (string-match-p "/shared/emacs/lisp/syzygy/" (locate-library "syzygy"))))

(ert-deftest config-test-surf-routes-externally ()
  "Ordinary links, searches and URL bookmarks use the external browser."
  (require 'bookmark+)
  (let (opened)
    (cl-letf (((symbol-function 'browse-url-default-browser)
               (lambda (url &rest _) (push url opened)))
              ((symbol-function 'portal-open-url)
               (lambda (&rest _) (ert-fail "Unexpected Portal navigation")))
              ((symbol-function 'mr-x/surf-posframe--cancel) #'ignore))
      (mr-x/surf-web)
      (mr-x/surf-search "two words & more")
      (with-temp-buffer
        (insert "https://example.com/path")
        (goto-char (point-min))
        (mr-x/surf-link-at-point)
        (mr-x/surf-posframe--commit))
      (browse-url "https://example.org")
      (funcall browse-url-secondary-browser-function "https://example.org/secondary" t)
      (bmkp-jump-url-browse
       '("Test stage" (filename . "   - no file -")
         (location . "http://127.0.0.1:8795/")
         (handler . bmkp-jump-url-browse))))
    (should (equal (nreverse opened)
                   '("https://duckduckgo.com"
                     "https://duckduckgo.com/?q=two%20words%20%26%20more"
                     "https://example.com/path" "https://example.com/path"
                     "https://example.org" "https://example.org/secondary"
                     "http://127.0.0.1:8795/")))))

(ert-deftest config-test-review-chat-keys-are-global-from-startup ()
  "Cmd+i is the review chat inside a review and major-pane elsewhere; Cmd+Shift+i hops.
Both are bound without the review package loaded; the commands themselves
are covered by review-keys-test.el."
  (should (eq (global-key-binding (kbd "s-i")) #'mr-x/chat-toggle))
  (should (eq (global-key-binding (kbd "s-I")) #'mr-x/chat-hop)))

(ert-deftest config-test-review-inbox-leader-key ()
  "SPC i opens the review inbox; the older review keys are unchanged.
The page and its keys are covered by review-inbox-test.el."
  (let ((leader-map (config-test--leader-map)))
    (should (eq (lookup-key leader-map (kbd "i")) #'diff-haven-inbox))
    (should (commandp #'diff-haven-inbox))
    (should (eq (lookup-key leader-map (kbd "g r")) #'mr-x/review))
    (should (eq (lookup-key leader-map (kbd "g R")) #'mr-x/pr-list))
    (should (eq (lookup-key leader-map (kbd "g w")) #'diff-haven-session-resume))
    ;; SPC i loads the package's own file, not the PR workflow.
    (let ((definition (symbol-function 'diff-haven-inbox)))
      (if (autoloadp definition)
          (should (equal (cadr definition) "diff-haven-inbox"))
        (should (string-match-p "/diff-haven-inbox\\.elc?\\'" (symbol-file 'diff-haven-inbox 'defun)))))))

(defvar diff-haven-session-targets)
(defvar diff-haven-panel-targets)

(ert-deftest config-test-review-frames-target-named-monitors ()
  "The review frames ask the monitor script for their displays, by name.
The diff frame goes ROMULUS then REMUS, the files frame LUPA.  One run of
the script per call, bounded to a second; only UUID-shaped lines count; a
script that fails, says nothing or hangs gives nil, so the frame stays
where it opened."
  (should (functionp diff-haven-session-targets))
  (should (functionp diff-haven-panel-targets))
  (let ((make-process (symbol-function 'make-process))
        (fake '(("romulus" . "00000000-0000-0000-0000-00000000000A")
                ("remus" . "00000000-0000-0000-0000-00000000000B")
                ("lupa" . "00000000-0000-0000-0000-00000000000C")))
        calls script)
    ;; The script is replaced by a shell snippet: by default it answers
    ;; like monitor-mode.sh, with noise on stdout and stderr around it.
    (cl-letf (((symbol-function 'make-process)
               (lambda (&rest args)
                 (let ((command (plist-get args :command)))
                   (push command calls)
                   (apply make-process
                          (plist-put args :command
                                     (list "sh" "-c"
                                           (or script
                                               (concat "echo warming up >&2; echo not-a-uuid; printf '%s\\n' "
                                                       (mapconcat (lambda (name) (cdr (assoc name fake)))
                                                                  (cddr command) " ")))))))))
              ((symbol-function 'process-lines)
               (lambda (&rest _) (ert-fail "unbounded process-lines"))))
      (should (equal (funcall diff-haven-session-targets)
                     (list (cdr (assoc "romulus" fake)) (cdr (assoc "remus" fake)))))
      (should (equal (funcall diff-haven-panel-targets) (list (cdr (assoc "lupa" fake)))))
      ;; One run of the script per call, each naming the read-only subcommand.
      (should (= (length calls) 2))
      (dolist (call calls)
        (should (string-suffix-p "monitor-mode.sh" (car call)))
        (should (equal (cadr call) "uuid")))
      ;; Fails, says nothing, or hangs: nil, within the bound, never a signal.
      (dolist (failure '("echo 00000000-0000-0000-0000-00000000000A; exit 1" "true" "sleep 5"))
        (setq script failure)
        (let ((start (float-time)))
          (should-not (funcall diff-haven-session-targets))
          (should (< (- (float-time) start) 2)))))
    ;; A script that cannot be started never signals either.
    (cl-letf (((symbol-function 'make-process)
               (lambda (&rest _) (signal 'file-missing '("Searching for program" "No such file or directory")))))
      (should-not (funcall diff-haven-panel-targets)))))

(defvar diff-haven-inbox-page-function)
(defvar diff-haven-inbox-directories)
(defvar diff-haven-inbox-finish-closed)
(defvar diff-haven-providers)
(declare-function mr-x/review-inbox-bootstrap "init")
(declare-function mr-x/review-inbox-steady-height "init")
(defvar vertico-resize)
(declare-function mr-x/review-inbox-page "review-inbox")
(declare-function mr-x/review-inbox-known-projects "review-inbox")
(declare-function diff-haven-inbox-page-plain "diff-haven-inbox")

;; Beside the leader-key case: that one checks what SPC i is bound to and
;; where it loads from; this one what loading it sets up, with and without
;; the forge libraries.
(ert-deftest config-test-review-inbox-bootstrap ()
  "Loading the inbox loads its forge providers, or says once why it cannot."
  (should (fboundp 'mr-x/review-inbox-bootstrap))
  ;; Loaded for real first, which runs the bootstrap once.
  (require 'diff-haven-inbox)
  (let ((require-function (symbol-function 'require)))
    ;; Forge or forgejo missing: the inbox still loads, and one message says why.
    (let ((said nil))
      (cl-letf (((symbol-function 'require)
                 (lambda (feature &rest args)
                   (if (eq feature 'pr-workflow)
                       (signal 'file-missing '("Cannot open load file" "No such file or directory" "forge"))
                     (apply require-function feature args))))
                ((symbol-function 'message)
                 (lambda (format &rest args) (push (apply #'format-message format args) said))))
        (mr-x/review-inbox-bootstrap))
      (should (= (length said) 1))
      (should (string-match-p "unavailable" (car said)))
      (should (string-match-p "forge" (car said))))
    ;; With them: the providers, the page and the known projects are set.
    (let ((diff-haven-inbox-page-function #'diff-haven-inbox-page-plain)
          (diff-haven-inbox-directories nil))
      (cl-letf (((symbol-function 'require)
                 (lambda (feature &rest args)
                   (if (eq feature 'pr-workflow) feature (apply require-function feature args)))))
        (mr-x/review-inbox-bootstrap))
      (should (eq diff-haven-inbox-page-function #'mr-x/review-inbox-page))
      (should (eq diff-haven-inbox-directories #'mr-x/review-inbox-known-projects))
      (should (eq diff-haven-inbox-finish-closed t))
      (should (advice-member-p #'mr-x/review-inbox-steady-height
                               'diff-haven-inbox-consult-read))
      (let ((vertico-resize t))
        (should (equal (mr-x/review-inbox-steady-height
                        (lambda (input) (list input vertico-resize)) "x")
                       '("x" nil))))
      (should (alist-get 'forgejo diff-haven-providers))
      (should (alist-get 'github diff-haven-providers)))))

(defconst config-test--viewer-languages
  '(("a.py" "import json\nx = data.get(1).row\n" "get" "row")
    ("a.ts" "const x = data.get(1);\n" "const" "get")
    ("a.tsx" "const x = data.get(1);\n" "const" "get")
    ("a.js" "const x = data.get(1).row;\n" "get" "row")
    ("a.go" "package a\n\nfunc f() { x := data.get(1).row }\n" "get" "row")
    ("a.lua" "local x = data.get(1).row\n" "get" "row")
    ("a.kt" "fun f() { val x = data.get(1).row }\n" "get" "row")
    ("a.c" "int f(void) { return data.get(1).row; }\n" "get" "row")
    ("a.el" "(defun a (x) (eq (car x) 1))\n" "defun" "eq" "car")
    ("a.sh" "if true; then echo \"hi\"; fi\n" "if" "then")
    ("a.css" "a { margin: 1px; }\n" "margin")
    ("a.json" "{\"row\": 1}\n" "row")
    ("a.yml" "row: get\n" "row")
    ("a.toml" "row = 1\n" "row"))
  "Samples as (FILE TEXT WORD...); each WORD must be colored.")

(defconst config-test--viewer-languages-not-set-up '("rust" "swift")
  "Languages with no highlighting here, reported but not checked.
Give one a sample in `config-test--viewer-languages' once it is set up.")

(defun config-test--face-runs (text)
  "TEXT's non-blank characters as a list of (CHAR . FACES)."
  (cl-loop for i below (length text)
           unless (memq (aref text i) '(?\s ?\n ?\t))
           collect (cons (aref text i)
                         (delq nil (ensure-list (get-text-property i 'face text))))))

(ert-deftest config-test-symbol-colors-by-role ()
  "Methods, properties and variable uses differ; config keys are names."
  (require 'diff-haven-session)
  (pcase-dolist (`(,name ,text . ,wanted)
                 '(("a.ts" "const total = user.items;\nuser.reset();\n"
                    ("total" . font-lock-variable-name-face) ("user" . font-lock-variable-use-face)
                    ("items" . font-lock-property-use-face) ("reset" . font-lock-function-call-face))
                   ("a.tsx" "const total = user.items;\nuser.reset();\n"
                    ("items" . font-lock-property-use-face) ("reset" . font-lock-function-call-face))
                   ("a.py" "total = user.items\nuser.reset()\n"
                    ("total" . font-lock-variable-name-face) ("user" . font-lock-variable-use-face)
                    ("items" . font-lock-property-use-face) ("reset" . font-lock-function-call-face))
                   ("a.kt" "import b.Config\nfun f(limit: Int) {\n val total = user.items\n user.reset(limit)\n}\n"
                    ("Config" . font-lock-type-face)
                    ("limit" . font-lock-variable-name-face) ("total" . font-lock-variable-name-face)
                    ("user" . font-lock-variable-use-face) ("items" . font-lock-property-use-face)
                    ("reset" . font-lock-function-name-face))
                   ("a.json" "{\"row\": 1}\n" ("row" . mr-x-config-key-face))
                   ("a.yml" "row: get\n" ("row" . mr-x-config-key-face))
                   ("a.toml" "row = 1\n" ("row" . mr-x-config-key-face))))
    (let ((code (string-join (diff-haven-session--fontified-lines text (concat "/tmp/" name)) "\n")))
      (pcase-dolist (`(,word . ,face) wanted)
        (string-match (concat "\\_<" word "\\_>") code)
        (should (equal (list name word face)
                       (list name word
                             (car (ensure-list (get-text-property (match-beginning 0) 'face code))))))))))

(ert-deftest config-test-language-servers-leave-symbol-colors-alone ()
  "Language servers must not repaint variables, parameters or properties."
  (require 'lsp-semantic-tokens)
  (dolist (type '("variable" "parameter" "property"))
    (should-not (cdr (assoc type (default-value 'lsp-semantic-token-faces)))))
  (pcase-dolist (`(,modifier . ,face) (default-value 'lsp-semantic-token-modifier-faces))
    (unless (equal modifier "deprecated")
      (should (equal (list modifier nil) (list modifier face))))))

(ert-deftest config-test-chat-code-colors-match-review ()
  "Code blocks in chat use the same symbol colors as the review viewer."
  (require 'diff-haven-session)
  (require 'agent-shell-markdown)
  (pcase-dolist (`(,lang ,file ,code)
                 '(("kotlin" "a.kt" "val total = user.items\nuser.reset()\n")
                   ("python" "a.py" "total = user.items\nuser.reset()\n")
                   ("ts" "a.ts" "const total = user.items;\nuser.reset();\n")
                   ("tsx" "a.tsx" "const total = user.items;\nuser.reset();\n")
                   ("js" "a.js" "const total = user.items;\nuser.reset();\n")
                   ("json" "a.json" "{\"total\": 1}\n")))
    (let ((chat (agent-shell-markdown--highlight-code code lang))
          (review (string-join (diff-haven-session--fontified-lines code (concat "/tmp/" file)) "\n")))
      (dolist (word '("total" "user" "items" "reset"))
        (when (string-match (concat "\\_<" word "\\_>") code)
          (let ((at (match-beginning 0)))
            (should (equal (list lang word (get-text-property at 'face review))
                           (list lang word (get-text-property at 'face chat))))))))))

(ert-deftest config-test-review-viewer-colors-match-major-mode ()
  "The review viewer colors each language as an ordinary buffer does.
The viewer delays mode hooks, so a color set only in a hook is missing
there.  Language servers are left out: the viewer never runs them."
  (require 'diff-haven-session)
  (message "Viewer colors not checked, language not set up: %s"
           (string-join config-test--viewer-languages-not-set-up ", "))
  (let ((dir (make-temp-file "viewer-colors" t)) (problems nil))
    (unwind-protect
        (cl-letf (((symbol-function 'lsp-deferred) #'ignore)
                  ((symbol-function 'lsp) #'ignore)
                  ((symbol-function 'flycheck-mode) #'ignore)
                  ((symbol-function 'y-or-n-p) #'ignore)
                  ((symbol-function 'yes-or-no-p) #'ignore))
          (pcase-dolist (`(,name ,text . ,words) config-test--viewer-languages)
            (let* ((file (expand-file-name name dir))
                   (viewer (string-join (diff-haven-session--fontified-lines text file) "\n"))
                   (buffer (progn (write-region text nil file nil 'silent)
                                  (find-file-noselect file t)))
                   (normal (unwind-protect
                               (with-current-buffer buffer
                                 (font-lock-mode 1)
                                 (font-lock-ensure)
                                 (buffer-string))
                             (with-current-buffer buffer (set-buffer-modified-p nil))
                             (kill-buffer buffer))))
              (cl-loop for a in (config-test--face-runs viewer)
                       for b in (config-test--face-runs normal)
                       unless (equal a b)
                       do (push (format "%s: %c is %S in the file, %S in the viewer"
                                        name (car b) (cdr b) (cdr a))
                                problems))
              (dolist (word words)
                (unless (and (string-match (concat "\\_<" word "\\_>") viewer)
                             (get-text-property (match-beginning 0) 'face viewer))
                  (push (format "%s: %s has no color in the viewer" name word) problems))))))
      (delete-directory dir t))
    (should-not (nreverse problems))))

