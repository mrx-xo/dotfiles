;;; -*- lexical-binding: t -*-

      ;; Large transcripts trigger Emacs's labeled restriction around
      ;; command hooks.  Corfu and Evil visual refresh can force redisplay
      ;; from those hooks; lift only that internal restriction, not a
      ;; user's own narrowing, and retain the long-line optimizations.
      (defun mr-x/agent-shell--redisplay-without-command-narrowing (original &rest args)
        "Run ORIGINAL without Emacs's internal command-hook restriction in chats."
        (if (derived-mode-p 'agent-shell-mode)
            (without-restriction :label 'long-line-optimizations-in-command-hooks
              (apply original args))
          (apply original args)))

      (with-eval-after-load 'corfu
        (advice-add 'corfu--post-command :around
                    #'mr-x/agent-shell--redisplay-without-command-narrowing))

      (with-eval-after-load 'evil
        (advice-add 'evil-visual-post-command :around
                    #'mr-x/agent-shell--redisplay-without-command-narrowing))

      (defun mr-x/agent-shell-stable-line-numbers ()
        "Keep chat line numbers and their gutter stable during temporary narrowing."
        (require 'display-line-numbers)
        (setq-local display-line-numbers-widen t
                    display-line-numbers-width-start t
                    display-line-numbers-grow-only t)
        (without-restriction :label 'long-line-optimizations-in-command-hooks
          (save-restriction
            (widen)
            (let ((width (if (numberp display-line-numbers-width)
                             display-line-numbers-width 1))
                  (display-line-numbers-type
                   (or display-line-numbers display-line-numbers-type)))
              (display-line-numbers-mode 1)
              (setq-local display-line-numbers-width
                          (max width display-line-numbers-width))))))

      (defcustom mr-x/agent-shell-prompt-color "#fabd2f"
        "Foreground for agent-shell, review chat and Quick Ask prompts."
        :type 'color
        :group 'convenience)

      (with-eval-after-load 'diff-haven-panel
        (set-face-attribute 'diff-haven-prompt nil :foreground mr-x/agent-shell-prompt-color))

      (use-package agent-shell
        :ensure (:host github :repo "xenodium/agent-shell")
        :demand t
        :after (acp shell-maker)
        :hook ((agent-shell-mode . orgtbl-mode)  ;; Auto-align org tables
               (agent-shell-mode . mr-x/agent-shell-stable-line-numbers)
               (agent-shell-mode . (lambda ()
                                     ;; Make sent input text green like strings
                                     (face-remap-add-relative 'comint-highlight-input
                                                              :foreground "#b8bb26")))
               (agent-shell-mode . (lambda ()
                                     ;; Share the prompt color with Diff Haven.
                                     (face-remap-add-relative 'comint-highlight-prompt
                                                              :foreground mr-x/agent-shell-prompt-color)))
               (agent-shell-mode . (lambda ()
                                     ;; Comint marks sent prompts with mouse-face
                                     ;; `highlight'; doom-gruvbox renders that as a
                                     ;; loud yellow block on hover.  Replace the
                                     ;; face buffer-locally with the same subtle
                                     ;; lift the pane tabs use — background only,
                                     ;; so the prompt's own text colors survive.
                                     (face-remap-set-base 'highlight
                                                          '(:background "#504945"))))
    )
        :config
        ;; Resumed/reloaded sessions replay the WHOLE conversation into
        ;; the buffer.  The default (minimal) shows only the session
        ;; title — which made every SPC c y resync look like a fresh
        ;; empty chat and silently broke the desync-lockdown promise
        ;; that a resync catches the buffer up on phone turns.
        ;; (agent-recall's resume renders history through its own
        ;; transcript path; this knob governs agent-shell's native
        ;; reload/resume.)
        (setq agent-shell-session-restore-verbosity 'full)

        ;; C-<tab> / C-S-<tab> belong to major-pane tab switching (global),
        ;; so strip upstream's session-mode cycle from every agent-shell map.
        ;; Mode cycling stays on SPC c m c.
        (define-key agent-shell-mode-map (kbd "C-<tab>") nil)
        (with-eval-after-load 'agent-shell-viewport
          (dolist (map (list agent-shell-viewport-edit-mode-map
                             agent-shell-viewport-view-mode-map))
            (define-key map (kbd "C-<tab>") nil)))
        ;; evil-collection re-adds it in normal state on its own setup.
        (with-eval-after-load 'evil-collection-agent-shell
          (advice-add 'evil-collection-agent-shell-setup :after
                      (lambda (&rest _)
                        (evil-define-key 'normal agent-shell-mode-map
                          (kbd "C-<tab>") nil))
                      '((name . mr-x/agent-shell-free-c-tab))))
        
        ;; CMD+Enter to submit prompt from normal OR insert mode (lazy mode)
        (evil-define-key 'normal agent-shell-mode-map (kbd "s-<return>") #'shell-maker-submit)
        (evil-define-key 'insert agent-shell-mode-map (kbd "s-<return>") #'shell-maker-submit)

        ;; Smart insert/append - jump to prompt if in history area
        (defun mr-x/agent-shell-smart-insert ()
          "Enter insert mode, jumping to prompt if not already there."
          (interactive)
          (cond
           ((shell-maker-point-at-last-prompt-p)
            (evil-insert-state))
           (t
            (goto-char (point-max))
            (if (shell-maker-point-at-last-prompt-p)
                (evil-insert-state)
              (message "Shell is busy — can't insert yet")))))

        (defun mr-x/agent-shell-smart-append ()
          "Enter append mode, jumping to prompt if not already there."
          (interactive)
          (cond
           ((shell-maker-point-at-last-prompt-p)
            (evil-append 1))
           (t
            (goto-char (point-max))
            (if (shell-maker-point-at-last-prompt-p)
                (evil-append 1)
              (message "Shell is busy — can't insert yet")))))

        (defun mr-x/agent-shell-smart-paste ()
          "Paste text or image from clipboard, jumping to prompt if not already there."
          (interactive)
          (unless (shell-maker-point-at-last-prompt-p)
            (goto-char (point-max)))
          (if (shell-maker-point-at-last-prompt-p)
              (call-interactively #'agent-shell-yank-dwim)
            (message "Shell is busy — can't paste yet")))

        (evil-define-key 'normal agent-shell-mode-map
          (kbd "i") #'mr-x/agent-shell-smart-insert
          (kbd "a") #'mr-x/agent-shell-smart-append
          (kbd "A") #'mr-x/agent-shell-smart-append
          (kbd "o") #'mr-x/agent-shell-smart-append
          (kbd "O") #'mr-x/agent-shell-smart-append
          (kbd "p") #'mr-x/agent-shell-smart-paste)

        ;; Turn jumps: evil-collection's comint bindings only stop on
        ;; prompts typed here and skip the ones sent from the phone.
        (require 'agent-shell-turn-jump)
        (evil-define-key 'normal agent-shell-mode-map
          (kbd "[[") #'agent-shell-turn-jump-previous
          (kbd "]]") #'agent-shell-turn-jump-next
          (kbd "gk") #'agent-shell-turn-jump-previous
          (kbd "gj") #'agent-shell-turn-jump-next)

        ;; Permission response keys — bound to the Creator Micro macro pad's
        ;; F13-F16 (see skhdrc), not digits, so 1/2/3/0 stay evil count
        ;; prefixes in normal mode. Direct define-key (not evil-define-key)
        ;; so they fire in every evil state, matching skhd's global reach.
        (define-key agent-shell-mode-map (kbd "<f13>") #'mr-x/agent-shell-allow)
        (define-key agent-shell-mode-map (kbd "<f14>") #'mr-x/agent-shell-deny)
        (define-key agent-shell-mode-map (kbd "<f15>") #'mr-x/agent-shell-allow-always)
        (define-key agent-shell-mode-map (kbd "<f16>") #'mr-x/agent-shell-view-diff)

        ;; Clear prompt with CMD+backspace
        (defun mr-x/agent-shell-clear-prompt ()
          "Clear the current prompt input in agent-shell."
          (interactive)
          (goto-char (point-max))
          (let ((inhibit-read-only t))
            (delete-region (comint-line-beginning-position) (point-max))))

        (evil-define-key 'normal agent-shell-mode-map (kbd "s-<backspace>") #'mr-x/agent-shell-clear-prompt)
        (evil-define-key 'insert agent-shell-mode-map (kbd "s-<backspace>") #'mr-x/agent-shell-clear-prompt)

        ;; Fenced block -> vterm, no Enter.  The agent says "run this",
        ;; you hit SPC c ! on the block, then RET in the terminal.  The
        ;; text goes in as a bracketed paste so a multi-line block sits
        ;; on the prompt as one unit instead of running line by line.
        (defun mr-x/agent-shell-command-at-point ()
          "Return the shell text under point: region, fenced block body, or line.
A leading `$ ' prompt is dropped from every line.  Signals a
`user-error' when the result is blank."
          (let* ((raw (cond
                       ((use-region-p)
                        (buffer-substring-no-properties
                         (region-beginning) (region-end)))
                       ;; The body tag skips the char after the last
                       ;; line, so an end-of-line point also looks back.
                       ((and (fboundp 'agent-shell-markdown-source-block-at-point)
                             (or (agent-shell-markdown-source-block-at-point)
                                 (and (> (point) (point-min))
                                      (agent-shell-markdown-source-block-at-point
                                       (1- (point)))))))
                       (t (buffer-substring-no-properties
                           (line-beginning-position) (line-end-position)))))
                 (lines (mapcar (lambda (line)
                                  (string-trim
                                   (replace-regexp-in-string
                                    "\\`[ \t]*\\$ " "" line)))
                                (split-string raw "\n")))
                 (text (string-trim (string-join lines "\n"))))
            (when (string-empty-p text)
              (user-error "No command at point"))
            text))

        (defun mr-x/agent-shell-block-to-vterm ()
          "Paste the command at point into a vterm and go there, without running it.
Targets a vterm already showing in this frame, else the most recently
used live vterm, else a fresh multi-vterm popup in this chat's
directory.  Press RET there to run."
          (interactive)
          (let* ((text (mr-x/agent-shell-command-at-point))
                 (dir default-directory)
                 (live (seq-filter (lambda (b)
                                     (with-current-buffer b
                                       (and (derived-mode-p 'vterm-mode)
                                            (get-buffer-process b))))
                                   (buffer-list)))
                 (buf (or (seq-find (lambda (b) (get-buffer-window b)) live)
                          (car live))))
            (when (and (fboundp 'evil-visual-state-p) (evil-visual-state-p))
              (evil-exit-visual-state))
            (if buf
                (pop-to-buffer buf)
              (let ((default-directory dir))
                (mr-x/vterm-popup))
              (setq buf (current-buffer)))
            (with-current-buffer buf
              (vterm-send-string text t))
            (when (fboundp 'evil-insert-state)
              (evil-insert-state))
            (message "Pasted %d line(s), RET to run"
                     (length (split-string text "\n")))))

      ;; Global CMD+backspace - kill to beginning of line
      (defun mr-x/kill-to-line-beginning ()
        "Kill from point to beginning of line."
        (interactive)
        (kill-line 0))

      (global-set-key (kbd "s-<backspace>") #'mr-x/kill-to-line-beginning)

        ;; TODO: Fix buffer rename - causes "Wrong type argument: stringp, nil" error
        ;; Remove "Agent" from buffer name: "Claude Agent @ dir" -> "Claude @ dir"
        ;; Runs after shell-maker--initialize so markers are set up
        ;; (defun mr-x/agent-shell-rename-buffer (&rest _)
        ;;   "Remove Agent from agent-shell buffer names."
        ;;   (when (and (derived-mode-p 'agent-shell-mode)
        ;;              (string-match "\\(.*\\) Agent @ \\(.*\\)" (buffer-name)))
        ;;     (let* ((base-name (format "*%s @ %s*"
        ;;                               (match-string 1 (buffer-name))
        ;;                               (match-string 2 (buffer-name))))
        ;;            ;; rename-buffer returns actual name (includes <N> suffix if needed)
        ;;            (actual-name (rename-buffer base-name t)))
        ;;       ;; Use actual-name so shell-maker can find the buffer
        ;;       (setq-local shell-maker--buffer-name-override actual-name))))
        ;; (advice-add 'shell-maker--initialize :after #'mr-x/agent-shell-rename-buffer)

        ;; Use text header style - shows initialization status
        ;; (nil header + nil modeline = no feedback when session is initializing = errors)
        (setq agent-shell-header-style 'text)
        (setq agent-shell-show-welcome-message nil)
        
        ;; Enable @ and / completion (file paths and slash commands)
        (setq agent-shell-file-completion-enabled t)
        
        ;; Disable modeline info (header is enough for init feedback)
        (defun agent-shell--mode-line-format () nil)

        ;; Enable syntax highlighting in code blocks
        (setq agent-shell-highlight-blocks t)
        
        ;; agent-shell renders markdown with the in-place renderer
        ;; (agent-shell-markdown-replace-markup, text properties); the old
        ;; markdown-overlays renderer is deprecated upstream, so all
        ;; customizations live on agent-shell-markdown now.
        (with-eval-after-load 'agent-shell-markdown
          ;; Images: compact previews at 75% width, capped at 320px tall
          ;; by mr-x-image-lightbox.  RET/click opens
          ;; a lightbox instead of visiting the file in another window.
          ;; `q' or Escape closes it, restores the layout and kills the
          ;; buffer.  See lisp/mr-x-image-lightbox.el.
          (require 'mr-x-image-lightbox)
          (setq agent-shell-markdown-image-max-width 0.75)
          (setq mr-x-image-lightbox-fallback-function
                #'agent-shell-markdown-open-file)
          (setq agent-shell-markdown-open-file-function
                #'mr-x/image-lightbox-open-file)

          ;; Map fenced-block languages to tree-sitter modes
          ;; Emacs 30 ships tree-sitter-only modes for much of what the
          ;; agents write — there is no `go-mode', `bash-mode', `yaml-mode'
          ;; etc., and an unresolved language renders as flat, uncoloured
          ;; text.  Every entry below has its grammar installed.
          ;; (No rust: rust-ts-mode exists but the grammar isn't built.)
          (dolist (mapping '(("typescript" . "typescript-ts")
                             ("ts" . "typescript-ts")
                             ("tsx" . "tsx-ts")
                             ("javascript" . "js-ts")
                             ("js" . "js-ts")
                             ("go" . "go-ts")
                             ("golang" . "go-ts")
                             ("yaml" . "yaml-ts")
                             ("yml" . "yaml-ts")
                             ("toml" . "toml-ts")
                             ("json" . "json-ts")
                             ("dockerfile" . "dockerfile-ts")
                             ("kotlin" . "kotlin-ts")
                             ("kt" . "kotlin-ts")
                             ("python" . "python-ts")
                             ("py" . "python-ts")
                             ("jsx" . "js-ts")
                             ("c" . "c-ts")
                             ("css" . "css-ts")
                             ("java" . "java-ts")
                             ("lua" . "lua-ts")
                             ;; no bash-mode exists, so ```bash blocks
                             ;; render plain without an alias
                             ("bash" . "bash-ts")
                             ("sh" . "bash-ts")
                             ("shell" . "bash-ts")
                             ("zsh" . "bash-ts")))
            (add-to-list 'agent-shell-markdown-language-mapping mapping))

          ;; Rainbow parens in fenced blocks: upstream fontifies with
          ;; delay-mode-hooks, so rainbow-delimiters (hooked on prog-mode)
          ;; never activates in the fontification buffer — enable it
          ;; explicitly before font-lock runs.
          (defun mr-x/agent-shell-highlight-code-rainbow (code lang)
            "Like `agent-shell-markdown--highlight-code' plus rainbow-delimiters."
            (if-let* ((mode (agent-shell-markdown--resolve-lang-mode lang))
                      ((fboundp mode)))
                (with-temp-buffer
                  (insert code)
                  (let ((inhibit-message t)
                        (delay-mode-hooks t))
                    (funcall mode)
                    (when (fboundp 'rainbow-delimiters-mode)
                      (rainbow-delimiters-mode 1))
                    (font-lock-ensure))
                  (buffer-string))
              code))
          (advice-add 'agent-shell-markdown--highlight-code
                      :override #'mr-x/agent-shell-highlight-code-rainbow)

          ;; Code block labels: nerd-icon + dim language name instead of
          ;; upstream's "LANG ⧉", quiet hover instead of the theme's yellow
          ;; `highlight' flash, and no "Press RET to copy" echo-area sensor.
          ;; RET/mouse-1 on the label still copies the block (keymap kept).
          (defface mr-x/agent-shell-label-hover
            '((t :background "#2b2a2a"))
            "Hover highlight for agent-shell code block labels.")

          (defvar mr-x/agent-shell-lang-file-alist
            '(("elisp" . "a.el") ("emacs-lisp" . "a.el")
              ("typescript" . "a.ts") ("tsx" . "a.tsx")
              ("javascript" . "a.js") ("js" . "a.js")
              ("python" . "a.py") ("sh" . "a.sh") ("bash" . "a.sh")
              ("zsh" . "a.sh") ("shell" . "a.sh")
              ("json" . "a.json") ("yaml" . "a.yml") ("toml" . "a.toml")
              ("html" . "a.html") ("css" . "a.css") ("sql" . "a.sql")
              ("rust" . "a.rs") ("go" . "a.go") ("c" . "a.c")
              ("cpp" . "a.cpp") ("c++" . "a.cpp") ("java" . "a.java")
              ("ruby" . "a.rb") ("swift" . "a.swift") ("lua" . "a.lua")
              ("markdown" . "a.md") ("md" . "a.md") ("org" . "a.org")
              ("diff" . "a.diff") ("patch" . "a.diff"))
            "Fenced-block language → pseudo-filename for `nerd-icons-icon-for-file'.")

          (defun mr-x/agent-shell-code-block-icon (lang)
            "Brand-colored nerd icon for fenced-block language LANG."
            (if (require 'nerd-icons nil t)
                (nerd-icons-icon-for-file
                 (or (assoc-default (downcase lang) mr-x/agent-shell-lang-file-alist)
                     (format "a.%s" (downcase lang))))
              ""))

          (defun mr-x/agent-shell-restyle-code-labels (&rest _)
            "Swap freshly rendered \"LANG ⧉\" labels for icon + dim name.
Runs as :after advice on `agent-shell-markdown-replace-markup', so it
only sees the narrowed span just rendered.  Idempotent: restyled labels
no longer carry the upstream label face, so they never match twice."
            (let ((inhibit-read-only t)
                  (pos (point-min)))
              (while (< pos (point-max))
                (let ((next (or (next-single-property-change pos 'face) (point-max))))
                  (when (eq (get-text-property pos 'face)
                            'agent-shell-markdown-source-block-language)
                    (let* ((lang (string-trim
                                  (string-replace
                                   "⧉" "" (buffer-substring-no-properties pos next))))
                           (mermaid-source
                            (when (string-equal (downcase lang) "mermaid")
                              (when-let* ((body-start
                                           (text-property-any
                                            next (point-max)
                                            'agent-shell-markdown-source-block-body t))
                                          (body-end
                                           (next-single-property-change
                                            body-start
                                            'agent-shell-markdown-source-block-body
                                            nil (point-max))))
                                (buffer-substring-no-properties
                                 body-start body-end))))
                           (props (text-properties-at pos))
                           (new (concat
                                 (mr-x/agent-shell-code-block-icon lang) " "
                                 (propertize lang 'face '(:foreground "#a89984" :slant italic))
                                 "  " (propertize "⧉" 'face '(:foreground "#665c54")))))
                      (delete-region pos next)
                      (save-excursion (goto-char pos) (insert new))
                      (setq next (+ pos (length new)))
                      ;; Carry every original text property except the visual
                      ;; ones re-set below (`face' is per-segment in `new';
                      ;; mouse-face/cursor-sensor are intentionally quieted).
                      ;; This keeps agent-shell-ui-section ('body), read-only
                      ;; and front-sticky intact so the fragment body's property
                      ;; run stays contiguous.  Carrying only a hand-picked
                      ;; subset severed that run at the label, so a later
                      ;; collapse couldn't hide past it and the source block
                      ;; stayed visible after an expand/collapse cycle.
                      (cl-loop for (p v) on props by #'cddr
                               unless (memq p '(face mouse-face cursor-sensor-functions))
                               do (put-text-property pos next p v))
                      (when mermaid-source
                        (put-text-property
                         pos next 'mr-x/agent-shell-mermaid-source mermaid-source))
                      (put-text-property pos next 'mouse-face 'mr-x/agent-shell-label-hover)
                      ;; blend the label into the block panel: append the
                      ;; panel face so icon/name colors win but its bg and
                      ;; :extend fill the label line like upstream's did
                      (add-face-text-property pos next 'agent-shell-markdown-source-block t)
                      (when (fboundp 'agent-shell-markdown--mirror-face-to-font-lock-face)
                        (agent-shell-markdown--mirror-face-to-font-lock-face pos next))))
                  (setq pos next)))))
          (advice-add 'agent-shell-markdown-replace-markup :after
                      #'mr-x/agent-shell-restyle-code-labels)

          ;; Lists: one solid background panel over the whole list block
          ;; (like the source-block panel) + yellow markers, so numbered
          ;; steps are findable at a glance.  Runs over the narrowed
          ;; just-rendered span; a guard property at block start records
          ;; the styled block length so streaming re-runs only re-touch
          ;; blocks that grew.
          ;; panel inherits the real code-panel face (which the theme
          ;; section darkens to #1a1d1e over its org-block default) so
          ;; lists and code blocks share one background for real
          (defface mr-x/agent-shell-list-item
            '((t :inherit agent-shell-markdown-source-block :extend t))
            "Background panel for markdown list blocks in agent-shell.")

          (defface mr-x/agent-shell-list-marker
            '((t :inherit agent-shell-markdown-source-block
                 :foreground "#fabd2f" :weight bold))
            "Yellow marker (1. / -) for markdown list items in agent-shell.")

          (defun mr-x/agent-shell--header-pos-p (pos)
            "Non-nil when POS carries a rendered markdown header face.
The renderer strips the ## markup, so a numbered header line starts
with a bare \"1. \" and would otherwise match the list-item regex."
            (let ((face (get-text-property pos 'face)))
              (seq-some (lambda (f)
                          (memq f '(agent-shell-markdown-header-1
                                    agent-shell-markdown-header-2
                                    agent-shell-markdown-header-3
                                    agent-shell-markdown-header-4
                                    agent-shell-markdown-header-5
                                    agent-shell-markdown-header-6)))
                        (if (listp face) face (list face)))))

          (defun mr-x/agent-shell-tint-list-items (&rest _)
            "Panel-tint list blocks rendered by `agent-shell-markdown-replace-markup'."
            (let ((inhibit-read-only t)
                  (item-re "^[ \t]*\\(?:[0-9]+[.)]\\|[-*+]\\)[ \t]"))
              (save-excursion
                (goto-char (point-min))
                (while (re-search-forward item-re nil t)
                  (let ((blk-beg (match-beginning 0))
                        (markers (list (cons (match-beginning 0) (match-end 0))))
                        (blk-end (line-end-position)))
                    (if (or (get-text-property blk-beg 'agent-shell-markdown-frozen)
                            (mr-x/agent-shell--header-pos-p blk-beg))
                        (goto-char blk-end)
                      ;; walk to the end of the contiguous list block,
                      ;; swallowing blank lines between items
                      (goto-char blk-end)
                      (let ((continue t))
                        (while (and continue (< (point) (point-max)))
                          (forward-line 1)
                          (cond
                           ((and (looking-at item-re)
                                 (not (mr-x/agent-shell--header-pos-p (match-beginning 0))))
                            (push (cons (match-beginning 0) (match-end 0)) markers)
                            (goto-char (line-end-position))
                            (setq blk-end (point)))
                           ((and (looking-at "[ \t]*$")
                                 (save-excursion
                                   (forward-line 1)
                                   (looking-at item-re))))
                           (t (setq continue nil)))))
                      ;; include the final newline so :extend paints it
                      (setq blk-end (min (1+ blk-end) (point-max)))
                      (let ((styled (get-text-property blk-beg 'mr-x/list-item-styled)))
                        (unless (eql styled (- blk-end blk-beg))
                          ;; panel appended so bold/inline-code keep their
                          ;; colors; markers prepended so yellow wins
                          (add-face-text-property blk-beg blk-end 'mr-x/agent-shell-list-item t)
                          (dolist (m markers)
                            (add-face-text-property (car m) (cdr m) 'mr-x/agent-shell-list-marker))
                          (put-text-property blk-beg (1+ blk-beg) 'mr-x/list-item-styled (- blk-end blk-beg))
                          (when (fboundp 'agent-shell-markdown--mirror-face-to-font-lock-face)
                            (agent-shell-markdown--mirror-face-to-font-lock-face blk-beg blk-end))))
                      (goto-char blk-end)))))))
          (advice-add 'agent-shell-markdown-replace-markup :after
                      #'mr-x/agent-shell-tint-list-items))

        ;; ADHD-skill response vocabulary — the i-have-adhd skill (plus the
        ;; contract in ~/.claude/CLAUDE.md) makes the model open certain
        ;; lines with fixed prefixes.  Style just the prefix so the eye can
        ;; jump straight to the action line.
        ;;
        ;; STYLING API (shared with the phone, acp-mobile index.html):
        ;; `mr-x/agent-shell-cues' is the one table of cue prefixes.  Each
        ;; cue carries a STYLE symbol; each style is one face here and one
        ;; `--cue-<style>-fg/bg' CSS variable pair on the phone.  Add a cue
        ;; or change a color here first, then mirror it in AGENT_CUES /
        ;; :root of index.html.  The phone keeps a separate, empty-by-
        ;; default override block so it can diverge without touching the
        ;; shared defaults.
        ;;
        ;; `cue': gruvbox bright red on a 15% red tint of the #101112 chat
        ;; bg — picked from a sandbox swatch pass (2026-09-02).  Deliberately
        ;; not the inline-code gray (#3c3836) so cues never read as code
        ;; spans, and not orange so they never read as headings/markers.
        ;; `aside': gruvbox blue, same 15%-tint recipe — Separately: is a
        ;; deferred tangent, not an alert, so it must not shout like Next:.
        (defface mr-x/agent-shell-cue-face
          '((t :foreground "#fb4934" :background "#331917" :weight bold))
          "Face for action cue prefixes (Next:, Cause:, Fix:, Step N of M done:).")

        (defface mr-x/agent-shell-cue-aside-face
          '((t :foreground "#83a598" :background "#212726" :weight bold))
          "Face for the deferred-tangent cue prefix (Separately:).")

        (defvar mr-x/agent-shell-cue-styles
          '((cue   . mr-x/agent-shell-cue-face)
            (aside . mr-x/agent-shell-cue-aside-face))
          "Cue style name -> face.  Phone mirror: --cue-<style>-fg/bg.")

        (defvar mr-x/agent-shell-cues
          '((next       "Next:"                       line   cue)
            (separately "Separately:"                 line   aside)
            (step       "Step [0-9]+ of [0-9]+ done:" line   cue)
            (cause      "Cause:"                      inline cue)
            (fix        "Fix:"                        inline cue))
          "ADHD-skill cue prefixes: (NAME REGEXP POSITION STYLE).
POSITION `line' matches at line start, optionally after a list bullet or
number.  `inline' also matches after a sentence end, because the skill
puts Cause:/Fix: on one line.  STYLE keys `mr-x/agent-shell-cue-styles'.")

        (defun mr-x/agent-shell-cue-build-keywords ()
          "Build font-lock keywords from `mr-x/agent-shell-cues'."
          (mapcar (lambda (cue)
                    (pcase-let ((`(,_name ,re ,position ,style) cue))
                      (list (concat (if (eq position 'inline)
                                        "\\(?:^\\s-*\\|\\. \\)"
                                      "^\\s-*\\(?:[-*] \\|[0-9]+\\. \\)?")
                                    "\\(" re "\\)")
                            1 `(quote ,(alist-get style mr-x/agent-shell-cue-styles)) t)))
                  mr-x/agent-shell-cues))

        (defvar mr-x/agent-shell-cue-keywords nil
          "Font-lock keywords currently installed by `mr-x/agent-shell-cue-setup'.")

        (defun mr-x/agent-shell-cue-setup ()
          "Install (or refresh) cue-prefix font-lock in agent-shell buffers.
Idempotent: removes the previously installed keywords before adding the
freshly built ones, so re-running after editing the table never stacks.
Patches live buffers too, since mode-level keywords only reach new ones."
          (let ((old mr-x/agent-shell-cue-keywords)
                (new (mr-x/agent-shell-cue-build-keywords)))
            (font-lock-remove-keywords 'agent-shell-mode old)
            (font-lock-add-keywords 'agent-shell-mode new)
            (dolist (buf (buffer-list))
              (with-current-buffer buf
                (when (derived-mode-p 'agent-shell-mode)
                  (font-lock-remove-keywords nil old)
                  (font-lock-add-keywords nil new)
                  (font-lock-flush))))
            (setq mr-x/agent-shell-cue-keywords new)))
        (mr-x/agent-shell-cue-setup)

        ;; Grilling rounds (the grill-me skill): the model writes plain
        ;; `Q1 ·' and `Rec:' markers; lisp/mr-x-grill-icons.el draws scaled
        ;; Nerd Font icons over them, and leaves them plain where the glyph
        ;; is missing.  Not mirrored on the phone, which shows the markers.
        (when (require 'mr-x-grill-icons nil t)
          (mr-x/grill-icons-setup))

        ;; Custom icons
        (setq agent-shell-permission-icon "\uf259")
        (setq agent-shell-thought-process-icon "\uf29d")
        (setq agent-shell-prefer-session-resume nil)

        ;; Fix keybindings in agent-shell diff view (evil-mode conflicts)
        ;; The diff view uses buttons - we need to make sure evil doesn't intercept keys
        (defun mr-x/agent-shell-diff-mode-setup ()
          "Setup keybindings for agent-shell diff buffers.
    Uses evil normal state for full vim navigation (j/k/C-d/C-u/visual mode)
    with diff actions bound as evil local keys."
          (when (string-match-p "\\*agent-shell.*diff\\*" (buffer-name))
            (evil-normal-state)
            ;; Diff navigation and actions in normal state
            (evil-local-set-key 'normal (kbd "n") #'diff-hunk-next)
            (evil-local-set-key 'normal (kbd "p") #'diff-hunk-prev)
            (evil-local-set-key 'normal (kbd "q") #'kill-current-buffer)))
        (add-hook 'diff-mode-hook #'mr-x/agent-shell-diff-mode-setup)

        (defun mr-x/agent-shell-send-region-no-switch ()
          "Send region to agent-shell without switching windows."
          (interactive)
          (let ((shell-buffer (agent-shell--shell-buffer)))
            (agent-shell-insert
             :text (agent-shell--get-region-context
                    :deactivate t
                    :agent-cwd (with-current-buffer shell-buffer
                                 (agent-shell-cwd)))
             :shell-buffer shell-buffer
             :no-focus t)))

        (defun mr-x/agent-panel-spawn-test-env ()
          "Spawn test agent-shell buffers for picker testing.
Resolves agent config once, then spawns shells staggered 3s apart."
          (interactive)
          (let ((config (or (agent-shell--resolve-preferred-config)
                            (agent-shell-select-config :prompt "Agent for test shells: ")
                            (error "No agent config")))
                (dirs '("~/.dotfiles/" "~/roaming/" "~/roaming/projects/major-pane/")))
            (cl-loop for dir in dirs
                     for delay from 0 by 3
                     do (run-at-time delay nil
                          (lambda (d c)
                            (let ((default-directory (expand-file-name d)))
                              (agent-shell--start :config c :no-focus t :new-session t)))
                          dir config))
            (message "Spawning %d test shells (3s apart)..." (length dirs))))

        ;; DEPRECATED: Replaced by upstream agent-shell-yank-dwim in v0.42.1
        ;; Kept as reference — remove once upstream is confirmed working
        ;; (defun mr-x/agent-shell-send-clipboard ()
        ;;   "Send clipboard contents to agent-shell (text or image)."
        ;;   (interactive)
        ;;   (let* ((screenshots-dir (expand-file-name ".agent-shell/screenshots"
        ;;                                             (agent-shell-cwd)))
        ;;          (screenshot-path (expand-file-name
        ;;                            (format-time-string "clipboard-%Y%m%d-%H%M%S.png")
        ;;                            screenshots-dir)))
        ;;     (make-directory screenshots-dir t)
        ;;     (if (and (executable-find "pngpaste")
        ;;              (zerop (call-process "pngpaste" nil nil nil screenshot-path)))
        ;;         (agent-shell-insert
        ;;          :text (agent-shell--processed-files :files (list screenshot-path)))
        ;;       (let ((clipboard (gui-get-selection 'CLIPBOARD)))
        ;;         (if (and clipboard (not (string-empty-p clipboard)))
        ;;             (agent-shell-insert :text clipboard)
        ;;           (user-error "Clipboard is empty (no image or text)"))))))

        (defun mr-x/agent-shell-toggle ()
          "Toggle agent shell display (fixed to find project shells)."
          (interactive)
          (let ((shell-buffer (cond
                               (agent-shell-prefer-viewport-interaction
                                (agent-shell-viewport--buffer))
                               ((derived-mode-p 'agent-shell-mode)
                                (current-buffer))
                               ((or (derived-mode-p 'agent-shell-viewport-view-mode)
                                    (derived-mode-p 'agent-shell-viewport-edit-mode))
                                (agent-shell--current-shell))
                               (t (seq-first (agent-shell-project-buffers))))))
            (unless shell-buffer
              (user-error "No agent shell buffers available for current project"))
            (if-let* ((window (get-buffer-window shell-buffer)))
                (if (and (> (count-windows) 1)
                         (not (bound-and-true-p transient--prefix)))
                    (delete-window window)
                  (switch-to-prev-buffer))
              (agent-shell--display-buffer shell-buffer))))

        (defun mr-x/agent-shell-detach-to-ghostty ()
          "Resume the current Claude conversation in a new Ghostty window.
Runs `claude --resume <session-id>' in the shell's project directory, so
the same transcript continues outside Emacs.  Use it before anything that
restarts the daemon.  Send turns from one side at a time: the terminal and
agent-shell writing to one transcript together corrupts it."
          (interactive)
          (let* ((shell (or (and (derived-mode-p 'agent-shell-mode) (current-buffer))
                            (ignore-errors (agent-shell--current-shell))
                            (user-error "Not in an agent shell")))
                 (id (map-nested-elt (buffer-local-value 'agent-shell--state shell)
                                     '(:session :id)))
                 (cwd (with-current-buffer shell
                        (directory-file-name
                         (file-truename (agent-shell--resolve-path (agent-shell-cwd))))))
                 ;; Claude names its project dir after the resolved cwd with every
                 ;; non-alphanumeric character turned into "-".
                 (transcript (expand-file-name
                              (concat (replace-regexp-in-string "[^[:alnum:]]" "-" cwd)
                                      "/" (or id "") ".jsonl")
                              "~/.claude/projects/"))
                 (claude (executable-find "claude")))
            (unless id (user-error "Shell has no live session yet"))
            (unless claude (user-error "claude is not on exec-path"))
            (unless (file-exists-p transcript)
              (user-error "%s has no Claude transcript (%s); only Claude chats can detach"
                          (buffer-name shell) (abbreviate-file-name transcript)))
            (call-process "open" nil 0 nil "-na" "Ghostty.app" "--args"
                          (concat "--working-directory=" cwd)
                          "--wait-after-command=true"
                          "-e" "/bin/zsh" "-lc"
                          (format "exec %s --resume %s"
                                  (shell-quote-argument claude) (shell-quote-argument id)))
            (message "Resuming %s in Ghostty; send turns from one side at a time"
                     (substring id 0 8))))

        (defun mr-x/agent-shell-test-prompt ()
          "Send a random test prompt to exercise agent-shell functionality."
          (interactive)
          (mr-x/focus-ai-window)
          (goto-char (point-max))
          (insert "I am testing the functionality of agent-shell and the Emacs application. Modify random code files in this project - the actual code changes don't matter, just make some edits to test the tool calling flow.")
          (shell-maker-submit))

        ;; ============================================
        ;; Bash Command Watcher
        ;; ============================================

        (defvar mr-x/bash-watcher-buffer "*Bash Watcher*"
          "Buffer name for watching Bash commands.")

        (defun mr-x/bash-watcher-log (type &rest args)
          "Log to bash watcher buffer. TYPE is 'command, 'output, or 'separator."
          (let ((buf (get-buffer-create mr-x/bash-watcher-buffer)))
            (with-current-buffer buf
              (goto-char (point-max))
              (let ((inhibit-read-only t))
                (pcase type
                  ('command
                   (insert (propertize (format "\n[%s] " (format-time-string "%H:%M:%S"))
                                       'face 'font-lock-comment-face))
                   (insert (propertize "$ " 'face 'font-lock-keyword-face))
                   (insert (propertize (car args) 'face 'font-lock-string-face))
                   (insert "\n"))
                  ('output
                   (insert (car args))
                   (unless (string-suffix-p "\n" (car args))
                     (insert "\n")))
                  ('separator
                   (insert (propertize (make-string 60 ?─) 'face 'font-lock-comment-face))
                   (insert "\n"))))
              (unless (derived-mode-p 'special-mode)
                (special-mode)))))

        (defun mr-x/bash-watcher-toggle ()
          "Toggle the Bash watcher buffer."
          (interactive)
          (if-let* ((win (get-buffer-window mr-x/bash-watcher-buffer)))
              (delete-window win)
            (display-buffer (get-buffer-create mr-x/bash-watcher-buffer)
                            '((display-buffer-in-side-window)
                              (side . bottom)
                              (window-height . 0.3)))))

        ;; ============================================
        ;; Custom Permission System (v0.42.1+ hook-based)
        ;; Uses agent-shell-permission-responder-function to stash
        ;; the respond callback, then SPC c 1/2/3 calls it directly.
        ;; Supports stacked permissions via a queue.
        ;; ============================================

        (defvar mr-x/pending-permissions-queue nil
          "Queue of pending permissions, most recent first.
    Each entry is a plist with :respond, :options, :tool-call, :buffer, :tool-call-id.")

        ;; Legacy aliases for backward compat with context-sensitive keys
        (defvar mr-x/pending-permission nil)
        (defvar mr-x/pending-permissions nil)

        (defun mr-x/pending-permissions-update-legacy ()
          "Sync legacy variables from queue head."
          (if mr-x/pending-permissions-queue
              (let ((head (car mr-x/pending-permissions-queue)))
                (setq mr-x/pending-permission head)
                (setq mr-x/pending-permissions
                      (list (cons (plist-get head :tool-call-id)
                                  (list :buffer (plist-get head :buffer)
                                        :state nil :request nil)))))
            (setq mr-x/pending-permission nil)
            (setq mr-x/pending-permissions nil)))

        (defun mr-x/pending-permissions-remove (tool-call-id)
          "Remove the permission with TOOL-CALL-ID from the queue."
          (setq mr-x/pending-permissions-queue
                (cl-remove-if (lambda (p) (equal (plist-get p :tool-call-id) tool-call-id))
                              mr-x/pending-permissions-queue))
          (mr-x/pending-permissions-update-legacy))

        (setq agent-shell-permission-responder-function
              (lambda (permission)
                ;; Stash the respond function and options for SPC c 1/2/3
                (let* ((tool-call (map-elt permission :tool-call))
                       (tool-call-id (map-elt tool-call :tool-call-id))
                       (has-diff (map-elt tool-call :diff))
                       (shell-buf (or (and (derived-mode-p 'agent-shell-mode) (current-buffer))
                                      (seq-first (agent-shell-project-buffers)))))
                  ;; Push onto queue (most recent first).  NOTE: upstream
                  ;; reshaped the tool-call alist — it no longer carries
                  ;; :tool-call-id (stays nil, kept for legacy sync); the
                  ;; stable key is :permission-request-id, which
                  ;; agent-shell--send-permission-response also receives
                  ;; as :request-id.
                  (push (list :respond (map-elt permission :respond)
                              :options (map-elt permission :options)
                              :tool-call tool-call
                              :tool-call-id tool-call-id
                              :perm-id (map-elt tool-call :permission-request-id)
                              :buffer shell-buf)
                        mr-x/pending-permissions-queue)
                  (mr-x/pending-permissions-update-legacy)
                  (message "Permission: %s [1=allow 2=deny 3=always%s]%s"
                           (map-elt tool-call :title)
                           (if has-diff " 0=view" "")
                           (if (> (length mr-x/pending-permissions-queue) 1)
                               (format " (%d queued)" (length mr-x/pending-permissions-queue))
                             "")))
                ;; Return nil so the button UI still renders as fallback
                nil))

        ;; Auto-remove from queue when the rig answers (any UI path).
        ;; Matching on :request-id (= our :perm-id) — the tool-call-id
        ;; based removal silently matched nothing after upstream dropped
        ;; :tool-call-id from the tool-call alist, leaking every entry.
        (advice-add 'agent-shell--send-permission-response :after
                    (lambda (&rest args)
                      (when-let ((perm-id (plist-get args :request-id)))
                        (setq mr-x/pending-permissions-queue
                              (cl-remove-if
                               (lambda (p) (equal (plist-get p :perm-id) perm-id))
                               mr-x/pending-permissions-queue))
                        (mr-x/pending-permissions-update-legacy))))

        ;; A permission answered from ANOTHER client (the phone — acp-mobile
        ;; broadcasts request_permission to every frontend, first answer
        ;; wins) never passes through agent-shell--send-permission-response
        ;; here, so its queue entry would rot forever.  The agent always
        ;; follows a resolved permission with a tool_call_update — treat any
        ;; post-pending status as resolution: match by perm-id when the
        ;; state still maps the tool call to one, and sweep id-less entries
        ;; for the same buffer (claude asks one permission at a time).
        (defun mr-x/pending-permissions--on-update (&rest args)
          "Drop queue entries whose tool call progressed (answered elsewhere)."
          (when mr-x/pending-permissions-queue
            (let* ((update (map-nested-elt (plist-get args :acp-notification)
                                           '(params update)))
                   (state (plist-get args :state)))
              (when (and (member (map-elt update 'sessionUpdate)
                                 '("tool_call" "tool_call_update"))
                         (member (map-elt update 'status)
                                 '("in_progress" "completed" "failed")))
                (let* ((tcid (map-elt update 'toolCallId))
                       (perm-id (and tcid (map-nested-elt
                                           state
                                           (list :tool-calls tcid
                                                 :permission-request-id))))
                       (buf (map-elt state :buffer)))
                  (setq mr-x/pending-permissions-queue
                        (cl-remove-if
                         (lambda (p)
                           (or (and perm-id
                                    (equal (plist-get p :perm-id) perm-id))
                               (and (null (plist-get p :perm-id))
                                    (eq (plist-get p :buffer) buf))))
                         mr-x/pending-permissions-queue))
                  (mr-x/pending-permissions-update-legacy))))))
        (advice-add 'agent-shell--on-notification :before
                    #'mr-x/pending-permissions--on-update)

        (defun mr-x/respond-to-permission (kind)
          "Respond to the most recent pending permission with KIND.
    KIND should be \"allow_once\", \"reject_once\", or \"allow_always\"."
          (unless mr-x/pending-permissions-queue
            (user-error "No pending permission request"))
          (let* ((pending (car mr-x/pending-permissions-queue))
                 (respond-fn (plist-get pending :respond))
                 (options (plist-get pending :options))
                 (option (seq-find (lambda (o) (equal (map-elt o :kind) kind))
                                   options))
                 (option-id (map-elt option :option-id)))
            (unless option
              (user-error "No '%s' option available" kind))
            (condition-case err
                (funcall respond-fn option-id)
              (error
               ;; Remove stale permission and report
               (mr-x/pending-permissions-remove (plist-get pending :tool-call-id))
               (user-error "Permission response failed (process may have exited): %s"
                           (error-message-string err))))
            ;; Queue cleanup happens via the advice on agent-shell--send-permission-response
            (let ((remaining (length mr-x/pending-permissions-queue)))
              (message "Permission %s%s"
                       (pcase kind
                         ("allow_once" "allowed")
                         ("reject_once" "denied")
                         ("allow_always" "always allowed"))
                       (if (> remaining 0)
                           (format " (%d remaining)" remaining)
                         "")))))

        (defun mr-x/agent-shell-allow ()
          "Allow the current permission request."
          (interactive)
          (mr-x/respond-to-permission "allow_once"))

        (defun mr-x/agent-shell-deny ()
          "Deny the current permission request."
          (interactive)
          (mr-x/respond-to-permission "reject_once"))

        (defun mr-x/agent-shell-allow-always ()
          "Allow always the current permission request."
          (interactive)
          (mr-x/respond-to-permission "allow_always"))

        (defun mr-x/fontify-diff-with-language (mode-fn)
          "Apply MODE-FN syntax highlighting to diff hunks in current buffer.
    Highlights the actual code content, not just +/- markers."
          (save-excursion
            (goto-char (point-min))
            (let ((inhibit-read-only t))
              (while (not (eobp))
                (let ((line-start (point))
                      (line-end (line-end-position)))
                  ;; Only process +/- lines (actual code changes)
                  (when (and (< line-start line-end)
                             (memq (char-after line-start) '(?+ ?-)))
                    (let* ((code-start (1+ line-start))  ; skip the +/- marker
                           (code-text (buffer-substring-no-properties code-start line-end))
                           (fontified-text (with-temp-buffer
                                             (insert code-text)
                                             (funcall mode-fn)
                                             (font-lock-ensure)
                                             (buffer-string))))
                      ;; Apply the fontified properties to the original
                      (when (> (length fontified-text) 0)
                        (let ((pos 0))
                          (while (< pos (length fontified-text))
                            (let ((face (get-text-property pos 'face fontified-text)))
                              (when face
                                (add-face-text-property 
                                 (+ code-start pos) 
                                 (+ code-start pos 1)
                                 face t)))
                            (setq pos (1+ pos))))))))
                (forward-line 1)))))

        (defun mr-x/agent-shell-view-diff ()
          "View the diff for the current pending permission with syntax highlighting."
          (interactive)
          (if-let* ((pending (car mr-x/pending-permissions-queue))
                    (tool-call (plist-get pending :tool-call))
                    (diff (map-elt tool-call :diff))
                    (shell-buf (plist-get pending :buffer)))
              (let* ((filename (map-elt diff :file))
                     (mode-fn (assoc-default filename auto-mode-alist 'string-match)))
                (agent-shell-diff
                 :old (map-elt diff :old)
                 :new (map-elt diff :new)
                 :file filename
                 :title (file-name-nondirectory filename))
                ;; Apply language-specific syntax highlighting to diff content
                (with-current-buffer "*agent-shell-diff*"
                  (when (and mode-fn (fboundp mode-fn))
                    (mr-x/fontify-diff-with-language mode-fn)))
                ;; Re-add our keybindings since we called agent-shell-diff without them
                (with-current-buffer "*agent-shell-diff*"
                  (let ((map (make-sparse-keymap)))
                    (set-keymap-parent map (current-local-map))
                    (define-key map (kbd "n") 'diff-hunk-next)
                    (define-key map (kbd "p") 'diff-hunk-prev)
                    (define-key map (kbd "y") (lambda ()
                                                (interactive)
                                                (kill-current-buffer)
                                                (mr-x/agent-shell-allow)
                                                (when (buffer-live-p shell-buf)
                                                  (pop-to-buffer shell-buf))))
                    (define-key map (kbd "!") (lambda ()
                                                (interactive)
                                                (kill-current-buffer)
                                                (mr-x/agent-shell-allow-always)
                                                (when (buffer-live-p shell-buf)
                                                  (pop-to-buffer shell-buf))))
                    (define-key map (kbd "r") (lambda ()
                                                (interactive)
                                                (kill-current-buffer)
                                                (mr-x/agent-shell-deny)
                                                (when (buffer-live-p shell-buf)
                                                  (pop-to-buffer shell-buf))))
                    (define-key map (kbd "q") (lambda ()
                                                (interactive)
                                                ;; Disable on-exit to prevent "Accept changes?" prompt
                                                (setq agent-shell-on-exit nil)
                                                (kill-current-buffer)
                                                (when (buffer-live-p shell-buf)
                                                  (pop-to-buffer shell-buf))))
                    (use-local-map map))
                  (setq header-line-format
                        (concat "  "
                                (propertize (file-name-nondirectory filename) 'face 'mode-line-emphasis)
                                " "
                                (propertize "n" 'face 'help-key-binding) " next "
                                (propertize "p" 'face 'help-key-binding) " prev "
                                (propertize "y" 'face 'help-key-binding) " accept "
                                (propertize "!" 'face 'help-key-binding) " always "
                                (propertize "r" 'face 'help-key-binding) " reject "
                                (propertize "q" 'face 'help-key-binding) " exit"))))
            (message "No diff available for current permission")))


        ;; ── Cross-machine session handoff (MrX <-> MrX2) ────────────
        ;; Moved to shared/emacs/lisp/syzygy/syzygy-handoff.el (SPC c H =
        ;; syzygy-resume-handoff), required via the syzygy umbrella below.

        ;; Auto-close diff buffer when permission is accepted/rejected
        (advice-add 'agent-shell--send-permission-response :after
                    (lambda (&rest _)
                      (dolist (buf (buffer-list))
                        (when (string-match-p "\\*agent-shell.*diff\\*" (buffer-name buf))
                          ;; Disable on-exit before killing to prevent prompt
                          (with-current-buffer buf
                            (setq agent-shell-on-exit nil))
                          (kill-buffer buf)))))
        
        ;; Fix: Override keys in agent-shell diff buffers to exit cleanly and return to shell
        (defun mr-x/agent-shell-diff-clean-exit ()
          "Exit diff buffer cleanly and return to agent-shell."
          (interactive)
          (let ((shell-buf (when (car mr-x/pending-permissions-queue)
                             (plist-get (car mr-x/pending-permissions-queue) :buffer))))
            (setq agent-shell-on-exit nil)
            (kill-current-buffer)
            (when (and shell-buf (buffer-live-p shell-buf))
              (pop-to-buffer shell-buf))))
        
        ;; Apply clean exit and action keys to all agent-shell diff buffers
        (add-hook 'diff-mode-hook
                  (lambda ()
                    (when (string-match-p "\\*agent-shell.*diff\\*" (buffer-name))
                      (local-set-key (kbd "q") #'mr-x/agent-shell-diff-clean-exit)
                      (local-set-key (kbd "y") (lambda () (interactive)
                                                 (let ((shell-buf (when (car mr-x/pending-permissions-queue)
                                                                    (plist-get (car mr-x/pending-permissions-queue) :buffer))))
                                                   (setq agent-shell-on-exit nil)
                                                   (kill-current-buffer)
                                                   (mr-x/agent-shell-allow)
                                                   (when (and shell-buf (buffer-live-p shell-buf))
                                                     (pop-to-buffer shell-buf)))))
                      (local-set-key (kbd "!") (lambda () (interactive)
                                                 (let ((shell-buf (when (car mr-x/pending-permissions-queue)
                                                                    (plist-get (car mr-x/pending-permissions-queue) :buffer))))
                                                   (setq agent-shell-on-exit nil)
                                                   (kill-current-buffer)
                                                   (mr-x/agent-shell-allow-always)
                                                   (when (and shell-buf (buffer-live-p shell-buf))
                                                     (pop-to-buffer shell-buf)))))
                      (local-set-key (kbd "r") (lambda () (interactive)
                                                 (let ((shell-buf (when (car mr-x/pending-permissions-queue)
                                                                    (plist-get (car mr-x/pending-permissions-queue) :buffer))))
                                                   (setq agent-shell-on-exit nil)
                                                   (kill-current-buffer)
                                                   (mr-x/agent-shell-deny)
                                                   (when (and shell-buf (buffer-live-p shell-buf))
                                                     (pop-to-buffer shell-buf))))))))
        ;; Make codex-acp use the separately installed, up-to-date Codex CLI.
        (setq agent-shell-openai-codex-environment
              (agent-shell-make-environment-variables
               "CODEX_PATH" "/opt/homebrew/bin/codex"
               :inherit-env t))

        ;; Use existing Claude CLI login
        ;; Value must be the config-option *id* the agent advertises under
        ;; "Available models", NOT the underlying model string. Family
        ;; aliases track the newest model of that family; a pinned id such as
        ;; "claude-fable-5-1" stays on that version. Ids as of claude-agent-acp
        ;; 0.104.1 / Claude Code 2.1.322 (2026-11-20):
        ;;   fable        -> Fable 5.2 (1M context) · most capable  <-- this one
        ;;   default      -> whatever Claude Code resolves (was Fable 5.1)
        ;;   opus[1m]     -> Opus 5.5 (1M context)
        ;;   sonnet       -> Sonnet 5.5
        ;;   haiku        -> Haiku 5.5
        ;; (nil also works: the agent falls back to "default".)
        (setq agent-shell-anthropic-default-model-id "fable")
        ;; Long-lived token from `claude setup-token' (about one year), read
        ;; from Keychain at each session start. The `claude auth login'
        ;; session has a hard lifetime and dies with "reached its time limit
        ;; and cannot be renewed" (2026-12-15). Renew: `claude setup-token',
        ;; then pbpaste | tr -d '[:space:]' | secret --set claude-oauth-token.
        ;; Absolute path: the launchd daemon's PATH lacks /opt/homebrew/bin.
        (setq agent-shell-anthropic-authentication
              (agent-shell-anthropic-make-authentication
               :oauth (lambda ()
                        (let ((token (string-trim
                                      (car (or (ignore-errors
                                                 (process-lines "/opt/homebrew/bin/secret"
                                                                "claude-oauth-token"))
                                               '(""))))))
                          (if (string-empty-p token)
                              (user-error "No claude-oauth-token in Keychain; run `claude setup-token' and store it with `secret --set claude-oauth-token'")
                            token)))))
        ;; Resolve Claude Code at runtime: it self-updates and relocates itself
        ;; (npm -g shim -> native installer), so a hardcoded path eventually
        ;; dies as -32603 "native binary not found" when creating a session.
        ;; `executable-find' covers interactive frames; the fallback covers the
        ;; launchd daemon, whose PATH does not include ~/.local/bin.
        (setq agent-shell-anthropic-claude-environment
              (agent-shell-make-environment-variables
               "CLAUDE_CODE_EXECUTABLE" (or (executable-find "claude")
                                            (expand-file-name "~/.local/bin/claude"))
               :inherit-env t))
        ;; Chat mode is a cosmetic relabel Marcos declined on 2026-09-23.
        ;; The persistent prompt stays on at its upstream default.
        (setq agent-shell-chat-mode-enabled nil)
        ;; Launch the agent through acp-multiplex so this agent-shell session
        ;; becomes the multiplex PRIMARY: the proxy exposes a Unix socket that
        ;; acp-mobile discovers, letting the phone/Air attach to the same live
        ;; session over Tailscale (see ~/.dotfiles/docs/prd-remote-agent-access.md).
        ;; NOTE: use @agentclientprotocol/claude-agent-acp — the official
        ;; ACP package (continuation of the ACP spin-out from Zed).
        ;; Do NOT use @zed-industries/claude-agent-acp (0.23.x): it streams
        ;; agent_message_chunk out-of-turn after a cancel, desyncing C-c C-c
        ;; interrupts (empty prompt, then the PRIOR turn's reply lands next).
        ;; And NOT the ancient claude-code-acp (0.12.x) — it lacks session/list,
        ;; which agent-shell calls after every turn, spamming "Notices" errors.
        ;; See ~/shared/agent-shell-interrupt-bug.md for the full diagnosis.
        ;; Guarded so machines without the multiplex built (e.g. the Air)
        ;; fall back to agent-shell's default direct claude-agent-acp.
        (when (executable-find "acp-multiplex")
          (setq agent-shell-anthropic-claude-acp-command
                '("acp-multiplex" "claude-agent-acp")))

        ;; Codex through the same multiplex: the proxy is a provider-neutral
        ;; JSON-RPC tee (only touches spec-level ACP methods), so Codex
        ;; sessions get a socket and show up on the phone like Claude ones.
        (when (executable-find "acp-multiplex")
          (setq agent-shell-openai-codex-acp-command
                '("acp-multiplex" "codex-acp")))

        ;; OpenCode through the same multiplex so SYZYGY can discover it.
        ;; Keep the installer's absolute path: the long-running daemon may
        ;; not inherit ~/.opencode/bin in PATH. Direct ACP remains the fallback.
        (setq agent-shell-opencode-acp-command
              (append (when (executable-find "acp-multiplex") '("acp-multiplex"))
                      (list (expand-file-name "~/.opencode/bin/opencode") "acp")))

        ;; ── Gemini (Google API key) ─────────────────────────────
        ;; agent-shell defaults Google to :login (OAuth).  That fails here:
        ;; `security.auth.selectedType' in ~/.gemini/settings.json is
        ;; "gemini-api-key", and the gemini CLI never loads ~/.gemini/.env
        ;; when running as an ACP agent — ACP has no channel for the folder
        ;; trust prompt, so every cwd is untrusted ("Skipping project agents
        ;; due to untrusted folder") and dotenv loading is skipped.  session/new
        ;; then dies with -32000 "Gemini API key is missing or not configured."
        ;; Passing the key explicitly puts it in the child process environment,
        ;; which bypasses .env entirely and works from any cwd.
        (defun mr-x/gemini-api-key ()
          "Return the Gemini API key, or nil when it is not available.

Shells out to the `secret' helper, which reads the login Keychain item
\"gemini-api-token\" first and only falls back to Vaultwarden.  The
call is wrapped in `timeout' so a Keychain miss cannot wedge the Emacs
daemon on an interactive `rbw unlock' prompt.  Refresh the Keychain copy
with  secret --cache \"gemini-api-token\"."
          (when-let* ((secret-bin (executable-find "secret"))
                      (command (concat (if-let* ((timeout-bin (executable-find "timeout")))
                                           (concat (shell-quote-argument timeout-bin) " 5 ")
                                         "")
                                       (shell-quote-argument secret-bin) " "
                                       (shell-quote-argument "gemini-api-token")
                                       " 2>/dev/null"))
                      (key (string-trim (shell-command-to-string command)))
                      ((not (string-empty-p key))))
            key))

        (setq agent-shell-google-authentication
              (agent-shell-google-make-authentication
               :api-key #'mr-x/gemini-api-key))

        ;; ── Goose (local Ollama agent) ──────────────────────────
        ;; Goose talks to qwen3.5:9b through the local goose-scope proxy,
        ;; which routes to the primary fleet Ollama host.  The private host
        ;; topology is documented in ~/home-lab/docs/goose-ollama-setup.md.
        ;; Launch with  M-x mr-x/goose-local-start
        (require 'agent-shell-goose)
        ;; Provider is Ollama (set in ~/.config/goose/config.yaml), so disable
        ;; Goose's default xAI/OpenAI auth entirely — no API key needed.
        (setq agent-shell-goose-authentication
              (agent-shell-make-goose-authentication :none t))
        ;; `goose acp' (unlike `goose run') does NOT auto-load the extensions
        ;; enabled in config.yaml, so pass the developer builtin explicitly —
        ;; otherwise the session has zero file/shell tools and the model just
        ;; hallucinates ones that aren't there.
        (setq agent-shell-goose-acp-command
              '("goose" "acp" "--with-builtin" "developer"))
        ;; qwen3.5 is a reasoning model; Ollama's thinking+tools path returns
        ;; empty responses (ollama#10976). GOOSE_TOOLSHIM makes the model emit
        ;; tool calls as TEXT, then a small parser model reformats them to JSON
        ;; via constrained decoding. The parser stays on llama3.2:3b so both
        ;; models fit on either fleet Ollama host. NOTE:
        ;; GOOSE_TOOLSHIM_OLLAMA_MODEL is IGNORED in config.yaml —
        ;; it only takes effect as an env var, here.
        ;; OLLAMA_HOST points at the local goose-scope proxy (see goose-scope.el
        ;; below), which forwards to the fleet's primary Ollama host and logs
        ;; every call for the *goose-scope* observability panel. The proxy
        ;; auto-starts with the panel.
        (setq agent-shell-goose-environment
              (agent-shell-make-environment-variables
               "OLLAMA_HOST" "http://127.0.0.1:11435"
               "GOOSE_TOOLSHIM" "1"
               "GOOSE_TOOLSHIM_OLLAMA_MODEL" "llama3.2:3b"))

        ;; Start Goose with a CLEAN, minimal toolset. agent-shell injects the
        ;; global `agent-shell-mcp-servers' (ask-user, chrome-devtools
        ;; and friends) into every session; small models drown in a big tool list and
        ;; pick the wrong tool. Suppress it so qwen sees only the ~5 developer
        ;; tools (shell/read/write/edit/tree).
        (defun mr-x/goose-local-start ()
          "Start a local Goose session (Ollama) with MCP servers suppressed."
          (interactive)
          (let ((agent-shell-mcp-servers nil))
            (agent-shell-goose-start-agent)))

        ;; goose-scope: live observability panel for the local agent stack.
        ;; M-x goose-scope (or SPC c g) opens a *goose-scope* buffer that tails
        ;; the proxy's NDJSON log and renders each turn as a timeline. Opening it
        ;; auto-starts the proxy. See macos/scripts/goose-scope-proxy.py.
        (load (expand-file-name "goose-scope" user-emacs-directory) t)





        ;; MCP Servers injected into every agent-shell session
        ;; Stdio transport requires: name, command, args, env
        ;; env must be a vector [] for proper JSON array serialization
        ;; task-master-ai removed 2026-09-23: unused, and one copy per session
        ;; cost ~60 MB each.
        (setq agent-shell-mcp-servers
              `(((name . "ask-user")
    	     (command . "node")
    	     (args . ["/Users/marcosandrade/src/ask-user-mcp/build/index.js"])
    	     (env . []))

                ;; chrome-devtools-mcp through a wrapper that connects every
                ;; session to the ONE shared agent Brave (the agent-open one,
                ;; port 9333, on the yabai agent space) instead of launching
                ;; a Brave per session. It starts that browser in the
                ;; background on the first browser tool call; quitting it is
                ;; always safe. See macos/scripts/agent-devtools-mcp.
                ((name . "chrome-devtools")
                 (command . ,(expand-file-name "~/.dotfiles/macos/scripts/agent-devtools-mcp"))
                 (args . [])
                 (env . []))

                ;; axiom disabled: mcp-remote triggers an OAuth browser
                ;; pop-up on every new agent-shell session. Re-enable by
                ;; uncommenting this block.
                ;; ((name . "axiom")
                ;;  (command . "npx")
                ;;  (args . ["-y" "mcp-remote" "https://mcp.axiom.co/mcp"])
                ;;  (env . []))
                ))




        ;; Local Caveman opt-in applies after provider environments and MCPs.
        ;; Batch checks and machines without the local marker stay unchanged.
        (require 'agent-shell-caveman)
        (unless noninteractive (agent-shell-caveman-initialize))

        ;; ── One prompt symbol for every agent ───────────────────
        ;; Upstream gives each provider its own verbose prompt ("Claude> ",
        ;; "Codex> ", "Gemini> ", "OpenCode> ", ...).  In a 30%-wide agent
        ;; pane that is mostly noise, and it makes every agent's input line
        ;; look different for no reason.  Every provider builds its config
        ;; through `agent-shell-make-agent-config', so filtering that one
        ;; factory standardizes the prompt across all of them at once —
        ;; including providers added by future agent-shell releases.
        (defvar mr-x/agent-shell-prompt "𐆖 "
          "Input prompt used for every agent-shell agent by default.")

        (defvar mr-x/agent-shell-prompt-alist nil
          "Per-agent input prompt overrides, keyed by config `:identifier'.
Entries look like (gemini-cli . \"G> \").  Any agent not listed here
uses `mr-x/agent-shell-prompt'.")

        (defun mr-x/agent-shell-prompt-for (identifier)
          "Return the input prompt configured for agent IDENTIFIER."
          (or (alist-get identifier mr-x/agent-shell-prompt-alist)
              mr-x/agent-shell-prompt))

        (defun mr-x/agent-shell-standardize-prompt (config)
          "Replace CONFIG's provider-specific input prompt with ours.
Filters the return value of `agent-shell-make-agent-config', so
authentication, models, session modes, and future config fields keep
coming from the provider untouched."
          (when (consp config)
            (let ((prompt (mr-x/agent-shell-prompt-for
                           (alist-get :identifier config))))
              (setf (alist-get :shell-prompt config) prompt
                    (alist-get :shell-prompt-regexp config) prompt)))
          config)

        (unless (advice-member-p #'mr-x/agent-shell-standardize-prompt
                                 'agent-shell-make-agent-config)
          (advice-add 'agent-shell-make-agent-config
                      :filter-return
                      #'mr-x/agent-shell-standardize-prompt))

        ;; Custom prompt config.  :shell-prompt is omitted deliberately —
        ;; the advice above fills it in like it does for every other agent.
        (setq agent-shell-preferred-agent-config
              (agent-shell-make-agent-config
               :identifier 'claude-code
               :mode-line-name "Claude"
               :buffer-name "Claude"
               :icon-name "anthropic.png"
               :welcome-function #'agent-shell-anthropic--claude-code-welcome-message
               :client-maker (lambda (buffer)
                               (agent-shell-anthropic-make-claude-client :buffer buffer))
               :default-model-id (lambda () agent-shell-anthropic-default-model-id)))

        ;; Never show the "new session / resume previous" picker — every
        ;; shell starts fresh. Deliberate resumes go through agent-recall
        ;; / SPC c H, which pass session ids explicitly and ignore this.
        (setq agent-shell-session-strategy 'new)


      ;; Local slash commands for agent-shell
      (defun mr-x/agent-shell-clear-context ()
        "Start a fresh agent-shell session reusing the current config, no picker."
        (interactive)
        (let* ((config (map-elt agent-shell--state :agent-config))
               (shell-buffer (agent-shell--start :config config
                                                 :no-focus t
                                                 :new-session t)))
          (if (derived-mode-p 'agent-shell-mode 'agent-shell-viewport-view-mode
                              'agent-shell-viewport-edit-mode)
              (if agent-shell-prefer-viewport-interaction
                  (agent-shell-viewport--show-buffer :shell-buffer shell-buffer)
                (switch-to-buffer shell-buffer))
            (if agent-shell-prefer-viewport-interaction
                (agent-shell-viewport--show-buffer :shell-buffer shell-buffer)
              (pop-to-buffer shell-buffer)))))

      (defvar mr-x/agent-shell-local-commands
        '(("new" . mr-x/agent-shell-new-smart)
          ("clone" . mr-x/agent-shell-clone)
          ("fork" . syzygy-fork)
          ("clear" . mr-x/agent-shell-clear-context))
        "Local slash commands. Keys are names (without /), values are functions.")

      ;; Inject local commands into / completion
      (defun mr-x/agent-shell-inject-local-commands (orig-fun)
        "Add local commands to / completion."
        (when-let ((result (funcall orig-fun)))
          (let* ((start (nth 0 result))
                 (end (nth 1 result))
                 (candidates (nth 2 result))
                 (local-names (mapcar #'car mr-x/agent-shell-local-commands))
                 (all-candidates (append local-names candidates)))
            (list start end all-candidates
                  :exclusive t
                  :exit-function (lambda (_s _status) (insert " "))))))

      (advice-add 'agent-shell--command-completion-at-point
                  :around #'mr-x/agent-shell-inject-local-commands)

      ;; Intercept local commands on submit
      (defun mr-x/agent-shell--local-command-handler (input)
        "Return the local command handler named by INPUT, or nil."
        (when (string-prefix-p "/" input)
          (let* ((cmd (cadr (split-string input "/")))
                 (cmd-name (car (split-string cmd " "))))
            (cdr (assoc cmd-name mr-x/agent-shell-local-commands)))))

      (defun mr-x/agent-shell-intercept-local-commands (orig-fun &rest args)
        "Run local command instead of sending to Claude."
        (let* ((prompt-start (save-excursion
                               (goto-char (point-max))
                               (re-search-backward comint-prompt-regexp nil t)
                               (match-end 0)))
               (input (buffer-substring-no-properties prompt-start (point-max)))
               (handler (mr-x/agent-shell--local-command-handler input)))
          (if (not handler)
              (apply orig-fun args)
            (delete-region prompt-start (point-max))
            (funcall handler)
            nil)))

      (defun mr-x/agent-shell-intercept-busy-local-commands (orig-fun &rest args)
        "Run a local command instead of routing a busy prompt to the agent."
        (if-let* ((handler (mr-x/agent-shell--local-command-handler
                            (plist-get args :prompt))))
            (progn
              (funcall handler)
              t)
          (apply orig-fun args)))

      (advice-add 'shell-maker-submit :around
                  #'mr-x/agent-shell-intercept-local-commands
                  '((depth . -50)))
      (advice-add 'agent-shell--busy-submit :around
                  #'mr-x/agent-shell-intercept-busy-local-commands
                  '((depth . -50))))

      ;; Delta-powered syntax highlighting for agent-shell diffs
      (with-eval-after-load 'agent-shell-diff
        (require 'ansi-color)

        ;; Dynamic var to pass filename for delta syntax detection
        (defvar my/agent-shell-diff-filename nil
          "Current filename being diffed, for delta syntax detection.")

        ;; Use delta instead of plain diff, with proper file extension for syntax
        (defun my/agent-shell-diff-with-delta-insert (old new file _buf)
          "Insert delta-formatted diff of OLD and NEW into current buffer.
    FILE is used for syntax detection. _BUF is ignored (we insert at point)."
          (let* ((ext (or (and file (file-name-extension file))
                          (and my/agent-shell-diff-filename
                               (file-name-extension my/agent-shell-diff-filename))))
                 (suffix (if ext (concat "." ext) ""))
                 (old-file (make-temp-file "old" nil suffix))
                 (new-file (make-temp-file "new" nil suffix)))
            (unwind-protect
                (progn
                  (with-temp-file old-file (insert old))
                  (with-temp-file new-file (insert new))
                  (let ((process-environment (cons "FORCE_COLOR=1" process-environment)))
                    (call-process "delta" nil t nil
                                  "--syntax-theme" "gruvbox-dark"
                                  "--paging" "never"
                                  "--color-only"
                                  old-file new-file)))
              (delete-file old-file)
              (delete-file new-file))))

        ;; Capture filename from :title and apply ANSI colors after
        (defun my/agent-shell-diff-apply-ansi (orig-fun &rest args)
          "Run agent-shell-diff then apply ANSI colors to the result buffer."
          ;; Extract filename from :title arg
          (let ((my/agent-shell-diff-filename (plist-get args :title)))
            ;; Replace agent-shell-diff-mode with a minimal version that doesn't
            ;; clobber delta colors but runs the hook for evil setup
            (cl-letf (((symbol-function 'agent-shell-diff-mode)
                       (lambda ()
                         (kill-all-local-variables)
                         (setq major-mode 'agent-shell-diff-mode)
                         (setq mode-name "Agent-Diff")
                         ;; Don't run font-lock (preserves delta colors)
                         (setq font-lock-defaults nil)
                         (setq buffer-read-only t)
                         ;; Run diff-mode-hook so mr-x/agent-shell-diff-mode-setup fires
                         (run-mode-hooks 'diff-mode-hook))))
              (apply orig-fun args)))
          ;; Now find the diff buffer and apply colors
          (when-let ((buf (get-buffer "*agent-shell-diff*")))
            (with-current-buffer buf
              (let ((inhibit-read-only t))
                (ansi-color-apply-on-region (point-min) (point-max))))))

        (advice-add 'agent-shell-diff--insert-diff :override #'my/agent-shell-diff-with-delta-insert)
        (advice-add 'agent-shell-diff :around #'my/agent-shell-diff-apply-ansi))


      ;; Agent Shell Sidebar - Project-isolated sidebar for agent-shell
      (use-package agent-shell-sidebar
        :ensure (:host github :repo "cmacrae/agent-shell-sidebar")
        :after agent-shell
        :config
        ;; Use the same config as agent-shell-preferred-agent-config
        (setq agent-shell-sidebar-default-config agent-shell-preferred-agent-config)
        ;; Position sidebar on the left (options: left, right)
        (setq agent-shell-sidebar-side 'left)
        (setq agent-shell-sidebar-locked nil)
        ;; Width as percentage of frame
        (setq agent-shell-sidebar-width "5%"))


      ;; Deliberately hidden sessions (`major-pane-exclude-buffer': a review's
      ;; answering agent, Quick Ask) stay out of the manager and out of the
      ;; `SPC c j' prefix picker.  `ejected' chats are real and stay listed.
      ;; Advice on the two lists' builders; `agent-shell-buffers' itself is
      ;; left alone because other code needs every shell.
      (defun mr-x/agent-shell-hidden-p (buffer)
        "Non-nil when BUFFER is a deliberately hidden background session."
        (and (buffer-live-p buffer)
             (boundp 'major-pane--excluded)
             (eq t (buffer-local-value 'major-pane--excluded buffer))))

            ;; Hidden helper sessions (Quick Ask, a review's answering agent) start on
      ;; direct ACP, not acp-multiplex: the multiplex socket is what SYZYGY
      ;; discovers, and these have no business on the phone.  Each direct
      ;; command is derived from the configured one, so the lists are
      ;; written once, where they are set (the acp-command variables above).
      (defvar agent-shell-anthropic-claude-acp-command)
      (defvar agent-shell-openai-codex-acp-command)
      (defvar agent-shell-opencode-acp-command)
      (defun mr-x/agent-shell-direct-command (command)
        "COMMAND without a leading acp-multiplex; any other COMMAND unchanged."
        (if (equal (car command) "acp-multiplex") (cdr command) command))

      (defun mr-x/agent-shell-direct-acp-call (thunk)
        "Call THUNK with agent-shell's ACP commands started without the multiplexer."
        (let ((agent-shell-anthropic-claude-acp-command
               (mr-x/agent-shell-direct-command agent-shell-anthropic-claude-acp-command))
              (agent-shell-openai-codex-acp-command
               (mr-x/agent-shell-direct-command agent-shell-openai-codex-acp-command))
              (agent-shell-opencode-acp-command
               (mr-x/agent-shell-direct-command agent-shell-opencode-acp-command)))
          (funcall thunk)))

      (defun mr-x/agent-shell-manager-hide-excluded (groups)
        "Drop hidden sessions from GROUPS, `agent-shell-manager--groups' output.
Each group is (NAME ENTRY...) and each ENTRY starts with its buffer; a
group left empty is dropped."
        (delq nil
              (mapcar (lambda (group)
                        (let ((entries (cl-remove-if
                                        (lambda (entry) (mr-x/agent-shell-hidden-p (car entry)))
                                        (cdr group))))
                          (and entries (cons (car group) entries))))
                      groups)))

      (defun mr-x/agent-shell-skip-hidden (orig buffer &rest args)
        "Around advice: call ORIG with BUFFER and ARGS unless BUFFER is hidden.
For attention's marking, messaging and notifying functions, which all
take the buffer first; a hidden session gets nil and no side effects."
        (unless (mr-x/agent-shell-hidden-p buffer)
          (apply orig buffer args)))

      (defun mr-x/agent-shell-attention-hide-pending (entries)
        "Drop hidden sessions from ENTRIES, an alist of (BUFFER . ENTRY)."
        (cl-remove-if (lambda (entry) (mr-x/agent-shell-hidden-p (car entry))) entries))

      (defun mr-x/agent-shell-attention-hide-buffers (buffers)
        "Drop hidden sessions from the list of BUFFERS."
        (cl-remove-if #'mr-x/agent-shell-hidden-p buffers))

      ;; Agent Shell Attention - Mode-line indicator for pending agent buffers
      (use-package agent-shell-attention
        :ensure (:host github :repo "ultronozm/agent-shell-attention.el")
        :after agent-shell
        :config
        ;; Define a custom face for the indicator
        (defface agent-shell-attention-face
          '((t :foreground "#fb4934" :weight bold))  ;; gruvbox red
          "Face for agent-shell-attention mode-line indicator.")

        ;; Override the render function to use our face
        (defun mr-x/agent-shell-attention-render (pending _active)
          "Render with custom face. PENDING is count, _ACTIVE ignored."
          (when (or agent-shell-attention-show-zeros (not (zerop pending)))
            (propertize (format agent-shell-attention-lighter pending)
                        'face 'agent-shell-attention-face
                        'mouse-face 'mode-line-highlight
                        'local-map agent-shell-attention--mode-line-map)))

        (setq agent-shell-attention-render-function #'mr-x/agent-shell-attention-render)

        ;; Stable per-session Shadows content images with AppleScript fallback.
        (require 'agent-shell-notify)
        (setq agent-shell-attention-notify-function #'mr-x/agent-shell-notify)
        ;; Opt-in per-buffer phone push (done/failed/permission) via HA
        ;; companion; SPC c N arms a conversation.  Design doc:
        ;; macos/docs/superpowers/specs/2026-09-05-agent-shell-phone-push-design.md
        (require 'agent-shell-push)
        ;; A hidden session is never marked pending or busy, never messaged or
        ;; notified, and absent from the lists (count, menu, dashboard, jump).
        (dolist (fn '(agent-shell-attention--mark-buffer
                      agent-shell-attention--message
                      agent-shell-attention--mark-busy
                      agent-shell-attention--should-notify-buffer
                      mr-x/agent-shell-notify))
          (advice-add fn :around #'mr-x/agent-shell-skip-hidden))
        (advice-add 'agent-shell-attention--pending-live-entries
                    :filter-return #'mr-x/agent-shell-attention-hide-pending)
        (dolist (fn '(agent-shell-attention--busy-live-buffers
                      agent-shell-attention--live-agent-shell-buffers))
          (advice-add fn :filter-return #'mr-x/agent-shell-attention-hide-buffers))
        (agent-shell-attention-mode 1))


      ;; Agent Shell Inbox - phone screenshots land in an armed buffer's prompt
      ;; (daemon: macos/scripts/agent-inbox-daemon.py; design doc:
      ;;  docs/phone-screenshot-ez-send.md)
      (require 'agent-shell-inbox)

      ;; Agent Terminal - read-only observer buffer showing every Bash command
      ;; any Claude session on this machine runs, fed by Claude Code hooks
      ;; (script: macos/scripts/agent-terminal-hook.sh; PRD:
      ;;  docs/agent-terminal-prd.md, Phase 1)
      (require 'agent-terminal)

      ;; Agent Shell Refs - Select text from responses to attach as context
      (require 'agent-shell-refs)

      ;; Agent Shell Context Limit - past `agent-shell-context-limit-tokens'
      ;; the context indicator turns red with a trailing ↻: time for a fresh
      ;; conversation (idle-session companion: macos/scripts/cold-cache-guard-hook.py)
      (require 'agent-shell-context-limit)
      (require 'agent-shell-continue-fresh)

      ;; Agent Shell Bookmark - bookmark-set in an agent-shell buffer records
      ;; the session; bookmark-jump reopens/resumes it (vendored from
      ;; dcluna/agent-shell-bookmark, see lisp/agent-shell-bookmark.el)
      (require 'agent-shell-bookmark)

      ;; Major Pane Workspace - keeps a snapshot history of which convos
      ;; were open (session id, cwd, agent, label, order) so a restart
      ;; can list them and resume the one you want (SPC c / w, C-u for
      ;; older snapshots).  Saves follow lifecycle and layout events.
      ;; See lisp/major-pane-workspace.el.
      (require 'major-pane-workspace)
      (major-pane-workspace-mode 1)

      ;; SYZYGY — cross-device conversation continuity (shared/emacs/lisp/syzygy/):
      ;; resync lockdown (SPC c y), live 2-way sync (SPC c Y), and
      ;; cross-machine handoff resume (SPC c H).
      (require 'syzygy)

      ;; Every fork goes through `syzygy-fork' (SPC c e, /fork), which
      ;; picks clone, native fork or fork-then-resume per agent and chat
      ;; state.  Remapping the upstream commands catches evil-collection's
      ;; g F in the shell and the viewport, and the manager's menu, so no
      ;; entry point reaches `agent-shell-fork' directly: claude-agent-acp
      ;; 0.75 breaks under it (see the Fork section of syzygy-recall.el).
      (with-eval-after-load 'agent-shell
        (define-key agent-shell-mode-map [remap agent-shell-fork] #'syzygy-fork)
        (define-key agent-shell-viewport-view-mode-map
                    [remap agent-shell-viewport-fork] #'syzygy-fork)
        (define-key agent-shell-viewport-edit-mode-map
                    [remap agent-shell-viewport-fork] #'syzygy-fork))

      ;; Transcript appends fire on every streamed chunk — phone-driven
      ;; turns included — and agent-shell's write-region has no coding
      ;; binding, so one undecoded byte in a chunk pops the blocking
      ;; "Select coding system" prompt and the whole daemon (and phone
      ;; flow behind it) stalls on the minibuffer.  utf-8 emits raw
      ;; eight-bit chars verbatim, so binding it loses nothing.
      (defun mr-x/agent-shell--transcript-utf8 (orig &rest args)
        "Never let a transcript write prompt for a coding system."
        (let ((coding-system-for-write 'utf-8))
          (apply orig args)))
      (advice-add 'agent-shell--append-transcript :around
                  #'mr-x/agent-shell--transcript-utf8)

      ;; Moved to shared/emacs/lisp/syzygy/syzygy-rig.el (syzygy-rig).

      ;; The ACP_MULTIPLEX_NAME injection (buffer name on phone cards) moved
      ;; to shared/emacs/lisp/syzygy/syzygy-rig.el as
      ;; `syzygy-rig-inject-multiplex-name', so NEMESIS gets it too.

      ;; Session bookmarks get their own jump (SPC m a) and are hidden from
      ;; the general SPC m j list. To unhide: rebind "m j" back to
      ;; plain bookmark-jump.
      (defun mr-x/agent-shell-bookmark-p (bm)
        "Non-nil if bookmark BM is an agent-shell session bookmark."
        (eq (bookmark-get-handler bm) 'agent-shell-bookmark-handler))

      (defun mr-x/agent-shell-bookmark-jump ()
        "Jump to an agent-shell session bookmark (only sessions offered)."
        (interactive)
        (bookmark-maybe-load-default-file)
        (let ((bookmark-alist (seq-filter #'mr-x/agent-shell-bookmark-p
                                          bookmark-alist)))
          (unless bookmark-alist
            (user-error "No agent-shell session bookmarks yet (SPC m s in a convo)"))
          (bookmark-jump (bookmark-completing-read "Agent session: "))))

      (defun mr-x/bookmark-jump-no-sessions ()
        "Like `bookmark-jump', but hide agent-shell session bookmarks."
        (interactive)
        (bookmark-maybe-load-default-file)
        (let ((bookmark-alist (seq-remove #'mr-x/agent-shell-bookmark-p
                                          bookmark-alist)))
          (bookmark-jump (bookmark-completing-read "Jump to bookmark: "))))

      ;; SPC m a was `mr-x/agent-shell-bookmark-jump'.  It now opens the
      ;; agent-recall catalogue browser (see the Catalogue design spec,
      ;; 2026-09-07): bookmark-alist lost entries and a jump to a session
      ;; that could not resume silently opened a fresh empty shell.  The
      ;; bookmark integration stays loaded; nothing points at it.
      (with-eval-after-load 'general
        (general-define-key
         :states '(normal visual)
         :prefix "SPC"
         "m a" '(agent-recall-catalogue-browse :wk "browse catalogue")
         "m j" '(mr-x/bookmark-jump-no-sessions :wk "jump to bookmark")))

      (defun mr-x/review-capture-target (go)
        "Send the selection to the open review's chat, when this is a review buffer.
A hook function of `agent-shell-refs-capture-target-functions': return
non-nil when it took the selection.  In a review pane the selection
becomes a chip in the review's chat; GO (the \"and go\" commands) also
moves into the chat.  The panel has no code selection: GO just shows and
focuses the chat, and a plain capture asks for lines in a pane."
        (let ((session (or (and (bound-and-true-p diff-haven-pane--session)
                                diff-haven-pane--session)
                           (and (bound-and-true-p diff-haven-panel--session)
                                diff-haven-panel--session))))
          (when (and session
                     (boundp 'diff-haven-session--current)
                     (eq session diff-haven-session--current))
            (cond
             ((bound-and-true-p diff-haven-pane--session)
              (diff-haven-thread-view-attach)
              (when go (diff-haven-thread-view-focus)))
             (go (diff-haven-thread-view-focus))
             (t (user-error "Select lines in a review pane to attach them")))
            t)))
      (add-hook 'agent-shell-refs-capture-target-functions
                #'mr-x/review-capture-target)

      (defun mr-x/agent-shell-refs-capture-and-go ()
        "Capture region as a ref, drop its [ref N] marker at the prompt,
land in insert mode ready to write about it.  Use SPC c a R for a
silent context-only capture with no marker.  Review panes target the
review chat.  A selected answer stays in its Quick Ask or review prompt."
        (interactive)
        (unless (or (mr-x/quote-answer-at-prompt)
                    (agent-shell-refs--target-taken-p t))
          (agent-shell-refs-capture)
          (when-let* ((buf (agent-shell-refs--find-shell-buffer)))
            ;; Just-captured ref is newest in capture order → number = count.
            ;; insert-marker handles the window-focus jump itself.
            (let ((n (length (buffer-local-value 'agent-shell-refs--list buf))))
              (agent-shell-refs-insert-marker n))
            (mr-x/agent-shell-smart-insert))))

      (defun mr-x/agent-shell-refs-capture-pick-and-go ()
        "Capture region as a ref on a PICKED conversation, then go write.
`mr-x/agent-shell-refs-capture-and-go' with a picker in front: the
ref and its [ref N] marker land in whichever conversation you choose
instead of the one the current buffer refers to.  SPC c a r stays
picker-free on purpose."
        (interactive)
        ;; A review has one chat, so no picker there.
        (unless (agent-shell-refs--target-taken-p t)
          ;; Snapshot before the picker: a minibuffer or hydra in between
          ;; can drop the region or leave another buffer current.
          (let ((src (current-buffer))
                (sel (agent-shell-refs--selection)))
            (unless (or sel (derived-mode-p 'image-mode))
              (user-error "No region selected"))
            (major-pane-pick-buffer
             (lambda (buf)
               (when (buffer-live-p src)
                 (with-current-buffer src
                   (agent-shell-refs-capture buf sel))
                 (major-pane-goto-conversation buf)
                 (agent-shell-refs-insert-marker
                  (length (buffer-local-value 'agent-shell-refs--list buf))
                  buf)
                 (mr-x/agent-shell-smart-insert)))
             'send-region))))

      (defun mr-x/agent-shell-refs-reply-and-go (n)
        "Insert a [ref N] reply marker at the prompt, land in insert mode."
        (interactive "NReply to ref: ")
        (agent-shell-refs-insert-marker n)
        (mr-x/agent-shell-smart-insert))

      ;; One named command per digit so which-key shows real names,
      ;; not anonymous lambdas.
      (dotimes (i 9)
        (let ((n (1+ i)))
          (defalias (intern (format "mr-x/agent-shell-refs-reply-%d" n))
            (lambda () (interactive) (mr-x/agent-shell-refs-reply-and-go n))
            (format "Insert a [ref %d] reply marker and enter insert mode." n))))

      (with-eval-after-load 'agent-shell
        (agent-shell-refs-setup)
        ;; Visual mode: capture selection as a ref
        (evil-define-key 'visual agent-shell-mode-map
          (kbd "C-c r") #'agent-shell-refs-capture)
        ;; Normal mode: manage refs
        (evil-define-key 'normal agent-shell-mode-map
          (kbd "C-c r") #'agent-shell-refs-preview
          (kbd "C-c R") #'agent-shell-refs-clear))

      ;; Leader key refs bindings — defer until general is loaded so init.el
      ;; doesn't error out on top-level general-define-key calls.
      (with-eval-after-load 'general
        (general-define-key
         :states '(normal visual)
         :prefix "SPC"
         "c a r" '(mr-x/agent-shell-refs-capture-and-go :wk "Capture ref + go")
         "c a R" '(agent-shell-refs-capture :wk "Capture ref")
         "c a c" '(agent-shell-refs-clear :wk "Clear refs")
         "c a p" '(agent-shell-refs-preview :wk "Preview refs")
         "c a q" '(mr-x/quick-ask-new-chat :wk "Quick Ask → new chat")
         "c a d" '(agent-shell-refs-remove :wk "Remove ref")
         ;; SPC c a 1..9 — pair the next words you type with queued ref N
         "c a n" '(mr-x/agent-shell-refs-reply-and-go :wk "Reply to ref…"))
        (dotimes (i 9)
          (let ((n (1+ i)))
            (general-define-key
             :states '(normal visual)
             :prefix "SPC"
             (format "c a %d" n)
             (list (intern (format "mr-x/agent-shell-refs-reply-%d" n))
                   :wk (format "Reply to ref %d" n)))))
        (general-define-key
         :states '(normal visual)
         :prefix "SPC"
         ;; Lowercase g starts a local Goose convo; capital G watches it.
         "c g" '(mr-x/goose-local-start :wk "Goose convo (local)")
         "c G" '(goose-scope :wk "Goose scope panel")))


      ;; Agent Shell Tool Group - Collapse consecutive tool calls under foldable headers
      (use-package agent-shell-tool-group
        :ensure (:host github :repo "Gleek/agent-shell-tool-group")
        :after agent-shell
        ;; Disabled 2026-08-14: after the agent-shell rendering rewrite,
        ;; group headers render jammed onto the previous fragment's line
        ;; (Gleek's --insert-header has no leading-newline guard, and there
        ;; is no updated release).  Package stays installed for debugging;
        ;; re-enable with:  :config (agent-shell-tool-group-mode 1)
        )


      ;; Agent Shell Manager - Dashboard for managing multiple agent sessions
      (use-package agent-shell-manager
        :ensure (:host github :repo "mrx-xo/agent-shell-manager")
        :after agent-shell
        :config
        ;; Position manager window (options: left, right, top, bottom, nil for no auto-display)
        (setq agent-shell-manager-side nil)
        (advice-add 'agent-shell-manager--groups
                    :filter-return #'mr-x/agent-shell-manager-hide-excluded)
        ;; The pane owns chat names: the manager shows and edits the same
        ;; labels as the pane tabs instead of keeping its own list.
        (require 'major-pane)
        ;; Use the same permission-mode words as the pane banner and presets.
        (setq agent-shell-manager-mode-name-function #'major-pane-mode-word)
        (setq agent-shell-manager-label-function
              (lambda (buffer) (gethash buffer major-pane--labels))
              agent-shell-manager-set-label-function
              #'major-pane-set-buffer-label)
        ;; The Needs you column and the `Needs me' filter (f) show the pane's
        ;; SPC c j stack, numbered in the order SPC c j visits it.
        (defun mr-x/agent-shell-manager-with-attention (build-groups)
          "Use one snapshot of the pane queue for all rows in BUILD-GROUPS."
          (let* ((queue (major-pane-attention-queue))
                 (agent-shell-manager-attention-function
                  (lambda (buffer)
                    (when-let* ((pos (cl-position buffer queue :test #'eq)))
                      (cons pos (format "%d %s" (1+ pos)
                                        (major-pane--attention-reason-text buffer)))))))
            (funcall build-groups)))
        (advice-add 'agent-shell-manager--groups
                    :around #'mr-x/agent-shell-manager-with-attention)
        ;; Evil keybindings — preview, filter, and navigation all built-in now
        (evil-define-key 'normal agent-shell-manager-mode-map
          (kbd "p") #'agent-shell-manager-toggle-preview
          (kbd "o") #'agent-shell-manager-peek
          (kbd "RET") #'agent-shell-manager-select
          (kbd "q") #'agent-shell-manager-quit
          (kbd "f") #'agent-shell-manager-cycle-filter
          (kbd "C-n") #'next-line
          (kbd "C-p") #'previous-line
          (kbd "gr") #'agent-shell-manager-refresh
          (kbd "K") #'agent-shell-manager-kill
          (kbd "c") #'agent-shell-manager-new
          (kbd "r") #'agent-shell-manager-restart
          (kbd "D") #'agent-shell-manager-delete-killed
          (kbd "m") #'agent-shell-manager-set-mode
          (kbd "M") #'agent-shell-manager-set-model
          (kbd "C-c C-c") #'agent-shell-manager-interrupt
          (kbd "t") #'agent-shell-manager-view-traffic
          (kbd "l") #'agent-shell-manager-toggle-logging
          (kbd "n") #'agent-shell-manager-set-label))

      (use-package deadgrep
        :ensure t
        :commands (deadgrep)
        :custom
        (deadgrep-display-buffer-function
         (lambda (buf)
           (select-window
            (display-buffer buf '(display-buffer-at-bottom (window-height . 0.35))))))
        :config
        (set-face-attribute 'deadgrep-filename-face nil
                            :foreground "#fabd2f" :inherit 'bold)

        (defvar mr-x/deadgrep--hl-overlay nil
          "Overlay for highlighting the current deadgrep result.")

        (defun mr-x/deadgrep--highlight-current ()
          "Highlight the current result line in deadgrep."
          (when (eq major-mode 'deadgrep-mode)
            (when mr-x/deadgrep--hl-overlay
              (delete-overlay mr-x/deadgrep--hl-overlay))
            (setq mr-x/deadgrep--hl-overlay
                  (make-overlay (line-beginning-position) (1+ (line-end-position))))
            (overlay-put mr-x/deadgrep--hl-overlay 'face 'hl-line)))

        (defun mr-x/deadgrep-forward-and-highlight ()
          "Move to next match and highlight."
          (interactive)
          (deadgrep-forward-match)
          (mr-x/deadgrep--highlight-current))

        (defun mr-x/deadgrep-backward-and-highlight ()
          "Move to previous match and highlight."
          (interactive)
          (deadgrep-backward-match)
          (mr-x/deadgrep--highlight-current))

        (defun mr-x/deadgrep-forward-file-and-highlight ()
          "Move to next file header and highlight."
          (interactive)
          (deadgrep-forward-filename)
          (mr-x/deadgrep--highlight-current))

        (defun mr-x/deadgrep-backward-file-and-highlight ()
          "Move to previous file header and highlight."
          (interactive)
          (deadgrep-backward-filename)
          (mr-x/deadgrep--highlight-current))

        (evil-define-key '(normal motion) deadgrep-mode-map
          (kbd "C-n") #'mr-x/deadgrep-forward-and-highlight
          (kbd "C-p") #'mr-x/deadgrep-backward-and-highlight
          (kbd "j") #'mr-x/deadgrep-forward-and-highlight
          (kbd "k") #'mr-x/deadgrep-backward-and-highlight
          (kbd "J") #'mr-x/deadgrep-forward-file-and-highlight
          (kbd "K") #'mr-x/deadgrep-backward-file-and-highlight
          (kbd "RET") #'deadgrep-visit-result-other-window))


      (use-package agent-recall
        :ensure nil
        ;; local project under ~/roaming (Syncthing) — skip entirely when absent
        :if (file-directory-p "~/roaming/projects/agent-recall")
        :load-path "~/roaming/projects/agent-recall"
        :after agent-shell
        :init
        ;; Ensure load-path is set up early so :commands autoloads can
        ;; find the file even before agent-shell triggers :after.
        (add-to-list 'load-path (expand-file-name "~/roaming/projects/agent-recall"))
        ;; consult-search lives in agent-recall-consult.el, not the main file,
        ;; so it needs its own autoload rather than going through :commands.
        (autoload 'agent-recall-consult-search "agent-recall-consult" nil t)
        :commands (agent-recall-search agent-recall-search-summaries
                   agent-recall-browse agent-recall-browse-project
                   agent-recall-resume
                   agent-recall-catalogue agent-recall-uncatalogue
                   agent-recall-catalogue-browse
                   agent-recall-backfill agent-recall-stats)
        :custom
        (agent-recall-search-paths '("~"))
        (agent-recall-search-function 'deadgrep)
        (agent-recall-consult-sort-order 'date-descending)
        (agent-recall-browse-sort 'modified-desc)
        (agent-recall-browse-preview t)
        ;; Show provider logos (Anthropic/OpenAI/Gemini) in the pickers.
        (agent-recall-show-provider-icons t)
        :hook (agent-shell-mode . agent-recall-track-sessions)
        :config
        ;; Override package defaults here; the header discovers active keys.
        ;; Use a/u for catalogue/back, leaving s/b to their ordinary commands.
        (define-key agent-recall-transcript-mode-map (kbd "s") nil)
        (define-key agent-recall-transcript-mode-map (kbd "b") nil)
        (with-eval-after-load 'evil
          (evil-define-key* 'normal agent-recall-transcript-mode-map
            (kbd "s") nil
            (kbd "b") nil
            (kbd "r") #'agent-recall-resume-current
            (kbd "R") #'agent-recall-force-resume-current
            (kbd "c") #'agent-recall-clean-view
            (kbd "a") #'agent-recall-catalogue
            (kbd "u") #'agent-recall-browse-from-transcript
            (kbd "q") #'agent-recall-quit-transcript))
        ;; Persist major-pane conversation labels across resumes via the
        ;; agent-recall sidecar metadata store (v0.7.0+).  Capture only
        ;; contributes when major-pane is loaded — returning (label . nil)
        ;; there means "label cleared", which removes it from the store.
        ;;
        ;; Only while the buffer is still a registered conversation.  On
        ;; kill, `major-pane--unregister-conversation' runs first on the
        ;; same hook and drops the label from the hash; the capture that
        ;; followed read nil and deleted the stored label of every killed
        ;; chat (observed 2026-09-08: "ANDROID SCEEEN" lost after a kill).
        ;; Unregister also removes the buffer from the conversations list,
        ;; so that membership is the "still alive" signal.
        (add-hook 'agent-recall-capture-functions
                  (defun mr-x/agent-recall-capture-label ()
                    (when (and (boundp 'major-pane--labels)
                               (boundp 'major-pane--state)
                               (memq (current-buffer)
                                     (major-pane-state-conversations
                                      major-pane--state)))
                      ;; The provisional mark rides along so a resumed
                      ;; "dotfiles 3" can still take the agent's title.
                      `((label . ,(gethash (current-buffer) major-pane--labels))
                        (label-provisional
                         . ,(and (fboundp 'major-pane-label-provisional-p)
                                 (major-pane-label-provisional-p (current-buffer))
                                 t))))))
        (add-hook 'agent-recall-restore-functions
                  (defun mr-x/agent-recall-restore-label (metadata shell-buffer)
                    (when-let ((label (alist-get 'label metadata)))
                      (when (and (require 'major-pane nil t)
                                 (boundp 'major-pane--labels))
                        (major-pane-set-buffer-label
                         shell-buffer label
                         (alist-get 'label-provisional metadata)))))))
        ;; agent-recall registers its embark keymap (o/r/R on transcript
        ;; rows) only when `agent-recall-browse' runs, so in a fresh daemon
        ;; the consult-search and workspace pickers had no `r' until you had
        ;; browsed once.  agent-recall self-registers at load when embark
        ;; is already in; this covers embark loading second.
        (with-eval-after-load 'embark
          (when (fboundp 'agent-recall--setup-embark)
            (agent-recall--setup-embark)))
        ;; Resume/browse placement needs no advice: agent-recall funnels
        ;; display through `agent-recall--display-buffer' (a plain
        ;; pop-to-buffer), which the "Claude Agent @" display-buffer-alist
        ;; entry routes into the major-pane.

      (use-package major-pane
        :ensure nil
        ;; No :after — that would defer :init (the global-set-key) behind
        ;; (eval-after-load 'agent-shell), leaving s-i unbound until agent-shell
        ;; loads. :commands autoloads the command, which pulls in agent-shell on
        ;; first use, so s-i can bind unconditionally at startup.
        :init
        ;; s-i is the review chat inside a review and `major-pane-toggle'
        ;; elsewhere; s-I hops between the review's code and its chat.  Both
        ;; commands are defined in the review section, and neither loads the
        ;; review package.
        (global-set-key (kbd "s-i") #'mr-x/chat-toggle)
        (global-set-key (kbd "s-I") #'mr-x/chat-hop)
        (global-set-key (kbd "C-<tab>") #'major-pane-next-tab)
        ;; GUI sends C-S-<tab>; some builds/terminals send C-<iso-lefttab>.
        (global-set-key (kbd "C-S-<tab>") #'major-pane-prev-tab)
        (global-set-key (kbd "C-<iso-lefttab>") #'major-pane-prev-tab)
        (global-set-key (kbd "s-M-<right>") #'major-pane-next-tab)
        (global-set-key (kbd "s-M-<left>") #'major-pane-prev-tab)
        ;; Same chord + shift chases green tabs: jump straight to the
        ;; next/prev convo with a finished, unengaged turn.
        (global-set-key (kbd "s-M-S-<right>") #'major-pane-next-done-tab)
        (global-set-key (kbd "s-M-S-<left>") #'major-pane-prev-done-tab)
        ;; Not a command, so it can't go in :commands — autoloaded by hand
        ;; so the display-buffer-alist entry (set early in init) can route
        ;; agent buffers into the pane before major-pane loads.
        (autoload 'major-pane-display-buffer-action "major-pane")
        :commands (major-pane-toggle
                   major-pane-next-tab
                   major-pane-prev-tab
                   major-pane-next-done-tab
                   major-pane-prev-done-tab
                   major-pane-capture-buffer
                   major-pane-set-home-frame
                   major-pane-set-placement
                   major-pane-new-chat
                   major-pane-close-conversation
                   major-pane-close-all-conversations
                   major-pane-eject-conversation
                   major-pane-adopt-conversation
                   major-pane-exclude-buffer
                   major-pane-swap-buffer
                   major-pane-set-label
                   major-pane-pick-buffer
                   major-pane-goto-conversation))

      ;; Every new chat started from the keyboard asks for a name, offering
      ;; a default like "dotfiles 3": a typed name is final, Enter keeps the
      ;; default as a provisional name.  Only these launchers bind the flag,
      ;; so chats from the phone, a fork, a restore or an agent-recall resume
      ;; never pop a prompt.  The project dashboard's `a' calls
      ;; `mr-x/agent-shell-start-preset', so it is covered.  The defvar makes
      ;; the let-binding dynamic before major-pane is loaded.
      (defvar major-pane-launch-prompt-label)
      (setq major-pane-prompt-label-on-start 'launch)
      (defun mr-x/major-pane-launch-with-name-prompt (orig &rest args)
        "Call ORIG with ARGS as a keyboard launch that asks for a chat name."
        (let ((major-pane-launch-prompt-label t))
          (apply orig args)))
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
        (advice-add launcher :around #'mr-x/major-pane-launch-with-name-prompt))

      ;; SPC c j walks the "needs me next" queue: chats waiting on an
      ;; approval or a question first, then finished turns you have not
      ;; read, oldest first.  Each press moves one along and says why
      ;; ("2/4  waiting: approval").  Any prefix keeps the old
      ;; agent-shell-attention behaviour: SPC u = picker, SPC u SPC u =
      ;; its dashboard.
      (defun mr-x/attention-jump (&optional prompt)
        "Go to the next chat that needs you; with PROMPT, pick from all chats."
        (interactive "P")
        (if prompt
            (agent-shell-attention-jump prompt)
          (major-pane-attention-next)))

      ;; Send commands (region/file/screenshot → conversation) live in
      ;; lisp/mr-x-agent-send.el — content routing, not pane management.
      ;; They use major-pane only for the picker and goto.
      (use-package mr-x-agent-send
        :ensure nil
        :commands (mr-x/agent-send-region
                   mr-x/agent-send-region-no-switch
                   mr-x/agent-send-file
                   mr-x/agent-send-other-file
                   mr-x/agent-send-screenshot
                   mr-x/agent-send-window-screenshot
                   mr-x/agent-send-clipboard-image
                   mr-x/agent-send-screen-1 mr-x/agent-send-screen-2
                   mr-x/agent-send-screen-3 mr-x/agent-send-screen-4
                   mr-x/agent-send-screen-5))

      (use-package agent-shell-macext
        :ensure (:host github :repo "cxa/agent-shell-macext")
        :hook (agent-shell-mode . agent-shell-macext-setup)
        :custom
        (agent-shell-macext-file-copy-policy 'auto)
        (agent-shell-macext-notifications nil)
        (agent-shell-macext-notify-current-buffer nil))

      ;; Permission UI Override - Hybrid Style (cleaner vertical layout)
      (defvar mr-x/permission-ui-style 'hybrid
        "Style for permission UI. Options:
    - 'minimal    - Basic vertical layout
    - 'spaced     - More padding/alignment  
    - 'separator  - Line between diff and actions
    - 'highlighted - Colored keybindings
    - 'icons      - Icons for each action
    - 'hybrid     - Highlighted keys + separator (recommended)")

      (with-eval-after-load 'agent-shell
        (defun mr-x/permission-format-line (char label keymap &optional is-diff)
          "Format a single permission line based on current style."
          (let* ((style mr-x/permission-ui-style)
                 (icon (when (eq style 'icons)
                         (cond (is-diff "👁 ")
                               ((string= char "y") "✓ ")
                               ((string= char "n") "✗ ")
                               ((string= char "!") "⚡ ")
                               (t ""))))
                 (key-face (if (memq style '(highlighted hybrid))
                               '(:foreground "#fabd2f" :weight bold)  ; gruvbox yellow
                             'link))
                 (padding (if (memq style '(spaced separator icons hybrid)) "   " "  "))
                 (formatted-char (propertize char 'font-lock-face key-face))
                 (formatted-label (propertize (concat (or icon "") label) 'font-lock-face 'default)))
            (propertize
             (concat padding formatted-char "   " formatted-label)
             'keymap keymap
             'mouse-face 'highlight
             'help-echo (format "Press %s to %s" char label)
             'agent-shell-permission-button t
             'cursor-sensor-functions
             (list (lambda (_window _old-pos sensor-action)
                     (when (eq sensor-action 'entered)
                       (message "Press RET or %s to %s" char label)))))))

        (defun mr-x/agent-shell--make-tool-call-permission-text (&rest args)
          "Minimal vertical permission UI override with multiple styles."
          (let* ((request (plist-get args :acp-request))
                 (client (plist-get args :client))
                 (state (plist-get args :state))
                 (tool-call-id (map-nested-elt request '(params toolCall toolCallId)))
                 (tool-title (map-nested-elt request '(params toolCall title)))
                 (tool-kind (map-nested-elt request '(params toolCall kind)))
                 (tool-name (or tool-title tool-kind "tool"))
                 (diff (map-nested-elt state `(:tool-calls ,tool-call-id :diff)))
                 (diff-available diff)
                 (style mr-x/permission-ui-style)
                 (request-id (map-elt request 'id))
                 (shell-buffer (map-elt state :buffer))
                 (actions (agent-shell--make-permission-actions
                           (map-nested-elt request '(params options))))
                 ;; Helper to make a respond function for a given action kind
                 (make-respond
                  (lambda (kind)
                    (when-let ((action (seq-find (lambda (a) (equal (map-elt a :kind) kind)) actions)))
                      (lambda ()
                        (interactive)
                        (agent-shell--send-permission-response
                         :client client
                         :request-id request-id
                         :option-id (map-elt action :option-id)
                         :state state
                         :tool-call-id tool-call-id
                         :message-text (map-elt action :option))
                        (when (equal kind "reject_once")
                          (with-current-buffer shell-buffer
                            (agent-shell-interrupt t)))))))
                 (allow-fn (funcall make-respond "allow_once"))
                 (deny-fn (funcall make-respond "reject_once"))
                 (always-fn (funcall make-respond "allow_always"))
                 ;; Build keymaps using closures
                 (yes-map (let ((map (make-sparse-keymap)))
                            (when allow-fn
                              (define-key map [mouse-1] allow-fn)
                              (define-key map (kbd "RET") allow-fn))
                            map))
                 (no-map (let ((map (make-sparse-keymap)))
                           (when deny-fn
                             (define-key map [mouse-1] deny-fn)
                             (define-key map (kbd "RET") deny-fn))
                           map))
                 (always-map (let ((map (make-sparse-keymap)))
                               (when always-fn
                                 (define-key map [mouse-1] always-fn)
                                 (define-key map (kbd "RET") always-fn))
                               map))
                 (diff-map (when diff-available
                             (let ((map (make-sparse-keymap))
                                   (view-fn (agent-shell--make-diff-viewing-function
                                             :diff diff :actions actions
                                             :client client :request-id request-id
                                             :state state :tool-call-id tool-call-id)))
                               (define-key map [mouse-1] view-fn)
                               (define-key map (kbd "RET") view-fn)
                               map)))
                 ;; Separator line for hybrid/separator styles
                 (separator (when (memq style '(separator hybrid))
                              (propertize "\n   ─────────────────────────────\n"
                                          'font-lock-face '(:foreground "#fe8019")))))
            ;; Build the permission text
            (concat
             ;; Header
             (propertize (format "\n   Allow %s?" tool-name) 'font-lock-face 'bold)
             "\n"
             ;; Diff option (if available)
             (when diff-available
               (concat
                (mr-x/permission-format-line "0" "View diff" diff-map t)
                (or separator "\n")))
             ;; When no diff, still add separator if style calls for it
             (when (and (not diff-available) separator)
               separator)
             ;; Action buttons (keys match SPC c bindings)
             (mr-x/permission-format-line "1" "Allow once" yes-map)
             "\n"
             (mr-x/permission-format-line "2" "Deny" no-map)
             "\n"
             (mr-x/permission-format-line "3" "Always allow" always-map)
             "\n")))

        ;; Apply the override
        (advice-add 'agent-shell--make-tool-call-permission-text
                    :override #'mr-x/agent-shell--make-tool-call-permission-text))







      ;; Adjust frame transparency for focused reading/viewing
      ;; DISABLED - using consistent transparency (80 80) instead
      ;; (defun mr-x/adjust-frame-alpha-for-focus ()
      ;;   "Make frame opaque when viewing focused content (Claude, PDF, markdown preview), transparent otherwise."
      ;;   (let ((should-be-opaque nil))
      ;;     ;; Check all windows in the current frame
      ;;     (walk-windows
      ;;      (lambda (win)
      ;;        (let ((buf (window-buffer win)))
      ;;          (when (or (string-match-p "\\*claude" (buffer-name buf))
      ;;                    (with-current-buffer buf (eq major-mode 'pdf-view-mode))
      ;;                    (with-current-buffer buf (eq major-mode 'xwidget-webkit-mode)))
      ;;            (setq should-be-opaque t))))
      ;;      nil 'visible)
      ;;     ;; Set alpha based on whether Claude or book is showing
      ;;     (if should-be-opaque
      ;;         (set-frame-parameter nil 'alpha '(100 100))   ;; opaque when reading
      ;;       (set-frame-parameter nil 'alpha '(80 50)))))    ;; transparent otherwise
      ;;
      ;; (add-hook 'window-configuration-change-hook #'mr-x/adjust-frame-alpha-for-focus)


      ;;; GPTel - Quick AI queries without launching a full agent

      (use-package gptel
        :ensure t
        :config
        ;; Use Ollama (local, free)
        (setq gptel-backend (gptel-make-ollama "Ollama"
                              :host "localhost:11434"
                              :stream t
                              :models '(llama3.2)))
        (setq gptel-model 'llama3.2))

      ;; GPTel-Quick - Instant word/region lookup in popup or echo area
      (use-package gptel-quick
        :ensure (:host github :repo "karthink/gptel-quick")
        :after gptel
        :config
        (setq gptel-quick-timeout 15)
        (setq gptel-quick-word-count 50))

      ;; Ensure Ollama is running before making requests
      (defun mr-x/ensure-ollama ()
        "Start Ollama if it's not already running. Returns t when ready."
        (unless (ignore-errors
                  (let ((proc (open-network-stream "ollama-check" nil "localhost" 11434)))
                    (delete-process proc)
                    t))
          (message "Starting Ollama...")
          (start-process "ollama" nil "ollama" "serve")
          (sleep-for 2)
          (unless (ignore-errors
                    (let ((proc (open-network-stream "ollama-check" nil "localhost" 11434)))
                      (delete-process proc)
                      t))
            (user-error "Ollama failed to start")))
        t)

      ;;; Quick Ask - context-aware AI popup powered by agent-shell

      (require 'quick-ask-scroll)

      ;; Session manager — hidden persistent agent-shell buffer
      (defvar mr-x/quick-ask--shell-buffer nil
        "The hidden agent-shell buffer used by Quick Ask.")

      (defun mr-x/quick-ask--session-healthy-p (buf)
        "Return non-nil if BUF is a healthy agent-shell session."
        (and buf
             (buffer-live-p buf)
             (with-current-buffer buf
               (and (boundp 'shell-maker--config)
                    shell-maker--config
                    (let ((proc (get-buffer-process (current-buffer))))
                      (and proc (process-live-p proc)))))))

      (defun mr-x/quick-ask--kill-zombie (buf)
        "Kill zombie agent-shell buffer BUF and reset state."
        (when (and buf (buffer-live-p buf))
          (message "Quick Ask: killing zombie session %s" buf)
          (let ((kill-buffer-query-functions nil))
            (kill-buffer buf)))
        (setq mr-x/quick-ask--shell-buffer nil))

      (defvar mr-x/quick-ask--sessions (make-hash-table :test #'equal)
        "Hidden Quick Ask sessions, one per project root.")

      (defun mr-x/quick-ask--project-directory (&optional dir)
        "The root of DIR's project, else DIR; home for remote or missing DIR.
      Quick Ask's agent runs there, so it can read the project it is asked about."
        (let ((dir (and dir (not (file-remote-p dir)) (file-directory-p dir) dir)))
          (file-name-as-directory
           (file-truename
            (or (and dir (ignore-errors
                           (when-let ((project (project-current nil dir)))
                             (project-root project))))
                dir
                "~")))))

      (defun mr-x/quick-ask--ensure-session (&optional dir)
        "Return a healthy agent-shell buffer for DIR's project, creating one if needed.
      It also becomes `mr-x/quick-ask--shell-buffer', the session abort and
      continue-in-chat act on."
        (let* ((root (mr-x/quick-ask--project-directory dir))
               (buf (gethash root mr-x/quick-ask--sessions)))
          (setq mr-x/quick-ask--shell-buffer
                (if (mr-x/quick-ask--session-healthy-p buf)
                    buf
                  (when buf (mr-x/quick-ask--kill-zombie buf))
                  (mr-x/quick-ask--start-session root)))
          (mr-x/quick-ask--track-response mr-x/quick-ask--shell-buffer)
          mr-x/quick-ask--shell-buffer))

      (defvar-local mr-x/quick-ask--response-chunks nil
        "Newest-first (MESSAGE-ID . RAW-TEXT) chunks from this shell's turn.")
      (defvar-local mr-x/quick-ask--response-subscription nil
        "Subscription capturing original Markdown before chat renders it.")

      (defvar-local mr-x/quick-ask--stream-target nil
        "Quick Ask buffer currently receiving this shell's visible text.")

      (defun mr-x/quick-ask--capture-response (event)
        "Capture raw agent messages from EVENT in the current shell buffer."
        (pcase (map-elt event :event)
          ('input-submitted (setq mr-x/quick-ask--response-chunks nil))
          ('agent-message-chunk
           (when-let ((text (map-nested-elt event '(:data :text-chunk))))
             (unless (string-empty-p text)
               (push (cons (map-elt (agent-shell--state) :chunked-group-count)
                           (substring-no-properties text))
                     mr-x/quick-ask--response-chunks)
               (when (buffer-live-p mr-x/quick-ask--stream-target)
                 (let ((shell (current-buffer)) (chunks mr-x/quick-ask--response-chunks))
                   (with-current-buffer mr-x/quick-ask--stream-target
                     (when (and (eq mr-x/quick-ask--phase 'waiting)
                                (not mr-x/quick-ask--thread-session)
                                (eq shell mr-x/quick-ask--shell-buffer))
                       (mr-x/quick-ask--append-answer
                        (concat (when (and (cdr chunks) (not (equal (caar chunks) (caadr chunks))))
                                  "\n\n")
                                (cdar chunks))))))))))))

      (defun mr-x/quick-ask--track-response (shell)
        "Capture SHELL's raw messages once, for the lifetime of the session."
        (when (buffer-live-p shell)
          (with-current-buffer shell
            (unless mr-x/quick-ask--response-subscription
              (setq mr-x/quick-ask--response-subscription
                    (agent-shell-subscribe-to
                     :shell-buffer shell :on-event #'mr-x/quick-ask--capture-response))))))

      (defun mr-x/quick-ask--start-session (&optional dir)
        "Create a hidden agent-shell session in DIR's project. Returns the buffer."
        (let* ((root (mr-x/quick-ask--project-directory dir))
               (default-directory root))
          (condition-case err
              (setq mr-x/quick-ask--shell-buffer
                    (mr-x/agent-shell-direct-acp-call
                     (lambda ()
                       (agent-shell--start
                        :config agent-shell-preferred-agent-config
                        :no-focus t
                        :new-session t))))
            (error
             (message "Quick Ask: agent-shell--start failed: %s" (error-message-string err))
             (setq mr-x/quick-ask--shell-buffer nil)
             nil))
          (when mr-x/quick-ask--shell-buffer
            (with-current-buffer mr-x/quick-ask--shell-buffer
              ;; DON'T rename — shell-maker-buffer looks up by name internally,
              ;; renaming breaks shell-maker--process lookup
              ;; Hide this background session from the agent panel buffer list.
              (major-pane-exclude-buffer)
              (puthash root (current-buffer) mr-x/quick-ask--sessions)
              (setq-local mr-x/quick-ask--session-root root)
              (add-hook 'kill-buffer-hook #'mr-x/quick-ask--forget-session nil t)))
          mr-x/quick-ask--shell-buffer))

      (defvar-local mr-x/quick-ask--session-root nil
        "Project root of this hidden Quick Ask session.")

      (defun mr-x/quick-ask--forget-session ()
        "Drop the current buffer from the Quick Ask session table."
        (let ((buf (current-buffer)))
          (when (eq (gethash mr-x/quick-ask--session-root mr-x/quick-ask--sessions) buf)
            (remhash mr-x/quick-ask--session-root mr-x/quick-ask--sessions))
          (when (eq mr-x/quick-ask--shell-buffer buf)
            (setq mr-x/quick-ask--shell-buffer nil))))

      ;; Pre-warm session on startup for instant first response
      (add-hook 'elpaca-after-init-hook #'mr-x/quick-ask--start-session)

      (defun mr-x/quick-ask--reset-session ()
        "Kill the hidden Quick Ask session. Next question starts fresh."
        (interactive)
        (when (and mr-x/quick-ask--shell-buffer
                   (buffer-live-p mr-x/quick-ask--shell-buffer))
          (kill-buffer mr-x/quick-ask--shell-buffer))
        (setq mr-x/quick-ask--shell-buffer nil)
        (message "Quick Ask session reset"))

      ;; Popup buffer-local variables
      (defvar-local mr-x/quick-ask--input-start nil
        "Marker for start of editable text region.")
      (defvar-local mr-x/quick-ask--input-end nil
        "Marker for end of editable text region.")
      (defvar-local mr-x/quick-ask--phase 'input
        "Current phase: input or response.")
      (defvar-local mr-x/quick-ask--field-overlay nil
        "Overlay for the text input field.")
      (defvar-local mr-x/quick-ask--question nil
        "The question that was asked (saved for piping).")
      (defvar-local mr-x/quick-ask--response nil
        "The raw response text (saved for piping).")
      (defvar-local mr-x/quick-ask--heartbeat nil
        "Agent Shell heartbeat for the editable prompt during a turn.")
      (defvar-local mr-x/quick-ask--turn-subscription nil
        "Subscription token for turn-complete events.")

      ;; Context picker
      (defvar-local mr-x/quick-ask--source-origin nil
        "Origin captured before the source selection or buffer disappears.")
      (defvar-local mr-x/quick-ask--source-context nil
        "Selected source text without review gutters or padding.")
      (defvar-local mr-x/quick-ask--posframe nil
        "Non-nil when the response is displayed in a child frame.")

      (defvar-local mr-x/quick-ask--context-items nil
        "List of context plists: ((:type TYPE :label LABEL :content CONTENT) ...)")
      (defvar mr-x/quick-ask-context-functions nil
        "Called with no arguments in the buffer Quick Ask starts from.
Each returns a context item (:type SYMBOL :label STRING :content STRING) or nil.")
      (defvar-local mr-x/quick-ask--source-buffer nil
        "The buffer that was current when Quick Ask was invoked.")
      (defvar-local mr-x/quick-ask--source-region nil
        "Cons of (BEG . END) if region was active, nil otherwise.")

      ;; The thread: one box holds a conversation.  Outside a review its exchanges
      ;; are kept here and each follow-up goes to the same hidden session.  Inside
      ;; one the review's thread is the record, and the box shows what was added
      ;; since it opened.
      (defvar-local mr-x/quick-ask--exchanges nil
        "The (QUESTION . ANSWER) pairs this box has answered, oldest first.
In a review a finished answer is (QUESTION ANSWER ID), ID its thread entry.")
      (defvar-local mr-x/quick-ask--thread-session nil
        "The review session this box asks through, or nil outside a review.")
      (defvar-local mr-x/quick-ask--mine nil
        "Ids of the thread's question entries this box asked.  It shows only those.")
      (defvar-local mr-x/quick-ask--stale nil
        "(QUESTION . LINE) for questions that were never asked, kept on screen.")
      (defvar-local mr-x/quick-ask--typed nil
        "Text typed in the input line when a redraw took it, put back by the next one.")
      (defvar-local mr-x/quick-ask--awaiting nil
        "The review question just sent, as (TEXT . LAST-ID-BEFORE), until its entry is claimed.")
      (defvar-local mr-x/quick-ask--drawn-key nil
        "What the box last drew from the thread, so a streamed chunk does not redraw it.")
      (defvar-local mr-x/quick-ask--context-sent nil
        "The context items the session was last given; a follow-up sends them only when changed.")
      (defvar mr-x/quick-ask--submitting nil
        "Non-nil while a review question is being handed to the thread.")

      (defun mr-x/quick-ask--attach-file ()
        "Attach a file's contents as context."
        (interactive)
        (let* ((file (read-file-name "Attach file: "))
               (size (file-attribute-size (file-attributes file))))
          (when (> size 102400)
            (unless (y-or-n-p (format "File is %dKB — attach truncated (100KB max)? " (/ size 1024)))
              (user-error "Cancelled")))
          (let ((content (with-temp-buffer
                           (insert-file-contents file nil 0 (min size 102400))
                           (when (> size 102400)
                             (goto-char (point-max))
                             (insert "\n... [truncated at 100KB]"))
                           (buffer-string))))
            (push (list :type 'file
                        :label (abbreviate-file-name file)
                        :content content)
                  mr-x/quick-ask--context-items)
            (mr-x/quick-ask--update-context-display))))

      (defun mr-x/quick-ask--attach-buffer ()
        "Attach the source buffer's contents as context."
        (interactive)
        (unless (and mr-x/quick-ask--source-buffer
                     (buffer-live-p mr-x/quick-ask--source-buffer))
          (user-error "Source buffer no longer exists"))
        (let* ((buf mr-x/quick-ask--source-buffer)
               (name (buffer-name buf))
               (content (with-current-buffer buf
                          (let ((lines (count-lines (point-min) (point-max))))
                            (if (> lines 500)
                                (concat (buffer-substring-no-properties
                                         (point-min)
                                         (save-excursion
                                           (goto-char (point-min))
                                           (forward-line 500)
                                           (point)))
                                        "\n... [truncated at 500 lines]")
                              (buffer-substring-no-properties (point-min) (point-max)))))))
          (push (list :type 'buffer :label name :content content)
                mr-x/quick-ask--context-items)
          (mr-x/quick-ask--update-context-display)))

      (defun mr-x/quick-ask--attach-region ()
        "Attach the region that was active when Quick Ask was invoked."
        (interactive)
        (unless mr-x/quick-ask--source-region
          (user-error "No region was active when Quick Ask was invoked"))
        (unless (and mr-x/quick-ask--source-buffer
                     (buffer-live-p mr-x/quick-ask--source-buffer))
          (user-error "Source buffer no longer exists"))
        (let* ((buf mr-x/quick-ask--source-buffer)
               (beg (car mr-x/quick-ask--source-region))
               (end (cdr mr-x/quick-ask--source-region))
               (content (with-current-buffer buf
                          (buffer-substring-no-properties beg end)))
               (line-beg (with-current-buffer buf
                           (line-number-at-pos beg)))
               (line-end (with-current-buffer buf
                           (line-number-at-pos end)))
               (label (format "%s (lines %d-%d)"
                              (buffer-name buf) line-beg line-end)))
          (push (list :type 'region :label label :content content)
                mr-x/quick-ask--context-items)
          (mr-x/quick-ask--update-context-display)))

      (defun mr-x/quick-ask--attach-recall ()
        "Attach an agent-recall transcript as context."
        (interactive)
        (unless (fboundp 'agent-recall--list-transcripts)
          (user-error "agent-recall not loaded"))
        (let* ((transcripts (agent-recall--list-transcripts))
               (selection (completing-read "Attach transcript: "
                                           (mapcar #'car transcripts) nil t))
               (file (cdr (assoc selection transcripts)))
               (content (with-temp-buffer
                          (insert-file-contents file)
                          (let ((str (buffer-string)))
                            (if (> (length str) 5000)
                                (concat (substring str 0 5000)
                                        "\n... [truncated at 5000 chars]")
                              str)))))
          (push (list :type 'recall :label selection :content content)
                mr-x/quick-ask--context-items)
          (mr-x/quick-ask--update-context-display)))

      (defun mr-x/quick-ask--detach-all ()
        "Remove all attached context."
        (interactive)
        (setq mr-x/quick-ask--context-items nil)
        (mr-x/quick-ask--update-context-display)
        (message "All context detached"))

      (defvar-local mr-x/quick-ask--context-end nil
        "End of the question card's context row, which attaching rewrites.")

      (defun mr-x/quote-answer-at-prompt ()
        "Quote a selected Quick Ask or review answer in its own draft.
Return non-nil when handled.  Other sources keep their usual capture target."
        (let* ((quick (derived-mode-p 'mr-x/quick-ask-mode))
               (chat (derived-mode-p 'diff-haven-chat-mode))
               (selection (and (or quick chat) (agent-shell-refs--selection))))
          (when selection
            (pcase-let* ((`(,beg . ,end) selection)
                         (start (if quick mr-x/quick-ask--input-start
                                  diff-haven-thread-view--input-start))
                         (text (string-trim-right (buffer-substring-no-properties beg end))))
              (unless (and start (<= end start) (not (string-blank-p text))
                           (if quick
                               (and (eq mr-x/quick-ask--phase 'response)
                                    (not (text-property-not-all beg end 'display-line-numbers-disable nil)))
                             (let ((id (get-text-property beg 'diff-haven-answer-id)))
                               (and id (not (text-property-not-all beg end 'diff-haven-answer-id id))))))
                (user-error "Select text in an answer to quote it"))
              (when (and (bound-and-true-p evil-local-mode) (evil-visual-state-p))
                (evil-exit-visual-state))
              (deactivate-mark)
              (when (and quick (window-live-p mr-x/quick-ask--prompt-window))
                (select-window mr-x/quick-ask--prompt-window 'norecord))
              (goto-char (if quick (1- mr-x/quick-ask--input-end) (point-max)))
              (agent-shell-refs-insert-quote text start
                                             (if quick (length (mr-x/quick-ask--header-items))
                                               (length diff-haven-thread-view--chips)))
              (when (bound-and-true-p evil-local-mode) (evil-insert-state))
              t))))

      (defun mr-x/attachment-chip (type label index)
        "Keep the icon, number and LABEL together when a row wraps."
        (subst-char-in-string ?\s ?\u00a0 (agent-shell-refs-chip type label index)))

      (defun mr-x/attachment-spacing ()
        "Display the nonbreaking spaces inside chips without underlining."
        (setq-local nobreak-char-display nil))
      (add-hook 'mr-x/quick-ask-mode-hook #'mr-x/attachment-spacing)
      (add-hook 'diff-haven-chat-mode-hook #'mr-x/attachment-spacing)

      (defvar-local mr-x/quick-ask--scopes nil
        "Available review scopes in cycling order, current scope first.")

      (defun mr-x/quick-ask--review-scopes (session region diff)
        "Capture SESSION's scope choices before moving away from the source.
      REGION and DIFF describe a selection, when there is one."
        (require 'diff-haven-thread-agent)
        (let* ((panel (bound-and-true-p diff-haven-panel--session))
               (index (if panel (or (get-text-property (point) 'diff-haven-file)
                                    (diff-haven-session-current session))
                        diff-haven-pane--file-index))
               (file (and index (< index (length (diff-haven-session-files session)))
                          (diff-haven-thread-agent-scope session index
                                                        (unless panel diff-haven-pane--side))))
               (all (diff-haven-thread-agent-scope session))
               (selection
                (when (and region (not panel))
                  (let* ((chip (diff-haven-thread-chip-here (car region) (cdr region)))
                         (start (plist-get chip :start))
                         (end (plist-get chip :end)))
                    (append chip
                            (list :diff diff
                                  :label (format "Selection · %s:%s"
                                                 (file-name-nondirectory (plist-get chip :path))
                                                 (if (equal start end) start (format "%s–%s" start end)))))))))
          (delq nil (if panel (list all file) (list selection file all)))))

      (defun mr-x/quick-ask-cycle-scope ()
        "Cycle the current draft through its available review scopes."
        (interactive)
        (when mr-x/quick-ask--request (user-error "The attached conversation has a fixed scope"))
        (unless (cdr mr-x/quick-ask--scopes)
          (user-error "No other review scope available"))
        (unless (memq mr-x/quick-ask--phase '(input response))
          (user-error "Wait for the answer before changing scope"))
        (setq mr-x/quick-ask--scopes (append (cdr mr-x/quick-ask--scopes)
                                             (list (car mr-x/quick-ask--scopes))))
        (mr-x/quick-ask--update-context-display))

      (defvar mr-x/quick-ask-scope-map
        (let ((map (make-sparse-keymap)))
          (define-key map [down-mouse-1] #'ignore)
          (define-key map [mouse-1] #'mr-x/quick-ask-cycle-scope)
          map)
        "Click a review scope to change it without moving point.")

      (defun mr-x/quick-ask--scope-chip (chip index)
        "Display CHIP as the scope for the next question."
        (let* ((label (plist-get chip :label))
               (display (mr-x/review-chip chip index))
               (next (cadr mr-x/quick-ask--scopes))
               (props (when next
                        (list 'keymap mr-x/quick-ask-scope-map 'pointer 'hand
                              'mouse-face 'highlight
                              'help-echo (concat (when-let ((path (plist-get chip :path)))
                                                   (concat path "\n"))
                                                 "Click or press SPC q in normal state for "
                                                 (plist-get next :label))))))
          (add-text-properties 0 (length display) props display)
          (apply #'propertize label 'display display props)))

      (defun mr-x/review-chip (chip index)
        "Show CHIP in the color of reference INDEX."
        (mr-x/attachment-chip
         (if (plist-get chip :scope) 'file 'code)
         (or (plist-get chip :label)
             (format "%s:%s" (file-name-nondirectory (or (plist-get chip :path) "?"))
                     (diff-haven-thread-view--lines (plist-get chip :start) (plist-get chip :end))))
         index))

      (defun mr-x/quick-ask--context-chip (item index)
        "Display ITEM as reference INDEX, keeping its full label for copying."
        (let* ((label (plist-get item :label))
               (type (pcase (plist-get item :type)
                       ('region (cond (mr-x/quick-ask--thread-session 'code)
                                      ((buffer-live-p mr-x/quick-ask--source-buffer)
                                       (with-current-buffer mr-x/quick-ask--source-buffer
                                         (agent-shell-refs--detect-type)))
                                      (t 'text)))
                       ('file 'file)
                       ('recall 'quote)
                       (_ 'text)))
               (short (if (memq (plist-get item :type) '(file region))
                          (file-name-nondirectory label)
                        (agent-shell-refs--truncate label agent-shell-refs-pill-snippet-length))))
          (propertize label 'display (mr-x/attachment-chip type short index) 'help-echo label)))

      (defun mr-x/quick-ask--header-items ()
        "Show the active scope first, followed by additional attachments."
        (let ((items (reverse mr-x/quick-ask--context-items))
              (scope (car mr-x/quick-ask--scopes)))
          (if (not scope) items
            (cons (list :type 'scope :label (plist-get scope :label))
                  (seq-remove (lambda (item)
                                (or (plist-get item :auto-selection)
                                    (and (plist-get scope :scope)
                                         (eq (plist-get item :type) 'walkthrough))))
                              items)))))

      (defun mr-x/quick-ask--context-label ()
        "Show attachments in capture order and the review location or project root."
        (let* ((origin (and mr-x/quick-ask--thread-session
                            (plist-get mr-x/quick-ask--source-origin :label)))
               (items (mr-x/quick-ask--header-items))
               (chips (cl-loop for item in items for index from 1
                               collect (if (eq (plist-get item :type) 'scope)
                                           (mr-x/quick-ask--scope-chip (car mr-x/quick-ask--scopes) index)
                                         (mr-x/quick-ask--context-chip item index))))
               (location (or origin (abbreviate-file-name
                                     (directory-file-name
                                      (mr-x/quick-ask--project-directory default-directory))))))
          ;; A selected review region already names its source.
          (string-join (delq nil (list (and chips (string-join chips " "))
                                       (unless (or mr-x/quick-ask--scopes (member origin chips)) location)))
                       "  /  ")))

      (defun mr-x/quick-ask--update-context-display ()
        "Rewrite the card's context row to show what is attached."
        (require 'diff-haven-panel)
        (mr-x/quick-ask--unpin)
        (setq-local header-line-format nil)
        (let ((inhibit-read-only t))
          (save-excursion
            (when (markerp mr-x/quick-ask--context-end)
              (delete-region (point-min) mr-x/quick-ask--context-end))
            (goto-char (point-min))
            (insert (diff-haven-panel-ask-context (mr-x/quick-ask--context-label)))
            (when (eq mr-x/quick-ask--phase 'response)
              (add-text-properties (point-min) (point)
                                   '(read-only t front-sticky (read-only) display-line-numbers-disable t)))
            (setq mr-x/quick-ask--context-end (point-marker))))
        (mr-x/quick-ask--refit (current-buffer)))

      (defun mr-x/quick-ask--format-context-preamble ()
        "Build context string from attached items."
        (if (null mr-x/quick-ask--context-items)
            ""
          (concat "<context>\n"
                  (mapconcat
                   (lambda (item)
                     (let ((type (plist-get item :type))
                           (label (plist-get item :label))
                           (content (plist-get item :content)))
                       (format "## %s: %s\n%s\n"
                               (capitalize (symbol-name type))
                               label content)))
                   (reverse mr-x/quick-ask--context-items)
                   "\n")
                  "</context>\n\n")))

      (defconst mr-x/quick-ask--response-style
        (concat "<quick-ask-response-style>\n"
                "Answer in concise Markdown for a narrow reading pane. "
                "Lead with the direct answer. For multiple topics, use short ## headings "
                "with blank lines between sections; do not use bold paragraphs as headings. "
                "Keep paragraphs short. Use numbered lists for steps and bullets for parallel items. "
                "Use balanced backticks for code and fenced blocks for multiline examples. "
                "Keep literal quotes inside code; do not wrap prose in quotation marks or a code fence. "
                "Avoid tables and decorative symbols. A short, single-topic answer needs no heading.\n"
                "</quick-ask-response-style>\n\n")
        "Presentation instructions sent with each Quick Ask question.")

      ;; Input phase keymap
      (defvar mr-x/quick-ask-input-map
        (let ((map (make-sparse-keymap)))
          (define-key map (kbd "RET") #'mr-x/quick-ask--submit)
          (define-key map (kbd "<return>") #'mr-x/quick-ask--submit)
          (define-key map (kbd "C-c C-c") #'mr-x/quick-ask--submit)
          (define-key map (kbd "C-j") #'newline)
          (define-key map (kbd "S-RET") #'newline)
          (define-key map (kbd "S-<return>") #'newline)
          (define-key map (kbd "C-g") #'mr-x/quick-ask--cancel)
          ;; Context picker
          (define-key map (kbd "C-c f") #'mr-x/quick-ask--attach-file)
          (define-key map (kbd "C-c b") #'mr-x/quick-ask--attach-buffer)
          (define-key map (kbd "C-c r") #'mr-x/quick-ask--attach-region)
          (define-key map (kbd "C-c h") #'mr-x/quick-ask--attach-recall)
          (define-key map (kbd "C-c d") #'mr-x/quick-ask--detach-all)
          ;; Hide and bring back (SPC Q), or move between popup and bottom.
          (define-key map (kbd "C-c C-q") #'mr-x/quick-ask-hide)
          (define-key map (kbd "C-c C-t") #'mr-x/quick-ask-toggle-placement)
          (define-key map (kbd "C-c C-n") #'mr-x/quick-ask-slot-next)
          map)
        "Keymap for the text input field.")

      ;; Waiting phase keymap (active during "Waiting for Claude...")
      (defvar mr-x/quick-ask-waiting-map
        (let ((map (make-keymap)))
          (suppress-keymap map t)
          (define-key map (kbd "C-g") #'mr-x/quick-ask--abort)
          (define-key map (kbd "C-c C-q") #'mr-x/quick-ask-hide)
          (define-key map (kbd "C-c C-t") #'mr-x/quick-ask-toggle-placement)
          (define-key map (kbd "C-c C-n") #'mr-x/quick-ask-slot-next)
          (define-key map (kbd "C-c C-c") #'mr-x/quick-ask--abort)
          map)
        "Keymap while waiting for an answer.  C-g aborts.")

      (defun mr-x/quick-ask--busy ()
        "Keep the next draft in the field while the current answer arrives."
        (interactive)
        (user-error "Still answering. Your draft is here until you send it"))

      (defvar mr-x/quick-ask-waiting-field-map
        (let ((map (make-sparse-keymap)))
          (set-keymap-parent map mr-x/quick-ask-input-map)
          (dolist (key '("RET" "<return>" "s-RET" "s-<return>" "C-c C-c"))
            (define-key map (kbd key) #'mr-x/quick-ask--busy))
          (define-key map (kbd "C-g") #'mr-x/quick-ask--abort)
          map)
        "Keep editing and abort available without starting a second turn.")

      ;; Permission requests from the hidden agent: reads go through, the
      ;; rest ask in the box (lisp/quick-ask-permission.el).
      ;; C-c 1 / 2 / 3 target the visible request from any Emacs window.
      ;; SPC c 1 / 2 / 3 still use the shared queue, even with the box hidden.
      (require 'quick-ask-permission)

      (defun mr-x/quick-ask--queue-permission (permission)
        "Offer PERMISSION to SPC c 1 / 2 / 3 as well as the box."
        (when (and (boundp 'mr-x/pending-permissions-queue)
                   (fboundp 'mr-x/pending-permissions-update-legacy))
         (let ((tool-call (map-elt permission :tool-call))
              (respond (map-elt permission :respond)))
          (push (list :respond (lambda (option-id)
                                 (quick-ask-permission-drop permission)
                                 (funcall respond option-id))
                      :options (map-elt permission :options)
                      :tool-call tool-call :tool-call-id nil
                      :perm-id (map-elt tool-call :permission-request-id)
                      :buffer mr-x/quick-ask--shell-buffer)
                mr-x/pending-permissions-queue)
          (mr-x/pending-permissions-update-legacy)
          (message "Quick Ask permission: %s [SPC c 1=allow 2=deny 3=always]"
                   (map-elt tool-call :title)))))
      (add-hook 'quick-ask-permission-queued-functions #'mr-x/quick-ask--queue-permission)

      ;; Response phase keymap
      (defvar mr-x/quick-ask-response-map
        (let ((map (make-keymap)))
          (suppress-keymap map t)
          (define-key map (kbd "RET") #'mr-x/quick-ask--dismiss)
          (define-key map (kbd "<return>") #'mr-x/quick-ask--dismiss)
          (define-key map (kbd "C-g") #'mr-x/quick-ask--dismiss)
          (define-key map (kbd "j") #'next-line)
          (define-key map (kbd "k") #'previous-line)
          (define-key map (kbd "G") #'end-of-buffer)
          (define-key map (kbd "gg") #'beginning-of-buffer)
          (define-key map (kbd "C-n") #'next-line)
          (define-key map (kbd "C-p") #'previous-line)
          ;; New question with fresh session
          (define-key map (kbd "R") #'mr-x/quick-ask--reset-and-restart)
          ;; Surface hidden agent-shell buffer
          (define-key map (kbd "C") #'mr-x/quick-ask--surface-session)
          (define-key map (kbd "c") #'mr-x/quick-ask--surface-session)
          (define-key map (kbd "u") #'mr-x/quick-ask--park)
          ;; Request changes with this conversation attached.
          (define-key map (kbd "C-c C-f") #'mr-x/quick-ask-fix-from-answer)
          (define-key map (kbd "C-c C-q") #'mr-x/quick-ask-hide)
          (define-key map (kbd "C-c C-t") #'mr-x/quick-ask-toggle-placement)
          (define-key map (kbd "C-c C-n") #'mr-x/quick-ask-slot-next)
          map)
        "Keymap for response viewing. C-c C-k dismiss, R reset+again, C surface agent-shell.
C-c C-f composes a change request from this conversation.")

      (defun mr-x/quick-ask-clear-prompt ()
        "Clear the entire Quick Ask draft and leave point at its start."
        (interactive)
        (when (and mr-x/quick-ask--input-start mr-x/quick-ask--input-end)
          (when (window-live-p mr-x/quick-ask--prompt-window)
            (select-window mr-x/quick-ask--prompt-window 'norecord))
          (goto-char mr-x/quick-ask--input-start)
          ;; The field owns its final newline, even when empty.
          (delete-region (point) (1- mr-x/quick-ask--input-end))))

      ;; Match agent-shell in both Evil states. The follow-up field
      ;; inherits the input map.
      (dolist (map (list mr-x/quick-ask-input-map mr-x/quick-ask-response-map))
        (define-key map (kbd "s-<return>") #'mr-x/quick-ask--submit)
        (define-key map (kbd "s-RET") #'mr-x/quick-ask--submit)
        (define-key map (kbd "s-<backspace>") #'mr-x/quick-ask-clear-prompt)
        (define-key map (kbd "s-DEL") #'mr-x/quick-ask-clear-prompt))

      (define-minor-mode mr-x/quick-ask-open-mode
        "Dismiss Quick Ask or answer a visible permission request from any window."
        :global t
        :group 'convenience
        :keymap (let ((map (make-sparse-keymap)))
                  (define-key map (kbd "C-c C-k") #'mr-x/quick-ask--dismiss)
                  map))

      (defun mr-x/quick-ask--closed ()
        "Release the dismissal key and any pending hidden-box notice."
        (mr-x/quick-ask-open-mode -1)
        (when mr-x/quick-ask-notification (mr-x/quick-ask--notify nil)))

      ;; Major mode
      (define-derived-mode mr-x/quick-ask-mode fundamental-mode "QuickAsk"
        "Major mode for Quick Ask popup."
        (require 'diff-haven-panel)
        (when (boundp 'mr-x/agent-shell-prompt-divider--string)
          (setq-local diff-haven-panel-ask-divider
                      (car (split-string mr-x/agent-shell-prompt-divider--string "\n"))))
        (when (facep 'mr-x/agent-shell-prompt-busy)
          (setq-local diff-haven-panel-ask-busy-face
                      '(mr-x/agent-shell-prompt-busy diff-haven-prompt)))
        (setq-local mode-line-format nil)
        (setq-local cursor-type 'bar)
        (visual-line-mode 1)
        (setq-local word-wrap t)
        (setq-local wrap-prefix "  ")
        ;; A question is prose: the global completion sources (Elisp
        ;; symbols, keywords, abbrevs) only pop up noise while typing it.
        (setq-local corfu-auto nil)
        ;; File links in the answer open where the question came from, not
        ;; in the card's own window (see `mr-x/quick-ask--open-file').
        (setq-local agent-shell-markdown-open-file-function #'mr-x/quick-ask--open-file)
        ;; The box has no mode line, so it shows the evil state itself.
        (add-hook 'post-command-hook #'mr-x/quick-ask--show-state nil t))

      (defvar-local mr-x/quick-ask--state-overlay nil
        "Overlay holding the evil state tag at the left of the footer.")

      (defun mr-x/quick-ask--state-tag ()
        "The mode line's Evil state tag at the card's normal text height."
        (let ((tag (or (ignore-errors
                         (and (fboundp 'doom-modeline-segment--modals)
                              (format-mode-line (doom-modeline-segment--modals))))
                       (and (boundp 'evil-mode-line-tag) (format-mode-line evil-mode-line-tag))
                       "")))
          (when (and (display-graphic-p) (not (string-empty-p tag)))
            (add-face-text-property 0 (length tag) (list :height (face-attribute 'default :height)) nil tag))
          tag))

      (defun mr-x/quick-ask--show-state ()
        "Put the evil state tag at the left edge of this box's footer row.
      The footer's keycap row is marked with `diff-haven-ask-footer'."
        (when (derived-mode-p 'mr-x/quick-ask-mode)
          (let ((row (text-property-any (point-min) (point-max) 'diff-haven-ask-footer t)))
            (if (not row)
                (when (overlayp mr-x/quick-ask--state-overlay)
                  (delete-overlay mr-x/quick-ask--state-overlay))
              (unless (and (overlayp mr-x/quick-ask--state-overlay)
                           (overlay-buffer mr-x/quick-ask--state-overlay))
                (setq mr-x/quick-ask--state-overlay (make-overlay row row nil t)))
              (move-overlay mr-x/quick-ask--state-overlay row row)
              (let ((tag (mr-x/quick-ask--state-tag)))
                (unless (equal tag (overlay-get mr-x/quick-ask--state-overlay 'before-string))
                  (overlay-put mr-x/quick-ask--state-overlay 'before-string tag)))))))

      (defvar mr-x/quick-ask-follow-up-map
        (let ((map (make-sparse-keymap)))
          (set-keymap-parent map mr-x/quick-ask-input-map)
          (define-key map (kbd "C-c C-f") #'mr-x/quick-ask-fix-from-answer)
          map)
        "Input bindings plus the answer actions in Evil normal state.")

      ;; Evil integration
      (with-eval-after-load 'evil
        (evil-set-initial-state 'mr-x/quick-ask-mode 'insert)
        (evil-define-key* 'normal mr-x/quick-ask-response-map
          (kbd "RET") #'mr-x/quick-ask--dismiss
          (kbd "R") #'mr-x/quick-ask--reset-and-restart
          (kbd "C") #'mr-x/quick-ask--surface-session
          (kbd "c") #'mr-x/quick-ask--surface-session
          (kbd "u") #'mr-x/quick-ask--park
          (kbd "j") #'next-line
          (kbd "k") #'previous-line
          (kbd "G") #'end-of-buffer
          (kbd "gg") #'beginning-of-buffer)
        ;; Evil looks up the active local map at point. The field overlay
        ;; replaces the response map when leaving insert on a follow-up.
        (evil-set-auxiliary-keymap
         mr-x/quick-ask-follow-up-map 'normal
         (evil-get-auxiliary-keymap mr-x/quick-ask-response-map 'normal)))

      ;; Share the chat renderer so prose, links and code keep their formatting.
      (defun mr-x/quick-ask--render-markdown ()
        "Render Markdown in the current buffer's accessible answer region."
        (require 'agent-shell-markdown)
        (agent-shell-markdown-replace-markup :complete t :render-images nil))

      ;; The box can be waiting for a review agent before a shell exists.
      ;; Give it its own clock, using Agent Shell's cadence and frame selector.
      (defvar agent-shell--state)

      (defun mr-x/quick-ask--stop-thinking-animation ()
        "Stop the prompt heartbeat before replacing or reusing the card."
        (when mr-x/quick-ask--heartbeat
          (agent-shell-heartbeat-stop :heartbeat mr-x/quick-ask--heartbeat)
          (setq mr-x/quick-ask--heartbeat nil)))

      (defun mr-x/quick-ask--start-thinking-animation ()
        "Animate only the live prompt prefix, without touching the draft."
        (require 'agent-shell-heartbeat)
        (require 'agent-shell-chat-mode)
        (add-hook 'change-major-mode-hook #'mr-x/quick-ask--stop-thinking-animation nil t)
        (add-hook 'kill-buffer-hook #'mr-x/quick-ask--stop-thinking-animation nil t)
        (let ((buffer (current-buffer)))
          (agent-shell-heartbeat-make
           :start t
           :on-heartbeat
           (lambda (_beat status)
             (when (and (eq status 'busy) (buffer-live-p buffer))
               (with-current-buffer buffer
                 (let* ((agent-shell--state (list (cons :heartbeat mr-x/quick-ask--heartbeat)))
                        (frame (agent-shell-chat--busy-frame)))
                   (mr-x/quick-ask--set-field-prefix
                    t (and frame (propertize frame 'face 'agent-shell-secondary))))))))))

      ;; Commands
      (defun mr-x/quick-ask--cancel ()
        "Cancel and close the popup."
        (interactive)
        (mr-x/quick-ask--dismiss)
        (message "Cancelled"))

      (defun mr-x/quick-ask--abort ()
        "Abort waiting for Claude and close the popup.
  Cleans up the subscription, timer, and optionally interrupts the shell process."
        (interactive)
        (message "Quick Ask: aborting...")
        ;; A review question still waiting for its agent is dropped with the box.
        (when (and mr-x/quick-ask--thread-session mr-x/quick-ask--awaiting
                   (diff-haven-thread-waiting-p mr-x/quick-ask--thread-session))
          (let ((mr-x/quick-ask--submitting t))
            (diff-haven-thread-cancel-waiting mr-x/quick-ask--thread-session)))
        (mr-x/quick-ask--stop-thinking-animation)
        ;; Unsubscribe from turn-complete
        (when mr-x/quick-ask--turn-subscription
          (ignore-errors
            (agent-shell-unsubscribe :subscription mr-x/quick-ask--turn-subscription))
          (setq mr-x/quick-ask--turn-subscription nil))
        ;; Interrupt the shell-maker process if it's running
        (when (and mr-x/quick-ask--shell-buffer
                   (not mr-x/quick-ask--thread-session)
                   (buffer-live-p mr-x/quick-ask--shell-buffer))
          (let ((proc (get-buffer-process mr-x/quick-ask--shell-buffer)))
            (when (and proc (process-live-p proc))
              (ignore-errors (interrupt-process proc))
              (message "Quick Ask: interrupted agent-shell process"))))
        (mr-x/quick-ask--dismiss)
        (message "Quick Ask: aborted"))

      (defun mr-x/quick-ask--dismiss ()
        "Close Quick Ask and restore focus to its source window."
        (interactive)
        (let ((buf (get-buffer "*quick-ask*")))
          (when (buffer-live-p buf)
            (let* ((source (buffer-local-value 'mr-x/quick-ask--source-buffer buf))
                   (source-window (and (buffer-live-p source)
                                       (get-buffer-window source t)))
                   (child (buffer-local-value 'mr-x/quick-ask--posframe buf))
                   (pane (buffer-local-value 'mr-x/quick-ask--pane buf)))
              (with-current-buffer buf
                (mr-x/quick-ask--unpin)
                (mr-x/quick-ask--return-pane)
                (when (and child (fboundp 'posframe-hide))
                  (posframe-hide buf)))
              ;; A window shared with the review chat goes back to the chat.
              (mr-x/quick-ask--slot-leave buf)
              ;; Do not quit the child frame's sole window.
              (dolist (window (get-buffer-window-list buf nil t))
                (unless (frame-parameter (window-frame window) 'parent-frame)
                  (quit-window nil window)))
              (kill-buffer buf)
              (when (and (or child pane) (window-live-p source-window))
                (select-window source-window)
                (when (display-graphic-p (window-frame source-window))
                  (select-frame-set-input-focus (window-frame source-window))))))))

      (defun mr-x/quick-ask--park ()
        "Park the question with its captured text and source origin."
        (interactive)
        (require 'syzygy-park)
        (let ((question (or mr-x/quick-ask--question
                            (user-error "No question to park")))
              (context mr-x/quick-ask--source-context)
              (origin mr-x/quick-ask--source-origin)
              (source mr-x/quick-ask--source-buffer))
          (if (buffer-live-p source)
              (with-current-buffer source (syzygy-park question context origin))
            (syzygy-park question context origin))
          (mr-x/quick-ask--dismiss)))

      (defun mr-x/quick-ask--copy ()
        "Copy the answer and dismiss the response."
        (interactive)
        (kill-new (or mr-x/quick-ask--response ""))
        (mr-x/quick-ask--dismiss)
        (message "Response copied"))

      (defvar-local mr-x/quick-ask--scroll-limit nil
        "How far the popup may scroll, as (START . VSCROLL); nil is no limit.
      At the limit the card's last row sits on the popup's bottom edge.  A
      card that fits whole has its start and 0, and cannot scroll.")

      (defun mr-x/quick-ask--content-pixels (buf)
        "Pixel height of BUF's card in its posframe, or nil if not measurable.
      Measured after a redisplay: a child frame not yet drawn reports 0 px."
        (let* ((frame (and (boundp 'posframe--frame) (buffer-local-value 'posframe--frame buf)))
               (window (and (frame-live-p frame) (frame-root-window frame))))
          (when (window-live-p window)
            (redisplay t)
            ;; To the end: the last row's padding lives on its newline.
            (let ((px (cdr (window-text-pixel-size window nil nil))))
              (and (integerp px) (> px 0) px)))))

      (defun mr-x/quick-ask--content-lines (buf)
        "Lines of frame height BUF's posframe needs to show all of it.
      Never less than twice the buffer's line count when it cannot be measured."
        (let ((px (mr-x/quick-ask--content-pixels buf))
              (frame (and (boundp 'posframe--frame) (buffer-local-value 'posframe--frame buf))))
          (if (and px (frame-live-p frame))
              (ceiling (/ (float px) (frame-char-height frame)))
            (* 2 (with-current-buffer buf (count-lines (point-min) (point-max)))))))

      (defun mr-x/quick-ask--measure-scroll-limit (window fits &optional end)
        "The scroll limit of the card in WINDOW; FITS means it shows whole."
        (with-current-buffer (window-buffer window)
          (if fits (cons (point-min) 0)
            ;; The body mask hides the spacer's newline. Reserve its height
            ;; explicitly so even the last page clears the prompt divider.
            (let* ((gap (and (eq window mr-x/quick-ask--body) end (> end (point-min))
                             (get-text-property (1- end) 'diff-haven-ask-padding)
                             (get-text-property (1- end) 'line-height)))
                   (body (max 1 (- (window-body-height window t) (or gap 0))))
                   (first (car (window-parameter window 'mr-x/quick-ask-range)))
                   (bottom (or end (point-max))))
              (pcase-let ((`(,_ ,height ,start)
                           (window-text-pixel-size window (cons bottom (- body)) bottom nil nil nil t)))
                (cond
                 ;; Never transfer a partial header row's offset to the question.
                 ((and first (< start first)) (cons first 0))
                 ;; Follow long answers from a whole visual row, including
                 ;; when the first visible line wraps. Manual scrolling is
                 ;; still pixel precise above this limit.
                 ((and gap (> height body))
                  (save-excursion
                    (goto-char start)
                    (vertical-motion 1 window)
                    (cons (if (and (< (point) bottom)
                                   (not (get-text-property (point) 'diff-haven-ask-padding)))
                              (point) start)
                          0)))
                 (t (cons start (max 0 (- height body))))))))))

      (defun mr-x/quick-ask--clamp-scroll (window &optional start)
        "Keep WINDOW from scrolling past the end of its card.
      On `window-scroll-functions', with the new START, for the scrolls
      redisplay makes itself; and on `pre-redisplay-functions', because a
      wheel scroll sets the window's start and vscroll directly, which
      runs no scroll hook."
        (with-current-buffer (window-buffer window)
          (let* ((range (window-parameter window 'mr-x/quick-ask-range))
                 (first (car range))
                 (to (or start (window-start window)))
                 (limit (cond ((and first (null (cdr range))) (cons first 0))
                              ((eq window mr-x/quick-ask--prompt-window)
                               (mr-x/quick-ask--measure-scroll-limit window nil (cdr range)))
                              (t mr-x/quick-ask--scroll-limit))))
            (when limit
              (let ((last (max (or first (point-min)) (car limit))))
                (cond ((and first (< to first))
                       (set-window-vscroll window 0 t)
                       (set-window-start window first t))
                      ((or (> to last)
                           (and (= to last) (> (window-vscroll window t) (cdr limit))))
                       ;; Forcing the start clears vscroll on the next redraw.
                       ;; Keep the last answer row fully visible while typing.
                       (set-window-start window last t)
                       (set-window-vscroll window (cdr limit) t t))
                      ((and start (< start last) (> (window-vscroll window t) 0))
                       (set-window-vscroll window 0 t))))))))

      (defcustom mr-x/quick-ask-placement 'float
        "Where Quick Ask opens: `float' uses an empty diff pane or a popup at point,
      `bottom' uses a window at the bottom of the frame, and `files' uses a
      window under a review's files panel (the bottom window if there is none).
      \\<mr-x/quick-ask-input-map>\\[mr-x/quick-ask-toggle-placement] moves an open one to the next place."
        :type '(choice (const :tag "Popup at point" float) (const :tag "Bottom window" bottom)
                       (const :tag "Review files frame" files))
        :group 'convenience)

      (defvar-local mr-x/quick-ask--placement nil
        "Where this Quick Ask is shown now; nil means `mr-x/quick-ask-placement'.")
      (defvar-local mr-x/quick-ask--hidden nil
        "Non-nil while this Quick Ask is hidden with its state kept.")

      (defvar mr-x/quick-ask-notification nil
        "What hidden Quick Ask has to say: `thinking', `ready', or nil.")
      (defvar mr-x/quick-ask-notify-functions nil
        "Called with the new `mr-x/quick-ask-notification' whenever it changes.")

      (defun mr-x/quick-ask--notify (note)
        "Set the hidden Quick Ask NOTE and tell `mr-x/quick-ask-notify-functions'."
        (setq mr-x/quick-ask-notification note)
        (pcase note
          ('ready (message "Quick Ask: answer ready (SPC Q)"))
          ('thinking (message "Quick Ask: still thinking; SPC Q brings it back")))
        (run-hook-with-args 'mr-x/quick-ask-notify-functions note))

      (defun mr-x/quick-ask--posframe-frame (buf)
        (and (boundp 'posframe--frame) (buffer-local-value 'posframe--frame buf)))

      (defun mr-x/quick-ask--fit-float (buf cap)
        "Size BUF's popup to its card, at most CAP lines, and limit its scrolling.
      posframe sizes by line count, but the card pads rows in pixels."
        (let ((frame (mr-x/quick-ask--posframe-frame buf))
              (px (mr-x/quick-ask--content-pixels buf)))
          (when (and (frame-live-p frame) px)
            ;; Hold the largest size seen during this showing. The current
            ;; geometry still wins if the available space gets smaller.
            (let* ((parent (frame-parent frame))
                   (ceiling (* cap (frame-char-height frame)))
                   ;; Even the minimum line count can exceed a short parent.
                   (ceiling (if parent (min ceiling (max 1 (- (frame-pixel-height parent) 4)))
                              ceiling))
                   (fits (<= px ceiling))
                   (target (with-current-buffer buf
                             (if mr-x/quick-ask--fixed-lines ceiling
                               (min ceiling (max px mr-x/quick-ask--float-height))))))
              (unless (= (frame-pixel-height frame) (+ target 2))
                (set-frame-height frame target nil t))
              (with-current-buffer buf
                (setq mr-x/quick-ask--float-height target
                      mr-x/quick-ask--float-full (= target ceiling))
                (setq mr-x/quick-ask--scroll-limit
                      (mr-x/quick-ask--measure-scroll-limit (frame-root-window frame) fits))
                (add-hook 'window-scroll-functions #'mr-x/quick-ask--clamp-scroll nil t)
                (add-hook 'pre-redisplay-functions #'mr-x/quick-ask--clamp-scroll nil t)))
            (mr-x/quick-ask--settle-float buf))))

      (defvar-local mr-x/quick-ask--source-rows nil
        "Frame pixel rows of the lines this Quick Ask is about, as (TOP . BOTTOM).
      The popup stays clear of them; nil when they could not be measured.")

      (defun mr-x/quick-ask--measure-source-rows (window start end)
        "The frame pixel rows START..END's lines take in WINDOW, as (TOP . BOTTOM).
      Lines scrolled out of WINDOW count from its edge.  Nil when nothing
      is drawn to measure, as in batch."
        (let* ((edges (window-pixel-edges window))
               ;; The same origin posframe measures point from.
               (origin (+ (nth 1 edges) (window-header-line-height window)
                          (if (fboundp 'window-tab-line-height) (window-tab-line-height window) 0)))
               (first (posn-at-point (max start (window-start window)) window))
               (last (posn-at-point end window)))
          (when (or first last)
            (cons (+ origin (if first (cdr (posn-x-y first)) 0))
                  (cond (last (+ origin (cdr (posn-x-y last))
                                 (with-selected-window window
                                   (save-excursion (goto-char end) (line-pixel-height)))))
                        ;; Scrolled off above: nothing to keep clear of.
                        ((< end (window-start window)) origin)
                        (t (nth 3 edges)))))))

      (defcustom mr-x/quick-ask-reserve-lines 14
        "Rows Quick Ask keeps clear when it places its popup over a review.
The place is chosen for a box at least this tall, so an answer that grows
into it does not make the box move."
        :type 'integer :group 'convenience)

      (defface mr-x/quick-ask-accent '((t :background "#504945" :extend t))
        "The Quick Ask box's border colour, also on the rows asked about
when the box sits away from them.")

      (defun mr-x/quick-ask--cell-cost (facts row col-start col-end)
        "Cost of covering columns COL-START..COL-END of ROW, given row FACTS.
FACTS is what `diff-haven-session-row-facts' returns: one (CLASS . TEXT-COLUMNS)
per screen row, indexed by ROW; columns count from the pane's left edge.
Nothing costs on a `filler' or `past-end' row, or past the row's text;
otherwise each covered column of text costs 1 on a `context' row and 4 on
a `changed' one."
        (let ((fact (and (<= 0 row) (< row (length facts)) (elt facts row))))
          (if (null fact) 0
            (let ((per-column (pcase (car fact) ('context 1) ('changed 4) (_ 0)))
                  (covered (- (1+ (min col-end (1- (cdr fact)))) col-start)))
              (* per-column (max 0 covered))))))

      (defun mr-x/quick-ask--pane-width (panes pane)
        "Columns PANE of PANES spans: its own fourth element, else the gap to the
pane after it, else its widest text."
        (or (nth 3 pane)
            (when-let* ((next (car (sort (seq-filter (lambda (p) (> (car p) (car pane))) panes)
                                         (lambda (a b) (< (car a) (car b)))))))
              (- (car next) (car pane)))
            (let ((widest 0))
              (seq-doseq (fact (nth 2 pane)) (setq widest (max widest (cdr fact))))
              widest)))

      (defun mr-x/quick-ask--best-place (panes width height selection &optional anchor-column)
        "Where a WIDTH by HEIGHT cell box hides the least of the diff, as (X . Y).
PANES lists (LEFT TOP FACTS [WIDTH]) for each review pane in the frame, in
frame character cells; FACTS are `diff-haven-session-row-facts', and
WIDTH defaults as in `mr-x/quick-ask--pane-width'.  SELECTION is
\(PANE-INDEX TOP-ROW BOTTOM-ROW): rows of that pane's FACTS.  Candidates
are every row the box fits at, at the left edges ANCHOR-COLUMN, flush
against the right edge of the selection's pane, and each other pane's left
and right edges.  A candidate covering a selected row is dropped.  The
lowest summed `mr-x/quick-ask--cell-cost' wins; ties go to the nearest the
selection, then directly below it, then to ANCHOR-COLUMN.  Nil when no
candidate fits or survives."
        (pcase-let* ((`(,index ,sel-top ,sel-bottom) selection)
                     (sel-pane (nth index panes))
                     (spans (mapcar (lambda (p) (list (car p) (nth 1 p) (nth 2 p)
                                                      (mr-x/quick-ask--pane-width panes p)))
                                    panes))
                     (sel-span (nth index spans))
                     (top (and spans (apply #'min (mapcar #'cadr spans))))
                     (bottom (and spans (apply #'max (mapcar (lambda (s) (+ (nth 1 s) (length (nth 2 s)))) spans))))
                     (xs (and sel-pane
                              (delete-dups
                               (delq nil
                                     (append
                                      (list anchor-column
                                            (- (+ (car sel-span) (nth 3 sel-span)) width))
                                      (cl-loop for s in spans for i from 0
                                               unless (= i index)
                                               append (list (car s) (- (+ (car s) (nth 3 s)) width))))))))
                     (best nil) (best-key nil))
          (dolist (x (seq-filter (lambda (x) (>= x 0)) xs))
            (cl-loop
             for y from (or top 0) to (- (or bottom 0) height)
             do (let* ((row (- y (nth 1 sel-span)))
                       (covers-columns (and (< x (+ (car sel-span) (nth 3 sel-span)))
                                            (> (+ x width) (car sel-span))))
                       (covers-selection (and covers-columns (<= row sel-bottom)
                                              (>= (+ row height -1) sel-top))))
                  (unless covers-selection
                    (let ((cost 0))
                      (dolist (s spans)
                        (let ((cs (- (max x (car s)) (car s)))
                              (ce (- (min (+ x width) (+ (car s) (nth 3 s))) 1 (car s))))
                          (when (<= cs ce)
                            (dotimes (j height)
                              (cl-incf cost (mr-x/quick-ask--cell-cost (nth 2 s) (+ (- y (nth 1 s)) j) cs ce))))))
                      (let ((key (list cost
                                       (cond ((> row sel-bottom) (- row sel-bottom 1))
                                             ((< (+ row height -1) sel-top) (- sel-top (+ row height -1) 1))
                                             (t 0))
                                       (if (> row sel-bottom) 0 1)
                                       (if (eql x anchor-column) 0 1)
                                       x y)))
                        (when (or (null best-key) (mr-x/quick-ask--key< key best-key))
                          (setq best (cons x y) best-key key))))))))
          best))

      (defun mr-x/quick-ask--key< (a b)
        "Non-nil when number list A sorts before B."
        (let (result done)
          (while (and a (not done))
            (cond ((< (car a) (car b)) (setq result t done t))
                  ((> (car a) (car b)) (setq done t)))
            (setq a (cdr a) b (cdr b)))
          result))

      (defvar-local mr-x/quick-ask--place nil
        "The review place of this showing: (X Y AWAY SIGNATURE ABOVE SIDE-HEIGHT).
SIDE-HEIGHT is the available pixel height when entirely in the other pane.
X and Y are frame pixels, AWAY is non-nil when there is a gap to the rows
asked about, SIGNATURE is the source window's start and size when it was
chosen.  ABOVE is (BOTTOM CAP), set for a place above the rows: BOTTOM is
the pixel row its bottom edge keeps, CAP the most pixels it may take.
Kept, in every phase, for as long as the box stays shown and SIGNATURE
still holds; hiding the box forgets it.")
      (defvar-local mr-x/quick-ask--anchor-x nil
        "Pixel column the popup would take below its anchor, for `mr-x/quick-ask--best-place'.")
      (defvar-local mr-x/quick-ask--accent nil
        "Overlay marking the rows asked about while the popup sits away from them.")

      (defun mr-x/quick-ask--clear-accent (&optional buf)
        "Remove the accent from the rows BUF's popup asks about."
        (with-current-buffer (or buf (current-buffer))
          (when (overlayp mr-x/quick-ask--accent) (delete-overlay mr-x/quick-ask--accent))
          (setq mr-x/quick-ask--accent nil)))

      (defun mr-x/quick-ask--set-accent (buf on)
        "Mark BUF's source rows with `mr-x/quick-ask-accent' when ON, else remove the mark."
        (mr-x/quick-ask--clear-accent buf)
        (when on
          (with-current-buffer buf
            (let ((source mr-x/quick-ask--source-buffer) (region mr-x/quick-ask--source-region))
              (when (buffer-live-p source)
                (with-current-buffer source
                  (let* ((start (if region (car region) (line-beginning-position)))
                         (end (if region (cdr region) (line-end-position)))
                         (overlay (make-overlay (min start end) (max start end) source)))
                    (overlay-put overlay 'face 'mr-x/quick-ask-accent)
                    (overlay-put overlay 'priority 100)
                    (overlay-put overlay 'evaporate t)
                    (with-current-buffer buf (setq mr-x/quick-ask--accent overlay)))))))))

      (defun mr-x/quick-ask--screen-row (window position)
        "Screen row of POSITION in the current review pane's WINDOW."
        (if (and (bound-and-true-p diff-haven-file-pane-mode)
                 (fboundp 'diff-haven-file-pane-screen-row))
            (diff-haven-file-pane-screen-row window position)
          (- (line-number-at-pos position) (line-number-at-pos (window-start window)))))

      (defun mr-x/quick-ask--review-geometry (buf)
        "Panes and selection of the review BUF asks about, in frame character cells.
A plist of :panes, :selection (see `mr-x/quick-ask--best-place'), :yoff (the
pixels the panes' rows sit below a whole row), :cw, :ch, :frame and
:opposite (the facing pane's body edges in pixels, if present); nil
outside a review, or when `diff-haven-session-row-facts' has nothing for a pane."
        (let* ((source (buffer-local-value 'mr-x/quick-ask--source-buffer buf))
               (region (buffer-local-value 'mr-x/quick-ask--source-region buf))
               (window (and (buffer-live-p source) (get-buffer-window source t)))
               (session (and window (fboundp 'diff-haven-session-row-facts)
                             (with-current-buffer source (bound-and-true-p diff-haven-pane--session)))))
          (when session
            (let* ((frame (window-frame window))
                   (windows (sort (delq nil (mapcar (lambda (b) (and (buffer-live-p b) (get-buffer-window b frame)))
                                                    (list (diff-haven-session-old-buffer session)
                                                          (diff-haven-session-new-buffer session))))
                                  (lambda (a b) (< (car (window-body-pixel-edges a)) (car (window-body-pixel-edges b))))))
                   (index (seq-position windows window)))
              (when index
                (let* ((cw (frame-char-width frame)) (ch (frame-char-height frame))
                       (yoff (mod (nth 1 (window-body-pixel-edges window)) ch))
                       (panes (mapcar (lambda (w)
                                        (let* ((edges (window-body-pixel-edges w))
                                               (facts (diff-haven-session-row-facts w))
                                               (left (floor (nth 0 edges) cw)))
                                          (and facts (list left (round (- (nth 1 edges) yoff) ch) facts
                                                           (- (ceiling (nth 2 edges) cw) left)))))
                                      windows))
                       (facts (and (not (memq nil panes)) (nth 2 (nth index panes))))
                       (selection
                        (when facts
                          (with-current-buffer source
                            (let* ((anchor (min (point-max) (max (point-min) (if region (cdr region) (point)))))
                                   (start (if region (car region) anchor))
                                   (end (if (and (> anchor start) (eq (char-before anchor) ?\n)) (1- anchor) anchor))
                                   (first (mr-x/quick-ask--screen-row window start))
                                   (last (mr-x/quick-ask--screen-row window end)))
                              (and (>= last 0) (< first (length facts))
                                   (list index (max 0 first) (min (1- (length facts)) last))))))))
                  (when selection
                    (list :panes panes :selection selection :yoff yoff :cw cw :ch ch :frame frame
                          :opposite (when (= 2 (length windows))
                                      (window-body-pixel-edges (nth (- 1 index) windows)))))))))))

      (defun mr-x/quick-ask--source-signature (buf)
        "What decides where BUF's rows are: its source window's start and body size."
        (let* ((source (buffer-local-value 'mr-x/quick-ask--source-buffer buf))
               (window (and (buffer-live-p source) (get-buffer-window source t))))
          (and window (list (window-start window) (window-vscroll window t)
                            (window-hscroll window) (window-body-pixel-edges window)))))

      (defun mr-x/quick-ask--forget-accent ()
        "Drop the accent when a Quick Ask buffer is reset, which loses its variables."
        (when (derived-mode-p 'mr-x/quick-ask-mode) (mr-x/quick-ask--clear-accent)))
      (add-hook 'change-major-mode-hook #'mr-x/quick-ask--forget-accent)

      (defun mr-x/quick-ask--empty-opposite-width (geometry)
        "Pixel width of the facing pane in GEOMETRY if all visible rows are blank."
        (when-let* ((edges (plist-get geometry :opposite))
                    (index (car (plist-get geometry :selection)))
                    (pane (nth (- 1 index) (plist-get geometry :panes)))
                    (facts (nth 2 pane)))
          (when (seq-every-p (lambda (fact) (memq (car fact) '(filler past-end))) facts)
            (- (nth 2 edges) (car edges)))))

      (defun mr-x/quick-ask--float-size (buf)
        "Return (COLUMNS . FIXED-LINES) for BUF, fixing only a blank left pane."
        (let* ((geometry (mr-x/quick-ask--review-geometry buf))
               (pixels (and (eq (car (plist-get geometry :selection)) 1)
                            (mr-x/quick-ask--empty-opposite-width geometry)))
               (cw (plist-get geometry :cw))
               (edges (plist-get geometry :opposite))
               ;; One column by the divider plus border clearance.
               (cols (min (- (frame-width) 4)
                          (if pixels (max 86 (min 102 (1- (floor (- pixels 6) cw)))) 86))))
          (cons cols (and pixels (<= (+ (* cols cw) 6) pixels)
                          (max 1 (floor (- (nth 3 edges) (cadr edges) 4)
                                        (plist-get geometry :ch)))))))

      (defun mr-x/quick-ask--review-place (buf width height anchor-x)
        "Where BUF's WIDTH by HEIGHT pixel popup goes, as in `mr-x/quick-ask--place'.
X and Y are frame pixels; ANCHOR-X is the pixel column below the anchor.
The place a showing of the box has stays, in every phase, while the source
window's start and size (SIGNATURE) are unchanged; hiding the box forgets it.
AWAY is non-nil when there is a gap between the box and the rows asked about.
Nil outside a review and when no place fits: the caller then places it
beside its rows as before."
        (with-current-buffer buf
          (let ((signature (mr-x/quick-ask--source-signature buf)))
            (if (and mr-x/quick-ask--place signature
                     (equal (nth 3 mr-x/quick-ask--place) signature))
                (let* ((held mr-x/quick-ask--place) (above (nth 4 held)))
                  (if (null above) held
                    ;; Above the rows the bottom edge is what stays: Y follows the
                    ;; box's current height, up to the rows reserved for it.
                    (let ((shown (min (+ height 4) (nth 1 above))))
                      (list (car held) (- (nth 0 above) shown) (nth 2 held) signature above))))
              (when-let* ((geometry (mr-x/quick-ask--review-geometry buf)))
                (let* ((cw (plist-get geometry :cw)) (ch (plist-get geometry :ch))
                       (frame (plist-get geometry :frame))
                       (selection (plist-get geometry :selection))
                       (panes (plist-get geometry :panes))
                       (opposite (plist-get geometry :opposite))
                       ;; Reserve the whole blank pane from the first prompt.
                       ;; Otherwise ties prefer the row below the selection,
                       ;; leaving no room for the answer to grow downward.
                       (empty (<= (+ width 4) (or (mr-x/quick-ask--empty-opposite-width geometry) 0)))
                       (cols (ceiling (+ width 4) cw))
                       (actual (ceiling (+ height 4) ch))
                       (max-rows (max 10 (- (frame-height frame) 4)))
                       ;; Chosen for the box's height or the reserve, never past the frame.
                       (rows (min max-rows (max actual mr-x/quick-ask-reserve-lines)))
                       (place (unless empty
                                (mr-x/quick-ask--best-place panes cols rows selection
                                                           (and anchor-x (floor anchor-x cw))))))
                  (cond
                   (empty (list (car opposite) (cadr opposite) t signature nil
                                (- (nth 3 opposite) (cadr opposite))))
                   (place
                    (pcase-let* ((`(,index ,top ,bottom) selection)
                                 (pane (nth index panes))
                                 (row (- (cdr place) (nth 1 pane)))
                                 ;; Above the selection the box's own bottom meets it; it
                                 ;; grows upward into the rows reserved above.
                                 (x (max 0 (min (* (car place) cw) (- (frame-pixel-width frame) width 4))))
                                 (side (and opposite (>= x (car opposite))
                                            (<= (+ x width 4) (nth 2 opposite))))
                                 (above (and (not side) (<= (+ row rows) top)))
                                 (row (if above (- top (min actual rows)) row))
                                 (y (+ (* (+ row (nth 1 pane)) ch) (plist-get geometry :yoff)))
                                 (shown (min actual rows))
                                 (beside (and (< (car place) (+ (car pane) (nth 3 pane)))
                                              (> (+ (car place) cols) (car pane))
                                              (or (= row (1+ bottom)) (= (+ row shown) top)))))
                      (list x y (not beside) signature
                            (and above
                                 (list (+ (* (+ top (nth 1 pane)) ch) (plist-get geometry :yoff))
                                       (* rows ch)))
                            (and side (- (nth 3 opposite) y))))))))))))

      (defun mr-x/quick-ask--float-cap (rows frame-height line want &optional place)
        "Most lines the popup may take beside ROWS in a FRAME-HEIGHT px frame.
LINE is a line's pixel height.  A review PLACE growing down keeps its
own top, which can be far below ROWS.  Otherwise fit WANT lines below
the rows or take the larger gap."
        (if (and place (not (nth 4 place)))
            (let ((room (min (- frame-height (cadr place))
                             (or (nth 5 place) frame-height))))
              (max 1 (floor (- room 4) line)))
          (let ((above (floor (- (car rows) 4) line))
                (below (floor (- frame-height (cdr rows) 4) line)))
            (max 6 (if (or (<= want below) (>= below above)) below above)))))

      (defun mr-x/quick-ask--popup-cap (buf parent want fallback)
        "Choose BUF's height limit in PARENT for WANT lines before fitting."
        (let* ((frame (mr-x/quick-ask--posframe-frame buf))
               (line (frame-char-height (if (frame-live-p frame) frame parent)))
               (rows (buffer-local-value 'mr-x/quick-ask--source-rows buf))
               (place (and (frame-live-p frame)
                           (mr-x/quick-ask--review-place
                            buf (frame-pixel-width frame) (* line (min want fallback))
                            (buffer-local-value 'mr-x/quick-ask--anchor-x buf)))))
          (if (or rows (and place (not (nth 4 place))))
              (mr-x/quick-ask--float-cap rows (frame-pixel-height parent) line want place)
            fallback)))

      (defun mr-x/quick-ask--float-y (rows height frame-height)
        "Where a HEIGHT px card goes beside ROWS in a FRAME-HEIGHT px frame.
      Below the rows, above them when the card only fits there, else the
      larger gap."
        (cond ((<= (+ (cdr rows) height) frame-height) (cdr rows))
              ;; 4 px: the card's border is outside its height.
              ((or (<= (+ height 4) (car rows))
                   (> (car rows) (- frame-height (cdr rows))))
               (max 0 (- (car rows) height 4)))
              (t (cdr rows))))

      (defun mr-x/quick-ask--bounded-y (y height frame-height)
        "Keep a HEIGHT pixel popup at Y inside FRAME-HEIGHT, allowing for its border."
        (max 0 (min y (- frame-height height 4))))

      (defun mr-x/quick-ask--poshandler (info)
        "Beside the rows asked about (`mr-x/quick-ask--float-y'); without
      them, below point or above it when the card would run off the bottom.
      Shifted left so it never runs past the frame's right edge."
        (let* ((below (posframe-poshandler-point-bottom-left-corner info))
               (height (plist-get info :posframe-height))
               (frame-height (plist-get info :parent-frame-height))
               (buf (plist-get info :posframe-buffer))
               (rows (and (bufferp buf) (buffer-live-p buf)
                          (buffer-local-value 'mr-x/quick-ask--source-rows buf)))
               (y (if rows (mr-x/quick-ask--float-y rows height frame-height)
                    (cdr (if (> (+ (cdr below) height) frame-height)
                             (posframe-poshandler-point-bottom-left-corner-upward info)
                           below))))
               (right (- (plist-get info :parent-frame-width) (plist-get info :posframe-width) 4))
               (x (max 0 (min (car below) right)))
               ;; Over a review: where it hides the least of the diff.  The
               ;; height is not final yet; `mr-x/quick-ask--settle-float' redoes this.
               (place (and (bufferp buf) (buffer-live-p buf)
                           (progn (with-current-buffer buf (setq mr-x/quick-ask--anchor-x x))
                                  (mr-x/quick-ask--review-place buf (plist-get info :posframe-width)
                                                                height x)))))
          (cons (or (car place) x)
                (mr-x/quick-ask--bounded-y (or (cadr place) y) height frame-height))))

      (defun mr-x/quick-ask--settle-float (buf)
        "Move BUF's popup to its place once its height is final.
Over a review that is where it hides the least of the diff
\(`mr-x/quick-ask--review-place'); elsewhere beside its rows.
posframe positions the frame before it has shrunk, and macOS pushes
a child frame that would overflow its parent back inside, so a card
that was tall a moment ago ends up over the rows it should avoid."
        (let* ((frame (mr-x/quick-ask--posframe-frame buf))
               (parent (and (frame-live-p frame) (frame-parent frame)))
               (rows (buffer-local-value 'mr-x/quick-ask--source-rows buf))
               (place (and (frame-live-p parent)
                           (mr-x/quick-ask--review-place
                            buf (frame-pixel-width frame) (frame-pixel-height frame)
                            (or (buffer-local-value 'mr-x/quick-ask--anchor-x buf)
                                (car (frame-position frame)))))))
          (with-current-buffer buf (setq mr-x/quick-ask--place place))
          (mr-x/quick-ask--set-accent buf (and place (nth 2 place)))
          ;; A box above the rows may take only the rows reserved for it.
          (when-let* ((above (nth 4 place))
                      ((> (frame-pixel-height frame) (nth 1 above))))
            (let ((height (- (nth 1 above) 4)))
              (set-frame-height frame height nil t)
              ;; The reserve can be smaller than the parent frame's cap.
              (with-current-buffer buf
                (setq mr-x/quick-ask--float-height height
                      mr-x/quick-ask--float-full t))))
          (when (frame-live-p parent)
            (redisplay t)
            (let* ((height (frame-pixel-height frame))
                   (frame-height (frame-pixel-height parent))
                   (position (frame-position frame))
                   (y (or (cadr place)
                          (and rows (mr-x/quick-ask--float-y rows height frame-height))
                          (cdr position)))
                   (top (mr-x/quick-ask--bounded-y y height frame-height)))
              (when (or place rows (/= top (cdr position)))
                (set-frame-position frame (or (car place) (car position)) top))))))

      (defun mr-x/quick-ask--show-float (buf source-window)
        "Show BUF as a card popup anchored at its source in SOURCE-WINDOW."
        (with-current-buffer buf
          (setq mr-x/quick-ask--posframe t)
          (add-hook 'kill-buffer-hook #'mr-x/quick-ask--clear-accent nil t)
          (dolist (window (get-buffer-window-list buf nil t))
            (unless (or (frame-parameter (window-frame window) 'parent-frame)
                        (eq window (frame-root-window (window-frame window))))
              (delete-window window)))
          (let ((source mr-x/quick-ask--source-buffer)
                (region mr-x/quick-ask--source-region)
                ;; posframe hides the cursor unless given one.  Give its
                ;; frame a box, like any frame: evil's normal state asks for
                ;; the frame default, so it shows a box, and insert its bar.
                (cursor 'box))
            ;; posframe resolves integer anchors in the selected window.
            (with-selected-window source-window
              (let* ((anchor (with-current-buffer source
                               (min (point-max) (max (point-min)
                                                    (if region (cdr region) (point))))))
                     (rows (with-current-buffer source
                             (mr-x/quick-ask--measure-source-rows
                              source-window (if region (car region) anchor) anchor)))
                     ;; Room for the card: all of the frame until its own
                     ;; height is known, then the gap it will sit in.
                     (cap (max 10 (- (frame-height) 4)))
                     (dimensions (mr-x/quick-ask--float-size buf))
                     (width (car dimensions))
                     (fixed (cdr dimensions))
                     (show (lambda (&rest size)
                             (apply #'posframe-show
                                    buf :position anchor
                                    :poshandler #'mr-x/quick-ask--poshandler
                                    :width width
                                    :min-width (min 40 (- (frame-width) 4))
                                    :border-width 1
                                    :border-color (face-background (quote mr-x/quick-ask-accent) nil t)
                                    :background-color "#282828" :accept-focus t
                                    :cursor cursor
                                    (append size (list :max-height cap)))
                             ;; posframe-show resets `cursor-type' and switches
                             ;; line numbers off; put both back.
                             (with-current-buffer buf
                               (when (bound-and-true-p evil-local-mode) (evil-refresh-cursor))
                               (when display-line-numbers-mode
                                 (setq display-line-numbers display-line-numbers-type))))))
                (with-current-buffer buf
                  (setq mr-x/quick-ask--source-rows rows mr-x/quick-ask--fixed-lines fixed))
                (if fixed
                    (progn
                      (setq cap fixed)
                      (funcall show :height fixed :min-height fixed))
                  (funcall show)
                  (let ((want (mr-x/quick-ask--content-lines buf)))
                    (setq cap (mr-x/quick-ask--popup-cap buf (selected-frame) want cap))
                    (let ((lines (min cap want)))
                      (funcall show :height lines :min-height lines))))
                (mr-x/quick-ask--fit-float buf cap))))
          (let ((frame (mr-x/quick-ask--posframe-frame buf)))
            (when (frame-live-p frame) (select-frame-set-input-focus frame)))))

      (defconst mr-x/quick-ask--dock-share 0.4
        "The most of its frame's height a docked Quick Ask window takes.")

      (defun mr-x/quick-ask--dock-cap (window)
        "The most lines docked WINDOW may take in its frame."
        (max window-min-height
             (round (* mr-x/quick-ask--dock-share
                       (window-total-height (frame-root-window window))))))

      (defun mr-x/quick-ask--fit-window (buf)
        "Make BUF's docked window as tall as its card, up to the dock cap.
      A short card under a fixed share of the frame leaves its footer in the
      middle of an empty window.  Only a window Quick Ask docked is resized."
        (when-let* ((window (seq-find (lambda (w) (window-parameter w 'mr-x/quick-ask-dock))
                                      (get-buffer-window-list buf nil t))))
          (let ((cap (mr-x/quick-ask--dock-cap window)))
            (fit-window-to-buffer window cap window-min-height nil nil t)
            ;; All of a card that fits is shown, whatever was scrolled before.
            (when (< (window-total-height window) cap)
              (set-window-start window (with-current-buffer buf (point-min)) t)))))

      (defun mr-x/quick-ask--leave-float (buf)
        "Put BUF's popup away before a window shows it."
        ;; The limit was measured for the popup; a window scrolls freely.
        (with-current-buffer buf (setq mr-x/quick-ask--posframe nil
                                       mr-x/quick-ask--scroll-limit nil))
        (when (fboundp 'posframe-hide) (ignore-errors (posframe-hide buf))))

      (defun mr-x/quick-ask--show-bottom (buf)
        "Show BUF in a window at the bottom of the frame."
        (mr-x/quick-ask--leave-float buf)
        (let ((window (or (get-buffer-window buf)
                          (when-let* ((new (display-buffer
                                            buf `((display-buffer-at-bottom)
                                                  (window-height . ,mr-x/quick-ask--dock-share)
                                                  (preserve-size . (nil . t))))))
                            (set-window-parameter new 'mr-x/quick-ask-dock t)
                            new))))
          (when (window-live-p window)
            (mr-x/quick-ask--fit-window buf)
            (select-window window))))

      (defun mr-x/quick-ask--review-session (buf)
        "The review BUF's Quick Ask belongs to, or the open one, or nil."
        (and (fboundp 'diff-haven-session-panel-frame)
             (or (buffer-local-value 'mr-x/quick-ask--thread-session buf)
                 (bound-and-true-p diff-haven-session--current))))

      ;; --- One window for the review chat and Quick Ask, as tabs ---
      ;; The shared window carries who is in it: `mr-x/quick-ask-slot-chat'
      ;; and `mr-x/quick-ask-slot-ask' hold the two buffers, and whichever
      ;; the window shows is the tab in front.  The strip is drawn only
      ;; while both are there.

      (defcustom mr-x/quick-ask-files-layout 'stack
        "How Quick Ask sits in a review's files frame beside the review chat.
      `stack': in a window of its own, between the files panel and the chat.
      `tabs': in the chat's window, each with a tab; a click on a tab or
      \\<mr-x/quick-ask-input-map>\\[mr-x/quick-ask-slot-next] brings the other forward."
        :type '(choice (const :tag "A window of its own" stack)
                       (const :tag "Tabs in the chat's window" tabs))
        :group 'convenience)

      (defface mr-x/quick-ask-tab '((t :background "#1d2021" :foreground "#a89984"))
        "A tab of the window Quick Ask shares with the review chat.")
      (defface mr-x/quick-ask-tab-current
        '((t :background "#3c3836" :foreground "#fabd2f" :weight bold))
        "The tab in front, in the window Quick Ask shares with the review chat.")

      (defun mr-x/quick-ask--slot (buf)
        "The window Quick Ask BUF is in with the review chat, in front or not."
        (seq-find (lambda (w) (eq (window-parameter w 'mr-x/quick-ask-slot-ask) buf))
                  (window-list-1 nil 'nomini t)))

      (defun mr-x/quick-ask--slot-chat (window)
        "The live review chat buffer sharing WINDOW, or nil."
        (let ((chat (window-parameter window 'mr-x/quick-ask-slot-chat)))
          (and (buffer-live-p chat) chat)))

      (defun mr-x/quick-ask--behind-p (buf)
        "The shared window where the chat is in front of Quick Ask BUF, or nil."
        (when-let* ((window (mr-x/quick-ask--slot buf))
                    ((mr-x/quick-ask--slot-chat window))
                    ((not (eq (window-buffer window) buf))))
          window))

      (defvar mr-x/quick-ask-slot-tab-map
        (let ((map (make-sparse-keymap)))
          (define-key map [tab-line mouse-1] #'mr-x/quick-ask-slot-click)
          map)
        "Keymap on a tab of the window Quick Ask shares with the review chat.")

      (defun mr-x/quick-ask--slot-tab-line ()
        "The tab strip of the selected window: Chat, then Ask."
        (let* ((window (selected-window))
               (ask (window-parameter window 'mr-x/quick-ask-slot-ask))
               (front (if (eq (window-buffer window) ask) 'ask 'chat))
               (tab (lambda (which label)
                      (propertize (concat "  " label "  ")
                                  'face (if (eq which front) 'mr-x/quick-ask-tab-current
                                          'mr-x/quick-ask-tab)
                                  'mr-x/quick-ask-tab which
                                  'mouse-face 'highlight
                                  'help-echo (format "%s (C-c C-n switches)" label)
                                  'local-map mr-x/quick-ask-slot-tab-map))))
          (concat (funcall tab 'chat "Chat")
                  (funcall tab 'ask (if (window-parameter window 'mr-x/quick-ask-slot-news)
                                        "Ask •" "Ask"))
                  (propertize " " 'face 'mr-x/quick-ask-tab
                              'display '(space :align-to right)))))

      (defun mr-x/quick-ask--slot-refresh (window)
        "Give WINDOW its tab strip while it holds both tabs, and none otherwise."
        (set-window-parameter
         window 'tab-line-format
         (and (mr-x/quick-ask--slot-chat window)
              (buffer-live-p (window-parameter window 'mr-x/quick-ask-slot-ask))
              '(:eval (mr-x/quick-ask--slot-tab-line))))
        (force-mode-line-update t))

      (defun mr-x/quick-ask--slot-put (window buffer)
        "Show BUFFER in shared WINDOW, which stays dedicated."
        (set-window-dedicated-p window nil)
        (set-window-buffer window buffer)
        (set-window-dedicated-p window t))

      (defun mr-x/quick-ask--slot-front (window which)
        "Bring tab WHICH, `chat' or `ask', forward in shared WINDOW and go to it."
        (let ((ask (window-parameter window 'mr-x/quick-ask-slot-ask))
              (chat (mr-x/quick-ask--slot-chat window)))
          (pcase which
            ('ask
             (when (and (eq (window-buffer window) chat)
                        (fboundp 'diff-haven-thread-view-remember-scroll))
               (diff-haven-thread-view-remember-scroll window))
             (mr-x/quick-ask--slot-put window ask)
             (set-window-parameter window 'mr-x/quick-ask-slot-news nil))
            ('chat
             (with-current-buffer ask (mr-x/quick-ask--unpin))
             ;; Through the chat's own showing, which asks for this window
             ;; back and puts its scroll where it was.
             (let ((session (mr-x/quick-ask--review-session ask)))
               (if (and session (fboundp 'diff-haven-thread-view-show))
                   (diff-haven-thread-view-show session)
                 (mr-x/quick-ask--slot-put window chat)))))
          (mr-x/quick-ask--slot-refresh window)
          (unless (eq (window-frame window) (selected-frame))
            (select-frame-set-input-focus (window-frame window)))
          (select-window window)
          (if (eq which 'chat) (goto-char (point-max))
            (mr-x/quick-ask--pin window))))

      (defun mr-x/quick-ask-slot-next ()
        "Bring the other tab forward, where the review chat and Quick Ask share a window."
        (interactive)
        (let* ((buf (get-buffer "*quick-ask*"))
               (window (and buf (mr-x/quick-ask--slot buf))))
          (unless (and window (mr-x/quick-ask--slot-chat window))
            (user-error "The review chat and Quick Ask are not sharing a window"))
          (mr-x/quick-ask--slot-front window (if (eq (window-buffer window) buf) 'chat 'ask))))

      (defun mr-x/quick-ask-slot-click (event)
        "Bring forward the tab clicked on."
        (interactive "e")
        (let* ((position (event-start event))
               (window (posn-window position))
               (string (posn-string position))
               (which (and string (get-text-property (cdr string) 'mr-x/quick-ask-tab
                                                     (car string)))))
          (when (and which (window-live-p window))
            (mr-x/quick-ask--slot-front window which))))

      (defun mr-x/quick-ask--slot-leave (buf)
        "Take Quick Ask BUF out of a window it shares; the chat keeps the window."
        (when-let* ((window (mr-x/quick-ask--slot buf)))
          (when (and (mr-x/quick-ask--slot-chat window) (eq (window-buffer window) buf))
            (save-selected-window (mr-x/quick-ask--slot-front window 'chat)))
          (dolist (parameter '(mr-x/quick-ask-slot-ask mr-x/quick-ask-slot-chat
                               mr-x/quick-ask-slot-news))
            (set-window-parameter window parameter nil))
          (mr-x/quick-ask--slot-refresh window)))

      (defun mr-x/quick-ask--offer-slot (session chat)
        "Quick Ask's window in SESSION's files frame, for the review CHAT to share.
      For `diff-haven-thread-view-slot-function': with the `tabs' layout the
      chat joins the box there as a tab instead of opening a third window."
        (when-let* (((eq mr-x/quick-ask-files-layout 'tabs))
                    (buf (get-buffer "*quick-ask*"))
                    (frame (diff-haven-session-panel-frame session))
                    (window (or (mr-x/quick-ask--slot buf)
                                (and (eq (buffer-local-value 'mr-x/quick-ask--placement buf) 'files)
                                     (not (buffer-local-value 'mr-x/quick-ask--hidden buf))
                                     (get-buffer-window buf frame))))
                    ((eq (window-frame window) frame)))
          (with-current-buffer buf
            (when mr-x/quick-ask--body
              (setq window mr-x/quick-ask--body)
              (mr-x/quick-ask--unpin)))
          (unless (mr-x/quick-ask--slot-chat window)
            ;; From the box's own size to the chat's: the window is shared now.
            (set-window-parameter window 'mr-x/quick-ask-dock nil)
            (window-preserve-size window nil nil)
            (ignore-errors
              (window-resize window
                             (- (round (* (bound-and-true-p diff-haven-thread-view-height)
                                          (window-total-height (frame-root-window frame))))
                                (window-total-height window)))))
          (set-window-parameter window 'mr-x/quick-ask-slot-ask buf)
          (set-window-parameter window 'mr-x/quick-ask-slot-chat chat)
          (mr-x/quick-ask--slot-refresh window)
          window))

      (defun mr-x/quick-ask--take-slot (_session window)
        "Keep shared WINDOW for Quick Ask when the review chat is hidden.
      For `diff-haven-thread-view-release-function'.  Non-nil when it did."
        (when-let* ((buf (window-parameter window 'mr-x/quick-ask-slot-ask))
                    ((buffer-live-p buf)))
          (set-window-parameter window 'mr-x/quick-ask-slot-chat nil)
          (mr-x/quick-ask--slot-put window buf)
          (mr-x/quick-ask--slot-refresh window)
          ;; Alone again, the box is as tall as its card.
          (set-window-parameter window 'mr-x/quick-ask-dock t)
          (with-current-buffer buf
            (mr-x/quick-ask--unpin)
            (mr-x/quick-ask--fit-window buf)
            (mr-x/quick-ask--pin window))
          t))

      (defvar diff-haven-panel-question-function)
      (setq diff-haven-panel-question-function #'agent-shell-refs-style-replies)
      (defvar diff-haven-thread-view-chip-function)
      (setq diff-haven-thread-view-chip-function #'mr-x/review-chip)
      (defvar diff-haven-thread-view-slot-function)
      (defvar diff-haven-thread-view-release-function)
      (setq diff-haven-thread-view-slot-function #'mr-x/quick-ask--offer-slot
            diff-haven-thread-view-release-function #'mr-x/quick-ask--take-slot)
      (with-eval-after-load 'diff-haven-thread-view
        (define-key diff-haven-chat-mode-map (kbd "C-c C-n") #'mr-x/quick-ask-slot-next))

      (defun mr-x/quick-ask--files-panel-window (buf)
        "The files panel's window in its own frame, in BUF's review, or nil."
        (when-let* ((session (mr-x/quick-ask--review-session buf))
                    (frame (diff-haven-session-panel-frame session))
                    ((frame-live-p frame))
                    (panel (diff-haven-session-panel session))
                    ((buffer-live-p panel)))
          (get-buffer-window panel frame)))

      (defun mr-x/quick-ask--show-files (buf)
        "Show BUF under the files panel, in the review's files frame.
      Returns its window, or nil where there is no such frame or no room in it."
        (when-let* ((panel (mr-x/quick-ask--files-panel-window buf))
                    (frame (window-frame panel))
                    ;; With the tabs layout, the chat's window if it has one.
                    (shared (list (and (eq mr-x/quick-ask-files-layout 'tabs)
                                       (or (mr-x/quick-ask--behind-p buf)
                                           (seq-find
                                            (lambda (w)
                                              (buffer-live-p
                                               (window-parameter w 'diff-haven-thread-view-chat)))
                                            (window-list frame 'nomini))))))
                    (window (or (get-buffer-window buf frame)
                                (car shared)
                                (ignore-errors
                                  (split-window panel (- (mr-x/quick-ask--dock-cap panel)) 'below)))))
          (mr-x/quick-ask--leave-float buf)
          (when (eq window (car shared))
            ;; The chat's window, as a second tab in front of it.
            (set-window-parameter window 'mr-x/quick-ask-slot-ask buf)
            (set-window-parameter window 'mr-x/quick-ask-slot-chat
                                  (window-parameter window 'diff-haven-thread-view-chat))
            (mr-x/quick-ask--slot-front window 'ask)
            (mr-x/quick-ask--unpin))
          ;; The panel keeps this window when it lays its frame out again.
          (set-window-parameter window 'diff-haven-panel-keep t)
          (unless (eq window (car shared))
            (set-window-parameter window 'mr-x/quick-ask-dock t)
            (set-window-buffer window buf)
            (set-window-dedicated-p window t)
            (mr-x/quick-ask--fit-window buf))
          (unless (eq frame (selected-frame)) (select-frame-set-input-focus frame))
          (select-window window)
          window))

      (defun mr-x/quick-ask--return-pane ()
        "Release the borrowed review window without overwriting a newer diff."
        (when mr-x/quick-ask--pane
          (mr-x/quick-ask--unpin)
          (pcase-let ((`(,window . ,original) mr-x/quick-ask--pane))
            (setq mr-x/quick-ask--pane nil)
            (remove-hook 'diff-haven-session-display-hook #'mr-x/quick-ask--review-moved)
            (remove-hook 'diff-haven-session-quit-functions #'mr-x/quick-ask--review-moved)
            (mr-x/quick-ask--clear-accent)
            (when (and (window-live-p window) (eq (window-buffer window) (current-buffer))
                       (buffer-live-p original))
              (diff-haven-session-restore-empty-pane window original)))))

      (defun mr-x/quick-ask--review-moved (_session)
        "Keep the conversation hidden when Diff Haven reclaims its windows."
        (when-let* ((buf (get-buffer "*quick-ask*")))
          (with-current-buffer buf
            (when mr-x/quick-ask--pane
              (mr-x/quick-ask--return-pane)
              (setq mr-x/quick-ask--hidden t)
              (when (eq mr-x/quick-ask--phase 'waiting) (mr-x/quick-ask--notify 'thinking))))))

      (defun mr-x/quick-ask--show-in-pane (buf window)
        "Borrow WINDOW for BUF until Quick Ask closes, moves or hides."
        (mr-x/quick-ask--leave-float buf)
        (setq mr-x/quick-ask--pane (cons window (window-buffer window)))
        (add-hook 'kill-buffer-hook #'mr-x/quick-ask--return-pane nil t)
        (add-hook 'change-major-mode-hook #'mr-x/quick-ask--return-pane nil t)
        (add-hook 'diff-haven-session-display-hook #'mr-x/quick-ask--review-moved)
        (add-hook 'diff-haven-session-quit-functions #'mr-x/quick-ask--review-moved)
        (set-window-buffer window buf)
        (mr-x/quick-ask--set-accent buf t)
        (select-window window))

      (defun mr-x/quick-ask--show (buf)
        "Show Quick Ask BUF in an empty review pane, popup or dock."
        (with-current-buffer buf
          (mr-x/quick-ask--unpin)
          (let* ((pos (point))
                 (source mr-x/quick-ask--source-buffer)
                 (source-window (and (buffer-live-p source) (get-buffer-window source t)))
                 (placement (or mr-x/quick-ask--placement mr-x/quick-ask-placement))
                 (pane (and (eq placement 'float) source-window
                            (fboundp 'diff-haven-session-empty-pane)
                            (diff-haven-session-empty-pane source-window))))
            (setq mr-x/quick-ask--placement placement
                  mr-x/quick-ask--hidden nil)
            (when mr-x/quick-ask-notification (mr-x/quick-ask--notify nil))
            (cond (pane (mr-x/quick-ask--show-in-pane buf pane))
                  ((and (eq placement 'float) (window-live-p source-window)
                        (require 'posframe nil t) (posframe-workable-p))
                   (mr-x/quick-ask--show-float buf source-window))
                  ((and (eq placement 'files) (mr-x/quick-ask--show-files buf)))
                  (t (mr-x/quick-ask--show-bottom buf)))
            (when (and (memq mr-x/quick-ask--phase '(input waiting response))
                       (markerp mr-x/quick-ask--input-start))
              (goto-char (max mr-x/quick-ask--input-start
                              (min pos (1- mr-x/quick-ask--input-end))))
              (when-let ((window (or pane (get-buffer-window buf t))))
                (set-window-point window (point)))
              (when (fboundp 'evil-insert-state) (evil-insert-state)))
            (mr-x/quick-ask--show-state)
            (mr-x/quick-ask--pin (or pane (get-buffer-window buf t))))))

      (defun mr-x/quick-ask--display-response (buf)
        "Show the answer in BUF, unless Quick Ask is hidden: then say it is ready."
        (cond ((buffer-local-value 'mr-x/quick-ask--hidden buf)
               (mr-x/quick-ask--notify 'ready))
              ;; Behind the chat's tab: say so on its own tab and stay there.
              ((mr-x/quick-ask--behind-p buf)
               (set-window-parameter (mr-x/quick-ask--behind-p buf)
                                     'mr-x/quick-ask-slot-news t)
               (force-mode-line-update t))
              ((buffer-local-value 'mr-x/quick-ask--pane buf)
               (mr-x/quick-ask--refit buf))
              ;; Reuse the visible child. Re-showing would first fit a
              ;; temporary frame and grab focus from the review.
              ((and (buffer-local-value 'mr-x/quick-ask--posframe buf)
                    (get-buffer-window buf 'visible))
               (mr-x/quick-ask--refit buf))
              (t (mr-x/quick-ask--show buf))))

      (defun mr-x/quick-ask--refit (buf)
        "Fit BUF without letting a temporary redisplay move the editing point."
        (when (and (buffer-live-p buf) (not (buffer-local-value 'mr-x/quick-ask--hidden buf)))
          (with-current-buffer buf
            ;; A visible child is already measurable.  Keep its temporary
            ;; single window off screen until the fixed rows are back.
            (let ((pos (point))
                  (inhibit-redisplay (or inhibit-redisplay mr-x/quick-ask--posframe)))
              (mr-x/quick-ask--unpin)
              (if mr-x/quick-ask--posframe
                  (when-let* ((frame (mr-x/quick-ask--posframe-frame buf))
                              ((frame-live-p frame))
                              (parent (frame-parent frame)))
                    ;; At full height, repin the new content without showing
                    ;; an intermediate one-window layout during redisplay.
                    (unless (and mr-x/quick-ask--float-full mr-x/quick-ask--place
                                 (equal (nth 3 mr-x/quick-ask--place)
                                        (mr-x/quick-ask--source-signature buf)))
                      (let ((cap (max 10 (- (frame-height parent) 4))))
                        (mr-x/quick-ask--fit-float buf (mr-x/quick-ask--popup-cap buf parent cap cap)))))
                (mr-x/quick-ask--fit-window buf))
              ;; A hidden popup can still show BUF on its child frame.
              (when-let* ((window (or (car mr-x/quick-ask--pane) (get-buffer-window buf t)))
                          ((window-live-p window))
                          ((eq (window-buffer window) buf)))
                (goto-char pos)
                (set-window-point window pos)
                (mr-x/quick-ask--pin window))))))

      (defun mr-x/quick-ask-hide ()
        "Hide Quick Ask, keeping the question, the wait or the answer. SPC Q brings it back."
        (interactive)
        (let ((buf (get-buffer "*quick-ask*")))
          (unless (buffer-live-p buf) (user-error "No Quick Ask open"))
          (with-current-buffer buf
            (mr-x/quick-ask--unpin)
            (mr-x/quick-ask--return-pane)
            (setq mr-x/quick-ask--hidden t
                  mr-x/quick-ask--place nil
                  mr-x/quick-ask--fixed-lines nil
                  mr-x/quick-ask--float-height 0
                  mr-x/quick-ask--float-full nil)
            (mr-x/quick-ask--clear-accent)
            (when (fboundp 'posframe-hide) (ignore-errors (posframe-hide buf)))
            ;; A window shared with the review chat goes back to the chat.
            (mr-x/quick-ask--slot-leave buf)
            (dolist (window (get-buffer-window-list buf nil t))
              (unless (frame-parameter (window-frame window) 'parent-frame)
                (delete-window window)))
            (when (eq mr-x/quick-ask--phase 'waiting) (mr-x/quick-ask--notify 'thinking))
            (let ((source-window (and (buffer-live-p mr-x/quick-ask--source-buffer)
                                      (get-buffer-window mr-x/quick-ask--source-buffer t))))
              (when (window-live-p source-window)
                (select-window source-window)
                (when (display-graphic-p (window-frame source-window))
                  (select-frame-set-input-focus (window-frame source-window))))))))

      (defun mr-x/quick-ask--focused-p (buf)
        "Non-nil when keys go to BUF: the selected window shows it."
        (eq (window-buffer (selected-window)) buf))

      (defun mr-x/quick-ask--focus (buf)
        "Move focus into the visible Quick Ask BUF, popup or bottom window.
      Returns non-nil when there was something to focus."
        (let ((frame (and mr-x/quick-ask--posframe (mr-x/quick-ask--posframe-frame buf))))
          (cond ((frame-live-p frame)
                 (select-frame-set-input-focus frame)
                 (select-window (frame-selected-window frame))
                 t)
                ((mr-x/quick-ask--behind-p buf)
                 (mr-x/quick-ask--slot-front (mr-x/quick-ask--behind-p buf) 'ask)
                 t)
                ((get-buffer-window buf t)
                 (let ((window (or mr-x/quick-ask--prompt-window mr-x/quick-ask--body
                                   (get-buffer-window buf t))))
                   (select-frame-set-input-focus (window-frame window))
                   (select-window window)
                   t)))))

      (defun mr-x/quick-ask-toggle ()
        "Bring a hidden Quick Ask back, focus a visible one, or hide the focused one."
        (interactive)
        (let ((buf (get-buffer "*quick-ask*")))
          (cond ((not (buffer-live-p buf)) (user-error "No Quick Ask open; SPC q asks one"))
                ((buffer-local-value 'mr-x/quick-ask--hidden buf) (mr-x/quick-ask--show buf))
                ;; Visible but not where keys go: jump into it.  A card with
                ;; nothing left to focus just hides.
                ((and (not (mr-x/quick-ask--focused-p buf))
                      (with-current-buffer buf (mr-x/quick-ask--focus buf))))
                (t (mr-x/quick-ask-hide)))))

      (defun mr-x/quick-ask--open-file (path)
        "Open PATH, a file link in the answer, where the question came from.
      The card hides first; SPC Q brings it back.  From a review pane the file
      opens as `diff-haven-session-visit-style' says.  Returns the window showing
      PATH, as `agent-shell-markdown-open-file-function' requires."
        (let* ((source mr-x/quick-ask--source-buffer)
               (session (and (buffer-live-p source)
                             (buffer-local-value 'diff-haven-pane--session source))))
          (mr-x/quick-ask-hide)
          (cond
           ;; An image takes the frame the question came from as a lightbox;
           ;; `q' gives the layout back, and SPC Q the card.
           ((and (fboundp 'mr-x/image-lightbox-p) (mr-x/image-lightbox-p path))
            (when-let* (((buffer-live-p source))
                        (window (get-buffer-window source t)))
              (select-frame (window-frame window))
              (select-window window))
            (mr-x/image-lightbox-open path))
           ((and session (fboundp 'diff-haven-session-open-path))
            (diff-haven-session-open-path session path))
           (t
            (let ((window (if (and (buffer-live-p source) (get-buffer-window source t))
                              (get-buffer-window source t)
                            (selected-window))))
              (select-window window)
              (switch-to-buffer (find-file-noselect path))
              window)))))

      (defun mr-x/quick-ask-toggle-placement ()
        "Move the open Quick Ask to its next place.
      From the popup at point to the bottom window, then, in a review whose
      files panel has its own frame, under that panel, then back to the popup."
        (interactive)
        (let ((buf (get-buffer "*quick-ask*")))
          (unless (buffer-live-p buf) (user-error "No Quick Ask open"))
          (with-current-buffer buf
            (let ((next (pcase (or mr-x/quick-ask--placement mr-x/quick-ask-placement)
                          ('float 'bottom)
                          ('bottom (if (mr-x/quick-ask--files-panel-window buf) 'files 'float))
                          (_ 'float))))
              (mr-x/quick-ask-hide)
              (setq mr-x/quick-ask--placement next)
              (mr-x/quick-ask--show buf)
              (message "Quick Ask: %s" (pcase next
                                         ('float (if mr-x/quick-ask--pane "review pane" "popup"))
                                         ('bottom "bottom window")
                                         (_ "files frame")))))))

      (defun mr-x/quick-ask--restart ()
        "Start a new question (same session — conversation memory preserved)."
        (interactive)
        (mr-x/quick-ask--dismiss)
        (mr-x/quick-ask))

      (defun mr-x/quick-ask--reset-and-restart ()
        "Reset session and start fresh."
        (interactive)
        (mr-x/quick-ask--dismiss)
        (mr-x/quick-ask--reset-session)
        (mr-x/quick-ask))

      (defun mr-x/quick-ask--surface-session ()
        "Continue in the agent shell, or in the review's thread when asked from a review."
        (interactive)
        (let* ((shell-buf mr-x/quick-ask--shell-buffer)
               ;; Capture provenance before dismiss changes buffer/window focus.
               (source mr-x/quick-ask--source-buffer)
               (review (and (buffer-live-p source)
                            (with-current-buffer source
                              (or (bound-and-true-p diff-haven-pane--session)
                                  (bound-and-true-p diff-haven-panel--session))))))
          (if review
              (progn (mr-x/quick-ask--dismiss)
                     (diff-haven-thread-view-show review))
            (mr-x/quick-ask--dismiss)
            (if (and shell-buf (buffer-live-p shell-buf))
                (progn
                  (pop-to-buffer shell-buf)
                  (setq mr-x/quick-ask--shell-buffer nil)
                  ;; It is a normal chat now; the next question starts afresh.
                  (maphash (lambda (root buf)
                             (when (eq buf shell-buf) (remhash root mr-x/quick-ask--sessions)))
                           mr-x/quick-ask--sessions))
              (message "No active Quick Ask session to surface")))))

      ;; Submit flow — sends to hidden agent-shell
      (defvar-local mr-x/quick-ask--stream-end nil
        "Insertion point just above the busy indicator while a reply arrives.")
      (defvar-local mr-x/quick-ask--stream-length 0)
      (defvar-local mr-x/quick-ask--draft-offset nil)

      (defun mr-x/quick-ask--remember-draft ()
        "Keep all draft whitespace and the editing position across phase changes."
        (when (and (markerp mr-x/quick-ask--input-start) (marker-buffer mr-x/quick-ask--input-start))
          (let ((pos (if (window-live-p mr-x/quick-ask--prompt-window)
                         (window-point mr-x/quick-ask--prompt-window) (point))))
            (setq mr-x/quick-ask--typed
                  (buffer-substring-no-properties mr-x/quick-ask--input-start
                                                  (1- mr-x/quick-ask--input-end))
                  mr-x/quick-ask--draft-offset (max 0 (- pos mr-x/quick-ask--input-start))))))

      (defun mr-x/quick-ask--answer-numbers ()
        "Use the same gutter for incoming and completed answers."
        (setq-local display-line-numbers-type 'visual display-line-numbers-width 2)
        (display-line-numbers-mode 1))

      (defun mr-x/quick-ask--draw-waiting (question &optional status)
        "Show QUESTION under previous exchanges with a live draft below."
        (setq mr-x/quick-ask--phase 'waiting mr-x/quick-ask--stream-length 0)
        (mr-x/quick-ask--draw-exchanges mr-x/quick-ask--exchanges (cons question status))
        (save-excursion
          (goto-char (text-property-any (point-min) (point-max) 'diff-haven-ask-anim t))
          ;; Insert before the spacer so the pinned prompt's boundary
          ;; advances even when the popup has no more room to grow.
          (setq mr-x/quick-ask--stream-end (copy-marker (line-beginning-position 0))))
        (setq buffer-read-only nil)
        (mr-x/quick-ask--answer-numbers)
        (use-local-map mr-x/quick-ask-waiting-map)
        (overlay-put mr-x/quick-ask--field-overlay 'local-map mr-x/quick-ask-waiting-field-map)
        (when (bound-and-true-p evil-local-mode) (evil-normalize-keymaps))
        (mr-x/quick-ask--show-state)
        (mr-x/quick-ask--refit (current-buffer))
        (setq mr-x/quick-ask--heartbeat (mr-x/quick-ask--start-thinking-animation)))

      (defun mr-x/quick-ask--append-answer (delta)
        "Append DELTA above the busy indicator, leaving the field and history alone.
Keep unfinished Markdown as text until the final render."
        (when (and (eq mr-x/quick-ask--phase 'waiting)
                   (markerp mr-x/quick-ask--stream-end) (not (string-empty-p delta)))
          (let ((page (mr-x/quick-ask--reading-position))
                (inhibit-read-only t)
                (buffer-undo-list t)
                (indent (diff-haven-panel-ask-indent)))
            (save-excursion
              (goto-char mr-x/quick-ask--stream-end)
              (when (zerop mr-x/quick-ask--stream-length)
                (insert (propertize "\n" 'read-only t))
                (backward-char))
              (insert (propertize (substring-no-properties delta)
                                  'line-prefix indent 'wrap-prefix indent 'read-only t))
              (set-marker mr-x/quick-ask--stream-end (point))
              (cl-incf mr-x/quick-ask--stream-length (length delta)))
            (when (and (not mr-x/quick-ask--hidden) (get-buffer-window (current-buffer) t))
              ;; The prompt shows the same buffer at full width, without
              ;; the body window's mask.  Measure there before disturbing
              ;; the pinned rows for a chunk that still fits.
              (unless (and (window-live-p mr-x/quick-ask--body)
                           (or mr-x/quick-ask--float-full
                               (and mr-x/quick-ask--posframe
                                    (window-live-p mr-x/quick-ask--prompt-window)
                                    (<= (cdr (window-text-pixel-size mr-x/quick-ask--prompt-window))
                                        mr-x/quick-ask--float-height))))
                (mr-x/quick-ask--refit (current-buffer)))
              (mr-x/quick-ask--restore-page page)))))

      (defun mr-x/quick-ask--stream-answer (text)
        "Append the unseen suffix of the review thread's cumulative answer TEXT."
        (when (and text (> (length text) mr-x/quick-ask--stream-length))
          (mr-x/quick-ask--append-answer (substring text mr-x/quick-ask--stream-length))))

      (defun mr-x/quick-ask--thread-chips ()
        "Use the scope captured at open, independent of later pane navigation."
        (when mr-x/quick-ask--scopes (list (car mr-x/quick-ask--scopes))))

      (defun mr-x/quick-ask--thread-max-id (session)
        "The highest entry id in SESSION's thread, 0 when empty."
        (apply #'max 0 (mapcar (lambda (e) (plist-get e :id)) (diff-haven-thread-entries session))))

      (defun mr-x/quick-ask--failed-text (answer)
        "The line a failed ANSWER leaves in the box, after whatever it said."
        (string-join (delq nil (list (let ((text (plist-get answer :text)))
                                       (and (stringp text) (not (string-empty-p text)) text))
                                     (format "Failed: %s" (or (plist-get answer :error) "no answer"))))
                     "\n\n"))

      (defun mr-x/quick-ask--thread-view (session)
        "What the box shows of SESSION's thread: (:exchanges LIST :waiting (QUESTION . STATUS)).
      The box shows only questions it asked itself.  A notice, or a failed
      answer, is a short line the box shows rather than drops."
        (let* ((entries (diff-haven-thread-entries session))
               exchanges waiting partial)
          ;; The entry of the question just sent: now, or when its wait ends.
          (when mr-x/quick-ask--awaiting
            (when-let ((entry (seq-find (lambda (e) (and (eq (plist-get e :kind) 'question)
                                                         (> (plist-get e :id) (cdr mr-x/quick-ask--awaiting))
                                                         (not (memq (plist-get e :id) mr-x/quick-ask--mine))
                                                         (equal (plist-get e :text) (car mr-x/quick-ask--awaiting))))
                                        entries)))
              (setq mr-x/quick-ask--mine (append mr-x/quick-ask--mine (list (plist-get entry :id)))
                    mr-x/quick-ask--awaiting nil)))
          (dolist (question (seq-filter (lambda (e) (and (eq (plist-get e :kind) 'question)
                                                         (memq (plist-get e :id) mr-x/quick-ask--mine)))
                                        entries))
            (let* ((text (plist-get question :text))
                   (answer (seq-find (lambda (e) (and (eq (plist-get e :kind) 'answer)
                                                      (eql (plist-get e :question-id) (plist-get question :id))))
                                     entries)))
              (pcase (and answer (plist-get answer :state))
                ((or 'nil 'streaming)
                 (setq waiting (cons text nil) partial (plist-get answer :text)))
                ;; A finished answer names its thread entry, for a fix request.
                ('done (push (list text (plist-get answer :text) (plist-get answer :id)) exchanges))
                (_ (push (cons text (mr-x/quick-ask--failed-text answer)) exchanges)))))
          ;; A question sent but not in the thread yet waits behind a notice, or
          ;; was never asked (the wait was cancelled, or the retry failed).
          (when mr-x/quick-ask--awaiting
            (let ((notice (plist-get (car (last (seq-filter (lambda (e) (and (eq (plist-get e :kind) 'notice)
                                                                             (> (plist-get e :id) (cdr mr-x/quick-ask--awaiting))))
                                                            entries)))
                                     :text)))
              (if (diff-haven-thread-waiting-p session)
                  (setq waiting (cons (car mr-x/quick-ask--awaiting) notice))
                (setq mr-x/quick-ask--stale
                      (append mr-x/quick-ask--stale
                              (list (cons (car mr-x/quick-ask--awaiting) (or notice "The question was not asked.")))))
                (setq mr-x/quick-ask--awaiting nil))))
          (list :exchanges (append (nreverse exchanges) mr-x/quick-ask--stale) :waiting waiting :partial partial
                ;; The agent's requests belong to the answer the box waits on.
                :permissions (and waiting (mr-x/quick-ask--thread-permission-ids session entries)))))

      (defvar mr-x/quick-ask--thread-requests nil
        "Requests review agents are waiting on, as (SESSION ENTRY-ID PERMISSION).
      Kept for the tool call's title and command; the thread says which still wait.")

      (defun mr-x/quick-ask--thread-permission-ids (session entries)
        "Entry ids of SESSION's requests waiting on the reviewer, the answerable one first.
      ENTRIES are its thread's."
        (when-let* (((fboundp 'diff-haven-thread-permission-waiting-id))
                    (first (diff-haven-thread-permission-waiting-id session)))
          (cons first
                (delq nil (mapcar (lambda (e)
                                    (and (eq (plist-get e :kind) 'permission)
                                         (eq (plist-get e :state) 'pending)
                                         (not (eql (plist-get e :id) first))
                                         (plist-get e :id)))
                                  entries)))))

      (defun mr-x/quick-ask--thread-request (session id)
        "SESSION's waiting request ID as the box's prompt takes one.
      Allow once and deny only, answered through the thread: the chat, the box
      and SPC c 1 / 2 all end the same request."
        (let ((known (nth 2 (seq-find (lambda (r) (and (eq (car r) session) (eql (nth 1 r) id)))
                                      mr-x/quick-ask--thread-requests)))
              (entry (seq-find (lambda (e) (eql (plist-get e :id) id))
                               (diff-haven-thread-entries session))))
          (list (cons :tool-call (or (map-elt known :tool-call)
                                     (list (cons :title (or (plist-get entry :text) "a tool")))))
                (cons :options (list (list (cons :kind "allow_once") (cons :option-id "allow_once"))
                                     (list (cons :kind "reject_once") (cons :option-id "reject_once"))))
                (cons :respond (lambda (kind) (diff-haven-thread-permission-resolve session id kind))))))

      (defun mr-x/quick-ask--thread-request-queued (session id permission)
        "Remember PERMISSION, request ID of SESSION, and show it in a box asking through SESSION.
      The thread changed before the request was answerable, so the box is redrawn here."
        (push (list session id permission) mr-x/quick-ask--thread-requests)
        (mr-x/quick-ask--on-thread-changed session nil))

      (defun mr-x/quick-ask--thread-request-ended (session id _permission)
        "Forget request ID of SESSION: it was answered, or its agent or review is gone."
        (setq mr-x/quick-ask--thread-requests
              (seq-remove (lambda (r) (and (eq (car r) session) (eql (nth 1 r) id)))
                          mr-x/quick-ask--thread-requests)))

      (with-eval-after-load 'diff-haven-thread-agent
        (add-hook 'diff-haven-thread-permission-queued-functions #'mr-x/quick-ask--thread-request-queued)
        (add-hook 'diff-haven-thread-permission-ended-functions #'mr-x/quick-ask--thread-request-ended))

      (defun mr-x/quick-ask--exchange-answer (exchange)
        "The answer text of EXCHANGE: (QUESTION . ANSWER), or (QUESTION ANSWER ID)."
        (if (consp (cdr exchange)) (cadr exchange) (cdr exchange)))

      (require 'quick-ask-request)

      (defun mr-x/quick-ask--input-text ()
        "What is typed in the input line, or nil."
        (when (and (markerp mr-x/quick-ask--input-start) (marker-buffer mr-x/quick-ask--input-start)
                   (markerp mr-x/quick-ask--input-end))
          (let ((text (string-trim (buffer-substring-no-properties
                                    mr-x/quick-ask--input-start mr-x/quick-ask--input-end))))
            (and (not (string-empty-p text)) text))))

      (defun mr-x/quick-ask--thread-sync ()
        "Redraw this box from its review's thread, when what it shows has changed.
      Text typed in the input line survives the redraw."
        (let* ((view (mr-x/quick-ask--thread-view mr-x/quick-ask--thread-session))
               (exchanges (plist-get view :exchanges))
               (waiting (plist-get view :waiting))
               (permissions (plist-get view :permissions))
               (key (list exchanges waiting permissions)))
          (unless (equal key mr-x/quick-ask--drawn-key)
            (setq mr-x/quick-ask--drawn-key key)
            (cond
             (waiting
              (mr-x/quick-ask--remember-draft)
              (setq mr-x/quick-ask--exchanges exchanges)
              (mr-x/quick-ask--draw-waiting (car waiting) (cdr waiting))
              ;; What the agent asks to run, above the busy indicator.
              (let ((session mr-x/quick-ask--thread-session))
                (setq quick-ask-permission--pending
                      (mapcar (lambda (id) (mr-x/quick-ask--thread-request session id)) permissions)))
              (when permissions (quick-ask-permission--draw)))
             (exchanges
              (mr-x/quick-ask--remember-draft)
              (setq quick-ask-permission--pending nil)
              (let ((last (car (last exchanges))))
                (setq mr-x/quick-ask--question (car last)
                      mr-x/quick-ask--response (mr-x/quick-ask--exchange-answer last)))
              (setq mr-x/quick-ask--exchanges exchanges)
              (mr-x/quick-ask--show-exchanges exchanges))))
          ;; Text changes do not replace the card, even during a tool request.
          (when waiting (mr-x/quick-ask--stream-answer (plist-get view :partial)))))

      (defun mr-x/quick-ask--on-thread-changed (session _entry)
        "Redraw an open box that asks through SESSION.
      An error here must not reach the thread, which is mid-question."
        (with-demoted-errors "Quick Ask: %S"
          (when-let* ((buf (get-buffer "*quick-ask*"))
                      ((buffer-live-p buf))
                      ((not mr-x/quick-ask--submitting))
                      ((eq session (buffer-local-value 'mr-x/quick-ask--thread-session buf))))
            (with-current-buffer buf (mr-x/quick-ask--thread-sync)))))

      (with-eval-after-load 'diff-haven-thread
        (add-hook 'diff-haven-thread-changed-functions #'mr-x/quick-ask--on-thread-changed))

      (defun mr-x/quick-ask--submit-thread (session question)
        "Ask QUESTION through SESSION's review thread; the box redraws from the thread.
      When the thread refuses (busy, or a question waiting), the box is left as it was."
        (require 'diff-haven-thread-agent)
        (let ((chips (mr-x/quick-ask--thread-chips))
              (before (mr-x/quick-ask--thread-max-id session)))
          (let ((mr-x/quick-ask--submitting t))
            (diff-haven-thread-ask session question chips))
          (setq mr-x/quick-ask--awaiting (cons question before)
                ;; The question is sent: its text is no longer a draft.
                mr-x/quick-ask--typed nil
                mr-x/quick-ask--input-start nil
                mr-x/quick-ask--input-end nil
                mr-x/quick-ask--drawn-key nil)
          (mr-x/quick-ask--thread-sync)))

      (defun mr-x/quick-ask--submit-session (question)
        "Send QUESTION to the hidden agent-shell session and wait for its answer."
        (let* ((follow-up (and mr-x/quick-ask--exchanges t))
               ;; The session remembers the context it was given.
               (preamble (if (and follow-up
                                  (equal mr-x/quick-ask--context-items mr-x/quick-ask--context-sent))
                             ""
                           (mr-x/quick-ask--format-context-preamble)))
               (full-prompt (concat preamble mr-x/quick-ask--response-style question))
               (popup-buf (current-buffer))
               (shell-buf (mr-x/quick-ask--ensure-session default-directory)))
          ;; Check if shell is busy
          (when (with-current-buffer shell-buf (shell-maker-busy))
            (user-error "Claude is still thinking about the previous question"))
          (unless (string-empty-p preamble)
            (cl-pushnew preamble mr-x/quick-ask--sent-contexts :test #'equal))
          (setq mr-x/quick-ask--context-sent (copy-sequence mr-x/quick-ask--context-items))
          ;; Show the busy card with its inline prompt spinner.
          (mr-x/quick-ask--draw-waiting question)
          (with-current-buffer shell-buf (setq mr-x/quick-ask--stream-target popup-buf))
          ;; Subscribe to turn-complete BEFORE sending (avoid race condition)
          (let ((sub-token nil))
            (setq sub-token
                  (agent-shell-subscribe-to
                   :shell-buffer shell-buf
                   :event 'turn-complete
                   :on-event
                   (lambda (_event)
                     ;; One-shot: unsubscribe immediately
                     (agent-shell-unsubscribe :subscription sub-token)
                     ;; Extract response and render in popup
                     (when (and (buffer-live-p popup-buf)
                                (eq sub-token (buffer-local-value 'mr-x/quick-ask--turn-subscription popup-buf)))
                       (let ((response (with-current-buffer shell-buf
                                         (setq mr-x/quick-ask--stream-target nil)
                                         (mr-x/quick-ask--last-response))))
                         (with-current-buffer popup-buf
                           (mr-x/quick-ask--show-response question response)))))))
            (setq mr-x/quick-ask--turn-subscription sub-token))
          ;; Send the prompt
          (agent-shell--insert-to-shell-buffer
           :shell-buffer shell-buf
           :text full-prompt
           :submit t
           :no-focus t)))

      (defun mr-x/quick-ask--submit ()
        "Submit the question: to the review's thread in a review, else to the hidden session.
      Typed in the box's input line, this also asks a follow-up under an answer."
        (interactive)
        (let ((question (string-trim
                         (buffer-substring-no-properties
                          mr-x/quick-ask--input-start
                          mr-x/quick-ask--input-end))))
          (when (eq mr-x/quick-ask--phase 'waiting) (mr-x/quick-ask--busy))
          (when (string-empty-p question)
            (user-error "No question provided"))
          (if mr-x/quick-ask--thread-session
              (mr-x/quick-ask--submit-thread mr-x/quick-ask--thread-session question)
            (mr-x/quick-ask--submit-session question))))

      (defun mr-x/quick-ask--last-response ()
        "Return the last turn's agent messages as Markdown, or nil.
      Use captured raw chunks: reconstructing streamed, already-rendered
      list items can lose closing emphasis and code delimiters.  Thoughts,
      notices and tool calls stay in the full conversation."
        (when mr-x/quick-ask--response-chunks
          (let ((first t) previous)
            (string-trim
             (mapconcat
              (lambda (chunk)
                (prog1 (concat (when (and (not first) (not (equal previous (car chunk))))
                                 "\n\n")
                               (cdr chunk))
                  (setq first nil previous (car chunk))))
              (reverse mr-x/quick-ask--response-chunks) "")))))

      (defvar-local mr-x/quick-ask--continuation nil
        "Overlay aligning hard line breaks with the field's soft wraps.")

      (defun mr-x/quick-ask--align-continuation ()
        "Keep the prompt on the first line only, without padding the draft."
        (let ((next (save-excursion
                      (goto-char mr-x/quick-ask--input-start)
                      (line-beginning-position 2))))
          (unless (overlayp mr-x/quick-ask--continuation)
            (setq mr-x/quick-ask--continuation (make-overlay next next))
            (overlay-put mr-x/quick-ask--continuation 'priority 1))
          (move-overlay mr-x/quick-ask--continuation next mr-x/quick-ask--input-end)
          (overlay-put mr-x/quick-ask--continuation 'line-prefix
                       (overlay-get mr-x/quick-ask--field-overlay 'wrap-prefix))))

      (defun mr-x/quick-ask--refit-on-change (beg end _old-length)
        "Grow the field as text wraps, keeping the answer where it was."
        (when (and mr-x/quick-ask--input-start (>= beg mr-x/quick-ask--input-start)
                   (<= end mr-x/quick-ask--input-end))
          (with-silent-modifications
            (put-text-property beg end 'display-line-numbers-disable t))
          (mr-x/quick-ask--align-continuation)
          (unless (mr-x/quick-ask--resize-prompt)
            ;; Fitting redisplays the old viewport before the new one exists.
            (save-excursion (mr-x/quick-ask--refit (current-buffer))))))

      (defun mr-x/quick-ask--set-field-prefix (&optional busy frame)
        "Draw the BUSY or idle prompt with optional animation FRAME."
        (pcase-let ((`(,prompt . ,indent) (diff-haven-panel-ask-prefixes busy frame)))
          (unless (equal-including-properties
                   prompt (overlay-get mr-x/quick-ask--field-overlay 'line-prefix))
            (overlay-put mr-x/quick-ask--field-overlay 'line-prefix prompt)
            (overlay-put mr-x/quick-ask--field-overlay 'wrap-prefix indent)
            (when (overlayp mr-x/quick-ask--continuation)
              (overlay-put mr-x/quick-ask--continuation 'line-prefix indent)))))

      (defun mr-x/quick-ask--make-field (start end &optional follow-up busy)
        "Make START..END editable, with FOLLOW-UP bindings and BUSY tint when requested."
        (require 'diff-haven-panel)
        (setq mr-x/quick-ask--input-start (copy-marker start))
        (set-marker-insertion-type mr-x/quick-ask--input-start nil)
        (setq mr-x/quick-ask--input-end (copy-marker end t))
        ;; Field overlay: its keymap replaces the box's own inside the field, so
        ;; typing works naturally and RET asks.
        (setq mr-x/quick-ask--field-overlay (make-overlay start end nil nil t))
        (overlay-put mr-x/quick-ask--field-overlay 'local-map
                     (if follow-up mr-x/quick-ask-follow-up-map mr-x/quick-ask-input-map))
        (overlay-put mr-x/quick-ask--field-overlay 'face '(:extend t :foreground "#ebdbb2"))
        (mr-x/quick-ask--set-field-prefix busy)
        (unless follow-up
          (add-hook 'after-change-functions #'mr-x/quick-ask--refit-on-change nil t)))

      (defun mr-x/quick-ask--draw-exchanges (exchanges &optional waiting)
        "Draw EXCHANGES, optional WAITING question and status, and a live field.
      Only the input line can be edited; the rest of the card is read-only."
        (require 'diff-haven-panel)
        (mr-x/quick-ask--stop-thinking-animation)
        (mr-x/quick-ask--unpin)
        (let ((inhibit-read-only t))
          (setq-local after-change-functions nil)
          (setq-local header-line-format nil)
          (erase-buffer)
          (remove-overlays)
          ;; The design's card (Figma "Compare / quick ask"): origin, then each
          ;; question and answer, the input line, and the exits as keycaps.
          (cond
           (waiting
            (diff-haven-panel-ask-waiting (mr-x/quick-ask--context-label)
                                          (car waiting) (cdr waiting) exchanges
                                          #'mr-x/quick-ask--render-markdown))
           (mr-x/quick-ask--request
            (diff-haven-panel-ask-thread
               (mr-x/quick-ask--request-label) exchanges #'mr-x/quick-ask--render-markdown
               '(("⌘↵" "Send now" yellow) ("C-c C-c" "Queue" fg)
                 ("C-c C-a" "Agent" fg) ("C-g" "Back" dim))
               "REQUEST CHANGES"))
           (t
            (diff-haven-panel-ask-thread
             (mr-x/quick-ask--context-label) exchanges #'mr-x/quick-ask--render-markdown
             (append diff-haven-panel-ask-default-exits '(("C-c C-f" "Request changes" yellow))))))
          (setq mr-x/quick-ask--context-end
                (copy-marker (or (text-property-not-all (point-min) (point-max)
                                                        'diff-haven-ask-context t)
                                 (point-min))))
          (let ((input (text-property-any (point-min) (point-max) 'diff-haven-ask-input t)))
            (mr-x/quick-ask--make-field input (1+ input) t waiting)
            (add-text-properties (point-min) input '(read-only t front-sticky (read-only)))
            ;; Typing at the field's start must pick up neither the lock nor the
            ;; thin row's 0.1 height from the character before it.
            (put-text-property (1- input) input 'rear-nonsticky '(read-only face display line-height))
            (add-text-properties (1+ input) (point-max) '(read-only t)))
          (when mr-x/quick-ask--typed
            (goto-char mr-x/quick-ask--input-start)
            (insert (agent-shell-refs-style-replies mr-x/quick-ask--typed))
            (put-text-property mr-x/quick-ask--input-start mr-x/quick-ask--input-end
                               'display-line-numbers-disable t)
            (mr-x/quick-ask--align-continuation)
            (setq mr-x/quick-ask--typed nil))
          (goto-char (min (1- mr-x/quick-ask--input-end)
                          (+ mr-x/quick-ask--input-start (or mr-x/quick-ask--draft-offset (buffer-size)))))
          (setq mr-x/quick-ask--draft-offset nil)
          (add-hook 'after-change-functions #'mr-x/quick-ask--refit-on-change nil t)))

      (defun mr-x/quick-ask--enter-response-phase ()
        "Put the box in its response phase and show it."
        (setq mr-x/quick-ask--phase 'response)
        (if mr-x/quick-ask--request
            (progn
              (use-local-map mr-x/quick-ask-request-map)
              (overlay-put mr-x/quick-ask--field-overlay 'local-map mr-x/quick-ask-request-map))
          (use-local-map mr-x/quick-ask-response-map))
        (when (bound-and-true-p evil-local-mode) (evil-normalize-keymaps))
        (mr-x/quick-ask--answer-numbers)
        (setq buffer-read-only (not (markerp mr-x/quick-ask--input-start)))
        (unless (markerp mr-x/quick-ask--input-start)
          (when (fboundp 'evil-normal-state)
            (evil-normal-state)))
        (mr-x/quick-ask--show-state)
        (mr-x/quick-ask--display-response (current-buffer)))

      (defun mr-x/quick-ask--show-exchanges (exchanges)
        "Render EXCHANGES in the popup buffer, ready for a follow-up."
        (let ((page (mr-x/quick-ask--reading-position)))
          (setq mr-x/quick-ask--stream-end nil)
          (mr-x/quick-ask--draw-exchanges exchanges)
          (mr-x/quick-ask--enter-response-phase)
          (when page (mr-x/quick-ask--restore-page page))))

      (defun mr-x/quick-ask--show-response (question response)
        "Render QUESTION and RESPONSE in the popup buffer, under what it answered before.
      A failed turn (RESPONSE nil) leaves a failed line and keeps the input line."
        (when (eq mr-x/quick-ask--phase 'waiting) (mr-x/quick-ask--remember-draft))
        ;; RESPONSE contains only agent messages, with original Markdown.
        (let ((clean-response (and response (string-trim response))))
          (when clean-response
            (setq mr-x/quick-ask--question question)
            (setq mr-x/quick-ask--response clean-response))
          (setq mr-x/quick-ask--exchanges
                (append mr-x/quick-ask--exchanges
                        (list (cons question (or clean-response "Failed: no response received")))))
          (mr-x/quick-ask--show-exchanges mr-x/quick-ask--exchanges)))

      ;; Main entry point
      (defun mr-x/quick-ask ()
        "Open Quick Ask, or cycle the scope inside an open review question."
        (interactive)
        (if (derived-mode-p 'mr-x/quick-ask-mode)
            (mr-x/quick-ask-cycle-scope)
          (mr-x/quick-ask--open)))

      (defun mr-x/quick-ask--open ()
        "Capture the source before opening the question card."
        (require 'syzygy-park)
        (let* ((source-buf (current-buffer))
               (source-directory default-directory)
               (session (or (bound-and-true-p diff-haven-pane--session)
                            (bound-and-true-p diff-haven-panel--session)))
               (region (unless (bound-and-true-p diff-haven-panel--session)
                         (agent-shell-refs--selection)))
               (region-beg (car region))
               (region-end (cdr region))
               ;; A spacer or an empty side has no source line to park.
               (source-origin (if (and session (not region))
                                  (condition-case nil (syzygy-park--origin) (user-error nil))
                                (syzygy-park--origin)))
               (selection (and region (derived-mode-p 'diff-haven-pane-mode)
                               (diff-haven-session-pane-selection region-beg region-end)))
               (source-context
                (when region
                  (if selection (plist-get selection :text)
                    (buffer-substring-no-properties region-beg region-end))))
               (source-diff (plist-get selection :diff))
               (scopes (and session (mr-x/quick-ask--review-scopes session region source-diff)))
               (file-item (when (and (not session) (not region) buffer-file-name
                                     (not (derived-mode-p 'special-mode 'image-mode)))
                            (save-restriction
                              (widen)
                              (list :type 'file :label (abbreviate-file-name buffer-file-name)
                                    :content (buffer-substring-no-properties (point-min) (point-max)))))))
          (let ((buf (get-buffer-create "*quick-ask*")))
            (with-current-buffer buf
              (mr-x/quick-ask--unpin)
              (let ((inhibit-read-only t))
                (erase-buffer)
                (remove-overlays)
                (mr-x/quick-ask-mode)
                (add-hook 'kill-buffer-hook #'mr-x/quick-ask--closed nil t)
                (mr-x/quick-ask-open-mode 1)
                (setq mr-x/quick-ask--phase 'input)
                (setq buffer-read-only nil)
                ;; Save source context
                (setq default-directory source-directory)
                (setq mr-x/quick-ask--source-origin source-origin
                      mr-x/quick-ask--source-context source-context)
                (setq mr-x/quick-ask--source-buffer source-buf)
                (setq mr-x/quick-ask--thread-session session
                      mr-x/quick-ask--scopes scopes
                      mr-x/quick-ask--source-region region
                      mr-x/quick-ask--context-items (and file-item (list file-item)))

                ;; Context the source buffer offers, e.g. the walkthrough step.
                ;; One failing function must not break Quick Ask: report it
                ;; and keep the rest.
                (dolist (item (with-current-buffer source-buf
                                (delq nil (mapcar (lambda (fn)
                                                    (condition-case err (funcall fn)
                                                      (error
                                                       (message "Quick Ask: context from %s failed: %s"
                                                                fn (error-message-string err))
                                                       nil)))
                                                  mr-x/quick-ask-context-functions))))
                  (push item mr-x/quick-ask--context-items))

                ;; Auto-attach region if active
                (when region
                  (let* ((content (or source-diff source-context))
                         (line-beg (with-current-buffer source-buf
                                     (line-number-at-pos region-beg)))
                         (line-end (with-current-buffer source-buf
                                     (line-number-at-pos region-end)))
                         (label (or (plist-get source-origin :label)
                                    (format "%s (lines %d-%d)"
                                            (buffer-name source-buf) line-beg line-end))))
                    (push (list :type 'region :label label :content content :auto-selection t)
                          mr-x/quick-ask--context-items)))

                ;; The design's card: context row, the question, keycaps.
                (require 'diff-haven-panel)
                (face-remap-set-base 'default :background "#282828")
                (setq mr-x/quick-ask--context-end nil)
                (mr-x/quick-ask--update-context-display)
                (goto-char (point-max))
                (insert (diff-haven-panel-ask-prompt-divider))

                ;; Editable text region, then the footer after it.
                (setq mr-x/quick-ask--input-start (point-marker))
                (set-marker-insertion-type mr-x/quick-ask--input-start nil)
                (insert "\n")
                (let ((end (point)))
                  (insert (diff-haven-panel-ask-input-padding)
                          (diff-haven-panel-ask-footer
                           '(("C-c f" "file" dim) ("C-c C-t" "dock" dim) ("C-c C-q" "hide" dim)
                             ("C-c C-k" "dismiss" dim))))
                  (mr-x/quick-ask--make-field mr-x/quick-ask--input-start end))))

            ;; A popup at point, or the bottom window (C-c C-t switches).
            (setq mr-x/quick-ask--placement nil)
            (mr-x/quick-ask--show buf))))



;; Pinned @-file aliases (@rig, @emacs-org, …) — see lisp/agent-shell-pins.el
(require 'agent-shell-pins)



;; Prompt divider: a short heavy rule in the prompt's yellow, then a
;; half-height gap, above the live input prompt.
(defface mr-x/agent-shell-prompt-divider
  '((t :foreground "#fabd2f"))
  "Rule drawn above the live agent-shell prompt.")

(defvar-local mr-x/agent-shell-prompt-divider--ov nil)

(defvar mr-x/agent-shell-prompt-divider--string
  (concat (propertize (make-string 24 ?━) 'face 'mr-x/agent-shell-prompt-divider)
          "\n"
          (propertize "\n" 'face '(:height 0.5)))
  "Before-string for the divider overlay.")

(defun mr-x/agent-shell-prompt-divider--sync (&rest _)
  "Move the divider to the live prompt, or hide it when there is none."
  (when (overlayp mr-x/agent-shell-prompt-divider--ov)
    (let ((start (and (fboundp 'agent-shell--live-input-prompt-p)
                      comint-last-prompt
                      (ignore-errors
                        (agent-shell--live-input-prompt-p comint-last-prompt))
                      (marker-position (car comint-last-prompt)))))
      (if start
          (move-overlay mr-x/agent-shell-prompt-divider--ov start start
                        (current-buffer))
        (delete-overlay mr-x/agent-shell-prompt-divider--ov)))
    (mr-x/agent-shell-busy-tint--sync)))

;; Busy tint: while the agent is generating, the divider and the prompt
;; symbol turn the phone's purple (`syzygy-live-phone-bar').  The divider is recolored with a
;; buffer-local face remap.  The symbol is the one before the sent input:
;; while busy `comint-last-prompt' is the empty live prompt at the bottom,
;; so the sent one is found by searching back for the prompt string that
;; still carries the prompt face.  Both symbols get an overlay, re-placed
;; on every sync because agent-shell re-renders the sent line under it.
;; Synced from every buffer change (streaming output) and from
;; `shell-maker-finish-output-hook' (the turn ending).
(defface mr-x/agent-shell-prompt-busy
  '((t :foreground "#c678dd"))
  "Divider and prompt symbol while the agent is generating.")

(defvar-local mr-x/agent-shell-busy-tint--cookie nil
  "Face-remap cookie for the divider while busy, nil when idle.")
(defvar-local mr-x/agent-shell-busy-tint--ovs nil
  "Overlays tinting the prompt symbols while busy.")

(defun mr-x/agent-shell-busy-tint--prompt-string ()
  "The prompt string of the current shell."
  (or (and (bound-and-true-p shell-maker--config)
           (fboundp 'shell-maker-prompt)
           (ignore-errors (shell-maker-prompt shell-maker--config)))
      (bound-and-true-p mr-x/agent-shell-prompt)))

(defun mr-x/agent-shell-busy-tint--ranges ()
  "Ranges (START . END) of the live and the sent prompt symbols."
  (let* ((prompt (mr-x/agent-shell-busy-tint--prompt-string))
         (live (and comint-last-prompt
                    (cons (marker-position (car comint-last-prompt))
                          (marker-position (cdr comint-last-prompt)))))
         (sent (when (and live prompt (not (string-empty-p prompt)))
                 (save-excursion
                   (goto-char (max (point-min) (1- (car live))))
                   (let ((re (concat "^" (regexp-quote prompt))) found)
                     (while (and (not found) (re-search-backward re nil t))
                       (let ((fl (get-text-property (point) 'font-lock-face)))
                         (when (and (not (invisible-p (point)))
                                    (or (eq fl 'comint-highlight-prompt)
                                        (and (listp fl)
                                             (memq 'comint-highlight-prompt fl))))
                           (setq found (cons (point) (+ (point) (length prompt)))))))
                     found)))))
    (delq nil (list live sent))))

(defun mr-x/agent-shell-busy-tint--place ()
  "Keep one tint overlay on each prompt symbol range."
  (let ((ranges (mr-x/agent-shell-busy-tint--ranges))
        keep)
    (dolist (o mr-x/agent-shell-busy-tint--ovs)
      (if (and (overlay-buffer o)
               (member (cons (overlay-start o) (overlay-end o)) ranges))
          (push o keep)
        (delete-overlay o)))
    (dolist (r ranges)
      (unless (seq-find (lambda (o) (and (= (overlay-start o) (car r))
                                         (= (overlay-end o) (cdr r))))
                        keep)
        (let ((o (make-overlay (car r) (cdr r) nil t nil)))
          (overlay-put o 'face 'mr-x/agent-shell-prompt-busy)
          (push o keep))))
    (setq mr-x/agent-shell-busy-tint--ovs keep)))

(defun mr-x/agent-shell-busy-tint--clear ()
  "Remove the busy tint."
  (when mr-x/agent-shell-busy-tint--cookie
    (face-remap-remove-relative mr-x/agent-shell-busy-tint--cookie)
    (setq mr-x/agent-shell-busy-tint--cookie nil))
  (mapc #'delete-overlay mr-x/agent-shell-busy-tint--ovs)
  (setq mr-x/agent-shell-busy-tint--ovs nil))

(defun mr-x/agent-shell-busy-tint--sync (&rest _)
  "Tint the divider and prompt symbols orange while busy, restore when idle."
  (let ((busy (and (fboundp 'shell-maker-busy)
                   (or (shell-maker-busy)
                       (bound-and-true-p syzygy-live--remote-turn-active)))))
    (cond
     (busy
      (unless mr-x/agent-shell-busy-tint--cookie
        (setq mr-x/agent-shell-busy-tint--cookie
              (face-remap-add-relative 'mr-x/agent-shell-prompt-divider
                                       'mr-x/agent-shell-prompt-busy)))
      (mr-x/agent-shell-busy-tint--place))
     (mr-x/agent-shell-busy-tint--cookie
      (mr-x/agent-shell-busy-tint--clear)))))

;; Some paths clear the busy flag after their last buffer change and never
;; run the finish hook (interrupt prints its prompt first, then clears), so
;; the tint stayed on.  Watch the flag itself: every set, on every path,
;; queues a sync in that buffer once the setter has returned.
(defun mr-x/agent-shell-busy-tint--watch (_symbol _value operation where)
  "Queue a busy tint sync in WHERE after `shell-maker--busy' changes."
  (when (and (eq operation 'set) (buffer-live-p where))
    (run-at-time 0 nil
                 (lambda ()
                   (when (buffer-live-p where)
                     (with-current-buffer where
                       (when (bound-and-true-p mr-x/agent-shell-prompt-divider-mode)
                         (mr-x/agent-shell-busy-tint--sync))))))))

(add-variable-watcher 'shell-maker--busy #'mr-x/agent-shell-busy-tint--watch)

(define-minor-mode mr-x/agent-shell-prompt-divider-mode
  "Draw a divider above the live agent-shell prompt."
  :lighter nil
  (if mr-x/agent-shell-prompt-divider-mode
      (progn
        (unless (overlayp mr-x/agent-shell-prompt-divider--ov)
          (setq mr-x/agent-shell-prompt-divider--ov (make-overlay 1 1 nil t t))
          (overlay-put mr-x/agent-shell-prompt-divider--ov 'before-string
                       mr-x/agent-shell-prompt-divider--string))
        (add-hook 'after-change-functions
                  #'mr-x/agent-shell-prompt-divider--sync nil t)
        (add-hook 'shell-maker-finish-output-hook
                  #'mr-x/agent-shell-busy-tint--sync nil t)
        (mr-x/agent-shell-prompt-divider--sync))
    (remove-hook 'after-change-functions
                 #'mr-x/agent-shell-prompt-divider--sync t)
    (remove-hook 'shell-maker-finish-output-hook
                 #'mr-x/agent-shell-busy-tint--sync t)
    (when (overlayp mr-x/agent-shell-prompt-divider--ov)
      (delete-overlay mr-x/agent-shell-prompt-divider--ov))
    (setq mr-x/agent-shell-prompt-divider--ov nil)
    (mr-x/agent-shell-busy-tint--clear)))

(add-hook 'agent-shell-mode-hook #'mr-x/agent-shell-prompt-divider-mode)



(defun mr-x/agent-shell--defer-narrowed-auto-scroll (original &rest args)
  "Skip ORIGINAL's visibility probe while an agent chat is narrowed."
  (unless (and (derived-mode-p 'agent-shell-mode) (buffer-narrowed-p))
    (apply original args)))

(with-eval-after-load 'shell-maker
  (advice-add 'shell-maker--should-auto-scroll-p :around
              #'mr-x/agent-shell--defer-narrowed-auto-scroll))

;; Prompt follow: pull the view down so the live prompt is the bottom line.
;; Runs just before redisplay (never a frame with the prompt floating) and
;; picks the start pixel-exactly: `recenter -1' could clip the prompt line,
;; and Emacs then nudged the view back up, a visible jump.
(defvar mr-x/agent-shell-prompt-follow--dirty nil)

(defun mr-x/agent-shell-prompt-follow--prompt-start ()
  "Start of the live input prompt in the current buffer, or nil."
  (and (fboundp 'agent-shell--live-input-prompt-p)
       comint-last-prompt
       (ignore-errors (agent-shell--live-input-prompt-p comint-last-prompt))
       (marker-position (car comint-last-prompt))))

(defun mr-x/agent-shell-prompt-follow--blank-below-p (window)
  "Non-nil when WINDOW shows at least one empty line below `point-max'."
  (let* ((content (cdr (window-text-pixel-size window (window-start window)
                                               (point-max))))
         (body (window-body-height window t)))
    (> (- body content) (frame-char-height (window-frame window)))))

(defun mr-x/agent-shell-prompt-follow--window (window)
  "Pin WINDOW so the live prompt sits exactly on its bottom line.
Runs before redisplay, so no frame shows the prompt pushed down by a
growing reply (Emacs alone scrolls a frame late) or floated up by a fold."
  (with-current-buffer (window-buffer window)
    (when-let* (((bound-and-true-p mr-x/agent-shell-prompt-follow-mode))
                (start (mr-x/agent-shell-prompt-follow--prompt-start))
                ((>= (window-point window) start)))
      (let* ((ws (window-start window))
             (body (window-body-height window t))
             (h (mr-x/agent-shell-prompt-follow--height window ws body)))
        ;; Reply grew (eob fell below the window), or text above shrank
        ;; (blank space under eob): both want the bottom-pinned start.
        (when (or (> h body)
                  (and (> ws (point-min))
                       (> (- body h) (frame-char-height (window-frame window)))))
          (when-let* ((new (mr-x/agent-shell-prompt-follow--bottom-start window))
                      ((/= new ws)))
            (set-window-start window new t)))))))

(defun mr-x/agent-shell-prompt-follow--height (window from body)
  "Pixel height of FROM..`point-max' in WINDOW, measured no further than
twice BODY.  Unbounded, one measure walks a whole multi-megabyte reply,
and this runs on every redisplay."
  (cdr (window-text-pixel-size window from (point-max) nil (* 2 body))))

(defun mr-x/agent-shell-prompt-follow--bottom-start (window)
  "Highest window start that still shows `point-max' fully in WINDOW.
Walks up from eob one screen line at a time.  Stops when a step makes
no progress (`vertical-motion' can stall on invisible text, which hung
the daemon on 2026-09-30) and after twice the window's line count."
  (let ((body (window-body-height window t))
        (steps (+ 10 (* 2 (window-body-height window))))
        (best nil))
    (save-excursion
      (goto-char (point-max))
      (beginning-of-visual-line)
      (catch 'done
        (while (> steps 0)
          (setq steps (1- steps))
          (if (> (mr-x/agent-shell-prompt-follow--height window (point) body)
                 body)
              (throw 'done nil)
            (setq best (point))
            (when (bobp) (throw 'done nil))
            (let ((prev (point)))
              (vertical-motion -1 window)
              (unless (< (point) prev) (throw 'done nil)))))))
    best))

(defun mr-x/agent-shell-prompt-follow--pre-redisplay (_windows)
  (when mr-x/agent-shell-prompt-follow--dirty
    (setq mr-x/agent-shell-prompt-follow--dirty nil)
    (dolist (window (window-list-1 nil 'nomini t))
      (ignore-errors (mr-x/agent-shell-prompt-follow--window window)))))

(add-hook 'pre-redisplay-functions #'mr-x/agent-shell-prompt-follow--pre-redisplay)

(defun mr-x/agent-shell-prompt-follow--schedule (&rest _)
  "Mark for a check just before the next redraw."
  (setq mr-x/agent-shell-prompt-follow--dirty t))

(define-minor-mode mr-x/agent-shell-prompt-follow-mode
  "Keep the live agent-shell prompt on the window's bottom line."
  :lighter nil
  (if mr-x/agent-shell-prompt-follow-mode
      (progn
        (add-hook 'after-change-functions
                  #'mr-x/agent-shell-prompt-follow--schedule nil t)
        (add-hook 'post-command-hook
                  #'mr-x/agent-shell-prompt-follow--schedule nil t)
        (add-hook 'window-size-change-functions
                  #'mr-x/agent-shell-prompt-follow--schedule)
        (mr-x/agent-shell-prompt-follow--schedule))
    (remove-hook 'after-change-functions
                 #'mr-x/agent-shell-prompt-follow--schedule t)
    (remove-hook 'post-command-hook
                 #'mr-x/agent-shell-prompt-follow--schedule t)))

(add-hook 'agent-shell-mode-hook #'mr-x/agent-shell-prompt-follow-mode)

