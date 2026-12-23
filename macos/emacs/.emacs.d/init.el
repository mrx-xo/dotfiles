;;; -*- lexical-binding: t; -*-

(load (expand-file-name "lisp/mr-x-boot-status" user-emacs-directory) nil t)
(mr-x/boot-status-start)

(defvar elpaca-installer-version 0.12)
(defvar elpaca-directory (expand-file-name "elpaca/" user-emacs-directory))
(defvar elpaca-builds-directory (expand-file-name "builds/" elpaca-directory))
(defvar elpaca-sources-directory (expand-file-name "sources/" elpaca-directory))
(defvar elpaca-order '(elpaca :repo "https://github.com/progfolio/elpaca.git"
                              :ref nil :depth 1 :inherit ignore
                              :files (:defaults "elpaca-test.el" (:exclude "extensions"))
                              :build (:not elpaca-activate)))
(let* ((repo  (expand-file-name "elpaca/" elpaca-sources-directory))
       (build (expand-file-name "elpaca/" elpaca-builds-directory))
       (order (cdr elpaca-order))
       (default-directory repo))
  (add-to-list 'load-path (if (file-exists-p build) build repo))
  (unless (file-exists-p repo)
    (make-directory repo t)
    (when (<= emacs-major-version 28) (require 'subr-x))
    (condition-case-unless-debug err
        (if-let* ((buffer (pop-to-buffer-same-window "*elpaca-bootstrap*"))
                  ((zerop (apply #'call-process `("git" nil ,buffer t "clone"
                                                  ,@(when-let* ((depth (plist-get order :depth)))
                                                      (list (format "--depth=%d" depth) "--no-single-branch"))
                                                  ,(plist-get order :repo) ,repo))))
                  ((zerop (call-process "git" nil buffer t "checkout"
                                        (or (plist-get order :ref) "--"))))
                  (emacs (concat invocation-directory invocation-name))
                  ((zerop (call-process emacs nil buffer nil "-Q" "-L" "." "--batch"
                                        "--eval" "(byte-recompile-directory \".\" 0 'force)")))
                  ((require 'elpaca))
                  ((elpaca-generate-autoloads "elpaca" repo)))
            (progn (message "%s" (buffer-string)) (kill-buffer buffer))
          (error "%s" (with-current-buffer buffer (buffer-string))))
      ((error) (warn "%s" err) (delete-directory repo 'recursive))))
  (unless (require 'elpaca-autoloads nil t)
    (require 'elpaca)
    (elpaca-generate-autoloads "elpaca" repo)
    (let ((load-source-file-function nil)) (load "./elpaca-autoloads"))))
(add-hook 'after-init-hook #'elpaca-process-queues)
(elpaca `(,@elpaca-order))

(elpaca elpaca-use-package
  ;; Enable Elpaca support for use-package's :ensure keyword.
  (elpaca-use-package-mode))

;; cond-let is required by magit-section but not on MELPA
(use-package cond-let
  :ensure (:host github :repo "tarsius/cond-let"))


;; compat MUST be queued before any package that depends on it (org-modern,
;; org-super-agenda, vertico, magit, ...). If it's declared later, elpaca has
;; already queued it as a transitive dependency and re-queuing it errors out
;; ("compat previously queued as dependency of ..." -> Wrong type argument: listp)
;; which aborts the rest of init in daemon mode.
;; Emacs 30 ships compat v30 but newer packages need v31+, so force-require it.
(use-package compat
  :ensure t
  :demand t
  :config
  (require 'compat-31))

(use-package transient
  :ensure t
  :demand t)

;; Load org early to avoid version conflicts
(elpaca org)
(elpaca-wait)

;; Ensure .org files always open in org-mode (fixes version mismatch issues)
(add-to-list 'auto-mode-alist '("\\.org\\'" . org-mode))

;; Function to fix any .org files stuck in fundamental-mode
(defun mr-x/fix-org-mode-buffers ()
  "Fix any .org files that opened in fundamental-mode"
  (interactive)
  (dolist (buffer (buffer-list))
    (when (and (buffer-file-name buffer)
               (string-match "\\.org$" (buffer-file-name buffer))
               (not (eq (with-current-buffer buffer major-mode) 'org-mode)))
      (with-current-buffer buffer
        (org-mode)))))




(prefer-coding-system 'utf-8)
(set-default-coding-systems 'utf-8)
(set-terminal-coding-system 'utf-8)
(set-keyboard-coding-system 'utf-8)

;; The blocking "Select coding system (default raw-text)" minibuffer
;; prompt has repeatedly stalled the daemon mid phone turn (acp-mobile):
;; some write got text where a char arrived as undecoded bytes (em-dash
;; as raw \342\200\224), and write-region prompts before writing.  When
;; raw eight-bit bytes are the only offenders, answering is pointless —
;; utf-8 emits eight-bit chars back as their original bytes, identical
;; output to the suggested raw-text — so answer utf-8 automatically and
;; log buffer, snippet, and backtrace to var/coding-prompt-trap.log to
;; identify the producer of the undecoded text.  Anything other than
;; pure raw bytes still prompts normally.
(defun mr-x/coding-prompt-trap (orig from to codings unsafe &optional rejected default)
  "Auto-answer the coding-system prompt when only raw bytes are at fault."
  (let* ((text (if (stringp from) from (buffer-substring-no-properties from to)))
         (raw-re "[\x3fff80-\x3fffff]")
         (raw-pos (string-match raw-re text)))
    (if (and raw-pos
             (let ((ok (find-coding-systems-string
                        (replace-regexp-in-string raw-re "" text))))
               (or (memq 'undecided ok) (memq 'utf-8 ok))))
        (prog1 'utf-8
          (ignore-errors
            (let ((coding-system-for-write 'utf-8)
                  (bt (with-output-to-string (backtrace)))
                  (log-file (expand-file-name "var/coding-prompt-trap.log"
                                              user-emacs-directory)))
              (write-region
               (format "%s buffer=%S snippet=%S\n%s\n---\n"
                       (format-time-string "%F %T")
                       (buffer-name)
                       (substring text
                                  (max 0 (- raw-pos 80))
                                  (min (length text) (+ raw-pos 20)))
                       (substring bt 0 (min 4000 (length bt))))
               nil log-file t 'silent)
              (message "Raw bytes written as-is (see coding-prompt-trap.log)"))))
      (funcall orig from to codings unsafe rejected default))))
(advice-add 'select-safe-coding-system-interactively :around #'mr-x/coding-prompt-trap)

(setq gc-cons-threshold (* 100 1024 1024)) ;; 100MB

;; "Idle" only means no keypress, so a plain idle GC fires while you
;; watch an agent stream and freezes the reply for ~130ms.  Skip the
;; pass while any agent-shell is busy; the next idle period retries.
(defun mr-x/agent-shell-busy-p ()
  "Non-nil when any agent-shell buffer has a request in flight."
  (and (fboundp 'agent-shell--active-requests-p)
       (seq-some (lambda (buf)
                   (with-current-buffer buf
                     (and (derived-mode-p 'agent-shell-mode)
                          (bound-and-true-p agent-shell--state)
                          (ignore-errors
                            (agent-shell--active-requests-p agent-shell--state)))))
                 (buffer-list))))

(defun mr-x/idle-garbage-collect ()
  "Collect garbage when idle, unless an agent is streaming."
  (unless (mr-x/agent-shell-busy-p)
    (garbage-collect)))

(run-with-idle-timer 5 t #'mr-x/idle-garbage-collect)

(setq native-comp-async-report-warnings-errors 'silent)

(require 'warnings)
(add-to-list 'warning-suppress-log-types '(files missing-lexbind-cookie))

(add-to-list 'load-path (expand-file-name "lisp" user-emacs-directory))
(add-to-list 'load-path (expand-file-name "~/.dotfiles/shared/emacs/lisp/syzygy"))

(dolist (command '(mr-x/strudel-play mr-x/strudel-update mr-x/strudel-stop
                   mr-x/strudel-show-audio mr-x/strudel-shutdown))
  (autoload command "strudel-control" nil t))

;; org-mcp is a local project under ~/roaming (synced via Syncthing); load it
;; only when present so a machine without ~/roaming yet doesn't abort all of init.
(let ((org-mcp-dir "~/roaming/projects/MCP servers/org-mcp/src/elisp"))
  (when (file-directory-p org-mcp-dir)
    (add-to-list 'load-path org-mcp-dir)
    (require 'org-mcp nil t)))


      (use-package org
        :ensure nil
        :demand t
  	:hook (org-mode . mr-x/org-mode-setup)
  	:config
  	;; Move org-agenda-files here
  	(setq org-agenda-files '("~/roaming/agenda.org"))
  	
  	;; Move clock persistence here  
  	(setq org-clock-persist t)
  	(org-clock-persistence-insinuate)
  	
  	;; Define setup function here
  	(defun mr-x/org-mode-setup()
  	  (visual-line-mode 1)
  	  (auto-fill-mode 0)
  	  (setq org-agenda-include-diary nil)
  	  (setq org-fold-core-style 'overlays)
  	  (setq org-agenda-span 'day)
  	  (setq evil-auto-indent nil))
  	
  	;; Rest of org config
  	(setq org-ellipsis " ‧")
  	(setq org-hide-emphasis-markers t)
  	(setq org-agenda-start-with-log-mode t)
  	(setq org-log-done 'time)
  	(setq org-log-into-drawer t)

  	;; testing

  	(setq org-M-RET-may-split-line '((default . nil)))

  	;; Follow file: links in the current window, not a new one.
  	(setf (alist-get 'file org-link-frame-setup) #'find-file)
  	(setq org-list-automatic-rules 
  	      '((checkbox . t)
  	       (indent . nil)
  	       (ordered . nil)))

  	(setq org-highlight-latex-and-related '(latex))

  					      ; org- habit setup

  	(require 'org-habit)
  	(add-to-list 'org-modules 'org-habit)
  	(setq org-habit-graph-column 60)
  	(advice-add 'org-habit-insert-consistency-graphs :before
  	            (lambda (&rest _)
  	              (setq org-habit-graph-column
  	                    (min 60 (- (window-width) 32)))))

  	;; org-habit-flex: weekday-specific habits
  	(require 'org-habit-flex)
  	(org-habit-flex-activate)

  	;; ── Color palette ──────────────────────────────────
  	(defvar mr-x/palettes
  	  '((dark
  	     . ((gold      . "#fabd2f")
  	        (orange    . "#fe8019")
  	        (green     . "#8ec07c")
  	        (lime      . "#b8bb26")
  	        (cream     . "#ebdbb2")
  	        (gray      . "#665c54")
  	        (gray-warm . "#897d6c")
  	        (red       . "#FF1800")
  	        (muted     . "#62656A")
  	        (mint      . "#B7CBA8")
  	        (bg        . "#1d2021")))
  	    (eink
  	     . ((gold      . "#000000")
  	        (orange    . "#5f0000")
  	        (green     . "#005f00")
  	        (lime      . "#005f00")
  	        (cream     . "#1c1c1c")
  	        (gray      . "#8a8a8a")
  	        (gray-warm . "#3a3a3a")
  	        (red       . "#5f0000")
  	        (muted     . "#767676")
  	        (mint      . "#00005f")
  	        (bg        . "#ffffff"))))
  	  "Per-profile color palettes for org-agenda and related UI.
Each profile maps the same semantic color names to display-tuned values;
`mr-x/color' resolves NAME against the current frame's profile.")

  	(defun mr-x/frame-profile (&optional frame)
  	  "Return the styling profile symbol for FRAME (default: selected).
Resolved from the frame's self-declared `device' parameter — set by that
device's emacsclient launcher (CALLIOPE's ~/.shortcuts/emx passes its
machine-id).  Falls back to the display type.

NOTE: the fallback keys purely on graphic-vs-tty, so ANY untagged tty
frame gets `eink'.  Fine while CALLIOPE is the only tty device — but if
another tty device joins that wants different styling, it MUST tag its
frame with a `device' param mapped in the pcase below, or it inherits
eink by default."
  	  (let ((frame (or frame (selected-frame))))
  	    (pcase (frame-parameter frame 'device)
  	      ('calliope 'eink)
  	      ;; new tty devices go here, e.g.  ('some-device 'dark)
  	      (_ (if (display-graphic-p frame) 'dark 'eink)))))

  	(defun mr-x/color (name &optional profile)
  	  "Look up semantic color NAME in PROFILE's palette.
PROFILE is a symbol (`dark' / `eink'); defaults to the current frame's
profile via `mr-x/frame-profile'.  Pass an explicit PROFILE for values
baked at load/config time, where the selected frame is unreliable (e.g.
during daemon init the selected frame is non-graphic)."
  	  (let* ((profile (or profile (mr-x/frame-profile)))
  	         (palette (alist-get profile mr-x/palettes)))
  	    (alist-get name palette)))

  	;; ── Agenda section header builder ──────────────────
  	(defvar mr-x/agenda-separator "────────────────────"
  	  "Separator string used under agenda section headers.")

  	(defun mr-x/agenda-header (icon name)
  	  "Build a section header with ICON, NAME, and a separator line.
  Color is applied post-render by `mr-x/style-agenda-separators'
  since org-agenda overrides text properties on headers."
  	  (concat "\n" icon "  " name "\n" mr-x/agenda-separator "\n"))

  	;; ── TODO keywords ─────────────────────────────────
  	(setq org-todo-keywords
  	      '((sequence
  		 "TODO(t)"
  		 "NEXT(n)"
  		 "WAIT(w@/!)"
  		 "|"
  		 "DONE(d!)"
  		 "CANC(k@)")))

        (defface mr-x/org-todo-todo-face
          `((t (:foreground ,(mr-x/color 'bg 'dark)
                :background ,(mr-x/color 'red 'dark) :weight bold)))
          "Face for TODO keywords; Calliope overrides it per frame.")

        (defface mr-x/org-todo-next-face
          `((t (:foreground ,(mr-x/color 'bg 'dark)
                :background ,(mr-x/color 'orange 'dark) :weight bold)))
          "Face for NEXT keywords; Calliope overrides it per frame.")

        (defface mr-x/org-todo-wait-face
          `((t (:foreground ,(mr-x/color 'bg 'dark)
                :background ,(mr-x/color 'mint 'dark) :weight bold)))
          "Face for WAIT keywords; Calliope overrides it per frame.")

        (defface mr-x/org-todo-done-face
          `((t (:foreground ,(mr-x/color 'bg 'dark)
                :background ,(mr-x/color 'muted 'dark) :weight bold)))
          "Face for DONE keywords; Calliope overrides it per frame.")

        (defface mr-x/org-todo-cancelled-face
          `((t (:foreground ,(mr-x/color 'bg 'dark)
                :background ,(mr-x/color 'muted 'dark) :weight bold)))
          "Face for CANC keywords; Calliope overrides it per frame.")

        (defconst mr-x/todo-faces
          '(("TODO" . mr-x/org-todo-todo-face)
            ("NEXT" . mr-x/org-todo-next-face)
            ("WAIT" . mr-x/org-todo-wait-face)
            ("DONE" . mr-x/org-todo-done-face)
            ("CANC" . mr-x/org-todo-cancelled-face))
          "TODO keyword faces used by both org and org-modern.")

  	(setq org-todo-keyword-faces mr-x/todo-faces)

  	(custom-set-faces
  	 '(org-level-1 ((t (:foreground "#fe8019" :weight bold :height 1.15))))
  	 '(org-level-2 ((t (:foreground "#fabd2f" :weight bold))))
  	 '(org-level-3 ((t (:foreground "#b8bb26"))))
  	 '(org-level-4 ((t (:foreground "#8ec07c"))))
  	 '(org-level-5 ((t (:foreground "#d3869b"))))
  	 '(org-level-6 ((t (:foreground "#505050"))))
  	 '(org-level-7 ((t (:foreground "#404040"))))
  	 '(org-link ((t (:foreground "#83a598" :underline t))))))

      (use-package org-modern
  	:ensure t
  	:hook (org-mode . org-modern-mode)
  	:custom
  	(org-modern-star 'replace)
  	(org-modern-replace-stars "❖✦⬡◈✧◇▸")
  	(org-modern-hide-stars nil)
  	(org-modern-table nil)
  	(org-modern-todo-faces mr-x/todo-faces))

      ;; phscroll — wide org tables scroll horizontally instead of
      ;; getting shredded by visual-line-mode; prose keeps wrapping.
      ;; Inside a table: C-x < / C-x > page, C-S-l recenters (cycles),
      ;; shift+wheel or two-finger horizontal swipe scrolls.
      (use-package phscroll
  	:ensure (:host github :repo "misohena/phscroll")
  	:after org
  	:config
  	(setq org-startup-truncated nil)
  	(require 'org-phscroll)
  	;; mac trackpad: two-finger horizontal swipe scrolls the table
  	(define-key phscroll-mode-map [wheel-left]  #'phscroll-mwheel-scroll-left*)
  	(define-key phscroll-mode-map [wheel-right] #'phscroll-mwheel-scroll-right*))

      ;; Skip org-indent in hidden buffers (leading-space names, e.g. agent
      ;; transcript renders): nobody sees them, and org 10.0-pre's headline
      ;; parser chokes on markdown-shaped content there with an endlessly
      ;; retried "rx '**' range error" from the org-indent init timer.
      (defun my/org-indent-unless-hidden ()
        (unless (string-prefix-p " " (buffer-name))
          (org-indent-mode 1)))
      (add-hook 'org-mode-hook #'my/org-indent-unless-hidden)

      ;; org-tidy replaces a :PROPERTIES:/:LOGBOOK: drawer with one mark parked
      ;; on the heading line. Two upstream bugs need guarding:
      ;;
      ;; 1. `org-element-end' counts an element's trailing blank lines, so the
      ;;    last drawer in a buffer yields an overlay reaching `point-max'.
      ;;    Headings appended below it land inside that overlay and stop being
      ;;    displayed — the text is still in the buffer, so search finds it and
      ;;    point can move there, but nothing renders.
      ;; 2. `org-tidy-overlays' is a `defvar-local', so `kill-all-local-variables'
      ;;    (revert-buffer, re-running the major mode) drops org-tidy's record of
      ;;    its overlays without deleting the overlays themselves.
      ;;    `org-tidy-untidy-buffer' can never reach them again, and each later
      ;;    session stacks a fresh set on top of the orphans.
      ;;
      ;; Together these hid 106 lines of roaming/notes/homelab.org behind five
      ;; stacked orphans, found 2026-09-06.
      (defface mr-x/org-tidy-mark
        `((t (:foreground ,(mr-x/color 'red 'dark))))
        "Face for org-tidy's collapsed-drawer mark.
Red, so it reads as distinct from the orange `org-ellipsis' dot, which
marks a fold made by hand rather than one org-tidy applied.")

      (defun mr-x/org-tidy-sweep-orphans (&rest _)
        "Delete org-tidy overlays that org-tidy no longer tracks."
        (let ((tracked (mapcar (lambda (i) (plist-get i :ov)) org-tidy-overlays))
              (marks (list "" (format " %s" org-tidy-properties-inline-symbol))))
          (dolist (o (overlays-in (point-min) (point-max)))
            (when (and (member (overlay-get o 'display) marks)
                       (not (memq o tracked)))
              (delete-overlay o)))))

      (defun mr-x/org-tidy-clamp-overlays (&rest _)
        "Clamp each org-tidy overlay to its drawer's :END: line."
        (dolist (item org-tidy-overlays)
          (let ((o (plist-get item :ov)))
            (when (and (overlayp o) (overlay-buffer o))
              (save-excursion
                (goto-char (overlay-start o))
                (when (re-search-forward "^[ \t]*:END:" (overlay-end o) t)
                  (move-overlay o (overlay-start o) (line-end-position))))))))

      (use-package org-tidy
  	:ensure t
  	:hook (org-mode . org-tidy-mode)
  	:custom
  	(org-tidy-properties-inline-symbol
  	 (propertize "‧" 'face 'mr-x/org-tidy-mark))
  	:config
  	(advice-add 'org-tidy-buffer :before #'mr-x/org-tidy-sweep-orphans)
  	(advice-add 'org-tidy-buffer :after  #'mr-x/org-tidy-clamp-overlays))

      (use-package org-super-agenda
  	:ensure t
  	:after org
  	:config
  	(setq org-super-agenda-header-map nil)
  	(org-super-agenda-mode 1))

      (defun mr-x/org-get-category (item)
  	"Return capitalized category for ITEM, without 'Category: ' prefix."
  	(when-let ((marker (or (get-text-property 0 'org-marker item)
  			       (get-text-property 0 'org-hd-marker item))))
  	  (with-current-buffer (marker-buffer marker)
  	    (goto-char marker)
  	    (capitalize (org-get-category (point))))))

      ;; Distraction-free centered reading for Mdox reader
      (use-package olivetti
  	:ensure t
  	:defer t
  	:custom
  	(olivetti-body-width 80)
  	(olivetti-minimum-body-width 72))


      ;; org agenda
      (setq org-agenda-skip-scheduled-if-done t
  	    org-agenda-skip-deadline-if-done t
  	    org-agenda-include-deadlines t
  	    org-agenda-block-separator #x2501
  	    org-agenda-compact-blocks t
  	    org-agenda-start-with-log-mode t)

      (setq org-agenda-clockreport-parameter-plist
  	    (quote (:link t :maxlevel 5 :fileskip0 t :compact t :narrow 80)))
      (setq org-agenda-deadline-faces
  	    '((1.0001 . org-warning)              ; due yesterday or before
  	      (0.0    . org-upcoming-deadline)))  ; due today or later

      (defun org-habit-streak-count ()
  	(goto-char (point-min))
  	(while (not (eobp))
  	  ;;on habit line?
  	  (when (get-text-property (point) 'org-habit-p)
  	    (let ((streak 0)
  		  (counter (+ org-habit-graph-column (- org-habit-preceding-days org-habit-following-days)))
  		  )
  	      (move-to-column counter)
  	      ;;until end of line
  	      (while (and (char-after (point))
  			  (= (char-after (point)) org-habit-completed-glyph))
  		(setq streak (+ streak 1))
  		(setq counter (- counter 1))
  		(backward-char 1))
  	      (end-of-line)
  	      (insert (number-to-string streak))))
  	  (forward-line 1)))

      ;; Auto-refresh agenda when org files are saved
      (defun mr-x/agenda-redo-preserving-position ()
  	"Redo agenda and restore cursor to the closest matching entry."
  	(let* ((marker (or (org-get-at-bol 'org-hd-marker)
  			   (org-get-at-bol 'org-marker)))
  	       (entry-text (buffer-substring-no-properties
  			    (line-beginning-position) (line-end-position))))
  	  (org-agenda-redo-all)
  	  (let ((found nil))
  	    (when marker
  	      (goto-char (point-min))
  	      (while (and (not found) (not (eobp)))
  		(when (equal marker (or (org-get-at-bol 'org-hd-marker)
  					(org-get-at-bol 'org-marker)))
  		  (setq found t))
  		(unless found (forward-line 1))))
  	    (unless found
  	      (goto-char (point-min))
  	      (unless (search-forward entry-text nil t)
  		(goto-char (point-min)))))))

      (defun mr-x/agenda-auto-refresh ()
        "Refresh visible agenda buffers when an org file is saved.
  Only refreshes buffers that are currently displayed in a window —
  `org-agenda-redo-all' calls `recenter', which errors when the
  selected window does not show the current buffer."
        (when (derived-mode-p 'org-mode)
          (dolist (buf (buffer-list))
            (when (and (buffer-live-p buf)
                       (with-current-buffer buf
                         (derived-mode-p 'org-agenda-mode))
                       (get-buffer-window buf t))
              (run-with-idle-timer 0.5 nil
                (lambda (b)
                  (when (buffer-live-p b)
                    (when-let ((win (get-buffer-window b t)))
                      (with-selected-window win
                        (mr-x/agenda-redo-preserving-position)))))
                buf)))))

      (add-hook 'after-save-hook #'mr-x/agenda-auto-refresh)

    ;; Auto-redo agenda after marking a habit done
    ;; org-agenda-todo only does an inline update, which doesn't redraw
    ;; the habit consistency graph — a full redo is needed.
    (defun mr-x/agenda-redo-after-habit-done (orig-fun &rest args)
      "After `org-agenda-todo', redo the agenda if the entry was a habit."
      (let ((was-habit (org-get-at-bol 'org-habit-p)))
        (apply orig-fun args)
        (when was-habit
          (org-agenda-redo-all))))
    (advice-add 'org-agenda-todo :around #'mr-x/agenda-redo-after-habit-done)

      ;; Reset finalize hook to prevent stale functions accumulating across reloads
      (setq org-agenda-finalize-hook nil)

      (add-hook 'org-agenda-finalize-hook 'org-habit-streak-count)

      (defun mr-x/clean-current-time-line ()
  	"Remove trailing grid characters from the current-time line in agenda."
  	(save-excursion
  	  (goto-char (point-min))
  	  (while (not (eobp))
  	    (let* ((beg (line-beginning-position))
  		   (end (line-end-position))
  		   (has-face nil))
  	      (save-excursion
  		(goto-char beg)
  		(while (< (point) end)
  		  (when (eq (get-text-property (point) 'face) 'org-agenda-current-time)
  		    (setq has-face t))
  		  (forward-char 1)))
  	      (when has-face
  		(let ((inhibit-read-only t))
  		  (save-excursion
  		    (goto-char beg)
  		    (when (re-search-forward "\\([0-9]+:[0-9]+\\)[┈─·.…]+" end t)
  		      (replace-match "\\1")
  		      (put-text-property beg (line-end-position) 'face 'org-agenda-current-time))))))
  	    (forward-line 1))))
      (add-hook 'org-agenda-finalize-hook 'mr-x/clean-current-time-line)

      (defun mr-x/style-routine-entries ()
        "Reformat routine (sexp) entries with ● icon and colored segments."
        (save-excursion
          (goto-char (point-min))
          (let ((inhibit-read-only t))
            (while (not (eobp))
              (when (string= (get-text-property (point) 'type) "sexp")
                (let* ((bol (line-beginning-position))
                       (eol (line-end-position))
                       (line (buffer-substring-no-properties bol eol))
                       (props (text-properties-at bol)))
                  (when (string-match "\\([0-9]\\{1,2\\}:[0-9]\\{2\\}\\).*?\\([A-Za-z].*\\)" line)
                    (let ((time (match-string 1 line))
                          (desc (string-trim (match-string 2 line))))
                      (delete-region bol eol)
                      (insert (propertize (format "%7s " time)
                                          'face 'org-time-grid
                                          'type "sexp"
                                          'org-category (plist-get props 'org-category))
                              (propertize "● "
                                          'face `(:foreground ,(mr-x/color 'gold))
                                          'type "sexp"
                                          'org-category (plist-get props 'org-category))
                              (propertize desc
                                          'face `(:foreground ,(mr-x/color 'cream))
                                          'type "sexp"
                                          'org-category (plist-get props 'org-category)))))))
              (forward-line 1)))))
      (add-hook 'org-agenda-finalize-hook 'mr-x/style-routine-entries)

      (defun mr-x/style-timed-todo-entries ()
        "Reformat timed TODO entries with ▲ icon to match agenda styling.
Turns `8:00┈┈┈┈┈Call SNAP' into `   8:00 ▲ Call SNAP'."
        (save-excursion
          (goto-char (point-min))
          (let ((inhibit-read-only t))
            (while (not (eobp))
              (let ((todo-state (get-text-property (point) 'todo-state)))
                (when (and todo-state
                           (not (string= (or (get-text-property (point) 'type) "") "sexp")))
                  (let* ((bol (line-beginning-position))
                         (eol (line-end-position))
                         (line (buffer-substring-no-properties bol eol))
                         (props (text-properties-at bol)))
                    (when (string-match "\\([0-9]\\{1,2\\}:[0-9]\\{2\\}\\)[^A-Za-z]+\\([A-Za-z].*\\)" line)
                      (let* ((time (match-string 1 line))
                             (desc (string-trim (match-string 2 line)))
                             (common (list 'org-marker (plist-get props 'org-marker)
                                           'org-hd-marker (plist-get props 'org-hd-marker)
                                           'org-category (plist-get props 'org-category)
                                           'todo-state todo-state
                                           'tags (plist-get props 'tags)
                                           'mouse-face 'highlight)))
                        (delete-region bol eol)
                        (insert (apply #'propertize (format "%7s " time)
                                       'face 'org-time-grid common)
                                (apply #'propertize "▲ "
                                       'face `(:foreground ,(mr-x/color 'gold)) common)
                                (apply #'propertize desc
                                       'face `(:foreground ,(mr-x/color 'cream)) common)))))))
              (forward-line 1)))))
      (add-hook 'org-agenda-finalize-hook 'mr-x/style-timed-todo-entries)

      (defun mr-x/style-agenda-entries ()
        "Colorize ▲ icons and add ◆ to NEXT tasks in one pass."
        (save-excursion
          (goto-char (point-min))
          (let ((inhibit-read-only t))
            (while (not (eobp))
              (when (search-forward "▲" (line-end-position) t)
                (if (string= (get-text-property (line-beginning-position) 'todo-state) "NEXT")
                    (replace-match
                     (concat (propertize "▲" 'face `(:foreground ,(mr-x/color 'gold)))
                             " "
                             (propertize "◆" 'face `(:foreground ,(mr-x/color 'orange)))))
                  (put-text-property (match-beginning 0) (match-end 0)
                                     'face `(:foreground ,(mr-x/color 'gold)))))
              (forward-line 1)))))
      (add-hook 'org-agenda-finalize-hook 'mr-x/style-agenda-entries)

      (defun mr-x/style-habit-entries ()
        "Colorize ↻ icons on habit lines."
        (save-excursion
          (goto-char (point-min))
          (let ((inhibit-read-only t))
            (while (not (eobp))
              (when (search-forward "↻" (line-end-position) t)
                (put-text-property (match-beginning 0) (match-end 0)
                                   'face `(:foreground ,(mr-x/color 'green))))
              (forward-line 1)))))
      (add-hook 'org-agenda-finalize-hook 'mr-x/style-habit-entries)

      (defun mr-x/style-agenda-separators ()
        "Color separator lines gray. Runs as finalize hook because
org-agenda overrides text properties on header strings."
        (save-excursion
          (goto-char (point-min))
          (let ((inhibit-read-only t)
                (sep-re (regexp-quote mr-x/agenda-separator)))
            (while (re-search-forward sep-re nil t)
              (put-text-property (match-beginning 0) (match-end 0)
                                 'face `(:foreground ,(mr-x/color 'gray)))))))
      (add-hook 'org-agenda-finalize-hook 'mr-x/style-agenda-separators)

      ;; Sort NEXT tasks to top within category groups
      (defun mr-x/agenda-cmp-next-first (a b)
        "Sort NEXT entries before other todo states."
        (let ((sa (or (get-text-property 1 'todo-state a) ""))
              (sb (or (get-text-property 1 'todo-state b) "")))
          (cond
           ((and (string= sa "NEXT") (not (string= sb "NEXT"))) -1)
           ((and (string= sb "NEXT") (not (string= sa "NEXT"))) +1))))

      ;; Must be set before agenda opens, not in a hook
      (setq org-agenda-window-setup 'only-window)

      ;; Hide empty agenda sections
      (defun mr-x/agenda-remove-empty-sections ()
        "Remove section headers that have no entries below them."
        (save-excursion
          (let ((inhibit-read-only t)
                (section-re "\\(Schedule\\|Do Today\\|Do Next\\|Deadlines\\|Habits\\|Timeline\\|Inbox\\|Priority\\|Unscheduled\\|Upcoming Deadlines\\|Waiting On\\|Stale Tasks\\|Done This Week\\)"))
            (goto-char (point-max))
            (while (re-search-backward section-re nil t)
              (let* ((header-start (line-beginning-position))
                     (sep-end (save-excursion
                                (goto-char (line-end-position))
                                (forward-line 1)
                                (if (looking-at ".*[━─┈═]\\{5,\\}")
                                    (progn (forward-line 1) (point))
                                  (point))))
                     (next-section (save-excursion
                                    (goto-char sep-end)
                                    (if (re-search-forward section-re nil t)
                                        (line-beginning-position)
                                      (point-max))))
                     (has-content nil))
                (save-excursion
                  (goto-char sep-end)
                  (while (and (< (point) next-section) (not has-content))
                    (unless (looking-at "^[ \t]*$")
                      (setq has-content t))
                    (forward-line 1)))
                (unless has-content
                  (let ((del-start (save-excursion
                                     (goto-char header-start)
                                     (while (and (> (point) (point-min))
                                                 (save-excursion
                                                   (forward-line -1)
                                                   (looking-at "^[ \t]*$")))
                                       (forward-line -1))
                                     (point))))
                    (delete-region del-start next-section)
                    (when (> (point) (point-min))
                      (insert "\n")))))))))
      (add-hook 'org-agenda-finalize-hook 'mr-x/agenda-remove-empty-sections 89)

      ;; Go to top when agenda is rendered (redo-preserving-position
      ;; will reposition after refresh, so this only matters for initial open)
      (add-hook 'org-agenda-finalize-hook
                (lambda () (goto-char (point-min)))
                90)

      (defun mr-x/style-org-agenda ()
  	"Set face attributes for agenda mode.
Colored faces are set on `(selected-frame)', not all frames — the hook
runs with the agenda's display frame selected, so each frame gets its
own profile's colors via `mr-x/color'.  (Setting them globally would
leak whichever frame last built the agenda — e.g. CALLIOPE's e-ink
colors onto the Mac.)  Size/slant stay global; they're display-neutral."
  	(set-face-attribute 'org-agenda-date nil :height 1.1)
  	(set-face-attribute 'org-agenda-date-today nil :height 1.1 :slant 'italic)
  	(set-face-attribute 'org-agenda-date-today (selected-frame)
  			    :foreground (mr-x/color 'gray-warm)
  			    :background nil
  			    :weight 'bold
  			    :underline nil)
  	(set-face-attribute 'org-agenda-date-weekend nil :height 1.1)
  	(set-face-attribute 'org-agenda-current-time (selected-frame)
  			    :foreground (mr-x/color 'gold) :weight 'bold)
  	(set-face-attribute 'org-super-agenda-header (selected-frame)
  			    :foreground (mr-x/color 'green) :weight 'bold))

      (add-hook 'org-agenda-mode-hook 'mr-x/style-org-agenda)


      (setq org-agenda-breadcrumbs-separator " ❱ "
  	    org-agenda-current-time-string "⏰ ┈┈┈┈┈┈┈┈┈┈┈ now"
  	    org-agenda-time-grid '((daily today)
  				   (800 1000 1200 1400 1600 1800 2000)
  				   "---" "┈┈┈┈┈┈┈┈┈┈┈┈┈")
  	    org-agenda-prefix-format '((agenda . "%i %-12:c [%e] %?-12t%b% s")
  				       (todo . " %i %-12:c [%e] ")
  				       (tags . " %i %-12:c")
  				       (search . " %i %-12:c")))




      ;; Diary-sexp helpers for schedule time markers
      ;; `date' must be dynamically bound for org diary-sexp evaluation
      (defvar date nil "Dynamic variable used by org diary-sexp evaluation.")
      (defun my/daily (_date) "Every day." t)
      (defun my/weekdays (date)
        "Monday through Friday."
        (memq (calendar-day-of-week date) '(1 2 3 4 5)))
      (defun my/weekends (date)
        "Saturday and Sunday."
        (memq (calendar-day-of-week date) '(0 6)))
      (defun my/on-days (date &rest days)
        "Match specific DAYS (symbols: mon tue wed thu fri sat sun)."
        (let ((day-map '((sun . 0) (mon . 1) (tue . 2) (wed . 3)
                         (thu . 4) (fri . 5) (sat . 6))))
          (memq (calendar-day-of-week date)
                (mapcar (lambda (d) (cdr (assq d day-map))) days))))

      ;; Habit skip helpers for agenda views
      (defun mr-x/agenda-skip-habits ()
        "Skip entries that are habits."
        (let ((end (save-excursion (org-end-of-subtree t))))
          (when (string= (org-entry-get nil "STYLE") "habit")
            end)))

      (defun mr-x/agenda-skip-non-habits ()
        "Skip entries that are NOT habits."
        (let ((end (save-excursion (org-end-of-subtree t))))
          (unless (string= (org-entry-get nil "STYLE") "habit")
            end)))

      (defun mr-x/agenda-routine-p ()
        "Return non-nil if entry at point is a routine."
        (string= (or (org-entry-get nil "CATEGORY" t) "") "Routines"))

      (defun mr-x/agenda-skip-untimed ()
        "Skip entries without a time-of-day (keeps routines)."
        (let ((end (save-excursion (org-end-of-subtree t)))
              (scheduled (org-entry-get nil "SCHEDULED"))
              (deadline (org-entry-get nil "DEADLINE")))
          (unless (or (and scheduled (string-match "[0-9]\\{1,2\\}:[0-9]\\{2\\}" scheduled))
                      (and deadline (string-match "[0-9]\\{1,2\\}:[0-9]\\{2\\}" deadline))
                      (mr-x/agenda-routine-p))
            end)))

      (defun mr-x/agenda-skip-timed ()
        "Skip entries with a time-of-day (skips routines)."
        (let ((end (save-excursion (org-end-of-subtree t)))
              (scheduled (org-entry-get nil "SCHEDULED"))
              (deadline (org-entry-get nil "DEADLINE")))
          (when (or (and scheduled (string-match "[0-9]\\{1,2\\}:[0-9]\\{2\\}" scheduled))
                    (and deadline (string-match "[0-9]\\{1,2\\}:[0-9]\\{2\\}" deadline))
                    (mr-x/agenda-routine-p))
            end)))

      (defun mr-x/agenda-skip-routines ()
        "Skip entries with category Routines."
        (let ((end (save-excursion (org-end-of-subtree t))))
          (when (mr-x/agenda-routine-p)
            end)))

      (defun mr-x/agenda-skip-if-deadline ()
        "Skip entries that have a DEADLINE."
        (let ((end (save-excursion (org-end-of-subtree t))))
          (when (org-entry-get nil "DEADLINE")
            end)))

      ;; Prompt for next action when marking a task DONE
      (add-to-list 'load-path (expand-file-name "lisp" user-emacs-directory))
      (require 'mr-x-popup)

      (defun mr-x/prompt-for-next-action ()
        "After marking a task DONE, prompt to set the next action in the project.
Uses `mr-x/select' to let the user pick from remaining TODO siblings."
        (when (and (member org-state '("DONE" "CANC"))
                   (not (string= (or (org-entry-get nil "STYLE") "") "habit")))
          (save-excursion
            (let* ((project-name nil)
                   (has-next nil)
                   (siblings '()))
              ;; Go up to the parent heading (the project's Tasks section or project root)
              (when (org-up-heading-safe)
                (setq project-name (org-get-heading t t t t))
                ;; Check all children for existing NEXT and collect TODOs
                (save-excursion
                  (org-map-entries
                   (lambda ()
                     (let ((state (org-get-todo-state))
                           (heading (org-get-heading t t t t)))
                       (cond
                        ((string= state "NEXT") (setq has-next t))
                        ((string= state "TODO")
                         (push (cons heading (point-marker)) siblings)))))
                   nil 'tree))
                ;; If no NEXT exists and there are remaining TODOs, prompt
                (when (and (not has-next) siblings)
                  (setq siblings (nreverse siblings))
                  (let ((choice (mr-x/select
                                 (format "Set next action for [%s]:" project-name)
                                 (mapcar #'car siblings)
                                 :description "Pick the next task to work on (cancel to skip)")))
                    (when choice
                      (let ((marker (cdr (assoc choice siblings))))
                        (when (and marker (marker-buffer marker))
                          (with-current-buffer (marker-buffer marker)
                            (goto-char marker)
                            (org-todo "NEXT"))))))))))))

      (add-hook 'org-after-todo-state-change-hook #'mr-x/prompt-for-next-action)

      ;; Stuck projects: custom function that lists Active project names with no NEXT task
      (defun mr-x/stuck-projects-block (&rest _)
        "Insert stuck Active projects into agenda buffer."
        (let ((inhibit-read-only t)
              stuck)
          (dolist (file (org-agenda-files))
            (when-let* ((buf (org-get-agenda-file-buffer file)))
              (with-current-buffer buf
                (org-with-wide-buffer
                 (goto-char (point-min))
                 (when (and (re-search-forward "^#\\+filetags:.*Active" nil t)
                            (not (progn
                                   (goto-char (point-min))
                                   (re-search-forward "^\\*+ NEXT " nil t))))
                   (let ((title (or (cadr (car (org-collect-keywords '("TITLE"))))
                                    (file-name-base (buffer-file-name)))))
                     (push title stuck)))))))
          (insert (mr-x/agenda-header "⚠" "Stuck Projects"))
          (insert (if stuck
                      (mapconcat (lambda (p) (format "  ▲ %s\n" p))
                                 (nreverse stuck) "")
                    "  No stuck projects!\n"))))

      (setq org-agenda-custom-commands
            '(("c" "Classic Agenda"
               ((agenda ""
                        ((org-agenda-overriding-header "Agenda")
                         (org-agenda-prefix-format
                          '((agenda . "  %?-12t% s")
                            (timeline . "  % s")
                            (todo . "  ")
                            (tags . "  ")
                            (search . "  ")))
                         (org-agenda-log-mode-items '(closed clock))))
                (todo "NEXT"
                      ((org-agenda-overriding-header
                        (mr-x/agenda-header "" "Projects"))
                       (org-agenda-files '("~/roaming/notes/stable-elpaca.org"
                                           "~/roaming/notes/omi-live.org"
                                           "~/roaming/notes/customize-org-agenda.org"
                                           "~/roaming/notes/openpair.org"
                                           "~/roaming/notes/rec.org"
                                           "~/roaming/notes/amazon-orders-sorting.org"
                                           "~/roaming/notes/personal-website.org"
                                           "~/roaming/notes/vibe-coding-video.org"
                                           "~/roaming/notes/kountdown.org"
                                           "~/roaming/notes/guitar-fretboard-js.org"
                                           "~/roaming/notes/virtual-museum.org"
                                           "~/roaming/notes/track01-s-w.org"
                                           "~/roaming/notes/typingpracticeapplication.org")))))
               nil)



              ("d" "Dashboard"
               ((alltodo ""
                         ((org-agenda-overriding-header
                           (mr-x/agenda-header "􀌂" "Inbox"))
                          (org-agenda-files '("~/roaming/notes/Inbox.org"))
                          (org-agenda-prefix-format "  ▲ ")))
                (agenda ""
                        ((org-agenda-overriding-header
                          (mr-x/agenda-header "􀋀" "Timeline"))
                         (org-agenda-span 'day)
                         (org-habit-show-habits nil)
                         (org-agenda-skip-function
                          '(or (mr-x/agenda-skip-habits)
                               (mr-x/agenda-skip-untimed)))
                         (org-agenda-prefix-format '((agenda . "  %?-12t")))
                         (org-agenda-time-grid '((daily today require-timed)
                                                 (800 1000 1200 1400 1600 1800 2000)
                                                 "" ""))))
                (agenda ""
                        ((org-agenda-overriding-header
                          (mr-x/agenda-header "􀋀" "Do Today"))
                         (org-agenda-span 'day)
                         (org-habit-show-habits nil)
                         (org-agenda-skip-function
                          '(or (mr-x/agenda-skip-habits)
                               (mr-x/agenda-skip-timed)))
                         (org-agenda-cmp-user-defined #'mr-x/agenda-cmp-next-first)
                         (org-agenda-sorting-strategy '(user-defined-up))
                         (org-agenda-prefix-format '((agenda . "  ▲ ")))
                         (org-agenda-time-grid nil)
                         (org-agenda-format-date "")))
                (agenda ""
                        ((org-agenda-overriding-header
                          (mr-x/agenda-header "􀁑" "Habits"))
                         (org-agenda-span 'day)
                         (org-habit-show-habits t)
                         (org-agenda-skip-function '(mr-x/agenda-skip-non-habits))
                         (org-agenda-prefix-format '((agenda . "  ↻ ")))
                         (org-agenda-time-grid nil)
                         (org-agenda-format-date "")))
                (tags-todo "+PRIORITY=\"A\"|+PRIORITY=\"B\""
                           ((org-agenda-overriding-header
                             (mr-x/agenda-header "􀀤" "Priority"))
                            (org-agenda-prefix-format "  ▲ ")
                            (org-agenda-cmp-user-defined #'mr-x/agenda-cmp-next-first)
                            (org-agenda-sorting-strategy '(user-defined-up priority-down))
                            (org-super-agenda-groups '((:auto-map mr-x/org-get-category)))
                            (org-agenda-skip-function
                             '(org-agenda-skip-entry-if 'scheduled)))))
               ((org-agenda-remove-tags t)
                (org-agenda-scheduled-leaders '("" ""))
                (org-agenda-deadline-leaders '("" "In %3d d. " "%2d d. ago "))
                (org-agenda-current-time-string "")
                (org-agenda-compact-blocks nil)
                (org-agenda-format-date "\n  %A, %B %e")))

              ("f" "Focus"
               ((agenda ""
                        ((org-agenda-overriding-header
                          (mr-x/agenda-header "􀎆" "Schedule"))
                         (org-agenda-span 'day)
                         (org-habit-show-habits nil)
                         (org-agenda-skip-function
                          '(or (mr-x/agenda-skip-habits)
                               (mr-x/agenda-skip-untimed)))
                         (org-agenda-prefix-format '((agenda . "  %-12t")))
                         (org-agenda-time-grid '((daily today)
                                                 (800 1000 1200 1400 1600 1800 2000)
                                                 "┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈" "┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈"))))
                (agenda ""
                        ((org-agenda-overriding-header
                          (mr-x/agenda-header "􀋀" "Do Today"))
                         (org-agenda-span 'day)
                         (org-habit-show-habits nil)
                         (org-agenda-include-diary nil)
                         (org-agenda-skip-function
                          '(or (mr-x/agenda-skip-habits)
                               (mr-x/agenda-skip-timed)
                               (mr-x/agenda-skip-if-deadline)))
                         (org-super-agenda-groups '((:auto-map mr-x/org-get-category)))
                         (org-agenda-cmp-user-defined #'mr-x/agenda-cmp-next-first)
                         (org-agenda-sorting-strategy '(user-defined-up))
                         (org-agenda-prefix-format '((agenda . "  ▲ ")))
                         (org-agenda-time-grid nil)
                         (org-agenda-format-date "")))
                (agenda ""
                        ((org-agenda-overriding-header
                          (mr-x/agenda-header "􀞟" "Deadlines"))
                         (org-agenda-span 'day)
                         (org-habit-show-habits nil)
                         (org-agenda-include-diary nil)
                         (org-agenda-entry-types '(:deadline))
                         (org-deadline-warning-days 14)
                         (org-super-agenda-groups '((:auto-map mr-x/org-get-category)))
                         (org-agenda-prefix-format '((agenda . "  ▲ ")))
                         (org-agenda-deadline-leaders '("Due!  " "In %3d d. " "%2d d. ago "))
                         (org-agenda-time-grid nil)
                         (org-agenda-format-date "")))
                (tags-todo "+Active/NEXT"
                           ((org-agenda-overriding-header
                             (mr-x/agenda-header "􀀤" "Do Next"))
                            (org-agenda-skip-function
                             '(org-agenda-skip-entry-if 'scheduled))
                            (org-agenda-prefix-format "  ▲ ")
                            (org-super-agenda-groups '((:auto-map mr-x/org-get-category)))))
                (agenda ""
                        ((org-agenda-overriding-header
                          (mr-x/agenda-header "􀁑" "Habits"))
                         (org-agenda-span 'day)
                         (org-habit-show-habits t)
                         (org-agenda-skip-function '(mr-x/agenda-skip-non-habits))
                         (org-agenda-prefix-format '((agenda . "  ↻ ")))
                         (org-agenda-time-grid nil)
                         (org-agenda-format-date ""))))
               ((org-agenda-remove-tags t)
                (org-agenda-scheduled-leaders '("" ""))
                (org-agenda-deadline-leaders '("" "In %3d d. " "%2d d. ago "))
                (org-agenda-skip-deadline-if-done t)
                (org-agenda-skip-scheduled-if-done t)
                (org-agenda-show-log nil)
                (org-agenda-current-time-string "")
                (org-agenda-compact-blocks nil)
                (org-agenda-format-date "\n  %A, %B %e")))

              ("F" "Focus (no habits)"
               ((agenda ""
                        ((org-agenda-overriding-header
                          (mr-x/agenda-header "􀎆" "Schedule"))
                         (org-agenda-span 'day)
                         (org-habit-show-habits nil)
                         (org-agenda-skip-function
                          '(or (mr-x/agenda-skip-habits)
                               (mr-x/agenda-skip-untimed)))
                         (org-agenda-prefix-format '((agenda . "  %-12t")))
                         (org-agenda-time-grid '((daily today)
                                                 (800 1000 1200 1400 1600 1800 2000)
                                                 "┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈" "┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈"))))
                (agenda ""
                        ((org-agenda-overriding-header
                          (mr-x/agenda-header "􀋀" "Do Today"))
                         (org-agenda-span 'day)
                         (org-habit-show-habits nil)
                         (org-agenda-include-diary nil)
                         (org-agenda-skip-function
                          '(or (mr-x/agenda-skip-habits)
                               (mr-x/agenda-skip-timed)
                               (mr-x/agenda-skip-if-deadline)))
                         (org-super-agenda-groups '((:auto-map mr-x/org-get-category)))
                         (org-agenda-cmp-user-defined #'mr-x/agenda-cmp-next-first)
                         (org-agenda-sorting-strategy '(user-defined-up))
                         (org-agenda-prefix-format '((agenda . "  ▲ ")))
                         (org-agenda-time-grid nil)
                         (org-agenda-format-date "")))
                (agenda ""
                        ((org-agenda-overriding-header
                          (mr-x/agenda-header "􀞟" "Deadlines"))
                         (org-agenda-span 'day)
                         (org-habit-show-habits nil)
                         (org-agenda-include-diary nil)
                         (org-agenda-entry-types '(:deadline))
                         (org-deadline-warning-days 14)
                         (org-super-agenda-groups '((:auto-map mr-x/org-get-category)))
                         (org-agenda-prefix-format '((agenda . "  ▲ ")))
                         (org-agenda-deadline-leaders '("Due!  " "In %3d d. " "%2d d. ago "))
                         (org-agenda-time-grid nil)
                         (org-agenda-format-date "")))
                (tags-todo "+Active/NEXT"
                           ((org-agenda-overriding-header
                             (mr-x/agenda-header "􀀤" "Do Next"))
                            (org-agenda-skip-function
                             '(org-agenda-skip-entry-if 'scheduled))
                            (org-agenda-prefix-format "  ▲ ")
                            (org-super-agenda-groups '((:auto-map mr-x/org-get-category))))))
               ((org-agenda-remove-tags t)
                (org-agenda-scheduled-leaders '("" ""))
                (org-agenda-deadline-leaders '("" "In %3d d. " "%2d d. ago "))
                (org-agenda-skip-deadline-if-done t)
                (org-agenda-skip-scheduled-if-done t)
                (org-agenda-show-log nil)
                (org-agenda-current-time-string "")
                (org-agenda-compact-blocks nil)
                (org-agenda-format-date "\n  %A, %B %e")))

              ;; ── CALLIOPE-only compact views ──────────────────────────
              ;; The e-ink tablet in landscape is wide but short and can't
              ;; scroll (dumb-glass tty, no keyboard).  So instead of the
              ;; full Focus view, split it into two that each FIT: "T" tasks
              ;; and "D" day.  Sent via SPC . a / SPC . d.
              ("T" "CALLIOPE Tasks"
               ((agenda ""
                        ((org-agenda-overriding-header
                          (mr-x/agenda-header "􀋀" "Do Today"))
                         (org-agenda-span 'day)
                         (org-habit-show-habits nil)
                         (org-agenda-include-diary nil)
                         (org-agenda-skip-function
                          '(or (mr-x/agenda-skip-habits)
                               (mr-x/agenda-skip-timed)
                               (mr-x/agenda-skip-if-deadline)))
                         (org-super-agenda-groups '((:auto-map mr-x/org-get-category)))
                         (org-agenda-cmp-user-defined #'mr-x/agenda-cmp-next-first)
                         (org-agenda-sorting-strategy '(user-defined-up))
                         (org-agenda-prefix-format '((agenda . "  ▲ ")))
                         (org-agenda-time-grid nil)
                         (org-agenda-format-date "")))
                (tags-todo "+Active/NEXT"
                           ((org-agenda-overriding-header
                             (mr-x/agenda-header "􀀤" "Do Next"))
                            (org-agenda-skip-function
                             '(org-agenda-skip-entry-if 'scheduled))
                            (org-agenda-prefix-format "  ▲ ")
                            (org-super-agenda-groups '((:auto-map mr-x/org-get-category))))))
               ((org-agenda-remove-tags t)
                (org-agenda-scheduled-leaders '("" ""))
                (org-agenda-deadline-leaders '("" "In %3d d. " "%2d d. ago "))
                (org-agenda-skip-deadline-if-done t)
                (org-agenda-skip-scheduled-if-done t)
                (org-agenda-show-log nil)
                (org-agenda-current-time-string "")
                (org-agenda-compact-blocks nil)
                (org-agenda-format-date "\n  %A, %B %e")))

              ("D" "CALLIOPE Day"
               ((agenda ""
                        ((org-agenda-overriding-header
                          (mr-x/agenda-header "􀎆" "Schedule"))
                         (org-agenda-span 'day)
                         (org-habit-show-habits nil)
                         (org-agenda-skip-function
                          '(or (mr-x/agenda-skip-habits)
                               (mr-x/agenda-skip-untimed)))
                         (org-agenda-prefix-format '((agenda . "  %-12t")))
                         (org-agenda-time-grid '((daily today)
                                                 (800 1000 1200 1400 1600 1800 2000)
                                                 "┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈" "┈┈┈┈┈┈┈┈┈┈┈┈┈┈┈"))))
                (agenda ""
                        ((org-agenda-overriding-header
                          (mr-x/agenda-header "􀞟" "Deadlines"))
                         (org-agenda-span 'day)
                         (org-habit-show-habits nil)
                         (org-agenda-include-diary nil)
                         (org-agenda-entry-types '(:deadline))
                         (org-deadline-warning-days 14)
                         (org-super-agenda-groups '((:auto-map mr-x/org-get-category)))
                         (org-agenda-prefix-format '((agenda . "  ▲ ")))
                         (org-agenda-deadline-leaders '("Due!  " "In %3d d. " "%2d d. ago "))
                         (org-agenda-time-grid nil)
                         (org-agenda-format-date ""))))
               ((org-agenda-remove-tags t)
                (org-agenda-scheduled-leaders '("" ""))
                (org-agenda-deadline-leaders '("" "In %3d d. " "%2d d. ago "))
                (org-agenda-skip-deadline-if-done t)
                (org-agenda-skip-scheduled-if-done t)
                (org-agenda-show-log nil)
                (org-agenda-current-time-string "")
                (org-agenda-compact-blocks nil)
                (org-agenda-format-date "\n  %A, %B %e")))

              ("r" "Review"
               ((alltodo ""
                         ((org-agenda-overriding-header
                           (mr-x/agenda-header "􀌂" "Inbox"))
                          (org-agenda-files '("~/roaming/notes/Inbox.org"))
                          (org-agenda-prefix-format "  ▲ ")))
                (mr-x/stuck-projects-block "")
                (todo "WAIT"
                      ((org-agenda-overriding-header
                        (mr-x/agenda-header "⏳" "Waiting On"))
                       (org-agenda-prefix-format "  ▲ ")
                       (org-super-agenda-groups '((:auto-map mr-x/org-get-category)))))
                (agenda ""
                        ((org-agenda-overriding-header
                          (mr-x/agenda-header "📋" "Stale Tasks"))
                         (org-agenda-span 1)
                         (org-habit-show-habits nil)
                         (org-agenda-include-diary nil)
                         (org-scheduled-past-days 30)
                         (org-agenda-skip-function
                          '(or (mr-x/agenda-skip-habits)
                               (mr-x/agenda-skip-routines)
                               (org-agenda-skip-entry-if 'notscheduled)
                               (org-agenda-skip-entry-if 'todo 'done)
                               (org-agenda-skip-entry-if 'notregexp "^.*SCHEDULED:.*<[^>]+>")
                               (let ((scheduled (org-entry-get nil "SCHEDULED")))
                                 (when (and scheduled
                                            (not (time-less-p
                                                  (org-time-string-to-time scheduled)
                                                  (current-time))))
                                   (org-end-of-subtree t)))))
                         (org-super-agenda-groups '((:auto-map mr-x/org-get-category)))
                         (org-agenda-prefix-format '((agenda . "  ▲ ")))
                         (org-agenda-time-grid nil)
                         (org-agenda-format-date "")))
                (todo "DONE"
                      ((org-agenda-overriding-header
                        (mr-x/agenda-header "✓" "Done This Week"))
                       (org-agenda-prefix-format "  ▲ ")
                       (org-super-agenda-groups
                        '((:auto-map mr-x/org-get-category)))
                       (org-agenda-skip-function
                        '(let ((closed (org-entry-get nil "CLOSED")))
                           (if (and closed
                                    (time-less-p
                                     (time-subtract (current-time) (days-to-time 7))
                                     (org-time-string-to-time closed)))
                               nil
                             (org-end-of-subtree t)))))))
               ((org-agenda-remove-tags t)
                (org-agenda-scheduled-leaders '("" "%2d d. ago "))
                (org-agenda-deadline-leaders '("" "In %3d d. " "%2d d. ago "))
                (org-agenda-current-time-string "")
                (org-agenda-compact-blocks nil)
                (org-agenda-format-date "")))

              ("v" "Full View"
               ((alltodo ""
                         ((org-agenda-overriding-header
                           (mr-x/agenda-header "􀌂" "Inbox"))
                          (org-agenda-files '("~/roaming/notes/Inbox.org"))
                          (org-agenda-prefix-format "  ▲ ")))
                (agenda ""
                        ((org-agenda-overriding-header
                          (mr-x/agenda-header "􀋀" "Timeline"))
                         (org-agenda-span 'day)
                         (org-habit-show-habits nil)
                         (org-agenda-skip-function
                          '(or (mr-x/agenda-skip-habits)
                               (mr-x/agenda-skip-untimed)))
                         (org-agenda-prefix-format '((agenda . "  %?-12t")))
                         (org-agenda-time-grid '((daily today require-timed)
                                                 (800 1000 1200 1400 1600 1800 2000)
                                                 "" ""))))
                (agenda ""
                        ((org-agenda-overriding-header
                          (mr-x/agenda-header "􀋀" "Do Today"))
                         (org-agenda-span 'day)
                         (org-habit-show-habits nil)
                         (org-agenda-skip-function
                          '(or (mr-x/agenda-skip-habits)
                               (mr-x/agenda-skip-timed)))
                         (org-agenda-cmp-user-defined #'mr-x/agenda-cmp-next-first)
                         (org-agenda-sorting-strategy '(user-defined-up))
                         (org-agenda-prefix-format '((agenda . "  ▲ ")))
                         (org-agenda-time-grid nil)
                         (org-agenda-format-date "")))
                (agenda ""
                        ((org-agenda-overriding-header
                          (mr-x/agenda-header "􀁑" "Habits"))
                         (org-agenda-span 'day)
                         (org-habit-show-habits t)
                         (org-agenda-skip-function '(mr-x/agenda-skip-non-habits))
                         (org-agenda-prefix-format '((agenda . "  ▲ ")))
                         (org-agenda-time-grid nil)
                         (org-agenda-format-date "")))
                (todo "TODO|NEXT"
                      ((org-agenda-overriding-header
                        (mr-x/agenda-header "􀋀" "Unscheduled"))
                       (org-agenda-prefix-format "  ▲ ")
                       (org-agenda-cmp-user-defined #'mr-x/agenda-cmp-next-first)
                       (org-agenda-sorting-strategy '(user-defined-up))
                       (org-agenda-skip-function
                        '(or (mr-x/agenda-skip-habits)
                            (org-super-agenda-groups '((:auto-map mr-x/org-get-category)))
                             (org-agenda-skip-entry-if 'scheduled 'deadline)))))
                (agenda ""
                        ((org-agenda-overriding-header
                          (mr-x/agenda-header "􀞟" "Upcoming Deadlines"))
                         (org-agenda-span 7)
                         (org-agenda-entry-types '(:deadline))
                         (org-agenda-time-grid nil)
                         (org-agenda-prefix-format "  %?-12t"))))
               ((org-agenda-remove-tags t)
                (org-agenda-scheduled-leaders '("" ""))
                (org-agenda-deadline-leaders '("" "In %3d d. " "%2d d. ago "))
                (org-agenda-current-time-string "")
                (org-agenda-compact-blocks nil)
                (org-agenda-format-date "\n  %A, %B %e")))))
      (setq org-agenda-format-date (lambda (date)
  				     (concat "\n" mr-x/agenda-separator
  					    "\n" (org-agenda-format-date-aligned date))))

      ;; Agenda visual styling
      (setq org-agenda-todo-keyword-format "")
      (setq org-agenda-block-separator "")

      ;; Custom habit glyphs
      (setq org-habit-completed-glyph ?●
            org-habit-today-glyph ?◌
            org-habit-missed-glyph ?○)

      ;; Overdue indicator advice: replace "Sched.34x:" with clean symbols
      (defun mr-x/agenda-overdue-indicator (orig-fn extra txt &rest args)
        "Replace verbose scheduled leader with visual overdue indicators."
        (let* ((new-extra
                (if (and (stringp extra)
                         (string-match "^-\\([0-9]+\\)$" extra))
                    (let ((d (string-to-number (match-string 1 extra))))
                      (cond
                       ((< d 1)  "")
                       ((< d 3)  " ·")
                       ((< d 7)  " !")
                       ((< d 14) " ‼")
                       (t        " ✖")))
                  (or extra ""))))
          (apply orig-fn new-extra txt args)))

      (advice-add 'org-agenda-format-item :around
                  #'mr-x/agenda-overdue-indicator)

      ;; Priority as exclamation marks
      (defun mr-x/agenda-prettify-priorities ()
        "Replace [#A] [#B] [#C] with exclamation marks."
        (save-excursion
          (goto-char (point-min))
          (while (re-search-forward "\\[#A\\]" nil t)
            (replace-match "!!!" t t))
          (goto-char (point-min))
          (while (re-search-forward "\\[#B\\]" nil t)
            (replace-match "!!" t t))
          (goto-char (point-min))
          (while (re-search-forward "\\[#C\\]" nil t)
            (replace-match "!" t t))))

      ;; Strike-through for done items
      (defun mr-x/agenda-strike-through-done ()
        "Apply strike-through to DONE items in agenda."
        (save-excursion
          (goto-char (point-min))
          (while (not (eobp))
            (when (member (org-get-at-bol 'todo-state) org-done-keywords)
              (let* ((ov (make-overlay (line-beginning-position) (line-end-position)))
                     (existing (get-text-property (point) 'face))
                     (new-face (if existing
                                   (list existing '(:strike-through t))
                                 '(:strike-through t))))
                (overlay-put ov 'face new-face)
                (overlay-put ov 'org-agenda-strike t)))
            (forward-line 1))))

      ;; Section header styling
      (defun mr-x/agenda-style-section-headers ()
        "Style section headers (with SF Symbol icons) with larger, bold text."
        (save-excursion
          (goto-char (point-min))
          (while (re-search-forward "^.\\{0,4\\}\\(Schedule\\|Do Today\\|Do Next\\|Deadlines\\|Habits\\|Timeline\\|Inbox\\|Priority\\|Unscheduled\\|Upcoming Deadlines\\)" nil t)
            (let ((ov (make-overlay (line-beginning-position) (match-end 0))))
              (overlay-put ov 'face '(:height 1.3 :weight bold))))))

      (add-hook 'org-agenda-finalize-hook
  		(lambda ()
  		  ;; Centered layout
  		  (setq visual-fill-column-width 110)
  		  (setq visual-fill-column-center-text t)
  		  (visual-fill-column-mode t)
  		  ;; Subtle line spacing
  		  (setq-local line-spacing 0.15)
  		  ;; Hide mode-line
  		  (setq-local mode-line-format nil)
  		  ;; Collapse excessive blank lines
  		  (let ((inhibit-read-only t))
  		    (save-excursion
  		      (goto-char (point-min))
  		      (while (re-search-forward "\n\\(\n\\)\\(\n\\)+" nil t)
  			(replace-match "\n\n"))))
  		  ;; Highlight the time grid line closest to current time
  		  (save-excursion
  		    (goto-char (point-min))
  		    (let* ((now-mins (+ (* (string-to-number (format-time-string "%H")) 60)
  				       (string-to-number (format-time-string "%M"))))
  			   (best-pos nil)
  			   (best-diff 999))
  		      (while (re-search-forward "^  \([0-9]\{1,2\}\):\([0-9]\{2\}\)" nil t)
  			(let* ((h (string-to-number (match-string 1)))
  			       (m (string-to-number (match-string 2)))
  			       (grid-mins (+ (* h 60) m))
  			       (diff (abs (- now-mins grid-mins))))
  			  (when (< diff best-diff)
  			    (setq best-diff diff
  				  best-pos (line-beginning-position)))))
  		      (when best-pos
  			(goto-char best-pos)
  			(let ((ov (make-overlay (line-beginning-position) (line-end-position))))
  			  (overlay-put ov 'face `(:foreground ,(mr-x/color 'gold) :weight bold))))))
  		  ;; Apply visual effects
  		  (mr-x/agenda-prettify-priorities)
  		  (mr-x/agenda-strike-through-done)
  		  (mr-x/agenda-style-section-headers)))






  (defun my-highlight-lowest-goal ()
    "Find and highlight the task in the 'Projects' section with the lowest 'GOAL #' number."
    (when (derived-mode-p 'org-agenda-mode)
      (save-excursion
  	(goto-char (point-min))
  	(let (lowest-goal lowest-pos)
  	  ;; Search for "Projects" section
  	  (when (re-search-forward "^Projects" nil t)
  	    ;; Iterate over tasks under "Projects"
  	    (while (re-search-forward "GOAL #\\([0-9]+\\)" nil t)
  	      (let* ((goal-num (string-to-number (match-string 1)))
  		     (line-start (line-beginning-position))
  		     (line-end (line-end-position)))
  		;; Track the lowest goal number and its position
  		(when (or (not lowest-goal) (< goal-num lowest-goal))
  		  (setq lowest-goal goal-num)
  		  (setq lowest-pos (cons line-start line-end))))))
  	  ;; Apply highlighting to the first occurrence of the lowest goal
  	  (when lowest-pos
  	    (let ((ov (make-overlay (car lowest-pos) (cdr lowest-pos))))
  	      (overlay-put ov 'face '(:background "dark red" :foreground "white" :weight bold))))))))


  (add-hook 'org-agenda-finalize-hook #'my-highlight-lowest-goal)

  ;; Auto-refresh agenda buffers every 5 minutes
  (defvar mr-x/agenda-refresh-timer nil
    "Timer for periodic agenda refresh.")

  (defun mr-x/agenda-refresh-all ()
    "Silently refresh all visible org-agenda buffers."
    (dolist (buf (buffer-list))
      (when (and (get-buffer-window buf t)
                 (with-current-buffer buf
                   (derived-mode-p 'org-agenda-mode)))
        (with-current-buffer buf
          (let ((inhibit-message t))
            (org-agenda-redo t))))))

  (setq mr-x/agenda-refresh-timer
        (run-with-timer 300 300 #'mr-x/agenda-refresh-all))

  ;; toc-org for table of contents generation
  (use-package toc-org
    :ensure t
    :commands toc-org-enable
    :hook (org-mode . toc-org-mode))

  ;; Org HTML Preview with Portal
  (defvar mr-x/org-preview-css-file
    (expand-file-name "etc/org-gruvbox.css" user-emacs-directory)
    "CSS file to use for org HTML preview.")

  (defun mr-x/org-preview-html ()
    "Export current org buffer to HTML and preview in Portal."
    (interactive)
    (let* ((org-file (buffer-file-name))
           (html-file (concat (file-name-sans-extension org-file) ".html"))
           (org-html-head (concat "<style>" (with-temp-buffer
                                            (insert-file-contents mr-x/org-preview-css-file)
                                            (buffer-string)) "</style>"))
           (org-html-head-include-default-style nil))
      (org-export-to-file 'html html-file nil nil nil nil nil)
      (portal-render-html html-file)))

  ;; Org heading insertion keybindings
  ;; s- (Cmd) = sibling, M- = context-aware (heading/list/etc), adding S- = TODO variant
  (with-eval-after-load 'org
    (define-key org-mode-map (kbd "s-<return>") #'org-insert-heading-respect-content)
    (define-key org-mode-map (kbd "s-S-<return>") #'org-insert-todo-heading-respect-content)
    (define-key org-mode-map (kbd "M-<return>") #'org-meta-return)
    (define-key org-mode-map (kbd "M-S-<return>") #'org-insert-todo-subheading))
  (with-eval-after-load 'evil
    (evil-define-key 'insert org-mode-map
      (kbd "s-<return>") #'org-insert-heading-respect-content
      (kbd "s-S-<return>") #'org-insert-todo-heading-respect-content
      (kbd "M-<return>") #'org-meta-return
      (kbd "M-S-<return>") #'org-insert-todo-subheading)
    (evil-define-key 'normal org-mode-map
      (kbd "s-<return>") #'org-insert-heading-respect-content
      (kbd "s-S-<return>") #'org-insert-todo-heading-respect-content
      (kbd "M-<return>") #'org-meta-return
      (kbd "M-S-<return>") #'org-insert-todo-subheading))



  (use-package ob-typescript
    :ensure t
    (:wait t))

	(org-babel-do-load-languages
	 'org-babel-load-languages
	 '((emacs-lisp . t)
	     (js . t)
	     (typescript . t)
	     (sqlite . t)
	     (sql . t)
	     (latex . t)
	     (python . t)))

	     (setq org-babel-python-command "python3")
  (require 'org-tempo)
  (add-to-list 'org-structure-template-alist '("ts" . "src typescript"))
  (add-to-list 'org-structure-template-alist '("el" . "src emacs-lisp"))
  (add-to-list 'org-structure-template-alist '("py" . "src python"))
  (add-to-list 'org-structure-template-alist '("C" . "comment"))
  (add-to-list 'org-structure-template-alist '("js" . "src javascript"))
  (add-to-list 'org-structure-template-alist '("l" . "export latex"))

   ;; Automatically tangle our Emacs.org config file when we save it
   (defun mr-x/org-babel-tangle-config ()
     (when (string-equal (buffer-file-name)
			    (expand-file-name "~/.dotfiles/macos/emacs/.emacs.d/emacs.org"))
	 ;; Dynamic scoping to the rescue
	 (let ((org-confirm-babel-evaluate nil))
	    (org-babel-tangle))))

   (add-hook 'org-mode-hook (lambda () (add-hook 'after-save-hook #'mr-x/org-babel-tangle-config)))

   (setq-default prettify-symbols-alist '(("#+BEGIN_SRC" . "†")
					   ("#+END_SRC" . "†")
					   ("#+begin_src" . "†")
					   ("#+end_src" . "†")
					   ("#+BEGIN_LaTeX" . "†")
					   ("#+END_LaTeX" . "†")
					   (">=" . "≥")
					   ("=>" . "⇨")))
(setq prettify-symbols-unprettify-at-point 'right-edge)
(add-hook 'org-mode-hook 'prettify-symbols-mode)



;; Resolve symlinks on visit so a project-repo symlink (e.g.
;; ~/.dotfiles/TODO.org -> ~/roaming/notes/dotfiles.org) opens as the
;; real roam file and agenda/roam treat it normally
(setq find-file-visit-truename t)

   (use-package org-roam
   :ensure t
   :demand t
   :custom
   (org-roam-directory "~/roaming/notes/")
   (org-roam-completion-everywhere t)
   (org-roam-capture-templates
    '(("d" "default" plain
   	"%?"
   	:if-new (file+head "${slug}.org" "#+title: ${title}\n")
   	:unnarrowed t)))
   ;; (org-roam-dailies-capture-templates
   ;;  '(("d" "default" entry "* %<%I:%M %p>: %?"
   ;; 	:if-new (file+head "%<%Y-%m-%d>.org" "#+title: %<%Y-%m-%d>\n"))))

   :bind (("C-c n f" . org-roam-node-find)
	     ("C-c n i" . org-roam-node-insert)
	     ("C-c n I" . org-roam-node-insert-immediate)
					    ; ("C-c n p" . my/org-roam-find-project)
					    ;("C-c n t" . my/org-roam-capture-task)
					    ; ("C-c n b" . my/org-roam-capture-inbox)
	     :map org-mode-map
	     ("C-M-i"   . completion-at-point)
	     :map org-roam-dailies-map
	     ("Y" . org-roam-dailies-capture-yesterday)
	     ("T" . org-roam-dailies-capture-tomorrow))
   :bind-keymap
   ("C-c n d" . org-roam-dailies-map)
   :config
   (require 'org-roam-dailies)

   ;; Clean slugs: hyphens instead of underscores, no timestamp prefix
   (cl-defmethod org-roam-node-slug ((node org-roam-node))
     "Generate a clean hyphenated slug from the node title."
     (let ((title (org-roam-node-title node)))
       (string-join (split-string (downcase title) "[^[:alnum:]]+" t) "-")))

   (org-roam-db-autosync-mode))

(setq org-roam-dailies-directory "journal/")


 ;; Bind this to C-c n I
 (defun org-roam-node-insert-immediate (arg &rest args)
   (interactive "P")
   (let ((args (cons arg args))
	    (org-roam-capture-templates (list (append (car org-roam-capture-templates)
						      '(:immediate-finish t)))))
     (apply #'org-roam-node-insert args)))

(with-eval-after-load 'org-roam
  (require 'org-roam-node)

 (defun my/org-roam-filter-by-tag (tag-name)
   (lambda (node)
     (member tag-name (org-roam-node-tags node))))

 (defun my/org-roam-list-notes-by-tag (tag-name)
   (mapcar #'org-roam-node-file
	      (seq-filter
	       (my/org-roam-filter-by-tag tag-name)
	       (org-roam-node-list))))

 (defun my/org-roam-refresh-agenda-list ()
   (interactive)
   (setq org-agenda-files (my/org-roam-list-notes-by-tag "Project")))

 (my/org-roam-refresh-agenda-list))


 (defun my/org-roam-project-finalize-hook ()
   "Adds the captured project file to `org-agenda-files' if the
	     capture was not aborted."
   ;; Remove the hook since it was added temporarily
   (remove-hook 'org-capture-after-finalize-hook #'my/org-roam-project-finalize-hook)

   ;; Add project file to the agenda list if the capture was confirmed
   (unless org-note-abort
     (with-current-buffer (org-capture-get :buffer)
	  (add-to-list 'org-agenda-files (buffer-file-name)))))


 (defun my/org-roam-find-project ()
   (interactive)
   ;; Add the project file to the agenda after capture is finished
   (add-hook 'org-capture-after-finalize-hook #'my/org-roam-project-finalize-hook)

   ;; Select a project file to open, creating it if necessary
   (org-roam-node-find
    nil
    nil
    (my/org-roam-filter-by-tag "Project")
    nil
    :templates
    '(("p" "project" plain
	  "* Goals\n\n%?\n\n* Tasks\n\n** TODO Add initial tasks\n\n* Dates\n\n"
	  :if-new (file+head "${slug}.org" "#+title: ${title}\n#+category: ${title}\n#+filetags: Project")
	  :unnarrowed t))))

 (global-set-key (kbd "C-c n p") #'my/org-roam-find-project)


 (defun my/org-roam-capture-inbox ()
   (interactive)
   (org-roam-capture- :node (org-roam-node-create)
			 :templates '(("i" "inbox" plain "* %?"
				       :if-new (file+head "Inbox.org" "#+title: Inbox\n")))))

 (global-set-key (kbd "C-c n b") #'my/org-roam-capture-inbox)


 (defun my/org-roam-capture-task ()
   (interactive)
   ;; Add the project file to the agenda after capture is finished
   (add-hook 'org-capture-after-finalize-hook #'my/org-roam-project-finalize-hook)

   ;; Capture the new task, creating the project file if necessary
   (org-roam-capture- :node (org-roam-node-read
				nil
				(my/org-roam-filter-by-tag "Project"))
			 :templates '(("p" "project" plain "** TODO %?"
				       :if-new (file+head+olp "${slug}.org"
							      "#+title: ${title}\n#+category: ${title}\n#+filetags: Project"
							      ("Tasks"))))))

 (global-set-key (kbd "C-c n t") #'my/org-roam-capture-task)



 (defun my/org-roam-renew-copied-ids ()
   "Give existing IDs in the copied journal subtree fresh identities."
   (save-excursion
     (org-map-entries
      (lambda ()
        (when (org-entry-get nil "ID")
          (org-id-get-create t)))
      nil 'tree)))

 (defun my/org-roam-copy-todo-to-today ()
   (interactive)
   (let ((org-refile-keep t) ;; Set this to nil to delete the original!
	    (org-roam-dailies-capture-templates
	     '(("t" "tasks" entry "%?"
		:if-new (file+head+olp "%<%Y-%m-%d>.org" "#+title: %<%Y-%m-%d>\n" ("Tasks")))))
	    (org-after-refile-insert-hook
           '(my/org-roam-renew-copied-ids save-buffer))
	    today-file
	    pos)

     ;; Check if the task is a habit by checking the STYLE property
     (unless (string= (org-entry-get nil "STYLE") "habit")
	  (save-window-excursion
	    (org-roam-dailies--capture (current-time) t)
	    (setq today-file (buffer-file-name))
	    (setq pos (point)))

	  ;; Only refile if the target file is different than the current file
	  (unless (equal (file-truename today-file)
			 (file-truename (buffer-file-name)))
	    (org-refile nil nil (list "Tasks" today-file nil pos))))))



 (add-to-list 'org-after-todo-state-change-hook
		 (lambda ()
		   (when (or (equal org-state "DONE")
			     (equal org-state "CANC"))
		     (my/org-roam-copy-todo-to-today))))

(use-package org-roam-ui
  :ensure t
  :after org-roam
  :config
  (setq org-roam-ui-sync-theme t
  org-roam-ui-follow t
  org-roam-ui-update-on-save t
  org-roam-ui-open-on-start t))

  ;;; ============================================
  ;;; Mdox Cheatsheet System
  ;;; ============================================

  (define-minor-mode mr-x/mdox-reader-mode
    "Clean, distraction-free reading mode for Mdox documentation."
    :lighter " Mdox"
    (if mr-x/mdox-reader-mode
        (progn
          (read-only-mode 1)
          (org-modern-mode 1)
          (olivetti-mode 1)
          (setq-local olivetti-body-width 80)
          (display-line-numbers-mode 1)
          (visual-line-mode 1)
          (setq-local org-hide-emphasis-markers t)
          (setq-local header-line-format
                      (propertize " Mdox  [q] quit  [n/p] navigate  [/] search  [TAB] fold"
                                  'face 'font-lock-comment-face))
          ;; Start collapsed — see everything at a glance
          (org-overview)
          (goto-char (point-min))
          ;; Evil keybindings — buffer-local so they override org-mode's
          (when (bound-and-true-p evil-mode)
            (evil-normal-state)
            (evil-local-set-key 'normal (kbd "q") #'quit-window)
            (evil-local-set-key 'normal (kbd "n") #'mr-x/mdox-next-heading)
            (evil-local-set-key 'normal (kbd "p") #'mr-x/mdox-prev-heading)
            (evil-local-set-key 'normal (kbd "/") #'consult-line)
            (evil-local-set-key 'normal (kbd "TAB") #'org-cycle)
            ))
      ;; Teardown
      (read-only-mode -1)
      (org-modern-mode -1)
      (olivetti-mode -1)
      (setq-local header-line-format nil)))

  (defun mr-x/mdox-next-heading ()
    "Navigate to next heading and auto-expand it."
    (interactive)
    (org-next-visible-heading 1)
    (org-show-entry)
    (org-show-children))

  (defun mr-x/mdox-prev-heading ()
    "Navigate to previous heading and auto-expand it."
    (interactive)
    (org-previous-visible-heading 1)
    (org-show-entry)
    (org-show-children))

  (defun mr-x/mdox--display (buf)
    "Show BUF in the mdox reader side window (right, 45% width) and select it.
Tall-and-narrow fits org outlines + olivetti's 80-col body; sits beside
your work instead of squishing it.  The window is un-dedicated so
multi-file lookups can preview-swap buffers in place instead of
spilling into a second window."
    (select-window
     (display-buffer buf
                     '((display-buffer-in-side-window)
                       (side . right)
                       (window-width . 0.45))))
    (set-window-dedicated-p (selected-window) nil))

  (defun mr-x/mdox-view (id)
    "Open an org-roam node by ID in the mdox reader popup."
    (interactive)
    (let* ((node (org-roam-node-from-id id))
           (file (org-roam-node-file node))
           (buf (find-file-noselect file)))
      (with-current-buffer buf
        (goto-char (point-min))
        (mr-x/mdox-reader-mode 1))
      (mr-x/mdox--display buf)))

  (defun mr-x/mdox-search ()
    "Fuzzy search all Mdox nodes via org-roam-node-find."
    (interactive)
    (let ((org-roam-node-display-template
           "${title:60} ${tags:20}"))
      (org-roam-node-find nil "mdox")))

  (defvar mr-x/shortcuts-file
    "~/roaming/notes/mr-x-rig-mdox.org"
    "Path to the rig reference file (shortcuts, commands, workflows).")

  (defun mr-x/view-shortcuts ()
    "Open the shortcuts file in the mdox reader popup."
    (interactive)
    (let ((buf (find-file-noselect mr-x/shortcuts-file)))
      (with-current-buffer buf
        (goto-char (point-min))
        (mr-x/mdox-reader-mode 1))
      (mr-x/mdox--display buf)))

  ;; --- Search-first lookup: the search IS the UI; the doc opens at the answer ---

  (defun mr-x/mdox--prep-buffers (files)
    "Visit FILES, ensure reader mode on each; return the buffer list."
    (mapcar (lambda (f)
              (let ((b (find-file-noselect (expand-file-name f))))
                (with-current-buffer b
                  (unless mr-x/mdox-reader-mode
                    (mr-x/mdox-reader-mode 1)))
                b))
            files))

  (defun mr-x/mdox-lookup (files)
    "Line-level search-first lookup across mdox FILES.
Opens the reader popup and immediately starts a live consult search
inside it; `C-g' aborts AND closes the popup, restoring your windows.
With multiple FILES, searches them together via `consult-line-multi'."
    (let ((wconf (current-window-configuration))
          (bufs (mr-x/mdox--prep-buffers files)))
      (mr-x/mdox--display (car bufs))
      (condition-case nil
          (if (cdr bufs)
              (consult-line-multi
               (list :include
                     (mapcar (lambda (b)
                               (concat "\\`" (regexp-quote (buffer-name b)) "\\'"))
                             bufs)))
            (consult-line))
        (quit (set-window-configuration wconf)))))

  (defun mr-x/mdox-lookup-headings (files)
    "Heading-level lookup across mdox FILES via `consult-org-heading'.
Candidates are org headings (with outline breadcrumbs), not body lines —
for docs where the heading names the concept.  Same popup/quit contract
as `mr-x/mdox-lookup'.
RET opens the hit's body; C-RET opens its whole subtree."
    (let ((wconf (current-window-configuration))
          (bufs (mr-x/mdox--prep-buffers files))
          (subtree nil))
      (mr-x/mdox--display (car bufs))
      (condition-case nil
          (progn
            (minibuffer-with-setup-hook
                (lambda ()
                  (let ((map (make-sparse-keymap)))
                    (define-key map (kbd "C-<return>")
                                (lambda () (interactive)
                                  (setq subtree t)
                                  (exit-minibuffer)))
                    (use-local-map (make-composed-keymap map (current-local-map)))))
              (consult-org-heading nil (mapcar #'expand-file-name files)))
            (if subtree (org-fold-show-subtree) (org-fold-show-entry)))
        (quit (set-window-configuration wconf)))))

  (defun mr-x/rig-lookup (&optional arg)
    "Live-search the rig doc, landing in the reader popup at the hit.
With \\[universal-argument] ARG, open the whole doc instead (browse mode)."
    (interactive "P")
    (if arg
        (mr-x/view-shortcuts)
      (mr-x/mdox-lookup (list mr-x/shortcuts-file))))

  (defvar mr-x/elisp-mdox-files
    '("~/roaming/notes/emacs-lisp-mdox.org"
      "~/roaming/notes/emacs-lisp-glossary-mdox.org")
    "Elisp reference mdoxes searched together by `mr-x/elisp-lookup'.
Glossary = quick definitions; emacs-lisp = in-depth examples.")

  (defun mr-x/elisp-lookup (&optional arg)
    "Heading-level search of the elisp reference + glossary mdoxes.
Headings name the concepts in these docs, so searching \"when\" lands
on the `when' section instead of every line containing the word.
With \\[universal-argument] ARG, do a full-text line search instead."
    (interactive "P")
    (if arg
        (mr-x/mdox-lookup mr-x/elisp-mdox-files)
      (mr-x/mdox-lookup-headings mr-x/elisp-mdox-files)))

  (defun mr-x/search-shortcuts ()
    "Open shortcuts file and immediately search with consult-line."
    (interactive)
    (find-file mr-x/shortcuts-file)
    (mr-x/mdox-reader-mode 1)
    (consult-line))

  ;;; ============================================
  ;;; File Grab — flat picker over the usual roots
  ;;; ============================================

  (defvar mr-x/file-grab-roots '("~/.dotfiles" "~/roaming")
    "Roots that `mr-x/insert-file-at-point' offers files from.")

  (defun mr-x/file-grab--candidates ()
    "All files under `mr-x/file-grab-roots' as abbreviated paths.
Uses fd: respects .gitignore, includes dotfiles, skips .git."
    (mapcar #'abbreviate-file-name
            (apply #'process-lines "fd" "--type" "f" "--hidden"
                   "--exclude" ".git" "--absolute-path" "."
                   (mapcar #'expand-file-name mr-x/file-grab-roots))))

  (defun mr-x/insert-file-at-point ()
    "Pick a file from the usual roots and insert its absolute path at point.
Flat list — orderless matches anywhere in the path, no directory
navigation.  Candidates are file targets, so embark actions
(`s-r') work on them too."
    (interactive)
    (let* ((files (mr-x/file-grab--candidates))
           (choice (completing-read
                    "Insert path: "
                    (lambda (str pred action)
                      (if (eq action 'metadata)
                          '(metadata (category . file))
                        (complete-with-action action files str pred)))
                    nil t)))
      (insert (expand-file-name choice))))

  ;;; ============================================
  ;;; Mdox Format Spec & Tooling
  ;;; ============================================

  ;; --- Spec (single source of truth) ---
  (defvar mr-x/mdox-spec
    '(:title-suffix "--Mdox"
      :directory "~/roaming/notes/"
      :required-headings ("Overview" "Quick Reference" "Concepts" "Patterns" "Gotchas" "Resources")
      :max-depth 3)
    "Canonical specification for Mdox document format.
  All Mdox tooling (scaffolder, linter) derives from this spec.")

  ;; --- Scaffolder ---
  (defun mr-x/mdox-new (topic)
    "Create a new Mdox document for TOPIC using the canonical spec."
    (interactive "sTopic: ")
    (let* ((slug (downcase (replace-regexp-in-string "[[:space:]]+" "-" (string-trim topic))))
           (filename (expand-file-name (concat slug "-mdox.org")
                                       (plist-get mr-x/mdox-spec :directory)))
           (id (org-id-uuid))
           (title (concat topic (plist-get mr-x/mdox-spec :title-suffix)))
           (headings (plist-get mr-x/mdox-spec :required-headings)))
      (when (file-exists-p filename)
        (user-error "Mdox already exists: %s" filename))
      (find-file filename)
      (insert ":PROPERTIES:\n"
              ":ID:       " id "\n"
              ":END:\n"
              "#+title: " title "\n")
      (dolist (h headings)
        (insert "\n* " h "\n"))
      (save-buffer)
      (goto-char (point-min))
      (re-search-forward "^\\* Overview$" nil t)
      (forward-line 1)
      (message "Created Mdox: %s" (file-name-nondirectory filename))))


  ;; BEGIN org-caldav (ARCA)
  (defun mr-x/machine-id ()
    "This box's id from ~/.config/machine-id, or \"\".
The daemon is started by launchd with no MACHINE_ID in its environment,
so the file is the only reliable source."
    (string-trim
     (or (ignore-errors
           (with-temp-buffer
             (insert-file-contents (expand-file-name "~/.config/machine-id"))
             (buffer-string)))
         "")))

  (defconst mr-x/arca-caldav-machine "mrx"
    "The one machine allowed to run `org-caldav-sync' against ARCA.")

  (defun mr-x/arca-caldav-on-sync-machine-p ()
    "True in the main daemon on the one syncing machine, with the URL file.
The main daemon is --fg-daemon=server (launchd) or a plain `emacs
--daemon'.  The local sandbox also runs on MrX with its own caldav state
dir, so the machine alone is not enough: it synced the same files until
2026-09-25."
    (and (string= (mr-x/machine-id) mr-x/arca-caldav-machine)
         (member (daemonp) '(t "server"))
         (mr-x/arca-caldav-url)
         t))

  (defun mr-x/arca-caldav-url ()
    "The CalDAV base URL for the ARCA calendars, read from ~/.config/org-caldav/url.
One line, e.g. https://HOST/remote.php/dav/calendars/USER. Kept out of the
public dotfiles on purpose. nil when the file is missing or empty."
    (let ((f (expand-file-name "~/.config/org-caldav/url")))
      (when (file-readable-p f)
        (let ((s (string-trim (with-temp-buffer (insert-file-contents f) (buffer-string)))))
          (unless (string-empty-p s) s)))))

  (use-package org-caldav
    :ensure t
    :defer t
    :commands (org-caldav-sync)
    :init
    (setq org-caldav-url (or (mr-x/arca-caldav-url) "https://unconfigured.invalid/caldav")
          ;; Two collections, two files. Keys other than the documented ones
          ;; bind org-<key> for that calendar's run, so :caldav-sync-todo binds
          ;; org-caldav-sync-todo and :icalendar-include-todo binds
          ;; org-icalendar-include-todo. Only the task list syncs TODOs; the
          ;; calendar collection is VEVENT-only on the server.
          org-caldav-calendars
          '((:calendar-id "marx"
             :files ("~/roaming/notes/arca-calendar.org")
             :inbox "~/roaming/notes/arca-calendar.org")
            (:calendar-id "marx-tasks"
             :files ("~/roaming/notes/arca-tasks.org")
             :inbox "~/roaming/notes/arca-tasks.org"
             :caldav-sync-todo t
             :icalendar-include-todo all))
          ;; Soak setting: ask before deleting on either side.
          org-caldav-delete-org-entries 'ask
          org-caldav-delete-calendar-entries 'ask
          ;; org-caldav-save-directory is owned by no-littering
          ;; (var/org/caldav/save), per machine, which is what the
          ;; one-machine rule needs.
          org-caldav-debug-level 1
          ;; No result window. The idle sync fires every 15 minutes and
          ;; pops "*org caldav sync result*" over whatever is on screen,
          ;; almost always to say "Nothing was done." The summary goes to
          ;; the echo area instead (see the advice below); the buffer is
          ;; still one M-x org-caldav-display-sync-results away.
          org-caldav-show-sync-results nil))

  ;; Home Assistant completes a task by setting STATUS:COMPLETED and leaves
  ;; PERCENT-COMPLETE alone. org-caldav exports every TODO with
  ;; PERCENT-COMPLETE:0 and, on import, trusts the percent whenever it is
  ;; present, so a task written from org and ticked by HA reads back as 0
  ;; percent, TODO, forever. Let STATUS win. (Found 2026-09-09, Phase 2.)
  (defun mr-x/arca-caldav--completed-wins (eventdata)
    "Return EVENTDATA with percent-complete forced to \"100\" when status is COMPLETED."
    (if (and (equal (alist-get 'status eventdata) "COMPLETED")
             (not (equal (alist-get 'percent-complete eventdata) "100")))
        (cons (cons 'percent-complete "100")
              (assq-delete-all 'percent-complete (copy-alist eventdata)))
      eventdata))

  (defun mr-x/arca-caldav--summarize-sync (&rest _)
    "Report the result of the last `org-caldav-sync' in the echo area.
Replaces the pop-up result buffer suppressed by
`org-caldav-show-sync-results'."
    (let ((errors (length (org-caldav-sync-result-filter-errors)))
          (ok (length (org-caldav-sync-result-filter-errors t))))
      (message
       (cond
        ((and (zerop errors) (zerop ok))
         "org-caldav: sync finished, nothing to do")
        ((zerop errors)
         (format "org-caldav: sync finished, %d item%s"
                 ok (if (= ok 1) "" "s")))
        (t
         (format "org-caldav: sync finished, %d item%s, %d error%s (M-x org-caldav-display-sync-results)"
                 ok (if (= ok 1) "" "s")
                 errors (if (= errors 1) "" "s")))))))

  (with-eval-after-load 'org-caldav
    (advice-add 'org-caldav-convert-event-or-todo--todo
                :filter-return #'mr-x/arca-caldav--completed-wins)
    (advice-add 'org-caldav-sync :after #'mr-x/arca-caldav--summarize-sync))

  ;; Since 2026-11-30 the sync runs outside this daemon. org-caldav holds
  ;; whichever Emacs runs it for a second or two (network, and comparing every
  ;; entry), so launchd runs it in a throwaway batch Emacs instead
  ;; (lisp/arca-sync-helper.el, macos/scripts/arca-sync.sh). The helper syncs
  ;; copies of the files, and when a copy changed it asks this daemon to take
  ;; it: `mr-x/arca-sync-apply' below, which is milliseconds and refuses
  ;; whenever the buffer has unsaved edits. This daemon stays the only writer
  ;; of the real files and never runs org-caldav.
  (defcustom mr-x/arca-caldav-in-daemon nil
    "Non-nil keeps the org-caldav sync inside this daemon, as before 2026-11-30.
The rollback switch: set it, then `mr-x/arca-caldav-enable-timer'."
    :type 'boolean)

  (defvar mr-x/arca-sync-directory (expand-file-name "~/.local/state/arca-sync/")
    "The sync helper's directory: work copies, state, removal list, log.")

  (defun mr-x/arca-sync--md5 (file)
    "MD5 of FILE's bytes, as the helper computes it, or nil."
    (when (file-readable-p file)
      (with-temp-buffer
        (set-buffer-multibyte nil)
        (insert-file-contents-literally file)
        (secure-hash 'md5 (current-buffer)))))

  (defun mr-x/arca-sync-clean-p ()
    "True when no file synced with ARCA has unsaved edits in a buffer.
The helper asks before it starts; it does not sync over unsaved edits."
    (cl-notany (lambda (file)
                 (let ((buffer (find-buffer-visiting file)))
                   (and buffer (buffer-modified-p buffer))))
               (mr-x/arca-caldav--files)))

  (defun mr-x/arca-sync-apply (work real md5)
    "Take the helper's synced copy WORK as the contents of REAL.
Return t when REAL now holds it. Refuse, with nil, when REAL is not a
synced file, WORK is not the helper's, REAL's buffer has unsaved edits, or
REAL is no longer the file the helper copied (MD5). The buffer's contents
are replaced in place, so point and markers stay on their text."
    (let* ((real (expand-file-name real))
           (work (expand-file-name work))
           (buffer (find-buffer-visiting real)))
      (cond
       ((not (member real (mr-x/arca-caldav--files))) nil)
       ((not (and (file-in-directory-p work mr-x/arca-sync-directory)
                  (file-readable-p work)))
        nil)
       ((and buffer (buffer-modified-p buffer)) nil)
       ((not (equal md5 (mr-x/arca-sync--md5 real))) nil)
       ((not buffer) (copy-file work real t) t)
       (t
        (with-current-buffer buffer
          (condition-case err
              ;; Nothing here may ask: a question from a background sync
              ;; lands on a frame nobody is looking at.
              (cl-letf (((symbol-function 'y-or-n-p) #'mr-x/arca-caldav--refuse-prompt)
                        ((symbol-function 'yes-or-no-p) #'mr-x/arca-caldav--refuse-prompt)
                        ((symbol-function 'ask-user-about-supersession-threat)
                         #'mr-x/arca-caldav--refuse-prompt))
                (unless (verify-visited-file-modtime buffer)
                  (revert-buffer :ignore-auto :noconfirm))
                (let ((source (generate-new-buffer " *arca-sync*")))
                  (unwind-protect
                      (progn
                        (with-current-buffer source (insert-file-contents work))
                        (replace-buffer-contents source))
                    (kill-buffer source)))
                (save-buffer)
                t)
            (error
             (message "arca sync: could not apply %s: %s"
                      (file-name-nondirectory real) (error-message-string err))
             ;; Back to what is on disk; the helper pulls again next run.
             (ignore-errors (revert-buffer :ignore-auto :noconfirm))
             nil)))))))

  (defun mr-x/arca-sync-kick (&optional remove-ids)
    "Have the helper sync soon; REMOVE-IDS may then be deleted on either side.
launchd watches the trigger file this touches. Returns t."
    (make-directory mr-x/arca-sync-directory t)
    (let ((ids (seq-filter (lambda (id)
                             (and (stringp id)
                                  (string-match-p "\\`[A-Za-z0-9._@-]\\{1,255\\}\\'" id)))
                           remove-ids)))
      (when ids
        (write-region (concat (mapconcat #'identity ids "\n") "\n") nil
                      (expand-file-name "remove-ids" mr-x/arca-sync-directory)
                      'append 'silent)))
    (write-region (format-time-string "%s\n") nil
                  (expand-file-name "kick" mr-x/arca-sync-directory) nil 'silent)
    t)

  (defun mr-x/arca-caldav-sync (&optional interactive)
    "Sync with ARCA, on MrX only: start the helper, which runs `org-caldav-sync'.
With `mr-x/arca-caldav-in-daemon', run `org-caldav-sync' here instead.
Elsewhere do nothing and return nil; say so when called INTERACTIVE-ly."
    (interactive "p")
    (if (mr-x/arca-caldav-on-sync-machine-p)
        (progn (if mr-x/arca-caldav-in-daemon (org-caldav-sync) (mr-x/arca-sync-kick)) t)
      (when interactive
        (message "org-caldav: sync runs on %s only; this is %s"
                 mr-x/arca-caldav-machine (mr-x/machine-id)))
      nil))

  ;; The idle sync must never prompt. A question asked from a timer in the
  ;; daemon can land on a frame nobody is looking at and freeze Emacs;
  ;; quitting it leaves an aborted sync, and the next run asks "resume?",
  ;; which freezes it again. (Found 2026-09-25.) So the timer resumes
  ;; without asking, skips deletions on both sides (a manual
  ;; `mr-x/arca-caldav-sync' still asks), and turns any other prompt into
  ;; an error. The files live in Syncthing'd ~/roaming, so a stale buffer
  ;; is reverted first rather than tripping the changed-on-disk prompt.
  (defun mr-x/arca-caldav--files ()
    "Absolute paths of every Org file synced with ARCA."
    (mapcar #'expand-file-name
            (apply #'append (mapcar (lambda (c) (plist-get c :files))
                                    org-caldav-calendars))))

  (defun mr-x/arca-caldav--refresh-buffers ()
    "Revert ARCA buffers whose file changed on disk.
Return the files that changed on disk AND have unsaved edits; those are
left alone."
    (let (conflicts)
      (dolist (f (mr-x/arca-caldav--files))
        (let ((b (find-buffer-visiting f)))
          (when (and b (not (verify-visited-file-modtime b)))
            (if (buffer-modified-p b)
                (push f conflicts)
              (with-current-buffer b
                (revert-buffer :ignore-auto :noconfirm))))))
      (nreverse conflicts)))

  (defun mr-x/arca-caldav--refuse-prompt (&rest args)
    "Signal an error instead of prompting; ARGS are the prompt's arguments."
    (error "org-caldav idle sync refused to prompt: %S" (car args)))

  (defvar mr-x/arca-caldav--remove-ids nil
    "Org IDs the running quiet sync may delete from Org without asking.
Bound by `mr-x/arca-caldav-nudged-sync'; nil on the plain idle sync.")

  (defun mr-x/arca-caldav--answer-prompt (prompt &rest args)
    "Answer org-caldav's delete question for a named heading; refuse the rest.
org-caldav asks \"Delete this entry locally?\" with point on the entry. The
answer is yes only when that entry's ID is in
`mr-x/arca-caldav--remove-ids' (a task Casa removed), no for any other
entry, and every other PROMPT with ARGS is an error, as before."
    (if (and mr-x/arca-caldav--remove-ids (stringp prompt)
             (string-prefix-p "Delete this entry locally" prompt))
        (and (member-ignore-case (or (org-id-get) "") mr-x/arca-caldav--remove-ids) t)
      (apply #'mr-x/arca-caldav--refuse-prompt prompt args)))

  (defun mr-x/arca-caldav-idle-sync ()
    "Sync with ARCA from the idle timer, never prompting."
    (require 'org-caldav)
    (let ((conflicts (mr-x/arca-caldav--refresh-buffers)))
      (if conflicts
          (message "org-caldav: idle sync skipped, unsaved edits in a file changed on disk: %s"
                   (mapconcat #'abbreviate-file-name conflicts ", "))
        (let ((org-caldav-resume-aborted 'always)
              (org-caldav-delete-org-entries (if mr-x/arca-caldav--remove-ids 'ask 'never))
              (org-caldav-delete-calendar-entries 'never))
          (cl-letf (((symbol-function 'y-or-n-p) #'mr-x/arca-caldav--answer-prompt)
                    ((symbol-function 'yes-or-no-p) #'mr-x/arca-caldav--refuse-prompt)
                    ((symbol-function 'ask-user-about-supersession-threat)
                     #'mr-x/arca-caldav--refuse-prompt)
                    ((symbol-function 'ask-user-about-lock)
                     #'mr-x/arca-caldav--refuse-prompt)
                    ;; A popup blocks in a recursive edit. Parked there, the
                    ;; timer never unwinds, so the overrides above stay in
                    ;; force for the whole daemon and every later y-or-n-p
                    ;; ("Interrupt?", "kill it?") is refused. (Found
                    ;; 2026-11-29.)
                    ;; `mr-x/popup--run' is the one function every blocking
                    ;; popup passes through, presets and custom ones alike.
                    ((symbol-function 'mr-x/popup--run)
                     #'mr-x/arca-caldav--refuse-prompt)
                    ;; A task ticked off in ARCA arrives through `org-todo',
                    ;; whose hook offers to pick the next action. Nobody is
                    ;; there to pick; stay quiet rather than abort the sync.
                    ((symbol-function 'mr-x/prompt-for-next-action) #'ignore))
            (mr-x/arca-caldav-sync))))))

  ;; A change made in Casa should reach Org at once, not at the next long
  ;; idle. Casa asks host-agent, which calls `mr-x/arca-caldav-nudge'; the
  ;; sync then runs at the next short pause, so it never lands mid-keystroke
  ;; (it holds Emacs for about two seconds). Tasks Casa removed are named, and
  ;; only those headings are deleted without the question a manual sync asks.
  (defvar mr-x/arca-caldav-nudge-ids nil
    "Org IDs removed in Casa, waiting for the nudged sync to delete them.")

  (defvar mr-x/arca-caldav-nudge-timer nil
    "One-shot idle timer for the nudged sync, or nil.")

  (defcustom mr-x/arca-caldav-nudge-idle-seconds 1
    "Seconds of idle time before a nudged sync with ARCA runs."
    :type 'number)

  (defun mr-x/arca-caldav-nudged-sync ()
    "Sync now, quietly, deleting the headings named by earlier nudges."
    (setq mr-x/arca-caldav-nudge-timer nil)
    (let ((ids mr-x/arca-caldav-nudge-ids))
      (setq mr-x/arca-caldav-nudge-ids nil)
      (condition-case err
          ;; org-caldav visits an entry it may delete; keep the windows.
          (save-window-excursion
            (let ((mr-x/arca-caldav--remove-ids ids))
              (mr-x/arca-caldav-idle-sync)))
        (error (message "org-caldav nudged sync failed: %s"
                        (error-message-string err))))))

  (defun mr-x/arca-caldav-nudge (&optional remove-ids)
    "Sync with ARCA at the next short pause; REMOVE-IDS may then be deleted.
Called by host-agent when Casa changed a task. Returns t when a sync is
arranged, nil on a machine that does not sync. Unless the sync is kept in
this daemon (`mr-x/arca-caldav-in-daemon'), this only starts the helper."
    (when (and (mr-x/arca-caldav-on-sync-machine-p) (not mr-x/arca-caldav-in-daemon))
      (mr-x/arca-sync-kick remove-ids))
    (when (and (mr-x/arca-caldav-on-sync-machine-p) mr-x/arca-caldav-in-daemon)
      (dolist (id remove-ids)
        (when (stringp id)
          (cl-pushnew id mr-x/arca-caldav-nudge-ids :test #'string=)))
      (unless (timerp mr-x/arca-caldav-nudge-timer)
        (setq mr-x/arca-caldav-nudge-timer
              (run-with-idle-timer mr-x/arca-caldav-nudge-idle-seconds nil
                                   #'mr-x/arca-caldav-nudged-sync))))
    (and (mr-x/arca-caldav-on-sync-machine-p) t))

  (defvar mr-x/arca-caldav-timer nil
    "Idle timer that runs `mr-x/arca-caldav-sync', or nil.")

  (defcustom mr-x/arca-caldav-idle-minutes 15
    "Minutes of idle time before org-caldav syncs with ARCA."
    :type 'integer)

  (defun mr-x/arca-caldav-disable-timer ()
    "Cancel the idle sync timer if it exists."
    (interactive)
    (when (timerp mr-x/arca-caldav-timer)
      (cancel-timer mr-x/arca-caldav-timer))
    (setq mr-x/arca-caldav-timer nil))

  (defun mr-x/arca-caldav-enable-timer ()
    "Start the idle sync timer on MrX. Return the timer, or nil elsewhere.
Does nothing unless the sync is kept in this daemon."
    (interactive)
    (when (and mr-x/arca-caldav-in-daemon (mr-x/arca-caldav-on-sync-machine-p))
      (mr-x/arca-caldav-disable-timer)
      (setq mr-x/arca-caldav-timer
            (run-with-idle-timer (* 60 mr-x/arca-caldav-idle-minutes) t
                                 (lambda ()
                                   (condition-case err
                                       (mr-x/arca-caldav-idle-sync)
                                     (error (message "org-caldav idle sync failed: %s"
                                                     (error-message-string err)))))))))
  ;; Enabled 2026-09-09 after the Phase 2 round trip passed. No-op off MrX.
  (mr-x/arca-caldav-enable-timer)

  ;; Casa's task card draws the tree Org works out for the tasks file
  ;; (lisp/casa-agenda.el): posted in the background after a save and after
  ;; each sync, from the one syncing daemon only. The endpoint lives in
  ;; ~/.config/casa-agenda/url, outside this public repo; no file, no post.
  (when (require 'casa-agenda nil t)
    (setq casa-agenda-enabled-function #'mr-x/arca-caldav-on-sync-machine-p)
    (casa-agenda-mode 1))

  ;; A task changed in Casa is changed here, in the one heading, by this
  ;; daemon (lisp/arca-task.el): milliseconds, no sync. host-agent hands the
  ;; edit over as a file. The save then posts the tree to Casa and starts the
  ;; sync helper, which carries the change to the server; a removed heading's
  ;; ID is named to the helper so it may delete it there.
  (when (require 'arca-task nil t)
    (require 'arca-task-document nil t)
    (setq arca-task-enabled-function #'mr-x/arca-caldav-on-sync-machine-p
          arca-task-removed-function #'mr-x/arca-sync-kick
          arca-task-silenced-functions '(mr-x/prompt-for-next-action)))
  ;; END org-caldav (ARCA)

(use-package osx-dictionary
  :ensure t
  :commands (osx-dictionary-search-word-at-point
             osx-dictionary-search-input)
  :config
  ;; USAGE / PHRASAL VERBS exist in the data but the package only
  ;; font-locks DERIVATIVES/ORIGIN/PHRASES
  (add-to-list 'osx-dictionary-mode-font-lock-keywords
               '("^\\(USAGE\\|PHRASAL VERBS\\)" . font-lock-comment-face))
  (add-hook 'osx-dictionary-mode-hook
            (lambda () (setq-local line-spacing 0.2)))

  (defun mr-x/osx-dictionary--prettify ()
    "Re-typeset the raw dictionary dump in the current buffer."
    (let ((inhibit-read-only t))
      (remove-overlays (point-min) (point-max) 'mr-x-dict t)
      ;; Headword: "word syl·la·ble | prōn | body…" → bold header line,
      ;; dimmed pronunciation, blank line before the body.  Homographs
      ;; ("bank") dump a bare headword line instead — just bold it; the
      ;; sense-spacing pass below already separates what follows.
      (goto-char (point-min))
      (cond
       ((looking-at "\\(.*?\\) | \\([^|]+\\) | ")
        (let ((head (match-string 1))
              (pron (match-string 2)))
          (delete-region (match-beginning 0) (match-end 0))
          (insert head "  " pron "\n\n")
          (let ((ov (make-overlay 1 (1+ (length head)))))
            (overlay-put ov 'mr-x-dict t)
            (overlay-put ov 'face '(:weight bold :height 1.2)))
          (let ((ov (make-overlay (+ 1 (length head))
                                  (+ 3 (length head) (length pron)))))
            (overlay-put ov 'mr-x-dict t)
            (overlay-put ov 'face 'shadow))))
       ((not (eobp))
        (let ((ov (make-overlay (point-min) (line-end-position))))
          (overlay-put ov 'mr-x-dict t)
          (overlay-put ov 'face '(:weight bold :height 1.2)))))
      ;; Blank line before each numbered sense and each • sub-sense
      (goto-char (point-min))
      (while (re-search-forward "^\\(?:[0-9]+ \\|\\s-*•\\)" nil t)
        (goto-char (match-beginning 0))
        (unless (or (= (point) (point-min))
                    (looking-back "\n\n" (- (point) 2)))
          (insert "\n"))
        (forward-line 1))
      ;; Sections: blank line before, header on its own line
      (goto-char (point-min))
      (while (re-search-forward
              "^\\(DERIVATIVES\\|ORIGIN\\|PHRASES\\|USAGE\\|PHRASAL VERBS\\) "
              nil t)
        (replace-match "\n\\1\n"))
      (goto-char (point-min))))

  (define-advice osx-dictionary--view-result
      (:after (word) mr-x/prettify)
    (when word
      (with-current-buffer
          (funcall osx-dictionary-generate-buffer-name-function word)
        (mr-x/osx-dictionary--prettify)))))



(with-eval-after-load 'transient
  (transient-define-prefix mr-x/cheatsheet ()
    "Mr-X Cheatsheet — Mdox & shortcuts launcher."
    [["Emacs"
      ("e" "Emacs" (lambda () (interactive) (mr-x/mdox-view "60696404-C620-4C10-9B1D-6DA0A4B19514")))
      ("E" "Evil Mode" (lambda () (interactive) (mr-x/mdox-view "2EFEE7F2-9EBE-4588-944E-5E3465477B79")))
      ("o" "Org Agenda" (lambda () (interactive) (mr-x/mdox-view "A6851501-B979-4F4C-9D52-142FCCC8C587")))
      ("p" "Projectile" (lambda () (interactive) (mr-x/mdox-view "C58D019A-3C9F-463C-BAD0-2A77328C5B40")))
      ("l" "Emacs Lisp" (lambda () (interactive) (mr-x/mdox-view "2FB11BB4-5AF7-4200-8D83-0053368BB891")))]
     ["Dev"
      ("j" "Javascript" (lambda () (interactive) (mr-x/mdox-view "067AD924-848B-44B0-B909-5A35D8598E42")))
      ("r" "ReactJS" (lambda () (interactive) (mr-x/mdox-view "247FB555-C20C-4CCB-A42A-F137630A51C1")))
      ("c" "CSS" (lambda () (interactive) (mr-x/mdox-view "C6B93280-2829-4946-AA81-72223332450B")))
      ("P" "Python" (lambda () (interactive) (mr-x/mdox-view "32E94F61-0E46-45C5-AFAD-1EB96534C457")))
      ("C" "CLI & Shell" (lambda () (interactive) (mr-x/mdox-view "EAADE325-69B0-4884-B9DB-0E437316B490")))]
     ["Tools"
      ("y" "Yabai" (lambda () (interactive) (mr-x/mdox-view "D5C1411B-FEEB-402E-92A1-98B58F82AF2F")))
      ("s" "SKHD" (lambda () (interactive) (mr-x/mdox-view "1DB63C28-7F86-42E0-9E60-12D0F370B184")))
      ("k" "Sketchybar" (lambda () (interactive) (mr-x/mdox-view "9470C0E0-458B-48AC-9830-12DC5B6EE0D5")))
      ("d" "Docker" (lambda () (interactive) (mr-x/mdox-view "74250C33-EA8C-49E4-B5AC-B2BE2A062D52")))
      ("b" "Blender" (lambda () (interactive) (mr-x/mdox-view "3BBEC094-A3C9-4F58-9EE6-FC53D56D1987")))
      ("a" "Ableton" (lambda () (interactive) (mr-x/mdox-view "3C319C1A-E64C-4630-A525-4528E734AFBB")))]
     ["Architecture"
      ("A" "Software Arch" (lambda () (interactive) (mr-x/mdox-view "0DA3C504-2CDA-470B-B05C-280FAF6C22E7")))
      ("D" "DTO Pattern" (lambda () (interactive) (mr-x/mdox-view "8378BB8C-6F0F-43B8-9ACC-95E3B9CB780A")))
      ("R" "Repository" (lambda () (interactive) (mr-x/mdox-view "41D87ADB-DB16-46EB-9636-CAD3B28A1C20")))
      ("S" "Service Layer" (lambda () (interactive) (mr-x/mdox-view "6A588C06-3672-4C06-AD65-529B0A800E70")))
      ("F" "Entity Framework" (lambda () (interactive) (mr-x/mdox-view "C38E08C6-A169-41E0-9F38-BC5670227851")))]
     ["Search & Quick Access"
      ("/" "Search all Mdox" mr-x/mdox-search)
      ("?" "Full shortcuts file" mr-x/view-shortcuts)
      ("." "Search in shortcuts" mr-x/search-shortcuts)
      ("N" "New Mdox" mr-x/mdox-new)
      ("M" "Mdox index" (lambda () (interactive) (mr-x/mdox-view "A934531C-9903-4C97-A8D6-B47647B273B3")))]]))



  (pcase system-type
    ('gnu/linux "It's Linux!")
    ('windows-nt "It's Windows!")
    ('darwin "It's macOS!"))

  (if (daemonp)
      (message "Loading in the daemon!")
    (message "Loading in regular Emacs!"))

  (defun mr-x/set-font-faces ()
    ;; tty frames (e.g. emacsclient -t over ssh from CALLIOPE) can't see GUI
    ;; fonts — find-font returns nil for everything and the Menlo fallback
    ;; would clobber the default face on ALL frames, GUI included. Fonts are
    ;; meaningless on a tty anyway, so only touch faces for graphic frames.
    (when (display-graphic-p)
      ;; Font family differs per machine (mrx has "Iosevka", others may only
      ;; have the Nerd Font build) — pick the first one actually installed.
      (set-face-attribute 'default nil
                          :font (cond ((find-font (font-spec :name "Iosevka")) "Iosevka")
                                      ((find-font (font-spec :name "Iosevka Nerd Font")) "Iosevka Nerd Font")
                                      ((find-font (font-spec :name "IosevkaTermSlab Nerd Font Mono")) "IosevkaTermSlab Nerd Font Mono")
                                      (t "Menlo"))
                          :height 240)
      ;; Enable SF Symbols rendering (macOS)
      (when (eq system-type 'darwin)
        (set-fontset-font t nil "SF Pro Display" nil 'append))))

    ;; Set the fixed pitch face

  (if (daemonp)
      (add-hook 'after-make-frame-functions
		(lambda (frame)
		  (setq doom-modeline-icon t)
		  (with-selected-frame frame
		    (mr-x/set-font-faces))))
    (mr-x/set-font-faces))

  (defun mr-x/eink-tty-faces (frame)
    "Black-on-white face overrides for FRAME when its profile is `eink'.
Per-frame only — the dark theme's light accent colors are unreadable on
the tablet's white e-ink, but themes are global, so instead of switching
theme we override the high-traffic named faces just on the eink frame.
GUI (dark-profile) frames never match and keep the theme untouched.

Gated on `mr-x/frame-profile' (not raw `display-graphic-p') so it tracks
the same device→profile mapping as `mr-x/color': a tty device that maps
to `dark' won't get these, and this is the named-face half of e-ink
styling (the palette/`mr-x/color' half covers colors baked at build)."
    (when (eq (mr-x/frame-profile frame) 'eink)
      ;; tty renders the menu bar as a text row eating the top line —
      ;; menu-bar-lines is per-frame, so only tablet frames lose it
      (set-frame-parameter frame 'menu-bar-lines 0)
      (pcase-dolist (`(,face . ,attrs)
                     '((default (:foreground "#000000" :background "#ffffff"))
                       (fringe (:background "#ffffff"))
                       (region (:foreground "#000000" :background "#c6c6c6"))
                       (hl-line (:background "#e4e4e4"))
                       (cursor (:background "#000000"))
                       (minibuffer-prompt (:foreground "#000000" :weight bold))
                       (mode-line (:foreground "#000000" :background "#d0d0d0"))
                       (mode-line-inactive (:foreground "#585858" :background "#eeeeee"))
                       (font-lock-comment-face (:foreground "#585858"))
                       (link (:foreground "#00005f" :underline t))
                       (org-link (:foreground "#00005f" :underline t))
                       (org-level-1 (:foreground "#000000" :weight bold))
                       (org-level-2 (:foreground "#000000" :weight bold))
                       (org-level-3 (:foreground "#262626" :weight bold))
                       (org-level-4 (:foreground "#262626"))
                       (org-todo (:foreground "#5f0000" :weight bold))
                       (org-done (:foreground "#005f00" :weight bold))
                       ;; TODO keyword badges use named faces so their styling
                       ;; can diverge per frame: hierarchy by contrast on e-ink,
                       ;; while GUI frames retain the dark palette defaults.
                       (mr-x/org-todo-todo-face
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
                         :weight normal :strike-through t))
                       (org-date (:foreground "#00005f"))
                       (org-agenda-date (:foreground "#000000" :weight bold))
                       (org-agenda-date-today (:foreground "#000000" :weight bold :underline t))
                       ;; section headers (mr-x/agenda-header text + icon) —
                       ;; default is gruvbox cream, unreadable silver on e-ink
                       (org-agenda-structure (:foreground "#000000" :weight bold))
                       ;; agenda item text by schedule state — several default
                       ;; to near-white (e.g. org-scheduled-previously #fbfbfb),
                       ;; i.e. invisible task text on white e-ink
                       (org-scheduled (:foreground "#000000"))
                       (org-scheduled-today (:foreground "#000000"))
                       (org-scheduled-previously (:foreground "#5f0000"))
                       (org-upcoming-deadline (:foreground "#5f0000"))
                       (org-agenda-done (:foreground "#767676"))
                       ;; org "hides" leading stars by painting them background-color;
                       ;; must track the e-ink white or they reappear as dark stars
                       (org-hide (:foreground "#ffffff"))
                       (line-number (:foreground "#8a8a8a" :background "#ffffff"))
                       (line-number-current-line (:foreground "#000000" :background "#e4e4e4" :weight bold))))
        (when (facep face)
          (apply #'set-face-attribute face frame (car attrs))))))

  (defun mr-x/apply-eink-faces-to-existing-frames ()
    "Apply E Ink styling to relevant frames that already exist.
On daemon reloads, only explicitly tagged Calliope frames qualify so the
untagged daemon pseudo-frame stays untouched.  In standalone Emacs every
existing frame passes through `mr-x/eink-tty-faces', whose profile check
still limits the actual styling to E Ink frames."
    (dolist (frame (frame-list))
      (when (or (not (daemonp))
                (eq (frame-parameter frame 'device) 'calliope))
        (mr-x/eink-tty-faces frame))))

  (add-hook 'after-make-frame-functions #'mr-x/eink-tty-faces)
  (mr-x/apply-eink-faces-to-existing-frames)

  ;; Every `org-mode' activation ends with (set-face-foreground 'org-hide BG),
  ;; where BG is whatever the *selected* frame's background is — a global
  ;; attribute write (frame nil), so it lands on every frame at once and
  ;; outranks face specs, override specs included. Open any org buffer with a
  ;; dark GUI frame selected and org-hide turns near-black everywhere; on
  ;; CALLIOPE's white e-ink the "hidden" leading stars come back as dark
  ;; asterisks. Re-derive the value per frame from that frame's own background
  ;; after each activation.
  (defun mr-x/org-hide-sync-to-frames (&rest _)
    "Repaint `org-hide' per frame to match that frame's own background."
    (dolist (frame (frame-list))
      (let ((bg (face-attribute 'default :background frame)))
        (when (and (stringp bg) (not (string-prefix-p "unspecified" bg)))
          (set-face-attribute 'org-hide frame :foreground bg)))))

  (advice-add 'org-mode :after #'mr-x/org-hide-sync-to-frames)
  (add-hook 'after-make-frame-functions #'mr-x/org-hide-sync-to-frames)
  (mr-x/org-hide-sync-to-frames)

  (defun mr-x/calliope-emx (&optional sleep)
    "Wake CALLIOPE and launch emx — live emacs on the e-ink.
With prefix arg SLEEP, put the tablet's screen to sleep instead.
Runs calliope-wake.sh asynchronously; the script wakes the screen
over the tailnet (adb), wipes stale Termux sessions and daemon tty
frames, and opens a fresh emx session. Tablet must be on a charger
— asleep off-charger means Wi-Fi is off and nothing can reach it.
Output lands in the *calliope* buffer."
    (interactive "P")
    (let ((script (expand-file-name "~/.dotfiles/macos/scripts/calliope-wake.sh"))
          (buf (get-buffer-create "*calliope*")))
      (with-current-buffer buf (erase-buffer))
      (message "CALLIOPE: %s..." (if sleep "sleeping screen" "waking + launching emx"))
      (make-process
       :name "calliope-wake"
       :buffer buf
       :command (if sleep (list script "sleep") (list script "emx"))
       :sentinel
       (lambda (proc _event)
         (when (memq (process-status proc) '(exit signal))
           (if (zerop (process-exit-status proc))
               (message "CALLIOPE: %s" (if sleep "screen asleep" "emx live on the e-ink"))
             (message "CALLIOPE: failed (off charger / needs adb re-arm?) — see *calliope*")))))))



(use-package exec-path-from-shell
  :ensure t
  :config
  ;; Run on macOS or when running as daemon (window-system is nil in daemon)
  (when (or (daemonp) (memq window-system '(mac ns x)))
    (exec-path-from-shell-initialize))
  ;; nvm-installed CLIs (claude-agent-acp, acp-multiplex, MCP servers) live in
  ;; ~/.nvm/versions/node/<ver>/bin, which nvm exports only from an *interactive*
  ;; shell (.zshrc).  exec-path-from-shell uses a *login* shell, so a launchd
  ;; daemon never sees them and agent-shell errors "claude-agent-acp not found".
  ;; Unless a copy is already on PATH (e.g. a brew-global /opt/homebrew/bin one,
  ;; as on MrX), splice in the newest nvm node bin that actually holds the binary.
  (unless (executable-find "claude-agent-acp")
    (let ((dir (car (seq-filter
                     (lambda (d) (file-exists-p (expand-file-name "claude-agent-acp" d)))
                     (sort (file-expand-wildcards "~/.nvm/versions/node/*/bin")
                           #'file-newer-than-file-p)))))
      (when dir
        (setq dir (expand-file-name dir))
        (add-to-list 'exec-path dir)
        (setenv "PATH" (concat dir path-separator (getenv "PATH")))))))



(use-package no-littering
  :ensure t
  :config
  (setq custom-file (no-littering-expand-etc-file-name "custom.el"))
  (load custom-file 'noerror)
  (no-littering-theme-backups))



;; External browser is the default; Portal is an explicit destination.
(setq browse-url-browser-function #'browse-url-default-browser
      browse-url-secondary-browser-function #'browse-url-default-browser)

(use-package portal
  :ensure nil
  :if (and (>= emacs-major-version 31)
           (file-directory-p "~/src/portal-mrx"))
  :load-path "~/src/portal-mrx"
  :commands (portal-open-url portal-render-markdown portal-render-html
             portal-terminal portal-terminal-new portal-excalidraw
             portal-web-bookmark-open portal-web-bookmark-set
             portal-hello)
  :init
  ;; Escape twice leaves a page, as Escape leaves insert state.
  (setq portal-input-double-escape 0.3
        portal-web-search-url "https://duckduckgo.com/?q=%s")
  :config
  (with-eval-after-load 'portal-web
    (when (fboundp 'portal-web-hints)   ; the fork's page actions
      (evil-define-key 'normal portal-web-mode-map
        "j" #'portal-web-scroll-down
        "k" #'portal-web-scroll-up
        "h" #'portal-web-scroll-left
        "l" #'portal-web-scroll-right
        "d" #'portal-web-scroll-half-down
        "u" #'portal-web-scroll-half-up
        (kbd "C-d") #'portal-web-scroll-half-down
        (kbd "C-u") #'portal-web-scroll-half-up
        "gg" #'portal-web-scroll-top
        "G" #'portal-web-scroll-bottom
        "f" #'portal-web-hints))
    (evil-define-key 'normal portal-web-mode-map
      "i" #'portal-input-focus
      "H" #'portal-web-back
      "L" #'portal-web-forward
      "r" #'portal-web-reload
      "/" #'portal-web-find
      "?" #'portal-web-find-backward
      "n" #'portal-web-find-next
      "N" #'portal-web-find-previous)))




    (use-package vterm
      :ensure t
      :config
      ;; Prevent evil-collection from messing with vterm keys


      (setq vterm-scroll-to-bottom-on-output nil)
      (with-eval-after-load 'evil-collection
        (setq evil-collection-vterm-bind-escape-in-insert nil)
        (delete 'vterm evil-collection-mode-list)))

    (use-package multi-vterm
      :ensure t
      :after (evil vterm)
      :config
      ;; Set buffer name prefix to "vterm"
      (setq multi-vterm-buffer-name "vterm")
      ;; Set dedicated terminal height
      (setq multi-vterm-dedicated-window-height-percent 40)
      
      ;; Setup vterm with evil properly
      (add-hook 'vterm-mode-hook
                (lambda ()
                  (setq-local evil-insert-state-cursor 'box)
                  (evil-insert-state)))
      
      ;; Basic vterm configuration
      (setq vterm-keymap-exceptions nil)
      
      ;; Define keys after vterm-mode-map exists
      (with-eval-after-load 'vterm
        (define-key vterm-mode-map [return] #'vterm-send-return)
        
        ;; Pass through common terminal keys in insert mode
        (evil-define-key 'insert vterm-mode-map (kbd "C-e")      #'vterm--self-insert)
        (evil-define-key 'insert vterm-mode-map (kbd "C-f")      #'vterm--self-insert)
        (evil-define-key 'insert vterm-mode-map (kbd "C-a")      #'vterm--self-insert)
        (evil-define-key 'insert vterm-mode-map (kbd "C-v")      #'vterm--self-insert)
        (evil-define-key 'insert vterm-mode-map (kbd "C-b")      #'vterm--self-insert)
        (evil-define-key 'insert vterm-mode-map (kbd "C-w")      #'vterm--self-insert)
        (evil-define-key 'insert vterm-mode-map (kbd "C-u")      #'vterm--self-insert)
        (evil-define-key 'insert vterm-mode-map (kbd "C-d")      #'vterm--self-insert)
        (evil-define-key 'insert vterm-mode-map (kbd "C-n")      #'vterm--self-insert)
        (evil-define-key 'insert vterm-mode-map (kbd "C-m")      #'vterm--self-insert)
        (evil-define-key 'insert vterm-mode-map (kbd "C-p")      #'vterm--self-insert)
        (evil-define-key 'insert vterm-mode-map (kbd "C-j")      #'vterm--self-insert)
        (evil-define-key 'insert vterm-mode-map (kbd "C-k")      #'vterm--self-insert)
        (evil-define-key 'insert vterm-mode-map (kbd "C-r")      #'vterm--self-insert)
        (evil-define-key 'insert vterm-mode-map (kbd "C-t")      #'vterm--self-insert)
        (evil-define-key 'insert vterm-mode-map (kbd "C-g")      #'vterm--self-insert)
        (evil-define-key 'insert vterm-mode-map (kbd "C-c")      #'vterm--self-insert)
        (evil-define-key 'insert vterm-mode-map (kbd "C-SPC")    #'vterm--self-insert)
        
        ;; CMD+Backspace to clear line (send C-u to terminal)
        (evil-define-key 'insert vterm-mode-map (kbd "s-<backspace>") 
          (lambda () (interactive) (vterm-send-key "u" nil nil t)))
        
        ;; Option+Backspace to delete word (send M-DEL to terminal)  
        (evil-define-key 'insert vterm-mode-map (kbd "M-<backspace>")
          (lambda () (interactive) (vterm-send-key "<backspace>" nil t nil)))
        
        ;; Normal mode keys
        (evil-define-key 'normal vterm-mode-map (kbd ",c")       #'multi-vterm)
        (evil-define-key 'normal vterm-mode-map (kbd ",n")       #'multi-vterm-next)
        (evil-define-key 'normal vterm-mode-map (kbd ",p")       #'multi-vterm-prev)
        (evil-define-key 'normal vterm-mode-map (kbd "i")        #'evil-insert-resume)
        (evil-define-key 'normal vterm-mode-map (kbd "o")        #'evil-insert-resume)
        (evil-define-key 'normal vterm-mode-map (kbd "<return>") #'evil-insert-resume)
        
        ;; Paste in normal mode - send clipboard to vterm
        (evil-define-key 'normal vterm-mode-map (kbd "p")
          (lambda () (interactive)
            (vterm-send-string (current-kill 0))))
        
        ;; CMD+Enter to send/execute in both modes
        (evil-define-key 'normal vterm-mode-map (kbd "s-<return>") #'vterm-send-return)
        (evil-define-key 'insert vterm-mode-map (kbd "s-<return>") #'vterm-send-return)))




      ;; Optional: set the shell explicitly if needed
      ;; (setq vterm-shell "/bin/zsh")
      
      ;; A plain multi-vterm already lands in the bottom popup slot: its
      ;; switch-to-buffer routes through display-buffer (we set
      ;; switch-to-buffer-obey-display-actions) where the popup rule in
      ;; display-buffer-alist matches.  This wrapper is just the
      ;; intention-revealing name.
      (defun mr-x/vterm-popup ()
        "Open multi-vterm in the bottom popup slot."
        (interactive)
        (multi-vterm))

      (defun mr-x/vterm-in-dir ()
        "Open a vterm in a directory chosen via prompt."
        (interactive)
        (let ((default-directory (read-directory-name "vterm dir: ")))
          (multi-vterm)))

      ;; One-shot command runner: the middle ground between
      ;; `async-shell-command' (dumb output, no TTY) and a hand-driven
      ;; vterm popup (real terminal, but you type and clean up yourself).
      ;; Prompts for a command, runs it in a vterm popup that popper
      ;; already tracks (vterm-mode rule), and leaves focus where it was.
      ;; The shell stays alive after the command so the output persists
      ;; until dismissed; the next run kills the previous popup.
      (defvar mr-x/vterm-run-history nil
        "Minibuffer history for `mr-x/vterm-run'.")

      (defun mr-x/vterm-run (command)
        "Run COMMAND in a fresh vterm popup and keep focus in the current window.
With a prefix argument, re-run the previous command without prompting.
Any earlier run popup is killed first so they never pile up; dismiss the
popup with `popper-toggle' or kill it like any vterm buffer."
        (interactive
         (list (if (and current-prefix-arg (car mr-x/vterm-run-history))
                   (car mr-x/vterm-run-history)
                 (read-shell-command "Run: " nil 'mr-x/vterm-run-history))))
        (when (string-empty-p (string-trim command))
          (user-error "No command"))
        (dolist (buf (buffer-list))
          (when (string-prefix-p "*run: " (buffer-name buf))
            (when-let ((proc (get-buffer-process buf)))
              (set-process-query-on-exit-flag proc nil))
            (kill-buffer buf)))
        (let ((origin (selected-window))
              (buf (vterm-other-window
                    (format "*run: %s*" (truncate-string-to-width command 40 nil nil "...")))))
          (with-current-buffer buf
            (when-let ((proc (get-buffer-process buf)))
              (set-process-query-on-exit-flag proc nil))
            (vterm-send-string command)
            (vterm-send-return))
          (when (window-live-p origin)
            (select-window origin))
          buf))

      (defun mr-x/vterm-buffer ()
        "Open multi-vterm as a normal buffer in the current window.
`display-buffer-overriding-action' outranks the popup rule in
`display-buffer-alist' — the formal escape hatch; marking the
buffer 'raised keeps popper from re-adopting it."
        (interactive)
        (let ((display-buffer-overriding-action '(display-buffer-same-window)))
          (multi-vterm))
        (setq-local popper-popup-status 'raised))

      (defun mr-x/vterm-frame ()
        "Open multi-vterm in a new dedicated frame, free from popper."
        (interactive)
        (let ((buf (save-window-excursion
                     (multi-vterm)
                     (current-buffer)))
              (frame (make-frame `((name . ,(format "Terminal: %s" default-directory))
                                   (unsplittable . t)))))
          (select-frame-set-input-focus frame)
          (delete-other-windows)
          (switch-to-buffer buf)
          (set-window-dedicated-p (selected-window) t)
          ;; Tell popper this buffer is "raised" — removes POP status
          ;; and prevents popper from re-classifying it
          (setq-local popper-popup-status 'raised)))

      (defun mr-x/vterm-restart ()
        "Restart the current vterm in the same window and directory."
        (interactive)
        (unless (derived-mode-p 'vterm-mode)
          (user-error "Not in a vterm buffer"))
        (let ((dir default-directory)
              (old-buf (current-buffer)))
          (let ((default-directory dir))
            (vterm (generate-new-buffer-name "vterm")))
          (when (buffer-live-p old-buf)
            (kill-buffer old-buf))))

      (defun mr-x/vterm-homelab ()
        "Open a vterm and SSH into homelab."
        (interactive)
        (let ((buf (save-window-excursion
                     (multi-vterm)
                     (current-buffer))))
          (display-buffer buf)
          (with-current-buffer buf
            (vterm-send-string "ssh homelab")
            (vterm-send-return))))


    ;; (use-package multi-vterm
    ;; 	 :config
    ;; 	 (add-hook 'vterm-mode-hook
    ;; 			 (lambda ()
    ;; 			 (setq-local evil-insert-state-cursor 'box)
    ;; 			 (evil-insert-state)))

    ;; 	 (define-key vterm-mode-map [return]                      #'vterm-send-return)

    ;; 	 (setq vterm-keymap-exceptions nil))

  (use-package ghostel
    :ensure (:host github :repo "dakra/ghostel"
  		 :files ("lisp/*.el" "build.zig" "build.zig.zon" "symbols.map"
  			 "src" "vendor" "etc")))





(defun mr-x/ports ()
  "Show listening TCP ports."
  (interactive)
  (async-shell-command "lsof -iTCP -sTCP:LISTEN -P -n" "*Ports*")
  (with-current-buffer "*Ports*"
    (setq-local truncate-lines t)))



    (use-package all-the-icons
      :ensure t
      :if (display-graphic-p)
      :config
      ;; all-the-icons ships its own fonts (not the Nerd fonts); auto-install
      ;; them on a fresh machine so icons render instead of tofu boxes.
      (unless (find-font (font-spec :family "all-the-icons"))
        (all-the-icons-install-fonts t)))

    (use-package doom-themes
      :ensure t
      :config
      (load-theme 'doom-gruvbox)
      ;; What each code color means, for every view: lisp/mr-x-code-colors.el
      (require 'mr-x-code-colors)
      (mr-x-code-colors-enable))

    (use-package doom-modeline
      :ensure t
      :init (doom-modeline-mode 1)
      :custom
      ;; Make modeline smaller and cleaner
      (doom-modeline-height 25)  ; Smaller height (default is 25)
      (doom-modeline-bar-width 3)  ; Thinner bar
      
      ;; Remove encoding to save space
      (doom-modeline-buffer-encoding nil)  ; Remove encoding indicator
      
      ;; Other space-saving options
      (doom-modeline-indent-info nil)  ; Remove indentation info
      (doom-modeline-minor-modes nil)  ; Hide minor modes (they take lots of space)
      (doom-modeline-buffer-file-name-style 'truncate-upto-root)  ; Shorter file paths
      
      ;; Keep useful stuff
      (doom-modeline-major-mode-icon t)  ; Keep major mode icon
      (doom-modeline-major-mode-color-icon t)  ; Colorful icons
      (doom-modeline-buffer-state-icon t)  ; Modified/saved state
      (doom-modeline-buffer-modification-icon t)  ; Show if modified
      (doom-modeline-lsp t)  ; Keep LSP indicator
      (doom-modeline-github nil)  ; Remove github notifications (saves space)
      (doom-modeline-persp-name nil)  ; Remove perspective name if not using
      (doom-modeline-modal-modern-icon nil)  ; Your existing setting
      
      ;; Performance
      (doom-modeline-checker-simple-format t)  ; Simpler error format
      (doom-modeline-env-version nil)  ; Don't show environment version
      (doom-modeline-unicode-fallback t)  ; Use unicode when icons unavailable

      :config
      ;; Commented out to prevent modeline shrinking when frame loses focus
      ;; (set-face-attribute 'mode-line nil :height 0.9)
      ;; (set-face-attribute 'mode-line-inactive nil :height 0.9)
      
      ;; Minimal modeline for agent-shell (just evil state, buffer name, line number)
      (doom-modeline-def-segment agent-shell-refs
        "Per-type ref counts (e.g. ❝2 📄1) when refs are attached.
Delegates to agent-shell-refs's own indicator so the icons stay in
sync with `agent-shell-refs-types'."
        (when (fboundp 'agent-shell-refs--modeline-indicator)
          (agent-shell-refs--modeline-indicator)))

      (doom-modeline-def-segment agent-shell-inbox
        "Show 📷 with a countdown while armed for an incoming phone screenshot.
The package's 1s poll timer forces modeline updates, so this ticks."
        (when (and (fboundp 'agent-shell-inbox-armed-p)
                   (agent-shell-inbox-armed-p))
          (let ((left (agent-shell-inbox-remaining-seconds)))
            (propertize (format " 📷%s %d:%02d"
                                (if (bound-and-true-p agent-shell-inbox--multi) "+" "")
                                (/ left 60) (% left 60))
                        'face 'shadow
                        'help-echo "Waiting for a phone screenshot — click to disarm"
                        'mouse-face 'mode-line-highlight
                        'local-map (let ((map (make-sparse-keymap)))
                                     (define-key map [mode-line mouse-1]
                                                 #'agent-shell-inbox-disarm)
                                     map)))))

      (doom-modeline-def-segment syzygy-live
        "⇄ LIVE badge while phone turns render in this buffer (SPC c Y).
Delegates to syzygy-live's own indicator."
        (when (fboundp 'syzygy-live--modeline-indicator)
          (syzygy-live--modeline-indicator)))

      (doom-modeline-def-segment syzygy-park
        "Parking sign + count while questions are parked on this chat
\(SPC c u p); click or SPC c u a asks them in a fork.  Delegates to
syzygy-park's own indicator."
        (when (fboundp 'syzygy-park--modeline-indicator)
          (syzygy-park--modeline-indicator)))

      ;; Modal indicator: the evil state as a plain, slightly enlarged
      ;; letter (n/i/v/r/o/m/e) colored by the state face — no icon, no
      ;; box, always renders regardless of font.  `doom-modeline--evil'
      ;; ships as a `defsubst' that the compiled `modals' segment inlined,
      ;; so we must clear the inline property AND rebuild the segment for
      ;; our override to take effect.
      (put 'doom-modeline--evil 'byte-optimizer nil)
      (defun doom-modeline--evil ()
        "The current evil state as a plain, slightly enlarged letter."
        (when (bound-and-true-p evil-local-mode)
          (let-alist (cond
                      ((evil-normal-state-p)   '((face . doom-modeline-evil-normal-state)   (ltr . "n")))
                      ((evil-emacs-state-p)    '((face . doom-modeline-evil-emacs-state)    (ltr . "e")))
                      ((evil-insert-state-p)   '((face . doom-modeline-evil-insert-state)   (ltr . "i")))
                      ((evil-motion-state-p)   '((face . doom-modeline-evil-motion-state)   (ltr . "m")))
                      ((evil-visual-state-p)   '((face . doom-modeline-evil-visual-state)   (ltr . "v")))
                      ((evil-operator-state-p) '((face . doom-modeline-evil-operator-state) (ltr . "o")))
                      ((evil-replace-state-p)  '((face . doom-modeline-evil-replace-state)  (ltr . "r")))
                      (t                       '((face . doom-modeline-evil-user-state)     (ltr . "u"))))
            (propertize .ltr
                        'face `(:inherit ,(doom-modeline-face .face) :height 1.25)
                        'help-echo (evil-state-property evil-state :name t)))))

      ;; Rebuild the stock `modals' segment so it calls our override
      ;; through the symbol instead of the inlined original.
      (doom-modeline-def-segment modals
        "Displays modal editing state.
Including `evil', `overwrite', `god', `ryo' and `xha-fly-kyes', etc."
        (when doom-modeline-modal
          (let* ((evil (doom-modeline--evil))
                 (ow (doom-modeline--overwrite))
                 (god (doom-modeline--god))
                 (ryo (doom-modeline--ryo))
                 (xf (doom-modeline--xah-fly-keys))
                 (boon (doom-modeline--boon))
                 (meow (doom-modeline--meow))
                 (vsep (doom-modeline-vspc))
                 (sep (and (or evil ow god ryo xf boon meow) (doom-modeline-spc))))
            (concat sep
                    (and evil (concat evil (and (or ow god ryo xf boon meow) vsep)))
                    (and ow (concat ow (and (or god ryo xf boon meow) vsep)))
                    (and god (concat god (and (or ryo xf boon meow) vsep)))
                    (and ryo (concat ryo (and (or xf boon meow) vsep)))
                    (and xf (concat xf (and (or boon meow) vsep)))
                    (and boon (concat boon (and meow vsep)))
                    meow
                    sep))))

      ;; Modeline color scheme "Deep Sea": near-black bg, aqua-blue file
      ;; name + project pill, muted path.  Re-applied after any theme
      ;; change so `load-theme' can't clobber it.
      (defun mr-x/apply-modeline-scheme (&rest _)
        "Recolor the modeline to the Deep Sea gruvbox scheme."
        (set-face-attribute 'mode-line-active nil :background "#1d2021")
        (set-face-attribute 'mode-line        nil :background "#1d2021")
        (dolist (f '(doom-modeline-buffer-file doom-modeline-buffer-modified mode-line-buffer-id))
          (when (facep f) (set-face-attribute f nil :foreground "#83a598")))
        (when (facep 'doom-modeline-project-dir)
          (set-face-attribute 'doom-modeline-project-dir nil :foreground "#83a598"))
        (when (facep 'doom-modeline-buffer-path)
          (set-face-attribute 'doom-modeline-buffer-path nil :foreground "#a89984")))
      (mr-x/apply-modeline-scheme)
      (add-hook 'enable-theme-functions #'mr-x/apply-modeline-scheme)

      ;; doom-modeline's stock 'main layout
      (doom-modeline-def-modeline 'main
        '(bar workspace-name window-number modals matches
          follow buffer-info remote-host buffer-position word-count parrot
          selection-info syzygy-park)
        '(compilation objed-state misc-info persp-name battery grip irc
          mu4e gnus github debug repl lsp minor-modes input-method
          indent-info buffer-encoding major-mode process vcs check time))

      (doom-modeline-def-modeline 'agent-shell-minimal
        '(bar modals buffer-info syzygy-live syzygy-park agent-shell-refs agent-shell-inbox)
        '())

      (with-eval-after-load 'nerd-icons
        (add-to-list 'nerd-icons-mode-icon-alist
                     '(agent-shell-mode nerd-icons-mdicon "nf-md-robot_happy"
                                        :face nerd-icons-silver :height 1.2)))

      ;; The dark #101112 chat-pane background is NOT set here: it belongs
      ;; to pane membership, not the mode.  major-pane remaps `default' to
      ;; `major-pane-conversation' on register and removes it on
      ;; unregister, so ejected/excluded agent-shell buffers keep the
      ;; frame background.
      (add-hook 'agent-shell-mode-hook
                (lambda ()
                  (doom-modeline-set-modeline 'agent-shell-minimal)))

      ;; Code rendering harmonized with the dark pane: the orange inline
      ;; chips and fenced blocks drop their warm #3c3836 boxes for quiet
      ;; dark panels sitting just above the pane bg.  agent-shell owns
      ;; these faces, so set them once it has loaded.
      (with-eval-after-load 'agent-shell
        ;; :extend nil — inherited :extend t (via org-code) floods the
        ;; wrap gap with chip bg when an inline-code span soft-wraps
        (set-face-attribute 'agent-shell-markdown-inline-code nil
                            :background "#26292b" :extend nil)
        (set-face-attribute 'agent-shell-markdown-source-block nil :background "#1a1d1e")
        (set-face-attribute 'agent-shell-markdown-source-block-language nil :background "#1a1d1e")))


    ;; (set-face-attribute 'default nil :font "JuliaMono" :height 280)

    (defun mr-x/general-setup ()
      (display-line-numbers-mode 1))

    (defun mr-x/new-scratch ()
      "Create a new scratch buffer with a unique name."
      (interactive)
      (let ((n 1)
            bufname)
        (while (progn
                 (setq bufname (format "*scratch<%d>*" n))
                 (get-buffer bufname))
          (setq n (1+ n)))
        (switch-to-buffer (get-buffer-create bufname))
        (org-mode)))

    (defun mr-x/surf-web ()
      "Open DuckDuckGo in the external browser."
      (interactive)
      (browse-url "https://duckduckgo.com"))

    (defun mr-x/surf-web-other-window ()
      "Open Portal with DuckDuckGo in other window."
      (interactive)
      (split-window-right)
      (other-window 1)
      (portal-open-url "https://duckduckgo.com"))

    (defun mr-x/surf-search (query)
      "Prompt for QUERY and search DuckDuckGo in the external browser."
      (interactive "sSearch: ")
      (browse-url
       (concat "https://duckduckgo.com/?q=" (url-hexify-string query))))

    ;; Spotlight-style floating search prompt (SPC s s).
    ;; A focusable posframe you type into: RET searches DDG in
    ;; the external browser (a full URL opens directly), ESC/C-g cancels.
    (defvar mr-x/surf-posframe-buffer " *surf-posframe*"
      "Buffer used for the floating search prompt.")

    (defvar mr-x/surf-posframe--parent nil
      "Frame that was focused before the search posframe opened.")

    (defvar mr-x/surf-posframe-mode-map
      (let ((map (make-sparse-keymap)))
        (define-key map (kbd "RET") #'mr-x/surf-posframe--commit)
        (define-key map (kbd "C-g") #'mr-x/surf-posframe--cancel)
        (define-key map (kbd "<escape>") #'mr-x/surf-posframe--cancel)
        map)
      "Keymap for `mr-x/surf-posframe-mode'.")

    (define-minor-mode mr-x/surf-posframe-mode
      "Minor mode for the floating search prompt buffer."
      :lighter nil
      :keymap mr-x/surf-posframe-mode-map)

    (with-eval-after-load 'evil
      (evil-define-key '(normal insert) mr-x/surf-posframe-mode-map
        (kbd "RET") #'mr-x/surf-posframe--commit
        (kbd "<escape>") #'mr-x/surf-posframe--cancel))

    (defun mr-x/surf-posframe--commit ()
      "Search for the query typed in the posframe, then close it."
      (interactive)
      (let ((query (string-trim (buffer-string))))
        (mr-x/surf-posframe--cancel)
        (unless (string-empty-p query)
          (if (string-match-p "\\`https?://" query)
              (browse-url query)
            (mr-x/surf-search query)))))

    (defun mr-x/surf-posframe--cancel ()
      "Close the search posframe and refocus the original frame."
      (interactive)
      (posframe-hide mr-x/surf-posframe-buffer)
      (when (frame-live-p mr-x/surf-posframe--parent)
        (select-frame-set-input-focus mr-x/surf-posframe--parent)))

    (defun mr-x/surf-posframe ()
      "Open a centered floating prompt; RET searches DDG externally."
      (interactive)
      (setq mr-x/surf-posframe--parent (selected-frame))
      (let ((buf (get-buffer-create mr-x/surf-posframe-buffer)))
        (with-current-buffer buf
          (erase-buffer)
          (remove-overlays)
          (let ((ov (make-overlay (point-min) (point-min))))
            (overlay-put ov 'before-string
                         (if (fboundp 'nerd-icons-mdicon)
                             (concat (nerd-icons-mdicon "nf-md-magnify") "  ")
                           (propertize "❯ " 'face '(:foreground "#fabd2f" :weight bold)))))
          (mr-x/surf-posframe-mode 1)
          (when (fboundp 'evil-insert-state)
            (evil-insert-state)))
        (let ((frame (posframe-show buf
                                    :poshandler #'posframe-poshandler-frame-center
                                    :width 44
                                    :height 1
                                    :left-fringe 16
                                    :right-fringe 16
                                    :internal-border-width 2
                                    :internal-border-color "#fabd2f"
                                    :accept-focus t)))
          (select-frame-set-input-focus frame))))

    (defun mr-x/surf-link-at-point ()
      "Open URL at point in the external browser."
      (interactive)
      (if-let* ((url (thing-at-point 'url)))
          (browse-url url)
        (message "No URL at point")))

    (defun mr-x/surf-url-other-window ()
      "Prompt for URL and open in other window."
      (interactive)
      (require 'portal-web)
      ;; Read before splitting, so cancelling leaves the layout intact.
      (let ((url (portal-web-read-url "Open URL or search: ")))
        (split-window-right)
        (other-window 1)
        (portal-open-url url)))

    (add-hook 'text-mode-hook #'mr-x/general-setup)
    (add-hook 'prog-mode-hook #'mr-x/general-setup)

  

  					  ; opacity - same value for focused and unfocused (consistent transparency)
    ;; Transparency off for now — uncomment to bring it back.
    ;; (set-frame-parameter (selected-frame) 'alpha '(80 80))
    ;; (add-to-list 'default-frame-alist '(alpha-background . 20))

    (defun my/clone-buffer-to-new-frame ()
      "Spawn a new frame showing the current buffer."
      (interactive)
      (let ((buf (current-buffer)))
        (select-frame-set-input-focus (make-frame))
        (switch-to-buffer buf)))
    (global-set-key (kbd "s-M-E") #'my/clone-buffer-to-new-frame)

  					  ; keybindings section
    (global-unset-key (kbd "s-t")) ; Disable macOS font panel (ns-popup-font-panel)

    ;; ── Hyper Emacs layer (Iris v3 draft, from the hotdox v4 d1) ────────
    ;; The keyboard emits real ✦ Hyper; skhd only claims a handful of Hyper
    ;; combos (e/a/f/h/j/k/l/t/space/1-5) for yabai and friends, so every
    ;; other Hyper letter falls straight through to Emacs.  Hyper+B was
    ;; agent-workspace until 2026-10-22; that moved to Meh+B so B could be
    ;; buffers here.  The Iris v3 Emacs layer sends HYPR(<letter>) per key,
    ;; and every letter also works today by holding Hyper on the home row.
    ;; Keep in sync with the layer in macos/keymap-explorer/index.html (pro5).
    ;;
    ;; Hybrid model (2026-10-22): most letters are one direct command; c m v
    ;; w open the matching SPC menu instead, replayed as C-SPC <letter> (the
    ;; leader's global prefix) so which-key shows the same labelled menu in
    ;; every evil state.
    (defun mr-x/hyper-leader-menu (letter)
      "Return a command that opens the SPC LETTER leader menu.
    Replays C-SPC LETTER, the leader's global prefix, so the menu and its
    which-key labels are exactly the ones SPC LETTER shows."
      (let ((keys (listify-key-sequence (kbd (concat "C-SPC " letter)))))
        (lambda ()
          (interactive)
          (setq unread-command-events (append keys unread-command-events)))))
    (global-set-key (kbd "H-i") #'consult-imenu)        ; imenu
    (global-set-key (kbd "H-b") #'consult-buffer)       ; buffers
    (global-set-key (kbd "H-g") #'magit-status)         ; magit
    (global-set-key (kbd "H-s") #'consult-line)         ; search buffer
    (global-set-key (kbd "H-r") #'consult-recent-file)  ; recent files
    (global-set-key (kbd "H-p") #'projectile-find-file) ; project find
    (global-set-key (kbd "H-o") #'ace-window)           ; jump window
    (global-set-key (kbd "H-d") #'dired-jump)           ; dired here
    (global-set-key (kbd "H-q") #'mr-x/quick-ask)       ; ask AI (= SPC q)
    (global-set-key (kbd "H-x") #'execute-extended-command) ; M-x
    (global-set-key (kbd "H-c") (mr-x/hyper-leader-menu "c")) ; Agent Shell menu
    (global-set-key (kbd "H-m") (mr-x/hyper-leader-menu "m")) ; bookmarks menu
    (global-set-key (kbd "H-v") (mr-x/hyper-leader-menu "v")) ; vterm menu
    (global-set-key (kbd "H-w") (mr-x/hyper-leader-menu "w")) ; window menu

    (global-set-key (kbd "C-<escape>") #'universal-argument)
    (global-set-key (kbd "C-c d") 'diff-buffer-with-file)
    (global-set-key (kbd "<escape>") 'keyboard-escape-quit) ; Make ESC quit prompts
    (global-set-key (kbd "C-c l") #'org-store-link) ; Suggested Key-binding from org-manual
    (global-set-key (kbd "C-c a") #'org-agenda) ; Suggested Key-binding from org-manual
    (global-set-key (kbd "C-c c") #'org-capture) ; Suggested Key-binding from org-manual







    (setq inhibit-startup-message t) ; Disable the startup message
    (scroll-bar-mode -1) ; Disable the visible scrollbar
    (tool-bar-mode -1)   ; Disable the toolbar
    (tooltip-mode -1)    ; Disable tooltips
    (menu-bar-mode -1)   ; Disable the menu bar
    (set-fringe-mode 10) ; Give some breathing room

  ;; Disable native fullscreen behavior
  (setq ns-use-native-fullscreen nil)

  ;; Make new frames tile properly instead of floating
  (setq ns-pop-up-frames nil)

  ;; Prevent Emacs from resizing frames
  (setq frame-resize-pixelwise t)

  ;; The first real GUI editor keeps its identity and hosts the AI pane.
  ;; This also repairs existing frames on live load; child/TTY frames never
  ;; claim main, and the pane's home is assigned before its package loads.
  (require 'mr-x-frames)


(use-package websocket
  :ensure t)

(use-package music-assistant
  :ensure nil
  :commands (music-assistant)
  :init
  (require 'savehist)
  (add-to-list 'savehist-additional-variables
               'music-assistant-last-player-id)
  :config
  (when (fboundp 'evil-set-initial-state)
    (evil-set-initial-state 'music-assistant-mode 'motion)))

(defun mr-x/music-remote-call (command)
  "Run COMMAND inside the Music Assistant dashboard buffer.
Starts the dashboard if it is not open yet, without stealing the
current window layout."
  (let ((buffer (get-buffer "*Music Assistant*")))
    (unless buffer
      (save-window-excursion
        (setq buffer (music-assistant))))
    (with-current-buffer buffer
      (funcall command))))


  (use-package perspective
  :ensure t
  :bind
  ("C-x C-i" . persp-ibuffer)
  :custom
  (persp-mode-prefix-key (kbd "C-x M-x"))  ; keep original prefix for compatibility
  :init
  (setq persp-show-modestring nil)
  (persp-mode)
  :config
  ;; Use consult-buffer with perspective filtering + preview
  (defun mr-x/persp-consult-buffer ()
    "Switch buffer restricted to current perspective, with preview."
    (interactive)
    (consult-buffer '(persp-consult-source)))
  (global-set-key (kbd "C-x C-b") #'mr-x/persp-consult-buffer)
  ;; Hide the GLOBAL perspective (used internally by persp-add-buffer-to-frame-global)
  (define-advice persp-names (:filter-return (names) hide-global)
    (cl-remove persp-frame-global-perspective-name names :test #'string=))

  ;; `persp-reactivate-buffers' reorders the buffer list by calling
  ;; `switch-to-buffer' on every buffer in the perspective, trusting the
  ;; following `set-window-configuration' to undo the display.  With
  ;; `switch-to-buffer-obey-display-actions' those calls become real
  ;; display-buffer calls: popup buffers pop, and minibuffer buffers
  ;; (which perspective's set-window-buffer advice adds to the persp)
  ;; get split into whichever frame display-buffer picks -- on frame
  ;; delete that was the MAIN frame, which came back with a giant
  ;; " *Minibuf-1*" window and a *Messages* popup.  Restore the plain
  ;; set-window-buffer semantics perspective was written against.
  (define-advice persp-reactivate-buffers (:around (fn buffers) plain-switch)
    (let ((switch-to-buffer-obey-display-actions nil))
      (funcall fn buffers)))

  ;; ── Sketchybar perspective integration ─────────────────────
  (defvar mr-x/sketchybar-persp--timer nil
    "Debounce timer for sketchybar perspective updates.")

  (defun mr-x/sketchybar--root-frame (&optional frame)
    "FRAME's top-level ancestor.
Child frames (corfu, posframe, the comment box) carry no perspective of
their own; the perspective shown belongs to the frame they sit on."
    (let ((f (or frame (selected-frame))))
      (while (frame-parameter f 'parent-frame)
        (setq f (frame-parameter f 'parent-frame)))
      f))

  (defun mr-x/sketchybar-update-persp--do ()
    "Actually push perspective state to sketchybar (called by debounce timer)."
    (setq mr-x/sketchybar-persp--timer nil)
    (let ((frame (mr-x/sketchybar--root-frame)))
      (when (and (bound-and-true-p persp-mode)
                 (not (string-match-p "SCRATCHPAD"
                                      (or (frame-parameter frame 'title) ""))))
        (let* ((active (with-selected-frame frame (persp-current-name)))
               (all-names (delq nil (with-selected-frame frame (persp-names))))
               (all-str (mapconcat #'identity all-names ","))
               (frame-title (or (frame-parameter frame 'title) "")))
          ;; The debounce timer fires with whatever frame is selected then.
          ;; A frame without a perspective (a child frame, a frame still
          ;; being born) has nothing to report; `shell-quote-argument' on
          ;; nil was the "Error running timer ... (wrong-type-argument
          ;; arrayp nil)" in the daemon log.
          (when active
            (start-process "sketchybar-persp" nil "bash" "-c"
                           (format "sketchybar --trigger emacs_persp_update EMACS_PERSP_NAME=%s EMACS_PERSP_ALL=%s EMACS_PERSP_FRAME_TITLE=%s"
                                   (shell-quote-argument active)
                                   (shell-quote-argument all-str)
                                   (shell-quote-argument frame-title))))))))

  (defun mr-x/sketchybar-update-persp (&rest _)
    "Push current perspective name to sketchybar (debounced 0.15s)."
    (when mr-x/sketchybar-persp--timer
      (cancel-timer mr-x/sketchybar-persp--timer))
    (setq mr-x/sketchybar-persp--timer
          (run-at-time 0.15 nil #'mr-x/sketchybar-update-persp--do)))

  (defun mr-x/sketchybar-persp-name-for-title (title)
    "Return the perspective name for the Emacs frame matching TITLE.
Called by sketchybar plugin via emacsclient --eval as fallback."
    (let ((result "main"))
      (dolist (frame (frame-list))
        (when (string= (frame-parameter frame 'title) title)
          (setq result (with-selected-frame frame (persp-current-name)))))
      result))

  (defun mr-x/sketchybar-hide-persp ()
    "Hide all emacs_persp items in sketchybar."
    (start-process "sketchybar-persp-hide" nil "bash" "-c"
                   "for i in {1..10}; do sketchybar --set emacs_persp.$i drawing=off 2>/dev/null; done"))

  (add-hook 'persp-switch-hook #'mr-x/sketchybar-update-persp)
  (add-hook 'persp-activated-hook #'mr-x/sketchybar-update-persp)

  (add-function :after after-focus-change-function
                (lambda ()
                  (when (frame-focus-state)
                    (mr-x/sketchybar-update-persp))))

  (add-hook 'delete-frame-functions
            (lambda (_frame)
              (run-at-time 0.5 nil #'mr-x/sketchybar-update-persp)))

  (add-hook 'kill-emacs-hook #'mr-x/sketchybar-hide-persp))

  ;; ── Sketchybar org-clock integration ──────────────────────
  (defvar mr-x/sketchybar-clock--timer nil
    "Debounce timer for sketchybar clock updates.")

  (defvar mr-x/sketchybar-clock--tick-timer nil
    "Repeating timer to update elapsed time while clocked in.")

  (defun mr-x/sketchybar-update-clock--do ()
    "Push org-clock state to sketchybar."
    (setq mr-x/sketchybar-clock--timer nil)
    (if (and (fboundp 'org-clocking-p) (org-clocking-p))
        (let* ((task (substring-no-properties org-clock-heading))
               (elapsed (org-duration-from-minutes (org-clock-get-clocked-time))))
          (start-process "sketchybar-clock" nil "bash" "-c"
                         (format "sketchybar --trigger emacs_clock_update EMACS_CLOCK_TASK=%s EMACS_CLOCK_TIME=%s"
                                 (shell-quote-argument task)
                                 (shell-quote-argument elapsed))))
      (start-process "sketchybar-clock" nil "bash" "-c"
                     "sketchybar --trigger emacs_clock_update EMACS_CLOCK_TASK=__NONE__")))

  (defun mr-x/sketchybar-update-clock (&rest _)
    "Push org-clock state to sketchybar (debounced 0.15s)."
    (when mr-x/sketchybar-clock--timer
      (cancel-timer mr-x/sketchybar-clock--timer))
    (setq mr-x/sketchybar-clock--timer
          (run-at-time 0.15 nil #'mr-x/sketchybar-update-clock--do)))

  (defun mr-x/sketchybar-clock-start-tick ()
    "Start a 60s repeating timer to update elapsed time in sketchybar."
    (mr-x/sketchybar-clock-stop-tick)
    (setq mr-x/sketchybar-clock--tick-timer
          (run-at-time 60 60 #'mr-x/sketchybar-update-clock))
    (mr-x/sketchybar-update-clock))

  (defun mr-x/sketchybar-clock-stop-tick ()
    "Stop the repeating clock timer and hide the item."
    (when mr-x/sketchybar-clock--tick-timer
      (cancel-timer mr-x/sketchybar-clock--tick-timer)
      (setq mr-x/sketchybar-clock--tick-timer nil))
    (mr-x/sketchybar-update-clock))

  (add-hook 'org-clock-in-hook #'mr-x/sketchybar-clock-start-tick)
  (add-hook 'org-clock-out-hook #'mr-x/sketchybar-clock-stop-tick)
  (add-hook 'org-clock-cancel-hook #'mr-x/sketchybar-clock-stop-tick)
  (add-hook 'kill-emacs-hook
            (lambda ()
              (when mr-x/sketchybar-clock--tick-timer
                (cancel-timer mr-x/sketchybar-clock--tick-timer))
              (start-process "sketchybar-clock-hide" nil "bash" "-c"
                             "sketchybar --trigger emacs_clock_update EMACS_CLOCK_TASK=__NONE__")))

  ;; Global scratch buffer — shared across all perspectives
  (setq mr-x/global-scratch-header
    "# and I've been global, so there's nothing foreign\n\n")

  (defun mr-x/global-scratch ()
    "Switch to a global scratch buffer shared across all perspectives."
    (interactive)
    (let ((buf (get-buffer-create "*global-scratch*")))
      (with-current-buffer buf
        (unless (derived-mode-p 'org-mode)
          (org-mode)
          (insert mr-x/global-scratch-header)
          (goto-char (point-max))))
      (persp-add-buffer-to-frame-global buf)
      (switch-to-buffer buf)))



  (defun mr-x/buffer-pane-prefix (name)
    "Candidate prefix marking pane membership for buffer NAME.
=▰= in the pane rotation, =⏏= agent buffer ejected/excluded,
padding otherwise."
    (let ((buf (get-buffer name)))
      (cond
       ((not (and buf
                  (fboundp 'major-pane--conversation-p)
                  (boundp 'major-pane-modes)
                  (apply #'provided-mode-derived-p
                         (buffer-local-value 'major-mode buf)
                         major-pane-modes)))
        "  ")
       ((major-pane--conversation-p buf)
        (propertize "▰ " 'face 'success))
       (t (propertize "⏏ " 'face 'shadow)))))

  (defun mr-x/buffer-pane--bufname (cand)
    "Resolve candidate CAND to a buffer name.
Unwraps consult's `multi-category' text property (consult-buffer
candidates carry (buffer . NAME) there); non-buffer multi candidates
resolve to nil."
    (if-let* ((multi (get-text-property 0 'multi-category cand)))
        (and (eq (car multi) 'buffer) (cdr multi))
      cand))

  (defun mr-x/buffer-pane-affixation (cands annotator)
    "Affixation for buffer candidates CANDS: pane marker prefix.
Suffix comes from ANNOTATOR (marginalia's annotation-function) so the
usual right-side annotations survive."
    (mapcar (lambda (cand)
              (list cand
                    (let ((name (mr-x/buffer-pane--bufname cand)))
                      (if name (mr-x/buffer-pane-prefix name) "  "))
                    (or (and annotator (funcall annotator cand)) "")))
            cands))

  (defun mr-x/buffer-pane--metadata-get (orig metadata prop &rest args)
    "Inject pane-marker affixation for buffer completion.
Covers the plain =buffer= category and consult-buffer's
=multi-category= wrapping."
    (if (and (eq prop 'affixation-function)
             (memq (completion-metadata-get metadata 'category)
                   '(buffer multi-category)))
        (let ((annotator (apply orig metadata 'annotation-function args)))
          (lambda (cands) (mr-x/buffer-pane-affixation cands annotator)))
      (apply orig metadata prop args)))

  (advice-add #'completion-metadata-get :around #'mr-x/buffer-pane--metadata-get)



  (defun mr-x/org-mode-visual-fill ()
    (setq visual-fill-column-width 100
	  visual-fill-column-center-text t)
    (visual-fill-column-mode 1))

  (use-package visual-fill-column
    :ensure t
    :config
    (add-hook 'org-mode-hook #'mr-x/org-mode-visual-fill))

  ;; Progressive ESC — peels back UI state layer by layer instead of hard quit
  ;; Inspired by Gleek's escape-quit (https://github.com/Gleek/.emacs)
  (defvar mr-x/escape-hook nil
    "Hook run by `mr-x/escape-quit'. If any function returns non-nil, stop there.")

  (defun mr-x/minibuffer-suspended-p ()
    "Non-nil when the active minibuffer is a picker parked by `vertico-suspend'."
    (when-let ((win (active-minibuffer-window)))
      (and (boundp 'vertico-suspend--ov)
           (buffer-local-value 'vertico-suspend--ov (window-buffer win)))))

  (defun mr-x/escape-quit (&optional interactive)
    "Layered escape: minibuffer > region > escape-hook > keyboard-quit."
    (interactive (list 'interactive))
    (cond
     ;; 1. Quit minibuffer if active -- unless it is a picker parked by
     ;;    `vertico-suspend' (agent-recall opens transcripts that way):
     ;;    its recursive edit is alive but hidden, and aborting it from
     ;;    the transcript would close the transcript and yank focus back
     ;;    to the picker's origin window.
     ((and (minibuffer-window-active-p (minibuffer-window))
           (not (mr-x/minibuffer-suspended-p)))
      (when interactive (setq this-command 'abort-recursive-edit))
      (abort-recursive-edit))
     ;; 2. Deactivate active region/selection
     ((region-active-p)
      (let (select-active-regions) (deactivate-mark)) t)
     ;; 3. Let hooked packages (which-key, popups, etc.) handle it
     ((run-hook-with-args-until-success 'mr-x/escape-hook))
     ;; 4. Don't interrupt macros
     ((or defining-kbd-macro executing-kbd-macro) nil)
     ;; 5. Fall back to regular keyboard-quit
     ((unwind-protect (keyboard-quit)
        (when interactive (setq this-command 'keyboard-quit))))))

  (global-set-key [remap keyboard-quit] #'mr-x/escape-quit)
  (global-set-key (kbd "<escape>") #'mr-x/escape-quit)

  ;; Point Stack — cursor breadcrumbs for navigation jumps
  ;; Keep manual bookmarks; bracket navigation uses the global jump history below.
  ;; Vendored from https://github.com/Gleek/.emacs/blob/master/packages/point-stack.el
  (use-package point-stack
    :ensure nil
    :commands (point-stack-pop point-stack-forward-stack-pop)
    :bind (("s-\\" . point-stack-push))
    :config
    (point-stack-setup-advices))


  ;; Ultra-scroll — smooth pixel scrolling for trackpad/wheel
  (use-package ultra-scroll
    :ensure (:host github :repo "jdtsmith/ultra-scroll")
    :bind (("C-<wheel-down>" . nil)
           ("C-<wheel-up>" . nil)
           ("C-M-<wheel-down>" . nil)
           ("C-M-<wheel-up>" . nil))
    :init
    (setq scroll-conservatively 99
          scroll-margin 0)
    :config
    (ultra-scroll-mode 1))

  ;; Rotate windows — cycle buffer contents across panes
  ;; From Gleek's core-window.el
  (defun mr-x/rotate-windows (arg)
    "Rotate buffer contents across windows. Prefix arg reverses direction."
    (interactive "P")
    (if (not (> (count-windows) 1))
        (message "You can't rotate a single window!")
      (let* ((rotate-times (prefix-numeric-value arg))
             (direction (if (or (< rotate-times 0) (equal arg '(4)))
                            'reverse 'identity)))
        (dotimes (_ (abs rotate-times))
          (dotimes (i (- (count-windows) 1))
            (let* ((w1 (elt (funcall direction (window-list)) i))
                   (w2 (elt (funcall direction (window-list)) (+ i 1)))
                   (b1 (window-buffer w1))
                   (b2 (window-buffer w2))
                   (s1 (window-start w1))
                   (s2 (window-start w2))
                   (p1 (window-point w1))
                   (p2 (window-point w2)))
              (set-window-buffer-start-and-point w1 b2 s2 p2)
              (set-window-buffer-start-and-point w2 b1 s1 p1)))))))

  ;; Toggle window fullscreen — maximize current window or restore layout
(defvar mr-x/window-fullscreen-config nil
  "Saved window config for fullscreen toggle.")

(defun mr-x/toggle-window-fullscreen ()
  "Toggle between single-window fullscreen and previous layout."
  (interactive)
  (if (and mr-x/window-fullscreen-config (= (count-windows) 1))
      (set-window-configuration mr-x/window-fullscreen-config)
    (setq mr-x/window-fullscreen-config (current-window-configuration))
    (delete-other-windows)))

;; Keyfreq — track command usage frequency
  (use-package keyfreq
    :ensure t
    :defer 2
    :config
    (keyfreq-mode 1)
    (keyfreq-autosave-mode 1)
    (setq keyfreq-excluded-commands
          '(self-insert-command
            org-self-insert-command
            next-line
            previous-line
            mwheel-scroll))
    ;; Same data, readable: sections with bars, typing and scrolling folded.
    (autoload 'mr-x/command-stats "mr-x-command-stats" nil t)
    (advice-add 'keyfreq-show :override #'mr-x/command-stats))

  ;; ESUP — Emacs Start Up Profiler
  (use-package esup
    :ensure t
    :defer t)

  ;; Visual bell — flash an eye icon via Hammerspoon (native macOS transparency)
  (defun mr-x/visual-bell ()
    "Flash an eye icon via Hammerspoon's hs.canvas overlay.
Guarded by a `pgrep' check: the hs CLI pops a blocking \"Hammerspoon is
not running — Launch?\" dialog whenever it can't reach Hammerspoon (e.g.
the login race before Hammerspoon has started), and the bell fires
constantly, so only invoke it when Hammerspoon is actually running."
    (start-process "bell-icon" nil "sh" "-c"
                   "pgrep -xq Hammerspoon && exec hs -c 'showBellIcon()'"))

  (setq ring-bell-function #'mr-x/visual-bell)
  (fset 'yes-or-no-p 'y-or-n-p)

  ;; Auto-revert mode to automatically refresh buffers when files change on disk
  (global-auto-revert-mode 1)
  (setq global-auto-revert-non-file-buffers t)

  ;; Electric pair: typing ( inserts () with point inside; typing ) steps over
  ;; the auto-inserted one instead of doubling.  Also handles [] {} "" ``.
  (electric-pair-mode 1)

  ;; Keep background notifications out of active prompts (including the
  ;; bookmark popup), without suppressing ordinary idle echo-area messages.
  ;; Messages still go to *Messages* while a prompt is active.
  (require 'minibuffer-message-guard)

  (use-package highlight
    :ensure t)

  ;; Never display acp stderr buffers in a window
  (add-to-list 'display-buffer-alist
               '("\\`acp-client-stderr"
                 (display-buffer-no-window)
                 (allow-no-window . t)))

  ;; Claude Code 2.1.285 forwards plugin `$.ui.log'/`$.ui.status' output
  ;; (jev-model-router) as system ui_log/ui_status messages.
  ;; claude-agent-acp does not know those subtypes and logs each one to
  ;; stderr as "Unexpected case: {...}", which agent-shell renders as a
  ;; Notices block every turn.  claude-agent-acp also prints its own
  ;; idle-compaction bookkeeping ("[idle-compaction] skip: disabled by
  ;; idleCompaction setting", "armed deadline=...", "disarmed") to stderr
  ;; after every idle turn.  Drop just those lines before any error
  ;; handler sees them; every other stderr line passes through.
  (defconst mr-x/acp-ui-log-noise-regexp
    "^\\(?:Unexpected case: {\"type\":\"system\",\"subtype\":\"ui_\\(?:log\\|status\\)\"\\|\\[idle-compaction\\] \\).*\n?"
    "Stderr lines from claude-agent-acp that are diagnostics, not errors.")

  (defun mr-x/acp-drop-ui-log-noise (args)
    "Wrap the :on-error handler in ARGS to drop plugin UI-log stderr lines."
    (let ((on-error (plist-get args :on-error)))
      (if (not on-error)
          args
        (plist-put (copy-sequence args) :on-error
                   (lambda (err)
                     (let ((msg (map-elt err 'message)))
                       (if (not (stringp msg))
                           (funcall on-error err)
                         (let ((kept (replace-regexp-in-string
                                      mr-x/acp-ui-log-noise-regexp "" msg)))
                           (cond ((string= kept msg) (funcall on-error err))
                                 ((string-blank-p kept) nil)
                                 (t (funcall on-error
                                             (cons (cons 'message kept)
                                                   (assq-delete-all
                                                    'message (copy-alist err))))))))))))))

  (advice-add 'acp-subscribe-to-errors :filter-args #'mr-x/acp-drop-ui-log-noise)

  ;; Agent-shell conversations always land in the major-pane, no matter
  ;; which code path displays them (agent-shell itself, agent-recall
  ;; resume, anything calling display-buffer/pop-to-buffer).  The action
  ;; fn reuses the pane window when visible, creates it otherwise, and
  ;; keeps major-pane state (chrome, s-i toggle) in sync.  It is
  ;; autoloaded from major-pane's :init, so this entry is safe even
  ;; before major-pane loads.
  (defun mr-x/agent-pane-buffer-p (buffer-name _action)
    "display-buffer-alist condition matching agent conversation buffers.
Real membership: any `major-pane-modes' (derived included) buffer —
covers every agent type (Claude, Goose, ...).  The \"Agent @ \" name
match is a mode-free fallback.  Deliberately package-free: this runs
inside display-buffer before major-pane may be loaded."
    (let ((buf (get-buffer buffer-name)))
      (and buf
           (or (apply #'provided-mode-derived-p
                      (buffer-local-value 'major-mode buf)
                      (if (boundp 'major-pane-modes)
                          major-pane-modes
                        '(agent-shell-mode)))
               (string-match-p "Agent @ " buffer-name)))))

  (add-to-list 'display-buffer-alist
               '(mr-x/agent-pane-buffer-p (major-pane-display-buffer-action)))

  ;; The pane window is soft-dedicated: display-buffer/pop-to-buffer
  ;; won't hijack it for random buffers (help, grep, magit, ...).
  ;; 'prompt keeps a deliberate escape hatch for STRONG dedication paths.
  (setq switch-to-buffer-in-dedicated-window 'prompt)

  ;; ...and this flag extends that protection to the ENTIRE
  ;; switch-to-buffer family (SPC b b, consult-buffer, find-file, file
  ;; links, everything) in one shot: switching routes through the
  ;; display-buffer machinery, whose same-window action declines
  ;; dedicated windows — so from the pane, buffers open in the main
  ;; area with focus following.  In normal (undedicated) windows the
  ;; behavior is unchanged.  Deliberate pane takeover: SPC & b
  ;; (major-pane-capture-buffer).
  (setq switch-to-buffer-obey-display-actions t)

  ;; Killing or burying a buffer must never hand a main window a pane
  ;; conversation.  `switch-to-prev-buffer' (used by kill-buffer,
  ;; bury-buffer and quit-window to pick the replacement) walks the
  ;; window's history, and the conversation is usually in it, so the
  ;; same buffer ended up on screen twice.  Skip two kinds of buffer:
  ;; anything already visible on some frame, and -- for every window
  ;; but the pane itself -- any pane conversation, on screen or not.
  ;; A FUNCTION value matters here: the symbol values (`this',
  ;; `visible') fall back to the first skipped buffer when nothing else
  ;; is left, which is exactly the duplicate we are avoiding.
  (defun mr-x/prev-buffer-skip-p (window buffer _bury-or-kill)
    "Non-nil when BUFFER must not replace what WINDOW shows.
Rejects buffers visible on any frame and, unless WINDOW is the
major-pane, every pane conversation whether displayed or not."
    (or (get-buffer-window buffer 'visible)
        (and (not (window-parameter window 'major-pane))
             (if (fboundp 'major-pane--conversation-p)
                 (major-pane--conversation-p buffer)
               (mr-x/agent-pane-buffer-p (buffer-name buffer) nil)))))

  (setq switch-to-prev-buffer-skip #'mr-x/prev-buffer-skip-p)

  ;; The function form has a hole: when every candidate is skipped,
  ;; `switch-to-prev-buffer' still returns non-nil (its NEW-BUFFER
  ;; variable holds the last rejected candidate), so
  ;; `replace-buffer-in-windows' believes the window was handled and
  ;; leaves the dying buffer in it.  kill-buffer's C safety net then
  ;; shows whatever buffer comes first, visible or not.  Catch that
  ;; case before the C code does: collapse the split when the window is
  ;; not the last one on its frame, otherwise show a scratch buffer
  ;; that is not already on screen.
  (defun mr-x/hidden-scratch-buffer ()
    "Return `*scratch*', or a fresh scratch buffer if that one is on screen.
Checks every frame, since the caller may be acting on a frame that is
not visible yet."
    (let ((scratch (get-scratch-buffer-create)))
      (if (get-buffer-window scratch t)
          (with-current-buffer (generate-new-buffer "*scratch*")
            (funcall initial-major-mode)
            (current-buffer))
        scratch)))

  (defun mr-x/replace-buffer-in-windows-no-duplicates (&optional buffer-or-name)
    "After `replace-buffer-in-windows', fix windows still on BUFFER-OR-NAME."
    (let ((buffer (window-normalize-buffer buffer-or-name)))
      (dolist (window (get-buffer-window-list buffer 'nomini t))
        (if (eq (window-deletable-p window) t)
            (delete-window window)
          (set-window-dedicated-p window nil)
          (set-window-buffer window (mr-x/hidden-scratch-buffer))))))

  (advice-add 'replace-buffer-in-windows :after
              #'mr-x/replace-buffer-in-windows-no-duplicates)

  ;; File links and ordinary buffer navigation from the pane reuse the
  ;; work area, or create it beside a full-frame conversation.  Specific
  ;; popup/conversation rules retain priority over this fallback.
  (autoload 'major-pane-work-buffer-p "major-pane")
  (autoload 'major-pane-display-work-buffer-action "major-pane")
  (add-to-list 'display-buffer-alist
               '(major-pane-work-buffer-p
                 (major-pane-display-work-buffer-action)) t)

  ;; Fallback for code that reads this variable directly; the
  ;; display-buffer-alist entry above takes precedence when it matches.
  (setq agent-shell-display-action
        '((display-buffer-in-direction)
          (direction . left)
          (window-width . 0.30)))

  ;; Popper for popup buffer management
  (use-package popper
    :ensure t
    :demand t  ;; Load at startup so popup rules are active immediately
    :bind (("C-`"     . popper-toggle)
           ("C-M-`"   . popper-toggle-type))
    :init
    ;; Group popups by perspective
    (setq popper-group-function #'popper-group-by-perspective)
    (setq popper-reference-buffers
          '("\\*Messages\\*"
            "\\*Warnings\\*"
            "\\*Compile-Log\\*"
            "\\*Backtrace\\*"
            "\\*evil-registers\\*"
            "\\*Apropos\\*"
            "\\*scratch\\*"
            "\\*Help\\*"
            "\\*helpful.*\\*"
            "\\*vterm.*\\*"
            "\\*compilation\\*"
            help-mode
            helpful-mode
            compilation-mode
            vterm-mode
            "\\*xref\\*"
            xref--xref-buffer-mode
            ;; ERT test results
            "\\*ert\\*"
            ert-results-mode
            ;; (Mdox reader buffers are NOT popper's: they live in a right
            ;; side window owned by `mr-x/mdox--display'.)
            ;; Agent shell manager
            "\\*Agent-Shell Buffers\\*"
            agent-shell-manager-mode
            ;; Parked questions list (SPC c u l)
            syzygy-park-list-mode
            "\\*Async Shell Command\\*"
            ;; DevDocs (devdocs-mode is the stock page; mr-x/docs-mode the digest)
            devdocs-mode
            mr-x/docs-mode))
    :config
    ;; Placement lives in `display-buffer-alist' (rule below); popper only
    ;; TRACKS popups: toggle, cycle, echo, perspective grouping.  Callers
    ;; that need an exception use `display-buffer-overriding-action' (which
    ;; outranks the alist by design), plus buffer-local `popper-popup-status'
    ;; 'raised to opt a buffer out of popup-hood for good.
    (setq popper-display-control nil)
    ;; Use Cmd+Ctrl+N for dispatch keys (macOS intercepts M-N)
    (setq popper-echo-dispatch-keys '("s-C-1" "s-C-2" "s-C-3" "s-C-4" "s-C-5"
                                       "s-C-6" "s-C-7" "s-C-8" "s-C-9" "s-C-0"))
    (popper-mode +1)
    (popper-echo-mode +1)

    (defun mr-x/popup-buffer-p (buffer-or-name &optional _action)
      "display-buffer-alist condition: BUFFER-OR-NAME belongs in the popup.
Same membership popper used when it controlled display: an already
tracked popup stays one, 'raised opts out, and fresh buffers match
`popper-reference-buffers' by name/mode."
      (let ((buf (get-buffer buffer-or-name)))
        (and buf
             (with-current-buffer buf
               (or (memq popper-popup-status '(popup user-popup))
                   (unless (eq popper-popup-status 'raised)
                     (popper-popup-p buf)))))))

    (defun mr-x/popup-window-height (win)
      "Size popup WIN: ~40% of the frame for the agent-shell manager and
DevDocs, fit-to-content within 1/6..1/3 of the frame for the rest.
NOTE: `window-height' functions must resize the window themselves —
returning a number is a silent no-op."
      (let* ((buf (window-buffer win))
             (fixed (when (or (string-match-p "\\*Agent-Shell Buffers\\*"
                                              (buffer-name buf))
                              (memq (buffer-local-value 'major-mode buf)
                                    '(devdocs-mode mr-x/docs-mode)))
                      (floor (frame-height) 2.5))))
        (fit-window-to-buffer win
                              (or fixed (floor (frame-height) 3))
                              (or fixed (floor (frame-height) 6)))))

    (defun mr-x/display-popup (buffer alist)
      "Display popup BUFFER using ALIST without replacing review chrome.
When the review footer is visible, use a normal window below the whole
diff area.  Reuse that window for subsequent popups; quitting it restores
the diff's height.  Other frames keep their usual bottom side window."
      (if (get-buffer-window "*review hints*" (selected-frame))
          (let* ((popup (seq-find
                         (lambda (win) (window-parameter win 'diff-haven-popup))
                         (window-list nil 'no-minibuffer)))
                 (action (cons '(inhibit-same-window . nil) alist))
                 (window
                  (or (and popup
                           (display-buffer-use-some-window
                            buffer (cons (cons 'some-window
                                               (lambda (_buffer _alist) popup))
                                         action)))
                      (display-buffer-in-direction
                       buffer (append '((direction . bottom)) action)))))
            (when window
              (set-window-parameter window 'diff-haven-popup t)
              ;; Quit removes the pane even after cycling through popups.
              (set-window-dedicated-p window 'soft))
            window)
        (display-buffer-in-side-window buffer alist)))

    ;; THE popup placement rule: bottom window, selected on display
    ;; (parity with the old popper-select-popup-at-bottom).
    (add-to-list 'display-buffer-alist
                 '(mr-x/popup-buffer-p
                   (mr-x/display-popup)
                   (side . bottom)
                   (slot . 0)
                   (window-height . mr-x/popup-window-height)
                   (body-function . select-window))))


(setq initial-major-mode 'org-mode)
(setq initial-scratch-message "\
# Clear your mind young one.")



  (defvar-local mr-x/fetch--logo nil
    "Raw ANSI logo lines for the current *fetch* buffer.")
  (defvar-local mr-x/fetch--info nil
    "Raw ANSI info lines for the current *fetch* buffer.")
  (defvar-local mr-x/fetch--mode nil
    "Current splash layout: `wide', `stack' or `logo'.")
  (defvar-local mr-x/fetch--extra nil
    "Extra propertized text appended below the splash (crash notice etc.).
The splash erases and re-renders itself on window changes, so anything
that should persist under it must live here, not be inserted once.")

  (defconst mr-x/fetch--gap 3
    "Columns between logo and info in the wide layout.")

  (defun mr-x/fetch--run (&rest args)
    "Run fastfetch with ARGS, returning raw (ANSI-coded) output."
    (with-temp-buffer
      (apply #'call-process "fastfetch" nil t nil "--pipe" "false" args)
      (buffer-string)))

  (defun mr-x/fetch--visible-width (s)
    "Display width of S with ANSI escape codes ignored."
    (string-width (ansi-color-filter-apply s)))

  (defun mr-x/fetch--block-width (lines)
    "Widest visible line in LINES."
    (apply #'max (mapcar #'mr-x/fetch--visible-width lines)))

  (defun mr-x/fetch--parts ()
    "Run fastfetch twice and store raw logo/info lines buffer-locally.
fastfetch does its side-by-side layout with cursor-movement escapes,
which ansi-color strips rather than interprets — fetching the parts
separately lets us do the column math (and responsive layouts) here."
    (let ((trim "\\(?:\e\\[[0-9;]*m\\|[ \t\n]\\)+\\'"))
      (setq mr-x/fetch--logo
            (split-string
             (replace-regexp-in-string
              trim "" (replace-regexp-in-string
                       "\e\\[[0-9;]*[ABCDG]" ""
                       (mr-x/fetch--run "--structure" "break")))
             "\n"))
      (setq mr-x/fetch--info
            (split-string
             (replace-regexp-in-string
              trim "" (mr-x/fetch--run
                       ;; fastfetch 2.x removed CLI module options
                       ;; (--custom-format), so the module list lives in JSON.
                       "-c" (expand-file-name "fetch-info.jsonc"
                                              user-emacs-directory)))
             "\n"))))

  (defun mr-x/fetch--compose-wide ()
    "Logo and info side by side as one raw ANSI string.
The logo's SGR color state spans lines, so carry it across the
interleaved info text and reset at each line end."
    (let ((logo-width (mr-x/fetch--block-width mr-x/fetch--logo))
          (state "")
          out)
      (dotimes (i (max (length mr-x/fetch--logo) (length mr-x/fetch--info)))
        (let ((ll (or (nth i mr-x/fetch--logo) ""))
              (il (or (nth i mr-x/fetch--info) ""))
              (pos 0))
          (push (if (string-empty-p il)
                    (concat state ll "\e[0m")
                  (concat state ll "\e[0m"
                          (make-string (+ (- logo-width
                                             (mr-x/fetch--visible-width ll))
                                          mr-x/fetch--gap)
                                       ?\s)
                          il))
                out)
          ;; Update carried SGR state from this logo line.
          (while (string-match "\e\\[\\([0-9;]*\\)m" ll pos)
            (setq pos (match-end 0))
            (if (member (match-string 1 ll) '("" "0"))
                (setq state "")
              (setq state (concat state (match-string 0 ll)))))))
      (concat (mapconcat #'identity (nreverse out) "\n") "\n")))

  (defun mr-x/fetch--compose-stack (with-info)
    "Logo with the info block below it (when WITH-INFO non-nil).
Each block is centered within the combined width."
    (let* ((lw (mr-x/fetch--block-width mr-x/fetch--logo))
           (iw (if with-info (mr-x/fetch--block-width mr-x/fetch--info) 0))
           (bw (max lw iw))
           (lpad (make-string (/ (- bw lw) 2) ?\s))
           (ipad (make-string (/ (- bw iw) 2) ?\s)))
      (concat (mapconcat (lambda (l) (concat lpad l))
                         mr-x/fetch--logo "\n")
              "\e[0m\n"
              (when with-info
                (concat "\n"
                        (mapconcat (lambda (l) (concat ipad l))
                                   mr-x/fetch--info "\n")
                        "\n")))))

  (defun mr-x/fetch--desired-mode (win)
    "Layout that fits WIN: side-by-side, stacked, or logo-only.
The apple never goes — logo-only is the floor even when it clips."
    (cond ((>= (window-body-width win)
               (+ (mr-x/fetch--block-width mr-x/fetch--logo)
                  mr-x/fetch--gap
                  (mr-x/fetch--block-width mr-x/fetch--info)))
           'wide)
          ((>= (window-body-height win)
               (+ (length mr-x/fetch--logo) 1 (length mr-x/fetch--info)))
           'stack)
          (t 'logo)))

  (defun mr-x/fetch--render ()
    "Erase and re-insert the splash for the current layout mode."
    (let ((inhibit-read-only t))
      (erase-buffer)
      ;; ansi-color colorizes via overlays here, which erase-buffer
      ;; leaves behind — clear them before re-running.
      (remove-overlays)
      (insert (pcase mr-x/fetch--mode
                ('wide (mr-x/fetch--compose-wide))
                ('stack (mr-x/fetch--compose-stack t))
                (_ (mr-x/fetch--compose-stack nil))))
      (ansi-color-apply-on-region (point-min) (point-max))
      (when mr-x/fetch--extra
        (goto-char (point-max))
        (insert "\n" mr-x/fetch--extra "\n"))
      (goto-char (point-min))))

  (defun mr-x/fetch--center (win)
    "Center the buffer content in WIN.
Horizontal via a buffer-local `line-prefix', vertical via blank
lines above the content."
    (let ((inhibit-read-only t)
          (width 0)
          height)
      (save-excursion
        ;; Strip any previous vertical padding, then measure content.
        (goto-char (point-min))
        (skip-chars-forward "\n")
        (delete-region (point-min) (point))
        (goto-char (point-min))
        (while (not (eobp))
          (end-of-line)
          (setq width (max width (current-column)))
          (forward-line 1))
        (setq height (count-lines (point-min) (point-max)))
        (setq-local line-prefix
                    (make-string
                     (max 0 (/ (- (window-body-width win) width) 2)) ?\s))
        (goto-char (point-min))
        (insert (make-string
                 (max 0 (/ (- (window-body-height win) height) 2)) ?\n)))
      (set-buffer-modified-p nil)))

  (defun mr-x/fetch--layout ()
    "Fit the splash to its window; runs on window-configuration changes.
Wide window → logo and info side by side; too narrow → info drops
below the logo; too short for that stack → info goes entirely and
the apple stands alone (absolute minimum)."
    (when-let ((win (get-buffer-window (current-buffer))))
      (when mr-x/fetch--logo
        (let ((want (mr-x/fetch--desired-mode win)))
          (unless (eq want mr-x/fetch--mode)
            (setq mr-x/fetch--mode want)
            (mr-x/fetch--render))))
      (mr-x/fetch--center win)))

  (defun mr-x/fetch-buffer ()
    "Return a fresh *fetch* buffer with fastfetch system info.
Falls back to a one-liner if fastfetch isn't installed."
    (let ((buf (get-buffer-create "*fetch*")))
      (with-current-buffer buf
        ;; special-mode first — it kills local variables and hooks.
        (special-mode)
        (setq-local truncate-lines t)  ;; never wrap the splash
        (add-hook 'window-configuration-change-hook #'mr-x/fetch--layout nil t)
        ;; Quiet hint when a crash snapshot is waiting to be reviewed.
        (when (and (fboundp 'mr-x/crash-pending-p)
                   (mr-x/crash-pending-p)
                   (null mr-x/fetch--extra))
          (let ((n (mr-x/crash-pending-count)))
            (setq mr-x/fetch--extra
                  (propertize (format "%d crash report%s pending — SPC R to review"
                                      n (if (= n 1) "" "s"))
                              'face 'warning))))
        (if (executable-find "fastfetch")
            (progn
              (require 'ansi-color)
              (mr-x/fetch--parts)
              (setq mr-x/fetch--mode 'wide)
              (mr-x/fetch--render))
          (let ((inhibit-read-only t))
            (erase-buffer)
            (insert (format "%s@%s · Emacs %s\n"
                            (user-login-name) (system-name) emacs-version))
            (when mr-x/fetch--extra
              (insert "\n" mr-x/fetch--extra "\n"))
            (goto-char (point-min)))))
      buf))

  (defun mr-x/fetch ()
    "Pop to a fresh fastfetch splash — the startup screen on demand."
    (interactive)
    (pop-to-buffer-same-window (mr-x/fetch-buffer)))

  ;; Every frame lands on the fetch splash, main and secondary alike.
  ;; Secondary frames used to get *scratch*, but *scratch* is a popper
  ;; popup and `switch-to-buffer-obey-display-actions' routes the
  ;; server's initial switch-to-buffer through display-buffer-alist: the
  ;; scratch landed in a bottom side window and the frame's main window
  ;; kept whatever buffer make-frame inherited from the old selected
  ;; window (the agent pane, typically).  The splash is not a popup, so
  ;; it takes the main window as intended.
  (setq initial-buffer-choice #'mr-x/fetch-buffer)



(use-package evil
  :ensure t
  :demand t
  :init (setq evil-want-integration t)
  (setq evil-want-keybinding nil)
  (setq evil-want-C-u-scroll t)
  (setq evil-want-C-i-jump nil)
  (setq evil-respect-visual-line-mode t)
  (setq evil-undo-system 'undo-redo)
  ;; / and ? stop at the buffer edge instead of wrapping around
  (setq evil-search-wrap nil)
  :config
  (evil-mode 1)
  ;; ESC in normal state → progressive escape instead of evil-force-normal-state
  (define-key evil-normal-state-map [escape] #'mr-x/escape-quit)
  ;; Visual block turns `transient-mark-mode' off as a global default,
  ;; and a mouse selection made meanwhile stores `(only . nil)' in that
  ;; buffer.  Deactivating it leaves a buffer-local nil behind: evil
  ;; keeps highlighting `V' selections, but `use-region-p' says there
  ;; is no region (ref capture refuses, ESC says Quit).  Nothing sets a
  ;; local nil on purpose, so drop it wherever it shows up.
  (defun mr-x/evil-drop-local-nil-transient-mark-mode (&rest _)
    "Kill a buffer-local nil `transient-mark-mode'."
    (when (and (local-variable-p 'transient-mark-mode)
               (null transient-mark-mode))
      (kill-local-variable 'transient-mark-mode)))
  (add-hook 'deactivate-mark-hook #'mr-x/evil-drop-local-nil-transient-mark-mode)
  (add-hook 'evil-visual-state-entry-hook #'mr-x/evil-drop-local-nil-transient-mark-mode)
  ;; Make M-backspace delete word without saving to register (like normal editors)
  (define-key evil-insert-state-map (kbd "M-<backspace>")
    (lambda () (interactive) (delete-region (point) (progn (backward-word) (point))))))




(require 'mr-x-jump-back)
(mr-x-jump-back-mode 1)
(global-set-key (kbd "s-[") #'mr-x/jump-back)
(global-set-key (kbd "s-]") #'mr-x/jump-forward)
(with-eval-after-load 'general
  (general-define-key
   :keymaps 'override
   :states '(normal motion)
   "C-o" #'mr-x/jump-back))



    (use-package general
      :ensure t
      :demand t
      :config
      ;; allow for shorter bindings -- e.g., just using things like nmap alone without general-* prefix
      (general-evil-setup t)

      ;; To automatically prevent Key sequence starts with a non-prefix key errors without the need to
      ;; explicitly unbind non-prefix keys, you can add (general-auto-unbind-keys) to your configuration
      ;; file. This will advise define-key to unbind any bound subsequence of the KEY. Currently, this
      ;; will only have an effect for general.el key definers. The advice can later be removed with
      ;; (general-auto-unbind-keys t).
      (general-auto-unbind-keys))

    (with-eval-after-load 'general
      (general-create-definer mr-x/leader-def
        :states '(normal visual motion emacs insert)
        :keymaps 'override
        :prefix "SPC"
        :global-prefix "C-SPC"))

    (defvar mr-x/link-hint--render-pages nil
      "Non-nil while `mr-x/link-hint-open-link' is opening a link.")

    (defun mr-x/link-hint--web-page-url-p (url)
      "Return non-nil when URL is a web page: HTTP(S), or a local HTML file."
      (string-match-p
       "\\`\\(?:https?://\\|file://[^?#]*\\.x?html?\\(?:[?#]\\|\\'\\)\\)" url))

    (defvar mr-x/link-hint--ask-destination nil
      "Non-nil while `mr-x/link-hint-open-link-with' is opening a link.")

    (defvar mr-x/link-hint-chrome-program
      "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
      "Chrome binary that the link hint commands open pages with.")

    (defun mr-x/link-hint--target-file (target)
      "Return the local file that link TARGET names, or nil.
TARGET is a link's destination as text: a path, or a `file:' link.  One
that carries a line (\"page.html:12\", \"page.html#L12\") or an Org search
returns nil, since no file has that name; it is a source reference."
      (when (stringp target)
        (let ((path (cond ((string-match "\\`file://" target)
                           (url-unhex-string (substring target (match-end 0))))
                          ((string-match "\\`file:" target)
                           (substring target (match-end 0)))
                          (t target))))
          (and (not (string-match-p "\\`[a-z][a-z0-9+.-]*://" path))
               (not (file-remote-p path))
               (file-regular-p (expand-file-name path))
               (expand-file-name path)))))

    (defun mr-x/link-hint--page-file (target)
      "Return the local HTML file that link TARGET names, or nil.
See `mr-x/link-hint--target-file' for what TARGET may be."
      (when-let* ((file (mr-x/link-hint--target-file target)))
        (and (string-match-p "\\.x?html?\\'" file) file)))

    (defun mr-x/link-hint--target (link)
      "Return (TARGET . FILE) for LINK, a link-hint link plist.
TARGET is the destination as text, or nil when the link has none.  FILE
is the local file it names, or nil."
      (let* ((type (plist-get link :type))
             (args (plist-get link :args))
             (parser (get type :parse))
             (window (plist-get link :win))
             ;; `:copy' is the one action every type answers with the
             ;; destination as text.
             (target (ignore-errors
                       (if parser (funcall parser args :copy) args))))
        (cons (and (stringp target) target)
              (with-current-buffer (if (window-live-p window)
                                       (window-buffer window)
                                     (current-buffer))
                (mr-x/link-hint--target-file target)))))

    (defun mr-x/link-hint--open-with (link)
      "Ask where to open LINK, then open it there.
Return nil to let LINK's own opener run, which is how a source reference
such as \"page.html:12\" still jumps to its line in Emacs."
      (pcase-let* ((`(,target . ,file) (mr-x/link-hint--target link))
                   (url (cond (file (browse-url-file-url file))
                              ((and target
                                    (string-match-p "\\`https?://" target))
                               target)))
                   (key (car (read-multiple-choice
                              (format "Open %s in"
                                      (or target "this link"))
                              '((?c "Chrome") (?p "Portal")
                                (?e "Emacs") (?y "copy"))))))
        (pcase key
          ((or ?c ?p)
           (unless url
             (user-error "Not a web page or a file: %s" (or target "link")))
           (if (eq key ?c)
               (let ((browse-url-chrome-program mr-x/link-hint-chrome-program))
                 (browse-url-chrome url))
             (portal-open-url url))
           t)
          (?y
           (unless target (user-error "This link has no address to copy"))
           (kill-new target)
           (message "Copied %s" target)
           t)
          (?e
           (cond (file (find-file file) t)
                 (url (eww-browse-url url) t))))))

    (defun mr-x/link-hint--open-page (action link)
      "Route LINK for the `SPC f' and `SPC F' link hint commands.
`:before-until' advice on `link-hint--action'.  For `SPC F'
\(`mr-x/link-hint--ask-destination') it asks where to open LINK.  For
`SPC f' (`mr-x/link-hint--render-pages') it visits Stage in existing Brave,
opens PRs in Diff Haven, and local HTML pages in the browser."
      (when (eq action :open)
        (cond
         (mr-x/link-hint--ask-destination
          (mr-x/link-hint--open-with link))
         (mr-x/link-hint--render-pages
          (let ((target (car (mr-x/link-hint--target link))))
            (cond
             ((and target (require 'stage-links)
                   (mr-x/stage-link-p target))
              (mr-x/stage-visit target)
              t)
             ((and target (string-match-p "\\`https?://" target)
                   (require 'pr-workflow nil t)
                   (mr-x/pr-review-url-p target))
              (mr-x/pr-review-open target)
              t)
             ((mr-x/link-hint--page-file target)
              (browse-url (browse-url-file-url (mr-x/link-hint--page-file target)))
              t)))))))

    (with-eval-after-load 'link-hint
      (advice-add 'link-hint--action :before-until
                  #'mr-x/link-hint--open-page))

    (defun mr-x/link-hint-open-link ()
      "Select a link: Stage in existing Brave, PRs in Diff Haven, pages in Chrome.
A web page is an HTTP(S) link or a local HTML file, whether the link is a
URL or a path.  Other link types retain their normal handlers.  The system browser handles the surf menu and ordinary web links.  `mr-x/link-hint-open-link-with' asks where to open instead."
      (interactive)
      (let ((avy-single-candidate-jump nil)
            (mr-x/link-hint--render-pages t)
            (browse-url-handlers
             (cons '(mr-x/link-hint--web-page-url-p . browse-url-chrome)
                   browse-url-handlers))
            (browse-url-chrome-program mr-x/link-hint-chrome-program))
        (call-interactively #'link-hint-open-link)))

    (defun mr-x/link-hint-open-link-with ()
      "Select a visible link with an Avy label, then choose where it opens.
Offers Chrome, Portal, Emacs (a page's source, or EWW for a web link) and
copying the address."
      (interactive)
      (let ((avy-single-candidate-jump nil)
            (mr-x/link-hint--ask-destination t))
        (call-interactively #'link-hint-open-link)))

    (with-eval-after-load 'general
      (mr-x/leader-def
        "a" '(:ignore t :wk "agenda")
        "a a" '(org-agenda :wk "dispatcher")
        "a c" '(mr-x/org-agenda-custom :wk "classic")
        "a d" '(mr-x/org-agenda-dashboard :wk "dashboard")
        "a f" '(mr-x/org-agenda-focus :wk "focus")
        "a t" '(arca-task-add :wk "add task")
        "a T" '(arca-task-add-undated :wk "add task (no day)")
        "a F" '(mr-x/org-agenda-focus-no-habits :wk "focus (no habits)")
        "a v" '(mr-x/org-agenda-full :wk "full view")
        "." '(:ignore t :wk "calliope")
        ". a" '(mr-x/calliope-send-tasks :wk "tasks")
        ". d" '(mr-x/calliope-send-day :wk "day (schedule)")
        ". s" '(mr-x/calliope-send-scratch :wk "global scratch")
        ". b" '(mr-x/calliope-send-buffer :wk "this buffer")
        ". g" '(:ignore t :wk "goto")
        ". g g" '(mr-x/calliope-goto-top :wk "top")
        ". G" '(mr-x/calliope-goto-bottom :wk "bottom")
        ". m" '(mr-x/calliope-mirror :wk "mirror (scrcpy)")
        ". n" '(calliope-notes-send-newest :wk "newest drawing -> chat")
        ;; "m" 'mu4e
        "f" '(mr-x/link-hint-open-link :wk "open link")
        "F" '(mr-x/link-hint-open-link-with :wk "open link in…")
        "p" 'projectile-command-map
        "w" '(:keymap evil-window-map :package evil :wk "window")
        "h" 'winner-undo
        "l" 'winner-redo
        ;; "s" 'mr-x/toggle-shortcuts
        "S" '(mr-x/new-scratch :wk "new scratch")
        "M" '(:ignore t :wk "music")
        "M SPC" '(music-assistant-play-pause :wk "play/pause")
        "M o" '(music-assistant :wk "open dashboard")
        "M p" '(music-assistant-previous :wk "previous")
        "M n" '(music-assistant-next :wk "next")
        "M h" '(music-assistant-seek-backward :wk "seek backward")
        "M l" '(music-assistant-seek-forward :wk "seek forward")
        "M -" '(music-assistant-volume-down :wk "volume down")
        "M +" '(music-assistant-volume-up :wk "volume up")
        "M =" '(music-assistant-volume-up :wk "volume up")
        "M j" '(music-assistant-queue-next :wk "queue next")
        "M k" '(music-assistant-queue-previous :wk "queue previous")
        "M RET" '(music-assistant-play-selected :wk "play selected")
        "M s" '(music-assistant-search :wk "search")
        "M P" '(music-assistant-choose-player :wk "choose player")
        "M g" '(music-assistant-refresh :wk "refresh")
        "M ?" '(describe-mode :wk "help")
        "M q" '(music-assistant-quit :wk "quit dashboard")
        ;; "v" 'multi-vterm
        "e" '((lambda () (interactive) (find-file (expand-file-name "~/.dotfiles/macos/emacs/.emacs.d/emacs.org"))) :wk "emacs.org")
        "t" '(mr-x/test-environment :wk "Test environment")
        "u" '(universal-argument :wk "universal arg")
        "," '(mr-x/mode-hydra :wk "mode hydra"))

      (with-eval-after-load 'evil
        (define-key evil-window-map "m" #'mr-x/toggle-window-fullscreen))

      (defun mr-x/mode-hydra ()
        "Launch the hydra for the current major mode."
        (interactive)
        (cond
         ;; A Diff Haven file pane is a real file in its own major mode,
         ;; so the review comes first or that mode's hydra would win.
         ((bound-and-true-p diff-haven-file-pane-mode) (hydra-diff-haven/body))
         ((derived-mode-p 'music-assistant-mode)
          (hydra-music-assistant/body))
         ((derived-mode-p 'portal-web-mode) (hydra-portal/body))
         ((derived-mode-p 'org-agenda-mode) (hydra-org-agenda/body))
         ((derived-mode-p 'org-mode) (hydra-org/body))
         ((derived-mode-p 'pdf-view-mode) (hydra-pdf/body))
         ((derived-mode-p 'syzygy-park-list-mode) (hydra-park/body))
         ((derived-mode-p 'agent-shell-manager-mode) (hydra-agent/body))
         ((derived-mode-p 'agent-shell-mode) (hydra-agent/body))
         ((derived-mode-p 'dired-mode) (hydra-dired/body))
         ((derived-mode-p 'ibuffer-mode) (hydra-ibuffer/body))
         ((derived-mode-p 'Info-mode) (hydra-info/body))
         ((derived-mode-p 'ediff-mode) (hydra-ediff/body))
         ((derived-mode-p 'diff-haven-pane-mode 'diff-haven-panel-mode) (hydra-diff-haven/body))
         ((or (derived-mode-p 'forgejo-pull-list-mode 'forgejo-pull-view-mode
                              'forge-pullreq-mode 'forge-topics-mode)
              (bound-and-true-p forgejo-diff--pr-number)
              (bound-and-true-p mr-x/pr--diff-context))
          (hydra-pr/body))
         ((derived-mode-p 'prog-mode) (hydra-fold/body))
         (t (message "No hydra for %s" major-mode))))

      ;; Dynamic workspace bindings (SPC 1-9)
      (dotimes (i 9)
        (let ((n (1+ i)))
          (eval `(mr-x/leader-def
                   ,(number-to-string n)
                   '((lambda () (interactive) (persp-switch-by-number ,n))
                     :wk ,(format "workspace %d" n)))
                t)))


      (defun mr-x/test-environment ()
        "Spawn agent-shell on left, dired ~/roaming/sandbox on right."
        (interactive)
        (delete-other-windows)
        (dired "~/roaming/sandbox")
        (split-window-horizontally)
        (agent-shell)
        (balance-windows))

      (mr-x/leader-def
        "d" '(:ignore t :wk "Dired")
        "d d" '(dired :wk "Open Dired")
        "d j" '(dired-jump :wk "Dired jump to current")
        "d h" '((lambda () (interactive) (dired "~/")) :wk "Dired home")
        "d r" '((lambda () (interactive) (dired "~/roaming")) :wk "Dired roaming")
        "d e" '((lambda () (interactive) (dired "~/.dotfiles")) :wk "Dired dotfiles")
        "d s" '((lambda () (interactive) (dired "~/shared")) :wk "Dired shared")
        "d w" '((lambda () (interactive) (dired "/ssh:vengeance:/c/Users/mnand/dotfiles/")) :wk "Dired Windows dotfiles")
        "d H" '(dired-omit-mode :wk "Dired Omit Mode")
        "d p" '(dired-preview-global-mode :wk "Toggle preview")
        "d f" '(dwim-shell-commands-macos-reveal-in-finder :wk "Reveal in Finder")
        "d o" '(dwim-shell-commands-macos-open-with :wk "Open with...")
        "d L" '(mr-x/dired-localsend :wk "Add to LocalSend"))

      (mr-x/leader-def
        "o" '(:ignore t :wk "OS")
        "o d" '(dwim-shell-commands-macos-toggle-dark-mode :wk "Toggle dark mode")
        "o c" '(dwim-shell-commands-macos-caffeinate :wk "Caffeinate")
        "o s" '(dwim-shell-commands-macos-screenshot-window :wk "Screenshot window")
        "o r" '(dwim-shell-commands-macos-ocr-text-from-image :wk "OCR from image")
        "o R" '(dwim-shell-commands-macos-ocr-text-from-desktop-region :wk "OCR from screen")
        "o k" '(dwim-shell-commands-kill-process :wk "Kill process")
        "o t" '(dwim-shell-commands-macos-empty-trash :wk "Empty trash"))

      (mr-x/leader-def
        "b" '(:ignore t :wk "buffer")
        "b b" '(mr-x/persp-consult-buffer :wk "switch buffer")
        "b k" '(kill-current-buffer :wk "kill this buffer")
        "b K" '(kill-buffer-and-window :wk "kill buffer and window")
        "b r" '(revert-buffer :wk "revert buffer")
        "b e" '(eval-buffer :wk "eval buffer")
        "b g" '(mr-x/global-scratch :wk "global scratch"))

      (defun mr-x/copy-last-message ()
        "Copy the last line from *Messages* to the kill ring and clipboard."
        (interactive)
        (with-current-buffer "*Messages*"
          (goto-char (point-max))
          (forward-line -1)
          (let ((line (string-trim (thing-at-point 'line t))))
            (kill-new line)
            (message "Copied: %s" line))))

      ;; Portal (see the Portal heading); commands autoload from ~/src/portal
      (mr-x/leader-def
        "k" '(:ignore t :wk "portal")
        "k t" '(portal-terminal :wk "terminal")
        "k T" '(portal-terminal-new :wk "new terminal")
        "k m" '(portal-render-markdown :wk "markdown preview")
        "k x" '(portal-excalidraw :wk "excalidraw"))

      (mr-x/leader-def
        "y" '(:ignore t :wk "yank")
        "y m" '(mr-x/copy-last-message :wk "copy last message"))

      (mr-x/leader-def
        "v" '(:ignore t :wk "vterm")
        "v v" '(mr-x/vterm-popup :wk "vterm popup")
        "v b" '(mr-x/vterm-buffer :wk "vterm buffer")
        "v f" '(mr-x/vterm-frame :wk "vterm frame")
        "v d" '(mr-x/vterm-in-dir :wk "vterm in dir")
        "v !" '(mr-x/vterm-run :wk "run command in popup")
        "v n" '(multi-vterm-next :wk "multi-vterm-next")
        "v p" '(multi-vterm-prev :wk "multi-vterm-prev")
        "v `" '(multi-vterm-dedicated-toggle :wk "multi-vterm-dedicated-toggle")
        "v V" '(mr-x/spawn-project-terminal-frame :wk "project terminal frame")
        "v r" '(mr-x/vterm-restart :wk "restart vterm")
        "v h" '(mr-x/vterm-homelab :wk "homelab"))

      (mr-x/leader-def
        "s" '(:ignore t :wk "streaming")
        "s y" '(ytr :wk "YouTube radio"))

      ;; Moved to shared/emacs/lisp/syzygy/syzygy-rig.el (syzygy-rig).

      ;; Smart new shell: replace window when already in agent-shell
      (defun mr-x/agent-shell-new-smart ()
        "Create new agent shell, replacing current window if already in agent-shell."
        (interactive)
        (require 'agent-shell)
        (let* ((config (or (and (fboundp 'agent-shell--resolve-preferred-config)
                                (agent-shell--resolve-preferred-config))
                           (agent-shell-select-config :prompt "Start new agent: ")
                           (error "No agent config found")))
               (shell-buffer (agent-shell--start :config config
                                                 :no-focus t
                                                 :new-session t)))
          (mr-x/agent-shell--display-new shell-buffer)))

      (defun mr-x/agent-shell-clone ()
        "Start a fresh shell with the current shell's agent, model, and directory.
This creates an independent session; it does not fork or copy history.
Display uses agent-shell's normal path so major-pane controls placement."
        (interactive)
        (require 'agent-shell)
        (unless (derived-mode-p 'agent-shell-mode)
          (user-error "Not in an agent-shell buffer"))
        (let* ((effort (agent-shell--current-thought-level-id (agent-shell--state)))
               (buf (agent-shell--start
                     :config (mr-x/agent-shell--clone-config (current-buffer))
                     :new-session t)))
          (when effort
            (run-at-time 1 nil #'mr-x/agent-shell--set-effort-when-ready buf effort 60))
          buf))

      ;; ------------------------------------------------------------------
      ;; Launch presets: model + permission-mode in one keystroke.
      ;;
      ;; Both `:default-model-id' and `:default-session-mode-id' are config-level
      ;; and applied automatically the instant a session starts (see
      ;; agent-shell.el's init handler). So a "preset" is nothing more than the
      ;; preferred config with those two overridden — each spawns a FRESH shell
      ;; already wearing that model + permission profile.
      ;;
      ;; Valid IDs (from the live ACP session, `agent-shell--get-available-*'):
      ;;   models: "default" "opus" (Opus 5.5) "fable" (Fable 5.2; the
      ;;           alias follows the newest Fable) "sonnet" "haiku", plus
      ;;           pinned ids such as "claude-fable-5-1" (2026-11-20)
      ;;   modes:  "auto" "default" "acceptEdits" "plan"
      ;;           "bypassPermissions"
      ;; Codex IDs (from a live codex-acp session).  GOTCHA: the session's
      ;; :models list shows suffixed ids ("gpt-5.6-sol[high]") but those are
      ;; display-only — codex-acp's `model' config option takes BARE families
      ;; and rejects suffixed ids with -32602 Invalid params.  Effort is its
      ;; own `reasoning_effort' config option, set post-init (EFFORT field).
      ;;   models: "gpt-6-astra" "gpt-6.1-sol" "gpt-6-luna"
      ;;           "gpt-5.6-sol" "gpt-5.6-terra" "gpt-5.6-luna"
      ;;           "gpt-5.5" "gpt-5.4" "gpt-5.4-mini" "gpt-5.3-codex-spark"
      ;;   modes:  "read-only" "agent" "agent-full-access"
      ;;   effort: "low" "medium" "high" "xhigh" "max" "ultra"
      ;; Add a preset = add one line to `mr-x/agent-shell-presets' (syzygy-rig.el).
      ;;
      ;; DeepSeek preset: DeepSeek's API speaks the Anthropic wire format
      ;; (https://api.deepseek.com/anthropic), so the stock claude-agent-acp
      ;; binary — still routed through acp-multiplex — works unchanged; only
      ;; the base URL + key env vars differ.  ANTHROPIC_MODEL pins the model,
      ;; so the preset's MODEL-ID stays "default".  Key lives in the login
      ;; Keychain under service `deepseek-api-key'.
      (defun mr-x/agent-shell--deepseek-key ()
        "DeepSeek API key from the login Keychain (service `deepseek-api-key')."
        (let ((key (string-trim
                    (shell-command-to-string
                     "security find-generic-password -s deepseek-api-key -w 2>/dev/null"))))
          (if (string-empty-p key)
              (user-error "No DeepSeek key; run: security add-generic-password -s deepseek-api-key -a deepseek -w '<key>'")
            key)))

      (defun mr-x/agent-shell-make-deepseek-config ()
        "Claude Code agent config pointed at DeepSeek's Anthropic-compatible API.
Copies the stock Claude config and swaps the client-maker for one that
injects the DeepSeek base URL, key, and model env vars.  Env vars are
prepended, so they shadow any inherited ANTHROPIC_* values."
        (let ((config (copy-alist (agent-shell-anthropic-make-claude-code-config))))
          (setf (alist-get :mode-line-name config) "DeepSeek")
          (setf (alist-get :buffer-name config) "DeepSeek")
          (setf (alist-get :client-maker config)
                (lambda (buffer)
                  (let ((key (mr-x/agent-shell--deepseek-key)))
                    (agent-shell--make-acp-client
                     :command (car agent-shell-anthropic-claude-acp-command)
                     :command-params (cdr agent-shell-anthropic-claude-acp-command)
                     :environment-variables
                     (append (list "ANTHROPIC_BASE_URL=https://api.deepseek.com/anthropic"
                                   (concat "ANTHROPIC_AUTH_TOKEN=" key)
                                   (concat "ANTHROPIC_API_KEY=" key)
                                   "ANTHROPIC_MODEL=deepseek-chat"
                                   "ANTHROPIC_SMALL_FAST_MODEL=deepseek-chat")
                             agent-shell-anthropic-claude-environment)
                     :context-buffer buffer))))
          config))

      ;; Codex accounts.  codex-acp spawns the real `codex app-server' with
      ;; its own environment passed through, and Codex keeps its login in
      ;; $CODEX_HOME/auth.json, so pointing CODEX_HOME at another directory
      ;; runs a Codex preset on another ChatGPT login.  ~/.codex-b symlinks
      ;; config.toml, hooks.json, AGENTS.md, skills and plugins back to
      ;; ~/.codex, so only the account differs.  Log one in once with
      ;;   CODEX_HOME=~/.codex-b codex login
      ;; Every Codex preset asks which account to use at spawn time (RET =
      ;; the first entry).  The phone spawn path stays on the first entry.
      (defvar mr-x/agent-shell-codex-accounts
        '(("main" . nil)
          ;; Account B disabled for now; keep its login and history on disk.
          ;; ("B" . "~/.codex-b")
          )
        "Codex accounts as (NAME . CODEX-HOME).
A nil home means Codex's default ~/.codex.  The first entry is the
default and the only one the phone spawn path uses.")

      (defun mr-x/agent-shell--codex-preset-p (preset)
        "Whether PRESET (a `mr-x/agent-shell-presets' tuple) spawns Codex."
        (eq (nth 4 preset) 'agent-shell-openai-make-codex-config))

      (defun mr-x/agent-shell--read-codex-account ()
        "Ask which of `mr-x/agent-shell-codex-accounts' to use; RET = the first.
With a single account there is nothing to choose, so return it unasked."
        (if (null (cdr mr-x/agent-shell-codex-accounts))
            (car mr-x/agent-shell-codex-accounts)
          (let* ((accounts mr-x/agent-shell-codex-accounts)
                 (prompt (concat (propertize "Account" 'face 'bold) "  "
                                 (string-join
                                  (seq-map-indexed (lambda (pair i)
                                                     (concat (propertize (number-to-string (1+ i))
                                                                         'face 'bold)
                                                             " " (car pair)))
                                                   accounts)
                                  "   ")
                                 (propertize "   RET = " 'face 'shadow)
                                 (propertize (car (car accounts)) 'face 'shadow)
                                 ": "))
                 (keys (number-sequence ?1 (+ ?0 (length accounts))))
                 (char (read-char-choice prompt (cons ?\r keys))))
            (if (eq char ?\r) (car accounts) (nth (- char ?1) accounts)))))

      (defun mr-x/agent-shell--config-for-codex-account (config account)
        "Return CONFIG pointed at Codex ACCOUNT, a (NAME . CODEX-HOME) pair.
An account without a home returns CONFIG untouched.  Any other gets a
copy whose client-maker prepends CODEX_HOME so the child `codex
app-server' reads that home, and whose buffer carries the account name."
        (if (null (cdr account))
            config
          (let ((config (copy-alist config))
                (home (expand-file-name (cdr account)))
                (name (concat "Codex " (car account))))
            (setf (alist-get :mode-line-name config) name)
            (setf (alist-get :buffer-name config) name)
            (setf (alist-get :client-maker config)
                  (lambda (buffer)
                    (agent-shell--make-acp-client
                     :command (car agent-shell-openai-codex-acp-command)
                     :command-params (cdr agent-shell-openai-codex-acp-command)
                     :environment-variables
                     (append (list (concat "CODEX_HOME=" home) "OPENAI_API_KEY=")
                             agent-shell-openai-codex-environment)
                     :context-buffer buffer)))
            config)))

      ;; A non-main account's transcript header reads "Codex B", which no
      ;; registered config matches, so agent-recall would fall back to the
      ;; agent picker and then resume under the wrong CODEX_HOME (where the
      ;; rollout does not exist).  Map the header back to its account.
      (defun mr-x/agent-shell--codex-account-config-for-transcript (file)
        "Return the Codex account config for transcript FILE, or nil.
Matches an Agent header of the form \"Codex NAME\" against
`mr-x/agent-shell-codex-accounts'."
        (when-let* ((agent (and (fboundp 'agent-recall--read-agent-name)
                                (agent-recall--read-agent-name file)))
                    ((string-match "\\`Codex \\(.+\\)\\'" agent))
                    (account (assoc (match-string 1 agent)
                                    mr-x/agent-shell-codex-accounts))
                    ((cdr account)))
          (require 'agent-shell-openai)
          (mr-x/agent-shell--config-for-codex-account
           (agent-shell-openai-make-codex-config) account)))

      (advice-add 'agent-recall--agent-config-for-transcript :before-until
                  #'mr-x/agent-shell--codex-account-config-for-transcript)

      ;; Workspace restore and bookmarks resume by agent identifier alone,
      ;; and every Codex account shares the identifier `codex', so a
      ;; "Codex B" convo came back under the main ~/.codex and failed with
      ;; "The recorded session could not be restored".  The rollout file is
      ;; the ground truth: whichever account's sessions/ holds it owns it.
      (defun mr-x/agent-shell--codex-account-for-session (session-id)
        "Return the non-default Codex account holding SESSION-ID, or nil."
        (when (and (stringp session-id) (not (string-empty-p session-id)))
          (let ((pattern (concat (regexp-quote session-id) "\\.jsonl\\'")))
            (seq-find
             (lambda (account)
               (when-let* ((home (cdr account))
                           (sessions (expand-file-name "sessions" home))
                           ((file-directory-p sessions)))
                 (directory-files-recursively sessions pattern)))
             mr-x/agent-shell-codex-accounts))))

      (defun mr-x/agent-shell--bookmark-resume-codex-account
          (orig session-id project-path agent-identifier &rest rest)
        "Resume a Codex SESSION-ID under the account that owns its rollout."
        (if-let* (((equal (format "%s" agent-identifier) "codex"))
                  (account (mr-x/agent-shell--codex-account-for-session session-id)))
            (let* ((find (symbol-function 'agent-shell-bookmark--find-config))
                   (config (progn (require 'agent-shell-openai)
                                  (mr-x/agent-shell--config-for-codex-account
                                   (or (funcall find agent-identifier)
                                       (agent-shell-openai-make-codex-config))
                                   account))))
              (cl-letf (((symbol-function 'agent-shell-bookmark--find-config)
                         (lambda (identifier)
                           (if (equal (format "%s" identifier) "codex")
                               config
                             (funcall find identifier)))))
                (apply orig session-id project-path agent-identifier rest)))
          (apply orig session-id project-path agent-identifier rest)))

      (with-eval-after-load 'agent-shell-bookmark
        (advice-add 'agent-shell-bookmark--resume :around
                    #'mr-x/agent-shell--bookmark-resume-codex-account))

      ;; Moved to shared/emacs/lisp/syzygy/syzygy-rig.el (syzygy-rig).

      (defun mr-x/agent-shell-apply-preset (&optional char)
        "Apply a preset's model + permission mode to the CURRENT agent shell.
Reads a preset CHAR from `mr-x/agent-shell-presets' unless supplied, then
switches the live session's model and session mode to match — no new shell
is spawned. The two changes are async ACP requests, so they are chained:
set the model first, then the mode, then report the applied preset."
        (interactive)
        (require 'agent-shell)
        (unless (derived-mode-p 'agent-shell-mode)
          (user-error "Not in an agent-shell buffer"))
        (unless (map-nested-elt (agent-shell--state) '(:session :id))
          (user-error "No active session"))
        (let* ((preset (mr-x/agent-shell--read-preset char))
               (label (nth 1 preset))
               (model-id (nth 2 preset))
               (word (mr-x/agent-shell--preset-mode-word (nth 3 preset)))
               (effort (nth 5 preset))
               (buffer (current-buffer)))
          ;; A preset names one vendor's ids; another vendor's chat would
          ;; reject them.  Switching agents needs a new shell.
          (unless (eq (mr-x/agent-shell--preset-vendor preset)
                      (mr-x/agent-shell--buffer-vendor))
            (user-error "%s is a %s preset; this chat is %s.  Use SPC c P for a new shell"
                        label (mr-x/agent-shell--preset-vendor preset)
                        (mr-x/agent-shell--buffer-vendor)))
          (agent-shell--config-option-set-model-id
           :model-id model-id
           :on-success
           (lambda ()
             (with-current-buffer buffer
               (mr-x/agent-shell-set-mode-word word)
               (when effort (mr-x/agent-shell--set-effort effort))
               (message "Agent preset applied: %s" label))))))

      (defun mr-x/agent-shell--read-preset-or-default ()
        "Read a preset char, or RET/SPC for the default (preferred/Claude) config.
Returns a preset tuple from `mr-x/agent-shell-presets', or nil for the
default config."
        (let* ((chars (mapcar #'car mr-x/agent-shell-presets))
               (char (read-char-choice
                      (mr-x/agent-shell--preset-prompt "Preset (RET = Claude default): ")
                      (append chars (list ?\r ?\n ?\s)))))
          (unless (memq char '(?\r ?\n ?\s))
            (or (assq char mr-x/agent-shell-presets)
                (user-error "No preset for %c" char)))))

      (defun mr-x/agent-shell--pick-project-dir ()
        "Prompt for a launch directory.  Dashboard projects are offered first
\(by name, path annotated), remaining projectile projects below, and any
path typed by hand is accepted.  Returns an expanded directory."
        (let* ((dashboard (when (boundp 'project-dashboard-projects)
                            project-dashboard-projects))
               ;; dashboard paths (expanded) so we can de-dup projectile
               (dash-paths (mapcar (lambda (p) (expand-file-name (cdr p))) dashboard))
               ;; projectile projects not already in dashboard (skip remote/TRAMP)
               (extra (cl-remove-if (lambda (p) (or (file-remote-p p)
                                                    (member (expand-file-name p) dash-paths)))
                                    projectile-known-projects))
               ;; build candidates: ((display . path) ...)
               (candidates (append
                            (mapcar (lambda (p) (cons (car p) (expand-file-name (cdr p))))
                                    dashboard)
                            (mapcar (lambda (p) (cons (abbreviate-file-name p) (expand-file-name p)))
                                    extra)))
               ;; annotation function shows path for dashboard entries
               (annotate (lambda (cand)
                           (when-let ((path (cdr (assoc cand candidates))))
                             (concat "  " (propertize (abbreviate-file-name path)
                                                      'face 'completions-annotations)))))
               (choice (completing-read "Agent shell in: "
                                        (lambda (str pred action)
                                          (if (eq action 'metadata)
                                              `(metadata (annotation-function . ,annotate))
                                            (complete-with-action action candidates str pred))))))
          (or (cdr (assoc choice candidates))
              (expand-file-name choice))))

      (defun mr-x/agent-shell-preset-in-project ()
        "Spawn a fresh agent shell: pick a preset (RET = Claude default), then
pick a project/path, then start the shell there.  One-shot answer to
\"new <preset> chat in <project>\"."
        (interactive)
        (require 'agent-shell)
        (let* ((preset (mr-x/agent-shell--read-preset-or-default))
               (default-directory (mr-x/agent-shell--pick-project-dir)))
          (if preset
              (mr-x/agent-shell--spawn-preset preset)
            (mr-x/agent-shell-new-smart))))

      (defun mr-x/agent-shell-sol ()
        "Spawn a fresh Sol (Codex, high effort) agent shell in one keystroke —
the `?c' preset from `mr-x/agent-shell-presets'."
        (interactive)
        (mr-x/agent-shell--spawn-preset
         (or (assq ?c mr-x/agent-shell-presets)
             (user-error "No Sol preset (?c) defined"))))

      (defun mr-x/agent-shell-in-project ()
        "Pick a project (or any path), then start a new agent shell there."
        (interactive)
        (let ((default-directory (mr-x/agent-shell--pick-project-dir)))
          (mr-x/agent-shell-new-smart)))

      (defun mr-x/agent-shell-roaming ()
        "Start a new agent shell in ~/roaming/claude."
        (interactive)
        (let ((default-directory "/Users/marcosandrade/roaming/claude/"))
          (agent-shell-new-shell)))

      (mr-x/leader-def
        "c" '(:ignore t :wk "Agent Shell")
        "c c" '(mr-x/agent-shell-new-smart :wk "New chat (Claude, here)")
        "c n" '(mr-x/agent-shell-clone :wk "Clone shell (model + here)")
        "c >" '(agent-shell-continue-fresh :wk "Continue fresh (review draft)")
        "c e" '(syzygy-fork :wk "Fork chat (history + here)")
        ;; Park: a side question goes on the chat (mode line shows a
        ;; parking sign + count) instead of into the thread.  List pops
        ;; them in a popper buffer (SPC , there opens `hydra-park'); ask
        ;; flushes them all as one numbered prompt in a single fork, C-u
        ;; asks them here.
        "c u" '(:ignore t :wk "Park")
        "c u p" '(syzygy-park :wk "Park question (ask later)")
        "c u l" '(syzygy-park-list :wk "List parked")
        "c u a" '(syzygy-park-ask :wk "Ask parked (fork; C-u: here)")
        "c C" '(mr-x/agent-shell-preset-in-project :wk "New chat (preset + where)")
        "c x" '(mr-x/agent-shell-sol :wk "Sol one-shot")
        "c P" '(mr-x/agent-shell-start-preset :wk "Preset → new shell")
        "c t" '(mr-x/agent-shell-toggle :wk "Toggle Agent Shell")
        "c w" '(mr-x/focus-ai-window :wk "Focus AI window")
        "c b" '(major-pane-swap-buffer :wk "Swap panel buffer")
        "c B" '(agent-shell-manager-toggle :wk "Buffer manager")
        "c z" '(agent-shell-manager-toggle-frame :wk "Manager frame")
        "c S" '(mr-x/agent-panel-spawn-test-env :wk "Spawn test env")
        "c j" '(mr-x/attention-jump :wk "Next that needs me")
        "c ," '(:ignore t :wk "Prompts")
        "c , p" '(agent-shell-prompt-compose :wk "Compose prompt")
        "c , r" '(mr-x/agent-shell-test-prompt :wk "Random test prompt")
        "c p" '(mr-x/agent-shell-apply-preset :wk "Preset → current shell")
        "c r" '(mr-x/agent-send-region-no-switch :wk "Send region (stay)")
        "c R" '(mr-x/agent-shell-refs-capture-pick-and-go :wk "Ref -> picked chat (go)")
        "c f" '(mr-x/agent-send-file :wk "Send file")
        "c F" '(mr-x/agent-send-other-file :wk "Send other file")
        "c d" '(agent-shell-send-dwim :wk "Send DWIM (region/error)")
        "c !" '(mr-x/agent-shell-block-to-vterm :wk "Block -> vterm (RET to run)")
        "c s" '(:ignore t :wk "Screenshot")
        "c s s" '(mr-x/agent-send-screenshot :wk "Select region")
        "c s w" '(mr-x/agent-send-window-screenshot :wk "Window")
        "c s c" '(mr-x/agent-send-clipboard-image :wk "Clipboard image")
        "c s 1" '(mr-x/agent-send-screen-1 :wk "TIBER")
        "c s 2" '(mr-x/agent-send-screen-2 :wk "LUPA")
        "c s 3" '(mr-x/agent-send-screen-3 :wk "ROMULUS")
        "c s 4" '(mr-x/agent-send-screen-4 :wk "REMUS")
        "c s 5" '(mr-x/agent-send-screen-5 :wk "NYX")
        "c i" '(agent-shell-interrupt :wk "Interrupt")
        "c I" '(agent-shell-inbox-arm :wk "Arm phone inbox")
        "c H" '(syzygy-resume-handoff :wk "Handoff resume (other machine)")
        "c D" '(mr-x/agent-shell-detach-to-ghostty :wk "Detach → Ghostty (claude --resume)")
        "c y" '(syzygy-resync-buffer :wk "Re-sync phone turns (C-u: send anyway)")
        "c Y" '(syzygy-live-mode :wk "LIVE 2-way sync (phone turns render)")
        "c N" '(agent-shell-push-mode :wk "Phone push toggle (done/perms to DAEMON)")
        "c o" '(agent-shell-other-buffer :wk "Other buffer (viewport/shell)")
        "c m" '(:ignore t :wk "Mode")
        "c m m" '(agent-shell-set-session-mode :wk "Pick mode...")
        "c m o" '(agent-shell-set-session-config-option :wk "Set option...")
        "c m c" '(agent-shell-cycle-session-mode :wk "Cycle")
        ;; Words, not ids: each resolves against whatever the chat's agent
        ;; offers (see `mr-x/agent-shell-set-mode-word').
        "c m d" '((lambda () (interactive) (mr-x/agent-shell-set-mode-word "manual" "ask" "build")) :wk "Manual")
        "c m e" '((lambda () (interactive) (mr-x/agent-shell-set-mode-word "accept edits")) :wk "Accept Edits")
        "c m p" '((lambda () (interactive) (mr-x/agent-shell-set-mode-word "plan")) :wk "Plan")
        "c m a" '((lambda () (interactive) (mr-x/agent-shell-set-mode-word "auto")) :wk "Auto")
        "c m b" '((lambda () (interactive) (mr-x/agent-shell-set-mode-word "full")) :wk "Full")
        "c ." '(agent-shell-set-session-model :wk "Set model")
        "c T" '(agent-shell-open-transcript :wk "Open transcript")
        "c q" '(agent-shell-prompt-queue :wk "Queue request")
        "c l" '(:ignore t :wk "Logs")
        "c l l" '(agent-shell-toggle-logging :wk "Toggle logging")
        "c l v" '(agent-shell-view-traffic :wk "View traffic")
        "c l a" '(agent-shell-view-acp-logs :wk "View ACP logs")
        "c l r" '(agent-shell-reset-logs :wk "Reset logs")
        "c l W" '(mr-x/bash-watcher-toggle :wk "Bash watcher")
        "c v" '(mr-x/agent-terminal :wk "Agent terminal (observer)")
        "c V" '(mr-x/agent-terminal-attach :wk "Agent tmux (C-u: toggle intercept)")
        "c L" '(mr-x/agent-terminal-live :wk "Agent terminal LIVE (C-u: own frame)")
        "c 1" '(mr-x/agent-shell-allow :wk "Allow")
        "c 2" '(mr-x/agent-shell-deny :wk "Deny")
        "c 3" '(mr-x/agent-shell-allow-always :wk "Allow always")
        "c 0" '(mr-x/agent-shell-view-diff :wk "View diff")
        ;; Catalogue: keep this chat on purpose (note + tags in
        ;; agent-recall's sidecar), and browse the kept ones.  Not a
        ;; bookmark: resumes go through syzygy's strict path, which
        ;; refuses to hand back a blank chat.
        "c k" '(agent-recall-catalogue :wk "Catalogue this chat")
        "c K" '(agent-recall-catalogue-browse :wk "Browse catalogue (C-u: by tag)")
        "c /" '(:ignore t :wk "Recall")
        "c / s" '(:ignore t :wk "Search")
        "c / s c" '(agent-recall-consult-search :wk "Consult")
        "c / s d" '(agent-recall-search :wk "Deadgrep")
        "c / s s" '(agent-recall-search-summaries :wk "Summaries")
        "c / b" '(:ignore t :wk "Browse")
        "c / b a" '(agent-recall-browse :wk "All")
        "c / b d" '(agent-recall-browse-project :wk "Directory")
        "c / r" '(agent-recall-resume :wk "Resume")
        "c / w" '(major-pane-workspace-resume :wk "Workspace (last open)")
        "c / W" '(major-pane-workspace-resume-all :wk "Workspace: resume all")
        "c / B" '(agent-recall-backfill :wk "Backfill")
        "c / t" '(agent-recall-stats :wk "Stats"))


      (mr-x/leader-def
        "s" '(:ignore t :wk "surf")
        "s s" '(mr-x/surf-posframe :wk "Search web (posframe)")
        "s S" '(mr-x/surf-web-other-window :wk "Portal home (other window)")
        "s h" '(mr-x/surf-web :wk "Surf home (DDG)")
        "s u" '(browse-url :wk "Open URL externally")
        "s U" '(mr-x/surf-url-other-window :wk "Portal URL (other window)")
        "s l" '(mr-x/surf-link-at-point :wk "Surf link at point")
        "s b" '(mr-x/bookmark-jump-no-sessions :wk "Open bookmark")
        "s B" '(bmkp-url-target-set :wk "Set URL bookmark")
        "s m" '(music-assistant :wk "Music Assistant")
        "s o" '(mr-x/org-preview-html :wk "Preview org as HTML"))

      (mr-x/leader-def
        "g" '(:ignore t :wk "git")
        "g g" '(magit-status :wk "magit status (fullframe)")
        "g G" '(mr-x/magit-status-side-window :wk "magit status (side window)")
        "g d" '(magit-diff-unstaged :wk "diff unstaged")
        "g D" '(difftastic-magit-diff :wk "structural diff (difftastic)")
        "g s" '(diffview-current :wk "side-by-side patch")
        "g c" '(magit-branch-or-checkout :wk "branch or checkout")
        "g l" '(magit-log-current :wk "log current")
        "g L" '(magit-log-oneline :wk "log oneline")
        "g b" '(magit-blame :wk "blame")
        "g p" '(magit-push-current :wk "push current")
        "g P" '(magit-pull-branch :wk "pull branch")
        "g r" '(mr-x/review :wk "review (PR here, else a range)")
        "g R" '(mr-x/pr-list :wk "pull requests (C-u pick repo)")
        "g w" '(diff-haven-session-resume :wk "review: back / resume (C-u pick)")
        "g f" '(magit-fetch :wk "fetch")
        ;; Everything reviewable: open pull requests, local ranges, paused reviews.
        "i" '(diff-haven-inbox :wk "review inbox"))

      ;; Bind after agent-shell loads
      (with-eval-after-load 'agent-shell
        (defun mr-x/agent-shell--mode-buffer ()
          "The agent-shell buffer a mode key acts on: this one, else the project's."
          (let ((buf (or (and (derived-mode-p 'agent-shell-mode) (current-buffer))
                         (seq-first (agent-shell-project-buffers)))))
            (unless buf (user-error "No agent-shell buffer found"))
            (unless (map-nested-elt (buffer-local-value 'agent-shell--state buf)
                                    '(:session :id))
              (user-error "No active session"))
            buf))

        (defun mr-x/agent-shell-set-mode-direct (mode-id)
          "Set agent-shell session mode directly by MODE-ID, skipping the picker.
Goes through agent-shell's own setter, which updates the `mode' config
option when the agent has one (all of ours do) and only falls back to
session/set_mode otherwise, so the banner and phone see the change."
          (with-current-buffer (mr-x/agent-shell--mode-buffer)
            (when (equal mode-id (agent-shell--current-mode-id (agent-shell--state)))
              (user-error "Already in %s mode" (or (agent-shell--resolve-session-mode-name
                                                    mode-id (agent-shell--get-available-modes
                                                             (agent-shell--state)))
                                                   mode-id)))
            (agent-shell--config-option-set-mode-id
             :mode-id mode-id
             :on-failure (lambda (err &rest _) (message "Failed to set mode: %s" err)))))

        (defun mr-x/agent-shell--codex-plan-option (state)
          "Codex's `collaboration_mode' option in STATE when it offers \"plan\".
Codex keeps Plan out of its permission modes; Claude and OpenCode don't."
          (when-let ((opt (agent-shell--config-option-by-category state "collaboration_mode")))
            (when (seq-find (lambda (v) (equal "plan" (map-elt v :value)))
                            (map-elt opt :options))
              opt)))

        (defun mr-x/agent-shell-set-mode-word (&rest words)
          "Switch to the first offered mode whose word is one of WORDS.
Words come from `mr-x/agent-shell--preset-mode-word', so \"full\" means
bypassPermissions on Claude, agent-full-access on Codex and bypass on
OpenCode.  Codex Plan lives in `collaboration_mode', handled here too."
          (with-current-buffer (mr-x/agent-shell--mode-buffer)
            (let* ((state (agent-shell--state))
                   (modes (agent-shell--get-available-modes state))
                   (hit (seq-find (lambda (m)
                                    (member (mr-x/agent-shell--preset-mode-word
                                             (map-elt m :id))
                                            words))
                                  modes))
                   (plan-opt (mr-x/agent-shell--codex-plan-option state)))
              (cond
               (hit
                ;; Leaving Codex Plan: drop the collaboration mode too.
                (when (and plan-opt (equal "plan" (map-elt plan-opt :current-value)))
                  (agent-shell--set-session-config-option
                   :config-id (map-elt plan-opt :id) :value "default"))
                (unless (equal (map-elt hit :id) (agent-shell--current-mode-id state))
                  (mr-x/agent-shell-set-mode-direct (map-elt hit :id))))
               ((and plan-opt (member "plan" words))
                (agent-shell--set-session-config-option
                 :config-id (map-elt plan-opt :id) :value "plan"
                 :on-success (lambda () (message "Session mode: Plan"))))
               (t
                (user-error "No %s mode here; offered: %s"
                            (string-join words "/")
                            (mapconcat (lambda (m) (map-elt m :id)) modes ", ")))))))

        (mr-x/leader-def
          "g m" '(mr-x/ai-commit-message :wk "AI commit message")))

      (mr-x/leader-def
        "x" '(:keymap perspective-map :wk "perspective"))

      (mr-x/leader-def
        "$" '(:ignore t :wk "finances")
        "$ q" '(my/ledger-quick-add :wk "quick add")
        "$ s" '(my/ledger-simplefin-sync :wk "sync from bank")
        "$ o" '((lambda () (interactive) (find-file (my/ledger-current-year-file))) :wk "open ledger")
        "$ b" '(:ignore t :wk "balances/reports")
        "$ b b" '(my/ledger-report-balance :wk "all balances")
        "$ b e" '(my/ledger-report-expenses :wk "expenses by amount")
        "$ b m" '(my/ledger-report-monthly :wk "monthly spending")
        "$ b s" '(my/ledger-report-subscriptions :wk "subscriptions")
        "$ b r" '(my/ledger-report-register :wk "full register")
        "$ b n" '(my/ledger-report-net-worth :wk "net worth"))

      (mr-x/leader-def
        "&" '(:ignore t :wk "Pane")
        "& w" '(major-pane-focus :wk "Focus pane")
        "& n" '(major-pane-new-chat :wk "New chat")
        "& N" '(major-pane-new-ejected-chat :wk "New ejected chat (C-u: new frame)")
        "& l" '(major-pane-set-label :wk "Label conversation")
        "& r" '(major-pane-mark-read :wk "Mark read (clear green)")
        "& p" '(major-pane-anchor-toggle :wk "Anchor tab left (blue rail)")
        "& b" '(major-pane-capture-buffer :wk "Capture buffer into pane")
        "& h" '(major-pane-set-home-frame :wk "Lock pane to this frame")
        "& m" '(major-pane-set-placement :wk "Pane placement")
        "& k" '(major-pane-close-conversation :wk "Close conversation")
        "& K" '(major-pane-close-all-conversations :wk "Close all")
        "& e" '(major-pane-eject-conversation :wk "Eject (C-u: new frame)")
        "& a" '(major-pane-adopt-conversation :wk "Adopt back into pane")
        "& /" '(major-pane-search-titles :wk "Search chat titles")
        "& f" '((lambda () (interactive)
                  (let ((current-prefix-arg '(4)))
                    (call-interactively #'major-pane-toggle)))
                :wk "Toggle fullscreen"))

      (mr-x/leader-def
        "r" '(:ignore t :wk "reading")
        "r r" '(mr-x/select-reading-book :wk "select book")
        "r n" '(mr-x/book-new :wk "new book")
        "r f" '(mr-x/book-mark-finished :wk "mark finished")
        "r s" '(mr-x/book-update-progress :wk "save progress")
        "r l" '((lambda () (interactive) (dired mr-x/books-directory)) :wk "browse books")
        "r o" '(mr-x/book-open-notes :wk "open notes"))

      (mr-x/leader-def
        "P" '(:ignore t :wk "Project Dashboard")
        "P p" '(project-dashboard-launch :wk "Launch project")
        "P a" '(project-dashboard-add-project :wk "Add project")
        "P d" '(project-dashboard-open :wk "Dashboard for current"))

      ;; Claude task output viewer
      (defun mr-x/claude-watch-task (task-id)
        "Watch output from a Claude background task in real-time.
TASK-ID is the ID shown when Claude runs a background command."
        (interactive "sTask ID: ")
        (let ((output-file (format "/tmp/claude/tasks/%s.output" task-id)))
          (if (file-exists-p output-file)
              (let ((buf (get-buffer-create (format "*claude-task:%s*" task-id))))
                (with-current-buffer buf
                  (read-only-mode -1)
                  (erase-buffer)
                  (insert-file-contents output-file)
                  (goto-char (point-max))
                  (ansi-color-apply-on-region (point-min) (point-max))
                  ;; Auto-revert to follow updates
                  (setq-local auto-revert-interval 1)
                  (auto-revert-mode 1)
                  (read-only-mode 1))
                (display-buffer buf)
                (message "Watching task %s (auto-refreshes every 1s)" task-id))
            (message "Task output file not found: %s" output-file))))

      (defun mr-x/claude-watch-latest-task ()
        "Watch the most recent Claude background task."
        (interactive)
        (let* ((task-dir "/tmp/claude/tasks/")
               (files (and (file-directory-p task-dir)
                           (directory-files task-dir nil "\\.output$" t))))
          (if files
              (let* ((latest (car (last (sort files #'string<))))
                     (task-id (file-name-sans-extension latest)))
                (mr-x/claude-watch-task task-id))
            (message "No Claude task output files found"))))

      (mr-x/leader-def
        "c o" '(mr-x/claude-watch-task :wk "Watch task output")
        "c O" '(mr-x/claude-watch-latest-task :wk "Watch latest task"))

      ;; SANDBOX TEST: Quick test environment setup
      (defun mr-x/sandbox-test-env ()
        "Spawn agent-shell on left, dired ~/roaming/sandbox on right."
        (interactive)
        (delete-other-windows)
        ;; Open dired on the right first (will become right after split)
        (dired "~/roaming/sandbox")
        ;; Split and put agent-shell on left
        (split-window-horizontally)
        (agent-shell)
        ;; Balance windows
        (balance-windows))

      ;; SANDBOX badge on every mode line, only in the sandbox daemon.
      ;; Loaded from here, not appended to the sandbox's init.el, so a
      ;; fresh copy of init.el into ~/.emacs-sandbox keeps it.
      (when (equal (daemonp) "sandbox")
        (with-eval-after-load 'doom-modeline
          (require 'mr-x-sandbox-badge)
          (mr-x/sandbox-badge-enable)))

      (defface mr-x/tldr-title
        '((t :inherit outline-1 :weight bold :height 1.2))
        "Face for the command name at the top of a `*tldr*' buffer.")

      (defface mr-x/tldr-heading
        '((t :inherit outline-2 :weight bold))
        "Face for section headings in a `*tldr*' buffer.")

      (defface mr-x/tldr-description
        '((t :inherit default))
        "Face for prose in a `*tldr*' buffer.  Plain text: the colour goes
      to commands, flags, and placeholders.")

      (defface mr-x/tldr-command
        '((t :inherit font-lock-string-face))
        "Face for runnable command text in a `*tldr*' buffer.")

      (defface mr-x/tldr-placeholder
        '((t :inherit font-lock-variable-name-face :slant italic))
        "Face for the parts of a command you substitute.")

      (defface mr-x/tldr-flag
        '((t :inherit font-lock-constant-face :weight bold))
        "Face for command-line flags in a `*tldr*' buffer.")

      (defface mr-x/tldr-code
        '((t :inherit mr-x/tldr-flag))
        "Face for inline `code' spans inside prose.")

      (defconst mr-x/tldr--palette
        '((mr-x/tldr-title       . ansi-color-magenta)
          (mr-x/tldr-heading     . ansi-color-magenta)
          (mr-x/tldr-command     . ansi-color-cyan)
          (mr-x/tldr-placeholder . ansi-color-red)
          (mr-x/tldr-flag        . ansi-color-yellow)
          (mr-x/tldr-code        . ansi-color-yellow))
        "Which ANSI colour each tldr face borrows.
This is the palette `tldr' itself uses in a terminal, so the buffer looks
the same as the command-line output.")

      (defun mr-x/tldr--sync-faces ()
        "Point the tldr faces at the current theme's ANSI colours.
Only the foreground is taken: the `ansi-color-*' faces also carry a
background, and inheriting them whole paints text over itself."
        (require 'ansi-color)
        (pcase-dolist (`(,face . ,ansi) mr-x/tldr--palette)
          (set-face-foreground face (face-foreground ansi nil t))))

      (defvar mr-x/tldr-man-width 76
        "Column width used when rendering a man page into a `*tldr*' buffer.")

      (defvar-local mr-x/tldr--command nil
        "The shell command this `*tldr*' buffer describes.")

      (defvar-local mr-x/tldr--man-shown nil
        "Non-nil once the full manual has been appended to this buffer.")

      ;;; Sources

      (defun mr-x/tldr--page (command)
        "Return the raw tldr markdown for COMMAND, or nil when there is no page."
        (let ((out (with-output-to-string
                     (with-current-buffer standard-output
                       (call-process "tldr" nil (list t nil) nil
                                     "--raw" "--quiet" command)))))
          (and (string-match-p "[^ \t\n]" out) out)))

      (defun mr-x/tldr--man (command)
        "Return COMMAND's man page as plain text, or nil when there is none."
        (let ((out (with-output-to-string
                     (with-current-buffer standard-output
                       (call-process-shell-command
                        (format "MANWIDTH=%d man %s 2>/dev/null | col -bx"
                                mr-x/tldr-man-width (shell-quote-argument command))
                        nil t)))))
          (and (string-match-p "[^ \t\n]" out) out)))

      (defun mr-x/tldr--man-section (man name)
        "Return the lines of section NAME in MAN as a list of strings."
        (when man
          (let ((in nil) (acc nil))
            (dolist (line (split-string man "\n") (nreverse acc))
              (cond ((equal line name) (setq in t))
                    ((and in (string-match-p "\\`[A-Z][A-Z0-9 ]*\\'" line)) (setq in nil))
                    (in (push line acc)))))))

      ;;; Flags

      (defconst mr-x/tldr--option-re
        (concat "\\`\\( \\{2,8\\}\\)"
                "\\(-\\{1,2\\}[A-Za-z0-9][^ \t,=]*"
                "\\(?:[ ]?[,|][ ]?-\\{1,2\\}[A-Za-z0-9][^ \t,=]*\\)*\\)")
        "Matches an option-definition line in a man page.
      Group 1 is the indent, group 2 the comma-separated flag cluster.  The
      indent is capped so that indented example blocks are not mistaken for
      option entries.")

      (defun mr-x/tldr--first-sentence (text)
        "Return the first sentence of TEXT, whitespace collapsed and length capped."
        (let* ((flat (string-trim (replace-regexp-in-string "[ \t\n]+" " " text)))
               (end (and (string-match "\\. \\|\\.\\'" flat) (match-end 0))))
          (string-trim (substring flat 0 (min (or end (length flat)) 220)))))

      (defun mr-x/tldr--man-flags (man)
        "Return an alist of (FLAG . DESCRIPTION) parsed out of MAN."
        (let ((lines (and man (split-string man "\n")))
              (alist nil))
          (while lines
            (let ((line (pop lines)))
              (when (string-match mr-x/tldr--option-re line)
                (let* ((indent (length (match-string 1 line)))
                       (cluster (match-string 2 line))
                       (rest (string-trim (substring line (match-end 2))))
                       (desc rest))
                  ;; man wraps a description over several lines, indented further
                  ;; than the flag itself.  Gather the whole paragraph so the text
                  ;; does not stop mid-sentence.
                  (let ((look lines) (parts (if (string-empty-p desc) nil (list desc))))
                    (when (string-empty-p desc)
                      (while (and look (string-empty-p (string-trim (car look))))
                        (pop look)))
                    (catch 'done
                      (while look
                        (let ((next (car look)))
                          (when (string-empty-p (string-trim next)) (throw 'done nil))
                          (unless (and (string-match "\\`\\( +\\)" next)
                                       (> (length (match-string 1 next)) indent))
                            (throw 'done nil))
                          (push (string-trim next) parts)
                          (pop look))))
                    (setq desc (mr-x/tldr--first-sentence
                                (mapconcat #'identity (nreverse parts) " "))))
                  (dolist (flag (split-string cluster "[ ,|]+" t))
                    (unless (assoc flag alist)
                      (push (cons flag desc) alist)))))))
          (nreverse alist)))

      (defun mr-x/tldr--example-flags (raw)
        "Return the flags used by RAW's examples as a list of (SHORT . LONG).
      Either half may be nil.  tldr writes a flag as `{{[-s|--long]}}'; when
      that pairs a bundled cluster with a list of long options, the two are
      zipped back into one entry per flag."
        (let ((found nil))
          (dolist (line (split-string raw "\n"))
            (when (string-match "\\``\\(.*\\)`\\'" line)
              (let ((command (match-string 1 line))
                    (start 0))
                ;; Flags written as tldr option placeholders.
                (while (string-match "{{\\[\\(-[^]|]+\\)|\\(--[^]]+\\)\\]}}" command start)
                  (setq start (match-end 0))
                  (let ((short (match-string 1 command))
                        (long (match-string 2 command)))
                    (if (string-match-p " " long)
                        (let ((shorts (cdr (string-to-list short)))
                              (longs (split-string long " " t)))
                          (while (and shorts longs)
                            (push (cons (string ?- (pop shorts)) (pop longs)) found)))
                      (push (cons short long) found))))
                ;; Bare flags, outside any placeholder.
                (dolist (token (split-string
                                (replace-regexp-in-string "{{.*?}}" " " command) " " t))
                  (cond ((string-match-p "\\`--[A-Za-z][A-Za-z0-9-]*\\'" token)
                         (push (cons nil token) found))
                        ((string-match-p "\\`-[A-Za-z0-9]\\'" token)
                         (push (cons token nil) found)))))))
          (delete-dups (nreverse found))))

      ;;; Rendering

      (defun mr-x/tldr--ins (text face)
        (insert (propertize text 'face face)))

      (defun mr-x/tldr--heading (text)
        (mr-x/tldr--ins (concat text "\n") 'mr-x/tldr-heading))

      (defun mr-x/tldr--prose (text face)
        "Insert TEXT in FACE, giving any `code' span the code face instead."
        (let ((start 0))
          (while (string-match "`\\([^`]+\\)`" text start)
            (mr-x/tldr--ins (substring text start (match-beginning 0)) face)
            (mr-x/tldr--ins (match-string 1 text) 'mr-x/tldr-code)
            (setq start (match-end 0)))
          (mr-x/tldr--ins (substring text start) face)))

      (defun mr-x/tldr--insert-command (command)
        "Insert COMMAND, highlighting its flags and substitution points."
        (let ((start 0) (len (length command)))
          (while (< start len)
            (if (string-match "{{\\(.*?\\)}}" command start)
                ;; Read everything out of the match data up front: the inner
                ;; `string-match' below overwrites it, and reading `match-end'
                ;; afterwards would move point backwards and loop forever.
                (let ((before (substring command start (match-beginning 0)))
                      (inner (match-string 1 command))
                      (next (match-end 0)))
                  (mr-x/tldr--ins before 'mr-x/tldr-command)
                  (if (string-match "\\`\\[\\(-[^]|]+\\)|\\(--[^]]+\\)\\]\\'" inner)
                      (mr-x/tldr--ins (match-string 1 inner) 'mr-x/tldr-flag)
                    (mr-x/tldr--ins inner 'mr-x/tldr-placeholder))
                  (setq start next))
              (mr-x/tldr--ins (substring command start) 'mr-x/tldr-command)
              (setq start len)))
          (insert "\n")))

      (defun mr-x/tldr--insert-header (raw)
        "Insert the command name and one-line description parsed from RAW."
        (dolist (line (split-string raw "\n"))
          (cond
           ((string-match "\\`# +\\(.*\\)" line)
            (insert "\n  ")
            (mr-x/tldr--ins (concat (match-string 1 line) "\n\n") 'mr-x/tldr-title))
           ((string-match "\\`> +\\(.*\\)" line)
            ;; The "More information" line is a URL; the man page supersedes it.
            (unless (string-prefix-p "More information" (match-string 1 line))
              (insert "  ")
              (mr-x/tldr--prose (match-string 1 line) 'mr-x/tldr-description)
              (insert "\n"))))))

      (defun mr-x/tldr--insert-examples (raw)
        "Insert the EXAMPLES section parsed from RAW."
        (let ((examples nil) (label nil))
          (dolist (line (split-string raw "\n"))
            (cond
             ((string-match "\\`- +\\(.*?\\):?\\'" line)
              (setq label (match-string 1 line)))
             ((string-match "\\``\\(.*\\)`\\'" line)
              (push (cons label (match-string 1 line)) examples))))
          (when examples
            (insert "\n")
            (mr-x/tldr--heading "EXAMPLES")
            (dolist (example (nreverse examples))
              (insert "\n  ")
              (mr-x/tldr--prose (concat (car example) ":") 'mr-x/tldr-description)
              (insert "\n\n    ")
              (mr-x/tldr--insert-command (cdr example))))))

      (defun mr-x/tldr--insert-synopsis (man)
        (let ((lines (seq-remove (lambda (l) (string-empty-p (string-trim l)))
                                 (mr-x/tldr--man-section man "SYNOPSIS"))))
          (when lines
            (insert "\n")
            (mr-x/tldr--heading "SYNOPSIS")
            (dolist (line lines)
              (insert "  ")
              (mr-x/tldr--insert-command (string-trim-left line))))))

      (defun mr-x/tldr--insert-flags (raw man)
        "Insert a FLAGS section: the flags RAW's examples use, explained from MAN."
        (let ((used (mr-x/tldr--example-flags raw))
              (known (mr-x/tldr--man-flags man)))
          (when used
            (insert "\n")
            (mr-x/tldr--heading "FLAGS")
            (dolist (pair used)
              (let* ((short (car pair))
                     (long (cdr pair))
                     (label (mapconcat #'identity (delq nil (list short long)) ", "))
                     (desc (or (cdr (assoc short known)) (cdr (assoc long known)))))
                (mr-x/tldr--ins (concat "  " label) 'mr-x/tldr-flag)
                (if desc
                    (progn
                      (insert (make-string (max 1 (- 24 (length label))) ?\s))
                      (mr-x/tldr--ins (concat desc "\n") 'mr-x/tldr-description))
                  (insert "\n")))))))

      (defun mr-x/tldr--insert-man (man)
        "Insert MAN, restyled with this buffer's own faces rather than Man-mode's."
        (dolist (line (split-string man "\n"))
          (cond
           ;; Running header and footer, e.g. "WC(1) ... WC(1)".
           ((string-match-p "\\`[A-Za-z0-9_.-]+([0-9n][A-Za-z]*)" line) nil)
           ((string-match-p "\\`[A-Z][A-Z0-9 ]*\\'" line)
            ;; man already leaves a blank line above each heading.
            (unless (eq (char-before (1- (point))) ?\n) (insert "\n"))
            (mr-x/tldr--heading line))
           (t
            (let ((text (if (string-match "\\`     " line) (substring line 3) line)))
              (if (string-match mr-x/tldr--option-re text)
                  (progn
                    (mr-x/tldr--ins (substring text 0 (match-end 2)) 'mr-x/tldr-flag)
                    (mr-x/tldr--ins (concat (substring text (match-end 2)) "\n")
                                    'mr-x/tldr-description))
                (mr-x/tldr--ins (concat text "\n") 'mr-x/tldr-description)))))))

      ;;; Commands

      (defun mr-x/tldr-show-man ()
        "Append the full manual for this buffer's command, below the tldr page."
        (interactive)
        (cond
         (mr-x/tldr--man-shown
          (goto-char mr-x/tldr--man-shown)
          (when (get-buffer-window (current-buffer)) (recenter 0))
          (message "Manual already shown"))
         ((not mr-x/tldr--command) (user-error "No command in this buffer"))
         (t
          (let ((man (mr-x/tldr--man mr-x/tldr--command))
                (inhibit-read-only t))
            (unless man (user-error "No man page for %s" mr-x/tldr--command))
            (goto-char (point-max))
            (insert "\n")
            (let ((start (point)))
              (mr-x/tldr--heading "MANUAL")
              (mr-x/tldr--insert-man man)
              (setq mr-x/tldr--man-shown start)
              (goto-char start)
              (when (get-buffer-window (current-buffer)) (recenter 0)))))))

      (defvar mr-x/tldr-mode-map
        (let ((map (make-sparse-keymap)))
          (define-key map (kbd "m") #'mr-x/tldr-show-man)
          map)
        "Keymap for `mr-x/tldr-mode'.")

      (define-derived-mode mr-x/tldr-mode special-mode "tldr"
        "Major mode for the `*tldr*' buffer.")

      (with-eval-after-load 'evil
        (evil-define-key 'normal mr-x/tldr-mode-map (kbd "m") #'mr-x/tldr-show-man))

      (defun mr-x/tldr (command)
        "Show practical examples for the shell COMMAND.
      Completes over every tldr page.  `m' appends the full man page below."
        (interactive
         (list (completing-read "tldr: " (process-lines "tldr" "--list")
                                nil t nil nil (thing-at-point 'symbol t))))
        (let ((raw (mr-x/tldr--page command))
              (man (mr-x/tldr--man command)))
          (unless (or raw man)
            (user-error "No tldr page and no man page for %s" command))
          (mr-x/tldr--sync-faces)
          (with-current-buffer (get-buffer-create "*tldr*")
            (let ((inhibit-read-only t))
              (erase-buffer)
              (if raw
                  (progn (mr-x/tldr--insert-header raw)
                         (mr-x/tldr--insert-synopsis man)
                         (mr-x/tldr--insert-examples raw)
                         (mr-x/tldr--insert-flags raw man))
                (mr-x/tldr--ins (concat command "\n") 'mr-x/tldr-title)
                (mr-x/tldr--ins "No tldr page; showing the manual.\n"
                                'mr-x/tldr-description))
              (mr-x/tldr-mode)
              (setq mr-x/tldr--command command
                    mr-x/tldr--man-shown nil)
              (unless raw (mr-x/tldr-show-man))
              (goto-char (point-min)))
            (pop-to-buffer (current-buffer)))))

      (mr-x/leader-def
        "t" '(mr-x/sandbox-test-env :wk "Test environment")
        "?" '(:ignore t :wk "lookup")
        "? ?" '(mr-x/rig-lookup :wk "Rig (C-u: browse)")
        "? e" '(mr-x/elisp-lookup :wk "Elisp")
        "? d" '(osx-dictionary-search-word-at-point :wk "Dictionary (at point)")
        "? D" '(osx-dictionary-search-input :wk "Dictionary (type word)")
        "? t" '(mr-x/tldr :wk "tldr (examples)")
        "? m" '(consult-man :wk "Man (search all pages)")
        "? c" '(mr-x/docs :wk "Code docs")
        "I" '(mr-x/insert-file-at-point :wk "Insert file path")
        "q" '(mr-x/quick-ask :wk "Quick question (AI)")
        "Q" '(mr-x/quick-ask-toggle :wk "Quick Ask focus/hide"))

      ;; Search commands under SPC C-s
      (mr-x/leader-def
        "C-s" '(:ignore t :wk "search")
        "C-s h" '(consult-org-heading :wk "Org headings"))

      ;; LSP commands under SPC ;
      (mr-x/leader-def
        ";" '(:ignore t :wk "LSP")
        "; s" '(consult-lsp-symbols :wk "Search symbol")
        "; S" '(consult-lsp-symbols :wk "Search symbol (global)")
        "; d" '(lsp-find-definition :wk "Find definition")
        "; D" '(lsp-find-declaration :wk "Find declaration")
        "; r" '(lsp-find-references :wk "Find references")
        "; i" '(lsp-find-implementation :wk "Find implementation")
        "; t" '(lsp-goto-type-definition :wk "Type definition")
        "; R" '(lsp-rename :wk "Rename")
        "; a" '(lsp-execute-code-action :wk "Code action")
        "; f" '(lsp-format-buffer :wk "Format buffer")
        "; F" '(lsp-format-region :wk "Format region")
        "; o" '(lsp-organize-imports :wk "Organize imports")
        "; h" '(lsp-describe-thing-at-point :wk "Describe at point")
        "; H" '(lsp-ui-doc-glance :wk "Doc glance")
        "; e" '(lsp-ui-flycheck-list :wk "Error list")
        "; p" '(lsp-ui-peek-find-definitions :wk "Peek definition")
        "; P" '(lsp-ui-peek-find-references :wk "Peek references")
        "; l" '(lsp :wk "Start LSP")
        "; q" '(lsp-disconnect :wk "Disconnect LSP")
        "; w" '(lsp-restart-workspace :wk "Restart workspace")
        "; I" '(:ignore t :wk "Imenu")
        "; I i" '(consult-imenu :wk "Imenu")
        "; I I" '(lsp-ui-imenu :wk "LSP Imenu")
        "; I t" '(lsp-treemacs-symbols :wk "Symbol tree"))

  )

    (defun mr-x/org-agenda-day ()
      (interactive)
      (org-agenda nil "a"))

    (defun mr-x/org-agenda-custom ()
      (interactive)
      (org-agenda nil "c"))

    (defun mr-x/org-agenda-dashboard ()
      (interactive)
      (org-agenda nil "d"))

    (defun mr-x/org-agenda-focus ()
      (interactive)
      (org-agenda nil "f"))

    (defun mr-x/org-agenda-focus-no-habits ()
      (interactive)
      (org-agenda nil "F"))

    (defun mr-x/org-agenda-full ()
      (interactive)
      (org-agenda nil "v"))



  ;; Drawings come the other way: BOOX Notes exports sync into
  ;; ~/calliope/notes and `calliope-notes-send-newest' (SPC . n) drops the
  ;; latest one into an agent-shell chat.  lisp/calliope-notes.el.
  (require 'calliope-notes)

  (defvar mr-x/calliope-launch-script
    (expand-file-name "~/.dotfiles/macos/scripts/calliope-wake.sh")
    "Path to the launcher that (re)starts emx on CALLIOPE (`... emx').")

  (defvar mr-x/calliope-emx-timeout 30
    "Seconds to wait for CALLIOPE's emx frame to connect after a launch.")

  (defun mr-x/calliope-frame ()
    "Return the CALLIOPE tty frame (the sole non-graphic frame), or nil.
CALLIOPE connects via `emx' as an `emacsclient -t' tty; the main
Emacs frames are all graphic, so the lone non-graphic frame is it.
Its existence means emx is running on the tablet."
    (seq-find (lambda (f) (not (display-graphic-p f))) (frame-list)))

  (defun mr-x/calliope--await-frame (callback deadline)
    "Poll for the CALLIOPE frame until DEADLINE, then call CALLBACK with it.
Re-schedules itself once a second; gives up (with a message) past DEADLINE."
    (let ((frame (mr-x/calliope-frame)))
      (cond
       (frame (funcall callback frame))
       ((time-less-p deadline (current-time))
        (message "emx didn't connect within %ss — check the tablet"
                 mr-x/calliope-emx-timeout))
       (t (run-with-timer 1 nil #'mr-x/calliope--await-frame callback deadline)))))

  (defun mr-x/calliope-ensure-frame (callback)
    "Ensure emx is running on CALLIOPE, then call CALLBACK with its frame.
If emx is already up, CALLBACK runs immediately. Otherwise launch emx
and, once the launcher exits cleanly, poll until the tty frame appears
(up to `mr-x/calliope-emx-timeout' seconds) before calling CALLBACK.
A failed launch (tablet unreachable) aborts with a message."
    (let ((frame (mr-x/calliope-frame)))
      (if frame
          (funcall callback frame)
        (message "emx not running on CALLIOPE — launching...")
        (let ((proc (start-process "calliope-emx" "*calliope-emx*"
                                   mr-x/calliope-launch-script "emx")))
          (set-process-sentinel
           proc
           (lambda (p _event)
             (when (memq (process-status p) '(exit signal))
               (if (zerop (process-exit-status p))
                   (mr-x/calliope--await-frame
                    callback
                    (time-add (current-time)
                              (seconds-to-time mr-x/calliope-emx-timeout)))
                 (message "Couldn't launch emx on CALLIOPE — tablet unreachable? (see *calliope-emx*)")))))))))

  (defun mr-x/calliope-display-buffer (buffer)
    "Wake CALLIOPE if needed, then display BUFFER full-frame on her e-ink.
BUFFER is a buffer or name. Async: the send happens once she's connected."
    (let ((buf (get-buffer buffer)))
      (mr-x/calliope-ensure-frame
       (lambda (frame)
         (with-selected-frame frame
           (switch-to-buffer buf)
           (delete-other-windows))
         (message "Sent %s to CALLIOPE" (buffer-name buf))))))

  (defun mr-x/calliope-send-buffer (&optional buffer)
    "Send BUFFER (default: current buffer) to CALLIOPE, waking her if asleep."
    (interactive)
    (mr-x/calliope-display-buffer (get-buffer (or buffer (current-buffer)))))

  (defun mr-x/calliope-send-scratch ()
    "Send the shared *global-scratch* buffer to CALLIOPE, waking her if asleep."
    (interactive)
    (let ((buf (get-buffer-create "*global-scratch*")))
      (with-current-buffer buf
        (unless (derived-mode-p 'org-mode)
          (org-mode)
          (insert mr-x/global-scratch-header)
          (goto-char (point-max))))
      (mr-x/calliope-display-buffer buf)))

  (defun mr-x/calliope--send-agenda-view (key label)
    "Build agenda custom-command KEY inside CALLIOPE's frame (waking if needed).
Rendered inside CALLIOPE's frame so window layout and dimensions match
the e-ink, not the Mac.  LABEL is only for the echo-area confirmation."
    (mr-x/calliope-ensure-frame
     (lambda (frame)
       (with-selected-frame frame
         (org-agenda nil key))
       (message "Sent %s to CALLIOPE" label))))

  ;; Landscape e-ink is short and can't scroll, so the full Focus view is
  ;; split into two that each fit — see the "T"/"D" custom commands above.
  (defun mr-x/calliope-send-tasks ()
    "Show the compact CALLIOPE tasks view (Do Today + Do Next) on the e-ink."
    (interactive)
    (mr-x/calliope--send-agenda-view "T" "tasks"))

  (defun mr-x/calliope-send-day ()
    "Show the CALLIOPE day view (Schedule timeline + Deadlines) on the e-ink."
    (interactive)
    (mr-x/calliope--send-agenda-view "D" "day"))

  (defun mr-x/calliope--scroll-edge (edge)
    "Jump CALLIOPE's visible window to EDGE (`top' or `bottom').
Acts on whatever buffer her tty frame is currently showing, not on a
buffer we pick here — the tablet is dumb glass, so \"scroll it\" means
\"scroll what is on the e-ink\".  With emx down there is nothing on the
panel to move, so this reports instead of launching it."
    (let ((frame (mr-x/calliope-frame)))
      (if (not frame)
          (message "emx isn't running on CALLIOPE — nothing on the e-ink to scroll")
        (let ((window (frame-selected-window frame)))
          (with-selected-window window
            (goto-char (if (eq edge 'top) (point-min) (point-max)))
            (recenter (if (eq edge 'top) 0 -1)))
          (message "CALLIOPE: %s of %s"
                   (if (eq edge 'top) "top" "bottom")
                   (buffer-name (window-buffer window)))))))

  (defun mr-x/calliope-goto-top ()
    "Scroll CALLIOPE's e-ink to the top of the buffer she is showing (evil `gg')."
    (interactive)
    (mr-x/calliope--scroll-edge 'top))

  (defun mr-x/calliope-goto-bottom ()
    "Scroll CALLIOPE's e-ink to the bottom of the buffer she is showing (evil `G')."
    (interactive)
    (mr-x/calliope--scroll-edge 'bottom))

  (defun mr-x/calliope-mirror ()
    "Live-mirror CALLIOPE's screen onto the Mac via scrcpy (boox-mirror.sh).
Same action as Cmd+Shift+B (skhd) and the `boox' shell alias.  Launched
async so the scrcpy window outlives this command; USB preferred, Wi-Fi
adb fallback — see the script."
    (interactive)
    (start-process "boox-mirror" "*boox-mirror*"
                   (expand-file-name "~/.dotfiles/macos/scripts/boox-mirror.sh"))
    (message "Launching CALLIOPE mirror (scrcpy)..."))



(winner-mode 1)



(use-package persistent-scratch
  :ensure t
  :config
  (setq persistent-scratch-scratch-buffer-p-function
        (lambda ()
          (string-match-p "\\*\\(scratch\\|global-scratch\\)\\(<[0-9]+>\\)?\\*"
                          (buffer-name))))

  ;; C-x C-s in a scratch buffer has nothing to write to disk, so instead of
  ;; the useless "no file" save, snapshot every scratch buffer to the
  ;; persistent-scratch store on demand.  This is belt-and-suspenders on top
  ;; of the 5-min autosave + kill-emacs save: a save you can *feel*.
  (defun mr-x/save-buffer-or-persist-scratch (orig-fn &rest args)
    "Snapshot scratch buffers via `persistent-scratch'; else save normally."
    (if (and persistent-scratch-scratch-buffer-p-function
             (funcall persistent-scratch-scratch-buffer-p-function))
        (progn
          (persistent-scratch-save)
          (set-buffer-modified-p nil)
          (message "Scratch snapshotted → %s"
                   (abbreviate-file-name persistent-scratch-save-file)))
      (apply orig-fn args)))
  (advice-add 'save-buffer :around #'mr-x/save-buffer-or-persist-scratch)

  ;; persistent-scratch saves via `rename-file', which lsp-mode advises to
  ;; send a blocking workspace/willRenameFiles to the *current buffer's*
  ;; server.  When the idle timer fires in a TS buffer, ts-ls's broad
  ;; filters match var/persistent-scratch.el and a slow tsserver times the
  ;; save out ("Timeout while waiting for response").  The scratch store is
  ;; never a project file, so skip the LSP round-trip.
  (defun mr-x/persistent-scratch-save-no-lsp-rename (orig-fn &rest args)
    "Run `persistent-scratch-save' without lsp-mode's rename-file hook."
    (defvar lsp-apply-edits-after-file-operations) ; dynamic even pre-lsp
    (let ((lsp-apply-edits-after-file-operations nil))
      (apply orig-fn args)))
  (advice-add 'persistent-scratch-save :around
              #'mr-x/persistent-scratch-save-no-lsp-rename)

  :hook (elpaca-after-init . (lambda () (persistent-scratch-setup-default))))



  (defvar mr-x/session-file
    (expand-file-name "session-state.el" user-emacs-directory)
    "File to store session state before daemon restart.")

  (defvar mr-x/session-workspace-file
    (expand-file-name "session-workspace.el" user-emacs-directory)
    "The open-convo list saved at the same moment as `mr-x/session-file'.
`mr-x/restore-session-state' resumes these after a restart, so the
layout and the convo set always come from one capture.")

  (defun mr-x/--buffer-restore-spec (buffer)
    "Return a restore-spec for BUFFER, or nil for plain buffers.
Each spec is a list whose car is a type tag dispatched on at restore time.
Stateful buffers (vterm, agent-shell, etc.) that can't survive a daemon
restart are reconstructed by their respective restore handler.

Handlers in mr-x/--restore-buffer-from-spec must stay in sync with this."
    (with-current-buffer buffer
      (cond
       ((eq major-mode 'vterm-mode)
        `(vterm :dir ,default-directory))
       ((and (derived-mode-p 'agent-shell-mode) (eq (bound-and-true-p major-pane--excluded) t))
        '(excluded-agent))
       ((derived-mode-p 'agent-shell-mode)
        (when (fboundp 'agent-shell--state)
          (let ((session-id (ignore-errors
                              (map-nested-elt (agent-shell--state) '(:session :id)))))
            (when session-id
              (append (list 'agent-shell :dir default-directory)
                      (major-pane-workspace--entry buffer))))))
       ((eq major-mode 'project-dashboard-mode)
        (when (boundp 'project-dashboard--project-root)
          `(project-dashboard :project ,project-dashboard--project-root)))
       ((eq major-mode 'magit-status-mode)
        `(magit-status :dir ,default-directory))
       ((eq major-mode 'dired-mode)
        `(dired :dir ,default-directory))
       (t nil))))

  (defun mr-x/--serialize-window-tree (window)
    "Serialize WINDOW tree into a readable sexp of splits and buffer info."
    (if (window-live-p window)
        (list :type 'leaf
              :buffer (buffer-name (window-buffer window))
              :file (buffer-file-name (window-buffer window))
              :restore-spec (mr-x/--buffer-restore-spec (window-buffer window))
              :point (window-point window)
              :start (window-start window)
              :dedicated (window-dedicated-p window)
              :pane-mode (and (window-parameter window 'major-pane)
                              (major-pane-state-mode major-pane--state)))
      ;; Internal node — has children
      (let* ((horizontal (window-left-child window))
             (children (window-child-windows-recursive
                        (or horizontal (window-top-child window))))
             (sizes (mapcar (lambda (w)
                              (if horizontal
                                  (window-total-width w)
                                (window-total-height w)))
                            children)))
        (list :type 'split
              :direction (if horizontal :horizontal :vertical)
              :sizes sizes
              :children (mapcar #'mr-x/--serialize-window-tree children)))))

  (defun window-child-windows-recursive (first-child)
    "Return list of sibling windows starting from FIRST-CHILD."
    (let ((windows nil)
          (w first-child))
      (while w
        (push w windows)
        (setq w (window-next-sibling w)))
      (nreverse windows)))

  (defun mr-x/--session-frame-eligible-p (frame)
    "Whether FRAME is an ordinary visible top-level graphical editor frame.
The daemon's bootstrap terminal frame, tty client frames, iconified
frames, child frames (posframes and other popups), and minibuffer-only
frames are excluded.  This one predicate decides both the session
snapshot and the run-scoped crash capture, so they always agree."
    (and (frame-live-p frame)
         (eq (framep frame) 'ns)
         (eq (frame-visible-p frame) t)
         (null (frame-parameter frame 'parent-frame))
         (not (eq (frame-parameter frame 'minibuffer) 'only))))

  (defun mr-x/--session-eligible-frames ()
    "Frames the session snapshot covers, in `frame-list' order."
    (filtered-frame-list #'mr-x/--session-frame-eligible-p))

  (defun mr-x/--session-frame-key (frame)
    "Return FRAME's stable restore key, assigning one on first use.
The key lives in a frame parameter so reconstruction can reapply it and
yabai placement can join on it instead of on titles or creation order."
    (or (frame-parameter frame 'mr-x/restore-key)
        (let ((key (format "frame-%s"
                           (substring (md5 (format "%s-%s-%s" (emacs-pid)
                                                   (float-time) (random)))
                                      0 12))))
          (set-frame-parameter frame 'mr-x/restore-key key)
          key)))

  (defun mr-x/--session-frame-keys ()
    "Restore keys of the currently eligible frames."
    (mapcar #'mr-x/--session-frame-key (mr-x/--session-eligible-frames)))

  (defun mr-x/--session-frames ()
    "Serialize every eligible frame: restore key, geometry, and window tree."
    (mapcar (lambda (f)
              (list :restore-key (mr-x/--session-frame-key f)
                    :left (frame-parameter f 'left)
                    :top (frame-parameter f 'top)
                    :width (frame-parameter f 'width)
                    :height (frame-parameter f 'height)
                    :fullscreen (frame-parameter f 'fullscreen)
                    :window-tree (mr-x/--serialize-window-tree
                                  (frame-root-window f))))
            (mr-x/--session-eligible-frames)))

  (defun mr-x/save-session-state ()
    "Save conversations and matching frame state through the shared capture path."
    (interactive)
    (when major-pane-workspace-inhibit-save (user-error "Workspace restoration is still running"))
    (let ((entries (major-pane-workspace--collect)))
      (mr-x/session-capture entries)
      (major-pane-workspace--save-history entries)
      (message "Session saved: %d frames" (length (car mr-x/session-capture-last)))))

  (defun mr-x/--collect-tree-buffers (tree)
    "Collect all buffer names from a serialized window TREE."
    (if (eq (plist-get tree :type) 'leaf)
        (list (plist-get tree :buffer))
      (apply #'append
             (mapcar #'mr-x/--collect-tree-buffers
                     (plist-get tree :children)))))

  (defun mr-x/session-state-summary ()
    "Return a human-readable summary of saved session state."
    (if (not (file-exists-p mr-x/session-file))
        "No session state file"
      (with-temp-buffer
        (insert-file-contents mr-x/session-file)
        (let* ((data (read (current-buffer))))
          (mapconcat
           (lambda (fd)
             (let ((bufs (mr-x/--collect-tree-buffers
                          (plist-get fd :window-tree))))
               (format "Frame [%dx%d]: %s"
                       (plist-get fd :width) (plist-get fd :height)
                       (string-join bufs " | "))))
           data "\n")))))

  (defun mr-x/--restore-buffer-from-spec (spec)
    "Reconstruct a stateful buffer from SPEC. Returns the new buffer or nil.
Signal handler errors; nil means no handler could reconstruct the buffer.
Either way the caller shows a note in that window."
    (condition-case err
        (pcase (car spec)
          ('vterm
           (when (require 'vterm nil t)
             (let ((default-directory (or (plist-get (cdr spec) :dir)
                                          default-directory)))
               (let ((buffer (save-window-excursion (vterm (generate-new-buffer-name "*restored-vterm*")))))
                 (mr-x/crash-workspace-own-buffer buffer)))))
          ('excluded-agent
           (let* ((name "*Recovery: excluded background agent*")
                  (existing (get-buffer name))
                  (buffer (get-buffer-create name)))
             (unless existing
               (with-current-buffer buffer
                 (insert "This window showed an excluded background agent. It was intentionally not restarted.\n")
                 (special-mode))
               (mr-x/crash-workspace-own-buffer buffer))
             buffer))
          ('agent-shell
           (mr-x/crash-workspace-buffer (plist-get (cdr spec) :agent)
                                        (plist-get (cdr spec) :session-id)))
          ('project-dashboard
           (when (fboundp 'project-dashboard-open)
             (save-window-excursion
               (project-dashboard-open (plist-get (cdr spec) :project)))
             (get-buffer (format "*Project: %s*"
                                 (file-name-nondirectory
                                  (directory-file-name
                                   (plist-get (cdr spec) :project)))))))
          ('magit-status
           (when (fboundp 'magit-status-setup-buffer)
             (let ((default-directory (plist-get (cdr spec) :dir)))
               (save-window-excursion (magit-status-setup-buffer)))))
          ('dired
           (dired-noselect (plist-get (cdr spec) :dir)))
          (_ nil))
      (error
       (error "Restore handler failed for %S: %s"
              (car spec) (error-message-string err)))))

  (defvar mr-x/--restore-skipped nil
    "Windows the running restore could not rebuild, as (BUFFER-NAME . REASON).")

  (defun mr-x/--restore-skipped-report ()
    "Log skipped windows to *Warnings* and return a short summary, or \"\".
The log never pops up: that would split the layout just restored."
    (let ((skipped (nreverse mr-x/--restore-skipped)))
      (setq mr-x/--restore-skipped nil)
      (if (null skipped)
          ""
        (let ((warning-minimum-level :error))
          (display-warning
           'crash-restore
           (mapconcat (lambda (s) (format "%s: %s" (car s) (cdr s))) skipped "\n")
           :warning))
        (format "; %d window%s not reopened (see *Warnings*)"
                (length skipped) (if (cdr skipped) "s" "")))))

  (defun mr-x/--restore-skip (name reason)
    "Record that the window showing NAME was not rebuilt because of REASON."
    (push (cons name reason) mr-x/--restore-skipped))

  (defun mr-x/--restore-note (name reason)
    "Record the skipped window for NAME and return a note buffer giving REASON."
    (mr-x/--restore-skip name reason)
    (let ((buffer (generate-new-buffer (format "*Not reopened: %s*" name))))
      (with-current-buffer buffer
        (insert (format "This window showed %s, which was not reopened.\n\n" name)
                (format "Reason: %s\n\n" reason)
                "Everything else was restored.  Nothing will retry this one.\n")
        (special-mode))
      (mr-x/crash-workspace-own-buffer buffer)))

  (defun mr-x/--restore-leaf-buffer (tree)
    "Return the live buffer leaf TREE showed, or signal why there is none."
    (let* ((file (plist-get tree :file))
           (buf-name (plist-get tree :buffer))
           (spec (plist-get tree :restore-spec))
           (buf (cond
                 (file
                  (unless (file-exists-p file)
                    (error "Cannot restore buffer %S: file missing: %s" buf-name file))
                  (find-file-noselect file))
                 (spec (mr-x/--restore-buffer-from-spec spec))
                 (t (get-buffer buf-name)))))
      (unless (buffer-live-p buf)
        (error "Cannot restore buffer %S%s"
               buf-name (if spec (format ": handler %S returned no live buffer" (car spec))
                          ": no saved file, restore handler, or live buffer")))
      buf))

  (defun mr-x/--restore-window-tree (window tree)
    "Restore TREE into WINDOW, splitting as needed.
Each leaf must resolve its saved file, restore-spec, or existing buffer name.
A leaf that cannot gets a note saying why, never another buffer, so one bad
window never costs the rest.  Quitting still stops the whole restore."
    (if (eq (plist-get tree :type) 'leaf)
        (let* ((reason nil)
               (buf (condition-case err
                        (mr-x/--restore-leaf-buffer tree)
                      (error (setq reason (error-message-string err)) nil))))
          (if reason
              (set-window-buffer window (mr-x/--restore-note (plist-get tree :buffer) reason))
            (set-window-buffer window buf)
            (set-window-point window (or (plist-get tree :point) 1))
            (set-window-start window (or (plist-get tree :start) 1))
            (set-window-dedicated-p window (plist-get tree :dedicated))
            (when (plist-get tree :pane-mode)
              (set-window-parameter window 'major-pane t)
              (set-window-parameter window 'mr-x/restored-pane-mode (plist-get tree :pane-mode)))))
      ;; Split node
      (let* ((direction (plist-get tree :direction))
             (children-data (plist-get tree :children))
             (sizes (plist-get tree :sizes))
             (total (apply #'+ sizes))
             (windows (list window)))
        ;; Create splits for each child after the first
        (dotimes (i (1- (length children-data)))
          (let* ((size (nth (1+ i) sizes))
                 (fraction (- (round (* (/ (float size) total)
                                        (if (eq direction :horizontal)
                                            (window-total-width window)
                                          (window-total-height window)))))))
            (condition-case err
                (push (split-window (car (last windows))
                                    fraction
                                    (if (eq direction :horizontal) 'right 'below))
                      windows)
              (error
               (dolist (name (mr-x/--collect-tree-buffers (nth (1+ i) children-data)))
                 (mr-x/--restore-skip name (error-message-string err)))
               (setq children-data
                     (append (seq-take children-data (1+ i))
                             (list nil)
                             (nthcdr (+ i 2) children-data)))))))
        (setq children-data (delq nil children-data)
              windows (nreverse windows))
        ;; Recurse into each child
        (cl-loop for w in windows
                 for child in children-data
                 do (mr-x/--restore-window-tree w child)))))

  (defvar mr-x/session-restore-result nil)
  (defvar mr-x/session-restore-operation nil)

  (defun mr-x/--session-restore-workspace ()
    "The convo list saved with the layout, or nil when there is none."
    (when (file-exists-p mr-x/session-workspace-file)
      (mr-x/crash-capture--read mr-x/session-workspace-file)))

  (defun mr-x/--session-restore-report (result)
    "One-line summary of a session restore RESULT, naming failed convos."
    (let ((failed (plist-get result :failed)))
      (format "Session restore: %s%s" (plist-get result :status)
              (if failed
                  (format ", %d failed: %s" (length failed)
                          (mapconcat (lambda (e) (or (plist-get e :label)
                                                     (plist-get e :buffer-name)
                                                     (plist-get e :session-id)))
                                     failed ", "))
                ""))))

  (defun mr-x/restore-session-state (&optional layout-only)
    "Asynchronously restore the saved frames and resume the saved convos.
By default every convo open at save time is resumed, including ones not
shown in any window; open ones are skipped.  With LAYOUT-ONLY (prefix
argument interactively) restore just the frames and the convos they
show.  The restart script polls `mr-x/session-restore-result' before
placement."
    (interactive "P")
    (unless (file-exists-p mr-x/session-file) (user-error "No session state file found"))
    (when mr-x/crash-workspace-current (user-error "A workspace restore is already running"))
    (let ((session (mr-x/crash-restore-legacy-session
                    (mr-x/crash-capture--read mr-x/session-file)))
          (workspace (unless layout-only (mr-x/--session-restore-workspace))))
      (setq mr-x/session-restore-result '(:status pending) mr-x/--restore-skipped nil)
      (condition-case err
          (setq mr-x/session-restore-operation
                (mr-x/crash-workspace-start
                 (format "manual-restore-%s" (float-time)) workspace session
                 #'mr-x/--crash-replay-tree
                 (lambda (result)
                   (setq mr-x/session-restore-result result)
                   (message "%s%s" (mr-x/--session-restore-report result)
                            (mr-x/--restore-skipped-report))
                   (major-pane-workspace-request-save))))
        ((error quit)
         (setq mr-x/session-restore-result
               (list :status 'failed :errors (list (error-message-string err))))))
      (plist-get mr-x/session-restore-result :status)))

  (defun mr-x/cancel-session-restore ()
    "Cancel only the active manual session restore."
    (interactive)
    (when mr-x/session-restore-operation
      (mr-x/crash-workspace-cancel mr-x/session-restore-operation)))



  (require 'mr-x-crash-bundle)
  (require 'mr-x-crash-restore)
  (require 'mr-x-crash-workspace)

  (defvar mr-x/yabai-state-file
    (expand-file-name "yabai-state.json" user-emacs-directory)
    "Where emacs-restart-restore.sh save-yabai writes window→space state.")

  (defvar mr-x/session-autosave-timer nil
    "Idle timer that keeps the session snapshot fresh.")

  (defconst mr-x/--restart-restore-script
    (expand-file-name "~/.dotfiles/macos/scripts/emacs-restart-restore.sh"))

  (defvar mr-x/session-placement-last nil)

  (defun mr-x/--session-layout-signature (frames)
    "Return FRAMES without volatile cursor and scroll positions."
    (cl-labels ((tree (node)
                 (if (eq (plist-get node :type) 'leaf)
                     (cl-loop for (key value) on node by #'cddr
                              unless (memq key '(:point :start)) append (list key value))
                   (plist-put (copy-sequence node) :children
                              (mapcar #'tree (plist-get node :children))))))
      (mapcar (lambda (frame)
                (plist-put (copy-sequence frame) :window-tree
                           (tree (plist-get frame :window-tree)))) frames)))

  (defun mr-x/--session-save-legacy-placement (frames)
    "Refresh the compatibility yabai mirror on structural layout changes.
This remains separate from validated crash-bundle placement."
    (let ((signature (mr-x/--session-layout-signature frames)))
      (when (and (not noninteractive) frames
                 (not (equal signature mr-x/session-placement-last))
                 (not (get-process "yabai-autosave"))
                 (file-exists-p mr-x/--restart-restore-script))
        (let* ((process-environment
                (cons (concat "YABAI_STATE=" mr-x/yabai-state-file) process-environment))
               (process (start-process "yabai-autosave" nil mr-x/--restart-restore-script "save-yabai")))
          (setq mr-x/session-placement-last signature)
          (set-process-query-on-exit-flag process nil)
          (set-process-sentinel
           process (lambda (proc _event)
                     (when (memq (process-status proc) '(exit signal))
                       (unless (zerop (process-exit-status proc))
                         (message "Legacy Space snapshot failed: exit %d" (process-exit-status proc)))
                       (major-pane-workspace-request-save 0.25))))))))

  (defvar mr-x/session-capture-last nil
    "Last successfully published (frames workspace) pair in this daemon.")

  (defun mr-x/session-capture (entries)
    "Publish ENTRIES and one matching frame collection after a workspace event."
    (let* ((frames (mr-x/--session-frames))
           (pair (list frames entries)))
      (unless (equal pair mr-x/session-capture-last)
        (when (or frames entries mr-x/session-capture-last)
          (when (bound-and-true-p mr-x/crash-runtime--identity)
            (let ((result (mr-x/crash-runtime-capture
                           (lambda () frames) nil #'mr-x/--session-frame-keys
                           (lambda () entries))))
              (unless (eq (plist-get result :status) 'committed)
                (error "Crash capture was not committed: %s"
                       (or mr-x/crash-runtime--last-error result)))))
          ;; The legacy mirror and picker history use this collection too.
          (make-directory (file-name-directory mr-x/session-file) t)
          (mr-x/crash-capture--write mr-x/session-file frames)
          (mr-x/crash-capture--write mr-x/session-workspace-file entries)
          (setq mr-x/session-capture-last (copy-tree pair))))
      (mr-x/--session-save-legacy-placement frames)))

  (defun mr-x/session-autosave ()
    "Explicitly flush the event-driven workspace capture."
    (major-pane-workspace--flush))

  (setq major-pane-workspace-capture-function #'mr-x/session-capture)

  (defun mr-x/--crash-store ()
    "The crash bundle store below `user-emacs-directory'."
    (expand-file-name "crash-state/" user-emacs-directory))

  (defun mr-x/--crash-legacy-p ()
    "Whether the pre-bundle flat snapshot still waits in the store.
It is read-only here: reviewable and discardable, never rewritten."
    (file-exists-p (expand-file-name "session-state.el" (mr-x/--crash-store))))

  (defun mr-x/--crash-active ()
    "Active bundle ID, or nil.  Store trouble never breaks the splash."
    (condition-case nil
        (and (file-directory-p (expand-file-name "bundles" (mr-x/--crash-store)))
             (mr-x/crash-bundle-active (mr-x/--crash-store)))
      (error nil)))

  (defun mr-x/crash-pending-p ()
    "Non-nil when a crash bundle or the legacy flat snapshot awaits review."
    (or (mr-x/--crash-active) (mr-x/--crash-legacy-p)))

  (defun mr-x/crash-pending-count ()
    "How many recoveries await review: pending bundles plus a legacy snapshot."
    (+ (condition-case nil
           (if (file-directory-p (expand-file-name "bundles" (mr-x/--crash-store)))
               (length (mr-x/crash-bundle-pending (mr-x/--crash-store)))
             0)
         (error 0))
       (if (mr-x/--crash-legacy-p) 1 0)))

  (defun mr-x/--crash-info ()
    "Plist describing what `SPC R' reviews now, or nil.
The newest pending bundle comes first; the legacy flat snapshot last."
    (let ((store (mr-x/--crash-store)))
      (cond
       ((mr-x/--crash-active)
        (let* ((id (mr-x/--crash-active))
               (directory (mr-x/crash-bundle-directory store id))
               (status (mr-x/crash-bundle-status directory))
               (session (expand-file-name "session-state.el" directory))
               (source (plist-get status :source-run)))
          (list :kind 'bundle :id id :directory directory :status status
                :phase (plist-get status :phase)
                :session (and (file-exists-p session) session)
                :report (expand-file-name "report.log" directory)
                :saved-at (format-time-string "%Y-%m-%d %H:%M"
                                              (or (plist-get source :started-at) 0))
                :pid (plist-get source :pid)
                :summary (if (file-exists-p session)
                             ;; Dynamic shadow so the summary reads the bundle copy.
                             (let ((mr-x/session-file session))
                               (mr-x/session-state-summary))
                           "no restorable session captured (diagnostics only)"))))
       ((mr-x/--crash-legacy-p)
        (let ((session (expand-file-name "session-state.el" store))
              (stderr (expand-file-name "stderr.log" store)))
          (list :kind 'legacy :session session :phase 'pending-frames
                :report (and (file-exists-p stderr) stderr)
                :saved-at (format-time-string
                           "%Y-%m-%d %H:%M"
                           (file-attribute-modification-time (file-attributes session)))
                :summary (let ((mr-x/session-file session))
                           (mr-x/session-state-summary))))))))

  (defun mr-x/--crash-excerpt (info)
    "Short diagnostic excerpt for the splash: the newest command error
records of a bundle, or the tail of a legacy stderr snapshot."
    (let ((report (plist-get info :report)))
      (when (and report (file-exists-p report))
        (with-temp-buffer
          (insert-file-contents report)
          (if (eq (plist-get info :kind) 'bundle)
              (when (progn (goto-char (point-min))
                           (search-forward "== latest command errors (tail) ==\n" nil t))
                (let ((start (point))
                      (end (if (search-forward "\n== recent messages" nil t)
                               (match-beginning 0)
                             (point-max))))
                  (goto-char end)
                  (forward-line -12)
                  (string-trim (buffer-substring (max start (point)) end))))
            (goto-char (point-max))
            (skip-chars-backward "\n")
            (forward-line -12)
            (string-trim-right (buffer-substring (point) (point-max))))))))

  (defun mr-x/--crash-section ()
    "Propertized crash report block for the splash buffer."
    (let* ((info (mr-x/--crash-info))
           (phase (plist-get info :phase))
           (excerpt (mr-x/--crash-excerpt info))
           (last-error (plist-get (plist-get info :status) :last-error))
           (more (1- (mr-x/crash-pending-count)))
           (keys (concat (pcase phase
                           ('pending-frames "[r] restore layout   ")
                           ('cleanup-pending "[r] retry cleanup   ")
                           ('pending-yabai "[r] placement pending, not implemented   ")
                           (_ ""))
                         "[d] full report   [x] discard   [q] quit")))
      (concat
       (propertize "── CRASH REPORT ─────────────────────────────────\n"
                   'face 'error)
       (propertize (if (eq (plist-get info :kind) 'bundle)
                       (format "%s · run started %s · pid %s · %s\n"
                               (plist-get info :id) (plist-get info :saved-at)
                               (or (plist-get info :pid) "unknown") phase)
                     (format "legacy snapshot · state saved %s\n"
                             (plist-get info :saved-at)))
                   'face 'warning)
       (plist-get info :summary) "\n"
       (when (and excerpt (not (string-empty-p excerpt)))
         (concat "\n" (propertize excerpt 'face 'shadow) "\n"))
       (when last-error
         (concat "\n" (propertize (format "last attempt: %s" last-error) 'face 'error) "\n"))
       (when (> more 0)
         (propertize (format "\n%d more pending after this one\n" more) 'face 'warning))
       "\n"
       (propertize keys 'face 'success))))

  (defvar mr-x/crash-review-map
    (let ((m (make-sparse-keymap)))
      (define-key m (kbd "r") #'mr-x/crash-restore)
      (define-key m (kbd "d") #'mr-x/crash-open-log)
      (define-key m (kbd "x") #'mr-x/crash-discard)
      m)
    "Keys active in the splash while reviewing a crash.")

  (defun mr-x/--crash-review-bind ()
    "Make r/d/x work in the splash regardless of evil state."
    (use-local-map (make-composed-keymap mr-x/crash-review-map
                                         (current-local-map)))
    (when (fboundp 'evil-local-set-key)
      (dolist (state '(normal motion))
        (evil-local-set-key state (kbd "r") #'mr-x/crash-restore)
        (evil-local-set-key state (kbd "d") #'mr-x/crash-open-log)
        (evil-local-set-key state (kbd "x") #'mr-x/crash-discard)
        (evil-local-set-key state (kbd "q") #'quit-window))))

  (defun mr-x/--crash-clear-splash ()
    "Drop the crash section/hint from the splash and re-render."
    (when-let ((buf (get-buffer "*fetch*")))
      (with-current-buffer buf
        (setq mr-x/fetch--extra nil)
        (when mr-x/fetch--logo
          (mr-x/fetch--render)
          (mr-x/fetch--layout)))))

  (defun mr-x/crash-recovery ()
    "Review the newest pending crash on the splash: evidence + actions."
    (interactive)
    (if (not (mr-x/crash-pending-p))
        (message "No crash state to review")
      (switch-to-buffer (mr-x/fetch-buffer))
      (setq mr-x/fetch--extra (mr-x/--crash-section))
      (if mr-x/fetch--logo
          (progn (mr-x/fetch--render)
                 (mr-x/fetch--layout))
        (let ((inhibit-read-only t))
          (goto-char (point-max))
          (insert "\n" mr-x/fetch--extra "\n")))
      (mr-x/--crash-review-bind)))

  (defvar mr-x/--crash-restore-active nil
    "Bundle ID whose recovery operation is running; one at a time.")

  (defun mr-x/--crash-replay-tree (frame tree)
    "Replay TREE into FRAME starting from its single live window."
    (with-selected-frame frame
      (delete-other-windows)
      (mr-x/--restore-window-tree (frame-selected-window frame) tree)))

  (defun mr-x/--crash-frames-with-keys (keys &optional owner)
    "Live frames whose restore key is one of KEYS."
    (cl-remove-if-not
     (lambda (f) (and (member (frame-parameter f 'mr-x/restore-key) keys)
                      (or (null owner) (equal (frame-parameter f 'mr-x/recovery-owner) owner))))
     (frame-list)))

  (defun mr-x/--crash-after-consume (splash-frame)
    "Show the next pending crash, or clear the splash and bury it."
    (if (mr-x/crash-pending-p)
        (mr-x/crash-recovery)
      (mr-x/--crash-clear-splash)
      (when (frame-live-p splash-frame)
        (lower-frame splash-frame))))

  (defvar mr-x/--crash-restore-operation nil)

  (defun mr-x/--crash-restore-missing (result)
    "One line naming RESULT's conversations that did not resume, or nil."
    (when-let ((failed (plist-get result :failed)))
      (mapconcat (lambda (f)
                   (format "%s (%s %s): %s"
                           (or (plist-get f :label) "unlabeled") (plist-get f :agent)
                           (plist-get f :session-id) (plist-get f :error)))
                 failed "; ")))

  (defun mr-x/--crash-restore-done (info splash-frame result)
    "Publish the settled RESULT without consuming incomplete recovery evidence.
Frames that came back stay up even when some conversations did not: those
windows hold placeholders, the bundle returns to `pending-frames' with the
missing conversations in :last-error, and nothing is consumed, so they can
still be recovered from the evidence."
    (let* ((directory (plist-get info :directory))
           (status (mr-x/crash-bundle-status directory))
           (leaked (append (plist-get result :leaked) (plist-get result :agent-leaks)))
           (missing (mr-x/--crash-restore-missing result))
           (skipped (mr-x/--restore-skipped-report))
           (restored-frames (mapcar (lambda (f) (list :restore-key (plist-get f :restore-key)
                                                     :window-id nil))
                                    (plist-get result :frames))))
      (unwind-protect
          (cond
           ((not (eq (plist-get result :status) 'restored))
            (mr-x/crash-bundle-transition
             directory 'restoring-frames (if leaked 'cleanup-pending 'pending-frames)
             :last-error (format "%S" (plist-get result :errors)) :residual-resources leaked)
            (mr-x/crash-recovery)
            (message "Recovery failed; evidence kept: %S%s" (plist-get result :errors) skipped))
           (missing
            (mr-x/crash-bundle-transition
             directory 'restoring-frames 'pending-frames
             :restored-frames restored-frames
             :last-error (format "Not resumed: %s" missing))
            (when (frame-live-p splash-frame)
              (lower-frame splash-frame))
            (message "Workspace restored: %d frames; %d conversation(s) not resumed, evidence kept%s"
                     (length (plist-get result :frames)) (length (plist-get result :failed)) skipped))
           (t
            (mr-x/crash-bundle-transition
             directory 'restoring-frames 'pending-yabai :restored-frames restored-frames)
            (if (plist-get status :yabai-required)
                (message "Conversations and frames restored; Space placement remains pending%s" skipped)
              (mr-x/crash-bundle-transition directory 'pending-yabai 'complete)
              (mr-x/crash-bundle-consume (mr-x/--crash-store) (plist-get info :id))
              (mr-x/--crash-after-consume splash-frame)
              (message "Workspace restored: %d frames%s" (length (plist-get result :frames)) skipped))))
        (setq mr-x/--crash-restore-active nil mr-x/--crash-restore-operation nil
              major-pane-workspace-inhibit-save nil)
        (major-pane-workspace-request-save))))

  (defun mr-x/--crash-restore-bundle (info)
    "Restore verified conversations before replaying the bundle's frames."
    (let* ((id (plist-get info :id)) (directory (plist-get info :directory))
           (status (mr-x/crash-bundle-status directory))
           (phase (plist-get status :phase))
           (owner (cons id (plist-get status :attempt)))
           (splash-frame (selected-frame)))
      (when (or mr-x/--crash-restore-active mr-x/crash-workspace-current)
        (user-error "A workspace recovery is already running"))
      (pcase phase
        ((or 'cleanup-pending 'restoring-frames)
         (let* ((keys (mapcar (lambda (fd) (plist-get fd :restore-key))
                              (mr-x/crash-capture--read (plist-get info :session))))
                (agent-leaks (mr-x/crash-workspace-cleanup owner)))
           (dolist (f (mr-x/--crash-frames-with-keys keys owner))
             (ignore-errors (delete-frame f t)))
           (let ((left (append agent-leaks
                               (mapcar (lambda (f) (frame-parameter f 'mr-x/restore-key))
                                       (mr-x/--crash-frames-with-keys keys owner)))))
             (mr-x/crash-bundle-transition
              directory phase (if left 'cleanup-pending 'pending-frames)
              :residual-resources left :last-error "Interrupted attempt cleanup")
             (mr-x/crash-recovery)
             (message (if left "Cleanup incomplete; retry cleanup" "Cleanup complete; retry recovery")))))
        ('pending-frames
         (let* ((data (mr-x/crash-workspace-read-bundle directory))
                (session (car data)) (workspace (cadr data))
                (attempt (1+ (plist-get status :attempt))))
           ;; Fail before creating resources or changing status on bad evidence.
           (mr-x/crash-workspace--entries workspace session)
           (mr-x/crash-bundle-transition directory 'pending-frames 'restoring-frames
                                         :owner (list :run-id (getenv "MR_X_EMACS_RUN_ID") :pid (emacs-pid))
                                         :attempt attempt)
           (setq mr-x/--crash-restore-active id major-pane-workspace-inhibit-save t
                 mr-x/--restore-skipped nil)
           (condition-case err
               (let ((operation
                      (mr-x/crash-workspace-start
                       (cons id attempt) workspace session #'mr-x/--crash-replay-tree
                       (lambda (result) (mr-x/--crash-restore-done info splash-frame result)))))
                 (when mr-x/--crash-restore-active
                   (setq mr-x/--crash-restore-operation operation)))
             ((error quit)
              (mr-x/--crash-restore-done
               info splash-frame (list :status 'failed :errors (list (error-message-string err))))))))
        (_ (user-error "Bundle %s is %s; restore is not available" id phase)))))

  (defun mr-x/--crash-restore-legacy (info)
    "Rebuild frames from the legacy flat snapshot; no placement is attempted."
    (let* ((splash-frame (selected-frame))
           (session (mr-x/crash-restore-legacy-session
                     (mr-x/crash-capture--read (plist-get info :session))))
           (result (mr-x/crash-restore-frames session #'mr-x/--crash-replay-tree))
           (skipped (mr-x/--restore-skipped-report)))
      (if (eq (plist-get result :status) 'restored)
          (progn
            (dolist (name '("session-state.el" "yabai-state.json" "stderr.log"))
              (let ((file (expand-file-name name (mr-x/--crash-store))))
                (when (file-exists-p file) (delete-file file))))
            (mr-x/--crash-after-consume splash-frame)
            (message "Legacy session restored: %d frames (no placement)%s"
                     (length (plist-get result :frames)) skipped))
        (message "Legacy restore failed; snapshot kept: %S" (plist-get result :errors)))))

  (defun mr-x/crash-restore ()
    "Rebuild the frames of the crash under review as one attempt.
Frames are created with a nil `client' parameter so this works from the
splash and through emacsclient alike.  On failure every frame this attempt
made is deleted and the evidence stays; the review shows why."
    (interactive)
    (let ((info (mr-x/--crash-info)))
      (unless info (user-error "No crash state"))
      (if (eq (plist-get info :kind) 'bundle)
          (mr-x/--crash-restore-bundle info)
        (mr-x/--crash-restore-legacy info))))

  (defun mr-x/crash-open-log ()
    "Open the full report of the crash under review, read-only."
    (interactive)
    (let ((info (mr-x/--crash-info)))
      (unless (and info (plist-get info :report) (file-exists-p (plist-get info :report)))
        (user-error "No report file for this crash"))
      (view-file (plist-get info :report))))

  (defun mr-x/crash-discard ()
    "Discard the crash under review, then show the next pending one."
    (interactive)
    (let ((info (mr-x/--crash-info)))
      (unless info (user-error "No crash state"))
      (if (eq (plist-get info :kind) 'bundle)
          (progn
            (when (equal mr-x/--crash-restore-active (plist-get info :id))
              (user-error "Recovery of %s is running" (plist-get info :id)))
            (condition-case err
                (mr-x/crash-bundle-discard (mr-x/--crash-store) (plist-get info :id))
              (error (user-error "Cannot discard %s: %s" (plist-get info :id)
                                 (error-message-string err)))))
        ;; Only the flat files: bundles share this directory now.
        (dolist (name '("session-state.el" "yabai-state.json" "stderr.log"))
          (let ((file (expand-file-name name (mr-x/--crash-store))))
            (when (file-exists-p file) (delete-file file)))))
      (if (mr-x/crash-pending-p)
          (mr-x/crash-recovery)
        (mr-x/--crash-clear-splash))
      (message "Crash state discarded")))

  (with-eval-after-load 'general
    (mr-x/leader-def
      "R" '(mr-x/crash-recovery :wk "crash recovery")))

  ;; Daemon-only wiring: keep the session snapshot fresh.  Crash detection
  ;; itself lives in the launcher path (mr-x-crash-runtime); a daemon started
  ;; without the helper gets no run directory and therefore no bundles.
  (when (daemonp)
    (when (timerp mr-x/session-autosave-timer)
      (cancel-timer mr-x/session-autosave-timer))
    (setq mr-x/session-autosave-timer nil))



(use-package helpful
  :ensure t)

(global-set-key (kbd "C-h v") #'helpful-variable)
(global-set-key (kbd "C-h k") #'helpful-key)
(global-set-key (kbd "C-h x") #'helpful-command)



(use-package devdocs
  :ensure t
  :commands (devdocs-lookup devdocs-install devdocs-update-all)
  :config
  ;; Gruvbox styling for shr (applies to devdocs, eww, etc.)
  (custom-set-faces
   '(shr-h1 ((t (:foreground "#fb4934" :weight bold :height 1.4))))
   '(shr-h2 ((t (:foreground "#fabd2f" :weight bold :height 1.2))))
   '(shr-h3 ((t (:foreground "#b8bb26" :weight bold :height 1.1))))
   '(shr-h4 ((t (:foreground "#8ec07c" :weight bold))))
   '(shr-code ((t (:foreground "#fe8019" :background "#3c3836"))))
   '(shr-link ((t (:foreground "#83a598" :underline t))))
   '(devdocs-code-block ((t (:background "#3c3836" :extend t)))))
  (add-hook 'devdocs-mode-hook
            (lambda ()
              (setq-local shr-max-width 90)
              (setq-local shr-use-fonts nil)
              (setq-local shr-bullet "  • ")
              (display-line-numbers-mode 1))))

;; html buffers carry inline js, so lookups search all three docsets
;; instead of whichever one got remembered buffer-locally first
(add-hook 'web-mode-hook
          (lambda () (setq-local devdocs-current-docs
                                 '("javascript" "dom" "html"))))

;; The lookup itself is ours: `SPC ? c' (lisp/mr-x-docs.el) searches every
;; installed docset at once and renders a digest in the tldr layout.
;; devdocs.el stays the downloader (`devdocs-install', `devdocs-update-all').
(require 'mr-x-docs)



(use-package link-hint
  :ensure t
  :config
  (require 'agent-shell-link-hint))



(use-package which-key
  :ensure t
  :config
  (which-key-mode)
  (setq which-key-separator " → ")
  (setq which-key-idle-delay 1)
  (setq which-key-sort-order 'which-key-prefix-then-key-order)
  (setq which-key-max-display-columns 4)
  (setq which-key-add-column-padding 2)

  ;; Hide noisy digit-argument entries (0-9)
  (push '(("\\`[0-9]\\'" . "digit-argument") . t) which-key-replacement-alist))



;; vundo renders Emacs' native undo history as a tree.  Arrow keys move
;; between nodes and the buffer updates live, so a branch abandoned earlier
;; is reachable without blindly alternating undo and redo.
(use-package vundo
  :ensure t
  :commands (vundo)
  :config
  (setq vundo-glyph-alist vundo-unicode-symbols))

(with-eval-after-load 'general
  (mr-x/leader-def
    "U" '(vundo :wk "undo tree")))



    (use-package evil-collection
      :ensure t
      :after evil
      :init
      ;; RET submits in both normal and insert state in REPL-like buffers
      ;; (agent-shell, cider, ...); S-RET still inserts a newline.
      ;; evil-collection 2.0 (2026-09-11) removed
      ;; `evil-collection-repl-submit-state' in favour of these overrides.
      (setq evil-collection-binding-overrides
            '((repl-submit  :state (normal insert))
              (repl-newline :enabled nil)))
      :config
      (evil-collection-init))

  (use-package evil-org
    :ensure t
    :after org
    :hook (org-mode . evil-org-mode)
    :config
    (require 'evil-org-agenda)
    (evil-org-agenda-set-keys))

  (use-package evil-snipe
    :ensure t
    :after evil
    :config
    (evil-snipe-mode +1)
    (evil-snipe-override-mode +1))  ;; Replace default f/F/t/T with snipe

  (use-package evil-nerd-commenter
    :ensure t
    :after evil
    :config
    (define-key evil-normal-state-map "gc" 'evilnc-comment-operator)
    (define-key evil-visual-state-map "gc" 'evilnc-comment-operator)
    (global-set-key (kbd "s-/") 'evilnc-comment-or-uncomment-lines))

  (use-package evil-visual-mark-mode
    :ensure t
    :after evil
    :config
    (evil-visual-mark-mode))

  (use-package bm
    :ensure t
    :demand t
    :init
    (setq bm-repository-file (expand-file-name "bm-repository" user-emacs-directory))
    (setq bm-buffer-persistence t)
    (setq bm-restore-repository-on-load t)
    :config
    (setq bm-cycle-all-buffers t)
    (setq bm-highlight-style 'bm-highlight-only-fringe)
    (add-hook 'after-init-hook 'bm-repository-load)
    (add-hook 'kill-buffer-hook 'bm-buffer-save)
    (add-hook 'kill-emacs-hook 'bm-buffer-save)
    (add-hook 'kill-emacs-hook 'bm-repository-save)
    (add-hook 'after-save-hook 'bm-buffer-save)
    (add-hook 'find-file-hook 'bm-buffer-restore)
    (add-hook 'after-revert-hook 'bm-buffer-restore)

    ;; Pure-visual line highlight — "look here" marks, NOT navigable.
    ;; Distinct from bm marks (which cycle with SPC m n/p): these are just
    ;; a persistent full-line highlight you toggle on/off. Per-session only
    ;; (overlays don't survive restart, unlike bm's repository).
    ;; Loud red face — intentionally louder than `region' (visual mode) so
    ;; these marks grab attention rather than blend in.
    (defface mr-x-line-highlight
      '((t :background "#fb4934" :foreground "#1d2021" :weight bold :extend t))
      "Face for pure-visual attention-grabbing line highlights.")
    (defun mr-x/highlight-line-toggle ()
      "Toggle a persistent full-line highlight on the current line."
      (interactive)
      (let ((ov (seq-find (lambda (o) (overlay-get o 'mr-x-hl))
                          (overlays-at (line-beginning-position)))))
        (if ov
            (delete-overlay ov)
          (let ((o (make-overlay (line-beginning-position)
                                 (min (point-max) (1+ (line-end-position))))))
            (overlay-put o 'mr-x-hl t)
            (overlay-put o 'face 'mr-x-line-highlight)))))

    (defun mr-x/highlight-line-clear-buffer ()
      "Remove all pure-visual line highlights in the current buffer."
      (interactive)
      (remove-overlays (point-min) (point-max) 'mr-x-hl t))

    ;; Gruvbox palette to cycle through — each entry is (BACKGROUND . FOREGROUND).
    (defvar mr-x-line-highlight-colors
      '(("#fb4934" . "#1d2021")   ; red
        ("#fe8019" . "#1d2021")   ; orange
        ("#fabd2f" . "#1d2021")   ; yellow
        ("#b8bb26" . "#1d2021")   ; green
        ("#83a598" . "#1d2021")   ; blue
        ("#d3869b" . "#1d2021"))  ; purple
      "Cycle of (BACKGROUND . FOREGROUND) pairs for `mr-x-line-highlight'.")
    (defvar mr-x-line-highlight-color-index 0
      "Index into `mr-x-line-highlight-colors' for the current color.")
    (defun mr-x/highlight-line-cycle-color ()
      "Cycle `mr-x-line-highlight' to the next color; recolors all marks live."
      (interactive)
      (setq mr-x-line-highlight-color-index
            (% (1+ mr-x-line-highlight-color-index)
               (length mr-x-line-highlight-colors)))
      (let ((pair (nth mr-x-line-highlight-color-index
                       mr-x-line-highlight-colors)))
        (set-face-attribute 'mr-x-line-highlight nil
                            :background (car pair) :foreground (cdr pair))
        (message "Line highlight color: %s" (car pair))))

    (with-eval-after-load 'general
      (mr-x/leader-def
        "m" '(:ignore t :wk "bookmarks")
        "m m" '(bm-toggle :wk "toggle bookmark")
        "m n" '(bm-next :wk "next bookmark")
        "m p" '(bm-previous :wk "prev bookmark")
        "m l" '(bm-show-all :wk "list all bookmarks")
        "m h" '(mr-x/highlight-line-toggle :wk "toggle line highlight")
        "m H" '(mr-x/highlight-line-clear-buffer :wk "clear line highlights")
        "m c" '(mr-x/highlight-line-cycle-color :wk "cycle highlight color"))))

  (use-package bookmark+
    :ensure (:host github :repo "emacsmirror/bookmark-plus")
    :after general
    :config
    (defun mr-x/bookmark-edit-location (bookmark)
      "Edit the target (file/dir path or URL) of BOOKMARK, then save.
Prompts for BOOKMARK by name, defaults the new value to its current
target, and updates the correct field: URL bookmarks store their
target in `location', file/dired bookmarks in `filename'. For
file/dired bookmarks the remembered point-context is cleared, so the
jump lands on the new target instead of trying to relocate to text
from the old one. The change is persisted with `bookmark-save'."
      (interactive (list (bookmark-completing-read "Edit bookmark")))
      (bookmark-maybe-load-default-file)
      (if (bmkp-url-bookmark-p bookmark)
          (let ((new (read-string "New URL: "
                                  (bookmark-prop-get bookmark 'location))))
            (bookmark-prop-set bookmark 'location new)
            (message "Bookmark %S -> %s" bookmark new))
        (let* ((current (or (bookmark-get-filename bookmark) ""))
               (new (expand-file-name (read-file-name "New location: " nil current))))
          (bookmark-prop-set bookmark 'filename new)
          ;; Old point-context is meaningless once the target changes.
          (bookmark-prop-set bookmark 'front-context-string nil)
          (bookmark-prop-set bookmark 'rear-context-string nil)
          (bookmark-prop-set bookmark 'position nil)
          (message "Bookmark %S -> %s" bookmark new)))
      (bookmark-save))
    (mr-x/leader-def
      "m s" '(bookmark-set :wk "set named bookmark")
      "m j" '(bookmark-jump :wk "jump to bookmark")
      "m e" '(mr-x/bookmark-edit-location :wk "edit bookmark target")
      "m d" '(bookmark-delete :wk "delete bookmark")
      "m L" '(bookmark-bmenu-list :wk "list named bookmarks")
      "m u" '(bmkp-url-target-set :wk "set URL bookmark")))


(require 'mr-x-bookmark-popup)

(defun mr-x/run-quietly (label &rest command)
  "Run COMMAND without blocking; report a failure as LABEL in the echo area."
  (let ((buffer (generate-new-buffer (format " *%s*" label)))
        ;; The selected buffer may be remote; these commands are for this Mac.
        (default-directory (expand-file-name "~/")))
    (make-process
     :name label :buffer buffer :noquery t
     :connection-type 'pipe
     :command command
     :sentinel (lambda (proc _event)
                 (unless (process-live-p proc)
                   (unless (zerop (process-exit-status proc))
                     (message "%s failed: %s" label
                              (string-trim (with-current-buffer buffer (buffer-string)))))
                   (kill-buffer buffer))))))

(defun mr-x/hammerspoon-call (lua)
  "Run LUA in Hammerspoon without blocking; report a failure in the echo area."
  (mr-x/run-quietly "Hammerspoon call" "/opt/homebrew/bin/hs" "-t" "5" "-c" lua))

(defun mr-x/restart-yabai ()
  "Restart yabai (same as alt+shift+R in skhdrc)."
  (interactive)
  (mr-x/run-quietly "Restart yabai" "/opt/homebrew/bin/yabai" "--restart-service"))

(defun mr-x/restart-skhd ()
  "Restart skhd."
  (interactive)
  (mr-x/run-quietly "Restart skhd" "/opt/homebrew/bin/skhd" "--restart-service"))

(defun mr-x/reset-monitors ()
  "Point every monitor back at POLLUX (same as ctrl+alt+0 in skhdrc)."
  (interactive)
  (mr-x/run-quietly "Reset monitors"
                    (expand-file-name "~/.dotfiles/macos/scripts/monitor-mode.sh")
                    "reset"))

(defun mr-x/ipad-display-connect ()
  "Connect the iPad as a wireless display (Sidecar)."
  (interactive)
  (mr-x/run-quietly "Connect iPad display"
                    (expand-file-name "~/.dotfiles/macos/scripts/sidecar.sh")
                    "connect"))

(defun mr-x/ipad-display-disconnect ()
  "Disconnect the iPad wireless display (Sidecar)."
  (interactive)
  (mr-x/run-quietly "Disconnect iPad display"
                    (expand-file-name "~/.dotfiles/macos/scripts/sidecar.sh")
                    "disconnect"))

(defun mr-x/keymap-overlay-toggle ()
  "Show or hide the floating keymap overlay."
  (interactive)
  (mr-x/hammerspoon-call "keymapWidget.toggleOverlay()"))

(defun mr-x/keymap-overlay-toggle-drag ()
  "Turn mouse dragging of the keymap overlay on or off."
  (interactive)
  (mr-x/hammerspoon-call "keymapWidget.toggleDrag()"))

(defun mr-x/keymap-overlay-recenter ()
  "Put the keymap overlay back in the middle of its display."
  (interactive)
  (mr-x/hammerspoon-call "keymapWidget.recenterOverlay()"))

(defun mr-x/keymap-overlay-toggle-remember ()
  "Make the keymap overlay keep (or stop keeping) its dragged spot between summons."
  (interactive)
  (mr-x/hammerspoon-call "keymapWidget.toggleRememberPosition()"))

(defun mr-x/review-inbox-open ()
  "Open the Diff Haven review inbox, same as clicking the SketchyBar review item."
  (interactive)
  (require 'pr-workflow)
  (mr-x-review-alerts-click))

;; Not at bookmark load: that is before no-littering points at the real
;; file, and a non-empty list then keeps that file from ever loading.
(defun mr-x/bookmark-define-launchers ()
  "Add the command bookmarks to the saved ones."
  (dolist (entry '(("Keymap overlay: show or hide" . mr-x/keymap-overlay-toggle)
                   ("Keymap overlay: drag on or off" . mr-x/keymap-overlay-toggle-drag)
                   ("Keymap overlay: recenter" . mr-x/keymap-overlay-recenter)
                   ("Keymap overlay: remember spot on or off"
                    . mr-x/keymap-overlay-toggle-remember)
                   ("Restart yabai" . mr-x/restart-yabai)
                   ("Restart skhd" . mr-x/restart-skhd)
                   ("Reset monitors" . mr-x/reset-monitors)
                   ("iPad: connect" . mr-x/ipad-display-connect)
                   ("iPad: disconnect" . mr-x/ipad-display-disconnect)))
    (mr-x/bookmark-define-command (car entry) (cdr entry)))
  (mr-x/bookmark-define-command "Keymap explorer: open"
                                'mr-x/keymap-explorer-open t)
  (mr-x/bookmark-define-command "Review inbox: open"
                                'mr-x/review-inbox-open t))
(add-hook 'elpaca-after-init-hook #'mr-x/bookmark-define-launchers)


(use-package lispyville
  :ensure t
  :after evil
  :hook ((emacs-lisp-mode lisp-mode lisp-interaction-mode scheme-mode clojure-mode)
         . lispyville-mode)
  :config
  (lispyville-set-key-theme
   '(operators                        ; d/c/x/dd never unbalance parens
     c-w                              ; insert-state C-w deletes a balanced sexp
     (atom-movement normal visual)    ; w/b/e move by sexp atoms
     additional                       ; M-drag / wrap / splice helpers
     slurp/barf-lispy)))              ; > slurp, < barf



    (use-package dired
    :ensure nil  
    :commands (dired dired-jump)
    :after evil
    :config
    (setq dired-kill-when-opening-new-dired-buffer t)
    (setq insert-directory-program "gls")
    (setq dired-use-ls-dired t)
    (setq dired-listing-switches "-al --group-directories-first")
    (evil-define-key 'normal dired-mode-map
      "h" 'dired-up-directory
      "l" 'dired-find-file)

    ;; Bind Y in dired-mode-hook so it always wins over evil-collection
    (add-hook 'dired-mode-hook
      (lambda ()
        (evil-local-set-key 'normal "Y"
          (lambda () (interactive) (dired-copy-filename-as-kill 0)))))

    (defun mr-x/dired-setup ()
      (dired-hide-details-mode 1)
      (display-line-numbers-mode 1)
      ;; Show dotfiles in git repos, hide them elsewhere.
      ;; Remote: skip the .git walk — locate-dominating-file stats every
      ;; parent dir, each one a TRAMP round trip.
      (unless (file-remote-p default-directory)
        (unless (locate-dominating-file default-directory ".git")
          (dired-omit-mode 1))))
    (add-hook 'dired-mode-hook #'mr-x/dired-setup))

  (use-package dired-x
    :ensure nil 
    :after dired
    :config
    (setq dired-omit-files (rx (seq bol "."))))

  (add-hook 'dired-mode-hook
  	    (lambda () (setq-local dired-omit-verbose t)))
  (setq dired-omit-verbose nil)



    (use-package all-the-icons-dired
      :ensure t
      :init
      ;; Icons stat each file — over TRAMP that's a round trip per entry.
      (defun mr-x/all-the-icons-dired-maybe ()
        (unless (file-remote-p default-directory)
          (all-the-icons-dired-mode 1)))
      :hook (dired-mode . mr-x/all-the-icons-dired-maybe))

    (use-package dired-preview
      :ensure t
      :config
      (setq dired-preview-delay 0.2)
      (setq dired-preview-display-action-alist
            '((display-buffer-in-side-window)
              (side . right)
              (window-width . 0.5))))

    (use-package dwim-shell-command
      :ensure t
      :commands (dwim-shell-command dwim-shell-command-on-marked-files)
      :config
      (require 'dwim-shell-commands))

    (defun mr-x/dired-localsend ()
      "Add marked local Dired files, or the file at point, to LocalSend.
Choose the receiving device in LocalSend.  Invoke its executable directly:
the macOS Open With handoff can open the app without adding the files."
      (interactive)
      (unless (and (eq system-type 'darwin) (derived-mode-p 'dired-mode))
        (user-error "Use this command in a local macOS Dired buffer"))
      (when (file-remote-p default-directory)
        (user-error "Copy remote files locally before adding them to LocalSend"))
      (let ((files (dired-get-marked-files))
            (executable
             (seq-find #'file-executable-p
                       (list "/Applications/LocalSend.app/Contents/MacOS/LocalSend"
                             (expand-file-name
                              "~/Applications/LocalSend.app/Contents/MacOS/LocalSend")))))
        (unless executable
          (user-error "LocalSend is not installed in Applications"))
        (dolist (file files)
          (unless (and (not (file-remote-p file)) (file-readable-p file))
            (user-error "LocalSend needs a readable local file: %s" file)))
        (prog1
            (make-process :name "localsend" :buffer "*LocalSend handoff*"
                          :command (cons executable files)
                          :connection-type 'pipe :noquery t)
          (message "Opening %d item(s) in LocalSend" (length files)))))

    (setq display-line-numbers-type 'visual)
    (dolist (mode '(text-mode-hook prog-mode-hook conf-mode-hook Info-mode-hook))
      (add-hook mode (lambda () (display-line-numbers-mode 1))))

  (use-package tramp
    :ensure nil
    :defer t
    :config
    ;; PTY by default — gives remote hosts an interactive shell so TRAMP
    ;; can find a prompt.  Windows/ConPTY needs pipe mode to avoid escape
    ;; code pollution, so we scope that per-host via advice.
    (defun mr-x/tramp-windows-pipe-a (orig-fun vec)
      "Use pipe instead of PTY for hosts whose shell pollutes the PTY.
Windows/ConPTY emits escape codes; mrx runs zsh with a fancy PS1 that
TRAMP can't match under a PTY — both need pipe mode."
      (let ((tramp-process-connection-type
             (if (string-match-p "vengeance\\|100\\.67\\.67\\.61\\|mrx"
                                  (tramp-file-name-host vec))
                 nil    ; pipe — avoids ConPTY / fancy-prompt escape codes
               t)))    ; PTY  — interactive shell for other Linux hosts
        (funcall orig-fun vec)))
    (advice-add 'tramp-maybe-open-connection :around #'mr-x/tramp-windows-pipe-a)
    (setq tramp-use-ssh-controlmaster-options nil)
    ;; Don't let vc-mode check version control over TRAMP
    (setq vc-ignore-dir-regexp
          (format "%s\\|%s" vc-ignore-dir-regexp tramp-file-name-regexp))
    ;; Disable auto-revert for remote files
    (setq auto-revert-remote-files nil)
    ;; Disable projectile for remote files
    (defun mr-x/projectile-ignore-remote-a (orig-fn &rest args)
      "Skip `projectile-project-root' on remote files."
      (unless (file-remote-p default-directory)
        (apply orig-fn args)))
    (with-eval-after-load 'projectile
      (advice-add 'projectile-project-root :around #'mr-x/projectile-ignore-remote-a)))


  ;; Vertico + Consult + Orderless + Marginalia + Embark
  ;; (compat is declared early, near the elpaca bootstrap, so it's queued
  ;; before everything that depends on it.)

  ;; Search input and picker keys are shared with the Windows config.
  (require 'mr-x-minibuffer)

  (use-package vertico
    :ensure t
    :init
    (vertico-mode 1))

  (use-package orderless
    :ensure t
    :custom
    (completion-styles '(orderless basic))
    (completion-category-overrides '((file (styles basic partial-completion)))))

  (use-package marginalia
    :ensure t
    :init
    (marginalia-mode 1)
    :config
    ;; Bookmark+ URL bookmarks store the placeholder "   - no file -" in
    ;; `filename' and the real URL in `location', so marginalia's stock
    ;; annotator shows the placeholder.  Prefer `location' when filename
    ;; is missing or the bmkp placeholder.
    (defun mr-x/marginalia-annotate-bookmark (cand)
      "Like `marginalia-annotate-bookmark', but show URLs for bookmark+ URL bookmarks."
      (when-let* ((bm (assoc cand (bound-and-true-p bookmark-alist))))
        (marginalia--fields
         ((marginalia--bookmark-type bm) :width 10 :face 'marginalia-type)
         ((let ((file (bookmark-prop-get bm 'filename)))
            (if (or (null file) (string-match-p "- no file -" file))
                (or (bookmark-prop-get bm 'location) "")
              file))
          :truncate 0.5 :face 'marginalia-file-name))))
    (setf (alist-get 'bookmark marginalia-annotators)
          '(mr-x/marginalia-annotate-bookmark marginalia-annotate-bookmark builtin none)))

  (use-package consult
    :ensure t
    :bind (("C-s"     . consult-line)
           ("C-x b"   . consult-buffer)
           ("M-g g"   . consult-goto-line)
           ("M-g M-g" . consult-goto-line)
           ("M-s r"   . consult-ripgrep)
           ("M-s l"   . consult-line)
           ("M-s f"   . consult-find))
    :config
    ;; Use consult for xref
    (setq xref-show-xrefs-function #'consult-xref
          xref-show-definitions-function #'consult-xref)
    ;; Auto-preview in consult-imenu
    (consult-customize consult-imenu :preview-key 'any))

  (use-package embark
    :ensure t
    :bind (("s-r" . embark-act)
           ("s-;" . embark-dwim))
    :config
    (setq prefix-help-command #'embark-prefix-help-command
          ;; Keep Agent Recall's picker active while resuming the selected
          ;; session behind it; all other Embark actions still quit normally.
          embark-quit-after-action
          '((agent-recall-embark-resume . nil)
            (t . t)))

    ;; Use which-key popup instead of a buffer split for embark actions
    (defun embark-which-key-indicator ()
      "Embark indicator that shows actions via which-key popup."
      (lambda (&optional keymap targets prefix)
        (if (null keymap)
            (which-key--hide-popup-ignore-command)
          (which-key--show-keymap
           (if (eq (plist-get (car targets) :type) 'embark-become)
               "Become"
             (format "Act on %s '%s'"
                     (plist-get (car targets) :type)
                     (plist-get (car targets) :target)))
           (if prefix
               (lookup-key keymap prefix)
             keymap)
           nil nil t (lambda (binding)
                       (not (string-suffix-p "-argument" (cdr binding))))))))

    ;; An empty insert cursor (blank agent-shell prompt, whitespace) is its
    ;; own target, so s-r there opens an "insert here" menu instead of
    ;; finding nothing.  Last finder, and only when no word touches point.
    (defun mr-x/embark-target-insert-point ()
      "Target the bare insert cursor when nothing else is at point."
      (when (and (bound-and-true-p evil-local-mode)
                 (evil-insert-state-p)
                 (not (bounds-of-thing-at-point 'symbol))
                 (not buffer-read-only))
        `(insert-point "here" ,(point) . ,(point))))
    (defun mr-x/embark-insert-file-path (_target)
      "Insert a file path from the `SPC I' picker."
      (call-interactively #'mr-x/insert-file-at-point))
    (defun mr-x/embark-insert-from-kill-ring (_target)
      "Insert an earlier kill-ring entry."
      (call-interactively #'consult-yank-pop))
    (defvar-keymap mr-x/embark-insert-point-map
      :doc "Embark actions for an empty insert cursor."
      "f" #'mr-x/embark-insert-file-path
      "y" #'mr-x/embark-insert-from-kill-ring)
    (add-to-list 'embark-keymap-alist
                 '(insert-point mr-x/embark-insert-point-map))
    (add-to-list 'embark-target-finders #'mr-x/embark-target-insert-point t)

    (setq embark-indicators '(embark-which-key-indicator
                              embark-highlight-indicator
                              embark-isearch-highlight-indicator))

    ;; Short display names for project-dashboard embark actions
    (dolist (entry '(("m" . "project-dashboard--action-magit")
                     ("d" . "project-dashboard--action-dired")
                     ("v" . "project-dashboard--action-vterm")
                     ("a" . "project-dashboard--action-agent-shell")
                     ("f" . "project-dashboard--action-find-file")
                     ("RET" . "project-dashboard--action-open")))
      (push `((nil . ,(cdr entry))
              nil . ,(replace-regexp-in-string
                      "project-dashboard--action-" "" (cdr entry)))
            which-key-replacement-alist))

    ;; Plain-English labels for embark's cryptic meta-actions in the
    ;; which-key popup ("embark-become" tells you nothing).
    (dolist (entry '(("embark-become"           . "swap cmd, keep input")
                     ("embark-export"           . "export→editable buffer")
                     ("embark-collect"          . "snapshot candidate list")
                     ("embark-live"             . "live candidate list")
                     ("embark-act-all"          . "act on all/marked")
                     ("embark-select"           . "mark for act-all")
                     ("embark-toggle-quit"      . "toggle close-minibuffer")
                     ("embark-dired-jump"       . "dired at file")
                     ("embark-insert-relative-path" . "insert rel path")
                     ("embark-save-relative-path"   . "copy rel path")
                     ("embark-eval-replace"     . "eval, replace w/ result")
                     ("embark-bury-buffer"      . "send buffer to back")
                     ("mr-x/rig-lookup"         . "rig lookup")
                     ("embark-copy-file-to-clipboard" . "copy file→clipboard")
                     ("mr-x/embark-copy-buffer-path"  . "copy buffer path")
                     ("mr-x/embark-markup-file" . "markup in Preview")))
      (push `((nil . ,(format "\\`%s\\'" (car entry)))
              nil . ,(cdr entry))
            which-key-replacement-alist))

    ;; macOS file actions
    (defun embark-open-in-finder (file)
      "Reveal FILE in Finder."
      (call-process "open" nil 0 nil "-R" (expand-file-name file)))
    (defun embark-open-externally (file)
      "Open FILE with default macOS app."
      (call-process "open" nil 0 nil (expand-file-name file)))
    (defun embark-copy-file-to-clipboard (file)
      "Put FILE itself on the macOS clipboard, like Cmd+C on it in Finder.
Pasteable into Finder, Slack, Mail, etc.  (\"w\" copies the path as text.)"
      (call-process "osascript" nil 0 nil "-e"
                    (format "set the clipboard to POSIX file %S"
                            (expand-file-name file)))
      (message "Clipboard: %s" (abbreviate-file-name (expand-file-name file))))
    (define-key embark-file-map (kbd "O") #'embark-open-externally)
    (define-key embark-file-map (kbd "F") #'embark-open-in-finder)
    (define-key embark-file-map (kbd "P") #'embark-copy-file-to-clipboard)

    ;; M = mark it up: Preview is macOS's markup app.  Opening the file is
    ;; the whole feature; the second call just clicks View > Show Markup
    ;; Toolbar so the pen and shapes are already out.
    ;;
    ;; That click is UI scripting, which needs an Accessibility grant, and
    ;; Emacs does not have one that sticks -- so it goes through Hammerspoon
    ;; instead, which is already granted and already running.  The Lua polls
    ;; because `open' returns before Preview has the document up; it stops
    ;; as soon as either markup menu item exists (the item is named "Hide
    ;; Markup Toolbar" when the toolbar is already showing), or after ~6s.
    ;; No Hammerspoon, no `hs' on PATH: the file still opens, Cmd+Shift+A
    ;; shows the toolbar by hand.
    (defconst mr-x/embark-markup-lua
      (concat "local n=0 local t t=hs.timer.doEvery(0.3,function() n=n+1 "
              "local a=hs.application.get(\"Preview\") "
              "if a and (a:selectMenuItem({\"View\",\"Show Markup Toolbar\"}) "
              "or a:findMenuItem({\"View\",\"Hide Markup Toolbar\"})) then "
              "a:activate() t:stop() elseif n>20 then t:stop() end end)")
      "Lua run in Hammerspoon to raise Preview's Markup toolbar.")

    (defun mr-x/embark-markup-file (file)
      "Open FILE in Preview with the Markup toolbar showing."
      (call-process "open" nil 0 nil "-a" "Preview" (expand-file-name file))
      (if-let* ((hs (executable-find "hs")))
          (call-process hs nil 0 nil "-c" mr-x/embark-markup-lua)
        (message "Opened in Preview (Cmd+Shift+A for markup tools)")))
    (define-key embark-file-map (kbd "M") #'mr-x/embark-markup-file)

    ;; Y = copy the current buffer's file path, from anywhere in the buffer
    ;; (target doesn't matter).  The menu-item :filter hides Y entirely in
    ;; buffers with no file (minibuffer, dired, *scratch*...).
    (defun mr-x/embark-copy-buffer-path ()
      "Copy the absolute path of the file the current buffer is visiting."
      (interactive)
      (if buffer-file-name
          (progn (kill-new buffer-file-name)
                 (message "Copied: %s" (abbreviate-file-name buffer-file-name)))
        (user-error "Buffer isn't visiting a file")))
    (define-key embark-general-map (kbd "Y")
      '(menu-item "copy buffer path" mr-x/embark-copy-buffer-path
                  :filter (lambda (cmd) (and buffer-file-name cmd))))

    ;; d = code docs on the symbol at point (find-definition stays on RET/dwim)
    (define-key embark-identifier-map (kbd "d") #'mr-x/docs)
    (define-key embark-symbol-map (kbd "d") #'mr-x/docs)
    ;; Search the target text, then let the user choose an actual index entry.
    (add-to-list 'embark-target-injection-hooks
                 '(mr-x/docs embark--allow-edit))

    ;; ? = rig lookup on any target; embark injects the target into the
    ;; consult search, so it opens pre-filled with the thing at point.
    ;; allow-edit stops embark from auto-submitting the injected query —
    ;; without it consult-line RETs instantly and the live search never shows
    (define-key embark-general-map (kbd "?") #'mr-x/rig-lookup)
    (add-to-list 'embark-target-injection-hooks
                 '(mr-x/rig-lookup embark--allow-edit))

    ;; Hide which-key popup when embark action completes/aborts
    (advice-add #'embark--quit :after
                (lambda (&rest _) (which-key--hide-popup-ignore-command))))

  (use-package embark-consult
    :ensure t
    :after (embark consult)
    :hook (embark-collect-mode . consult-preview-at-point-mode))



  ;; with-editor must be configured BEFORE magit loads
  (use-package with-editor
    :ensure t
    :hook ((shell-mode . with-editor-export-editor)
           (eshell-mode . with-editor-export-editor)
           (term-exec . with-editor-export-editor)
           (vterm-mode . with-editor-export-editor))
    :config
    ;; Fix for daemon mode - explicitly set the emacsclient path
    (setq with-editor-emacsclient-executable
          "/opt/homebrew/opt/emacs-plus@31/bin/emacsclient"))

  ;; Pane-aware magit display: fullcolumn-most-v1 splits below the
  ;; selected window and deletes the rest of the column — invoked from
  ;; the major-pane, that demolishes the conversation (soft dedication
  ;; only blocks window REUSE, not split-and-delete).  From the pane,
  ;; route magit to another window instead; elsewhere, fullcolumn as usual.
  (defun mr-x/magit-display-buffer-pane-aware (buffer)
    "Display magit BUFFER, keeping it out of the major-pane."
    (if (window-parameter (selected-window) 'major-pane)
        (display-buffer buffer '((display-buffer-use-some-window)
                                 (inhibit-same-window . t)))
      (magit-display-buffer-fullcolumn-most-v1 buffer)))

  (use-package magit
    :ensure t
    :after with-editor
    :commands (magit-status magit-get-current-branch)
    :custom
    ;; Fullframe by default - magit takes over, restores on quit;
    ;; but never at the major-pane's expense (see wrapper above)
    (magit-display-buffer-function #'mr-x/magit-display-buffer-pane-aware)
    :init
    ;; Fix for daemon mode - set EDITOR globally so git uses emacsclient
    (setenv "EDITOR" "/opt/homebrew/opt/emacs-plus@31/bin/emacsclient")
    :bind
    (:map magit-mode-map
          ("s-<return>" . magit-diff-visit-worktree-file-other-window)))

  ;; Side-window magit for IDE-style peek
  (defun mr-x/magit-status-side-window ()
    "Open magit-status in a side window on the right."
    (interactive)
    (let ((magit-display-buffer-function
           (lambda (buffer)
             (display-buffer buffer
                             '((display-buffer-in-side-window)
                               (side . right)
                               (window-width . 0.4))))))
      (magit-status)))

  ;; Syntax highlighting in Magit diffs via delta
  (use-package magit-delta
    :ensure t
    :hook (magit-mode . magit-delta-mode)
    :config
    (setq magit-delta-delta-args '("--syntax-theme" "gruvbox-dark")))

  ;; diff-hl — inline git diff markers in the fringe
  (use-package diff-hl
    :ensure t
    :init
    ;; Remote dired: diff-hl runs git over the TRAMP connection per dir.
    (defun mr-x/diff-hl-dired-maybe ()
      (unless (file-remote-p default-directory)
        (diff-hl-dired-mode 1)))
    :hook ((prog-mode . diff-hl-mode)
           (text-mode . diff-hl-mode)
           (dired-mode . mr-x/diff-hl-dired-maybe)
           (magit-post-refresh . diff-hl-magit-post-refresh))
    :config
    (diff-hl-flydiff-mode 1))

  ;; diffview — render a unified patch as aligned, read-only panes
  (defun mr-x/diffview-visual-setup ()
    "Give Diffview full-line contrast without changing global diff faces."
    (setq-local truncate-lines t)
    (face-remap-add-relative 'diff-added '(:background "#2e3b2e"))
    (face-remap-add-relative 'diff-removed '(:background "#3b2626"))
    (face-remap-add-relative 'diff-changed '(:background "#3b3520")))

  (use-package diffview
    :ensure t
    :commands (diffview-current diffview-region diffview-message)
    :hook (diffview-mode . mr-x/diffview-visual-setup)
    :config
    ;; Diffview defines these in its ordinary mode map, which Evil's normal
    ;; state shadows.  Restore the package's intended review controls.
    (evil-define-key 'normal diffview--mode-map (kbd "q") #'diffview--quit)
    (evil-define-key 'normal diffview--mode-map (kbd "}") #'diffview--next-file)
    (evil-define-key 'normal diffview--mode-map (kbd "{") #'diffview--prev-file)
    (evil-define-key 'normal diffview--mode-map (kbd "l") #'diffview--align-windows))

  ;; treesit-fold — code folding via tree-sitter
  (use-package treesit-fold
    :ensure (:host github :repo "emacs-tree-sitter/treesit-fold")
    :hook ((prog-mode . treesit-fold-mode))
    :config
    (defhydra hydra-fold (:color pink :hint nil)
      "
 _o_: open   _c_: close   _t_: toggle   _O_: open all   _C_: close all   _q_: quit
"
      ("o" treesit-fold-open)
      ("c" treesit-fold-close)
      ("t" treesit-fold-toggle)
      ("O" treesit-fold-open-all)
      ("C" treesit-fold-close-all)
      ("q" nil :exit t))
    (evil-define-key 'normal prog-mode-map (kbd "z f") #'hydra-fold/body))

  ;; Hydra — persistent key hint popups
  (use-package hydra
    :ensure t
    :config

    ;; ── Window Management Hydra ──────────────────────────────────
    ;; Entered with SPC W (leader, capital W). Stay in the hydra to
    ;; resize/split/navigate repeatedly with single keys.
    (defhydra hydra-window (:hint nil :foreign-keys run)
      "
  ╭─ Window ─────────────────────────────────────────────────────────────────╮
   Navigate    Resize                  Split/Layout
   _h_: ←  _l_: →  _H_: shrink-h  _L_: grow-h  _s_: horizontal  _d_: delete  _=_: balance
   _j_: ↓  _k_: ↑  _J_: shrink-v  _K_: grow-v  _v_: vertical    _r_: rotate  _R_: rotate ←
                                                      _u_: undo    _o_: only
  ╰──────────────────────────────── _q_: quit ─────────────────────────────────╯"
      ("h" evil-window-left)
      ("j" evil-window-down)
      ("k" evil-window-up)
      ("l" evil-window-right)
      ("H" shrink-window-horizontally)
      ("J" shrink-window)
      ("K" enlarge-window)
      ("L" enlarge-window-horizontally)
      ("s" evil-window-split)
      ("v" evil-window-vsplit)
      ("=" balance-windows)
      ("o" delete-other-windows :exit t)
      ("d" evil-window-delete)
      ("u" winner-undo)
      ("r" mr-x/rotate-windows)
      ("R" (mr-x/rotate-windows '(4)))
      ("q" nil :exit t))

    ;; ── Text Zoom Hydra ──────────────────────────────────────────
    (defhydra hydra-zoom (:hint nil)
      "
  ╭─── Zoom ────────────────╮
   _+_/_=_: in   _-_: out   _0_: reset
  ╰──────── _q_: quit ──────╯"
      ("+" text-scale-increase)
      ("=" text-scale-increase)
      ("-" text-scale-decrease)
      ("0" (text-scale-set 0) :exit t)
      ("q" nil :exit t))

    ;; ── Music Assistant Hydra ────────────────────────────────────
    (defhydra hydra-music-assistant (:hint nil :foreign-keys run)
      "
  ╭─── Music Assistant ───────────────────────────────────────────╮
   Playback                    Queue             Session
   _SPC_: play/pause             _j_/_k_: select      _s_: search
   _p_/_n_: previous/next        _RET_: play          _P_: player
   _h_/_l_: seek -/+10s          _g_: refresh         _?_: help
   _-_/_+_/_=_: volume                              _q_: quit
  ╰───────────────────────────────────────────────────────────────╯"
      ("SPC" music-assistant-play-pause)
      ("p" music-assistant-previous)
      ("n" music-assistant-next)
      ("h" music-assistant-seek-backward)
      ("l" music-assistant-seek-forward)
      ("-" music-assistant-volume-down)
      ("+" music-assistant-volume-up)
      ("=" music-assistant-volume-up)
      ("j" music-assistant-queue-next)
      ("k" music-assistant-queue-previous)
      ("RET" music-assistant-play-selected)
      ("s" music-assistant-search :exit t)
      ("P" music-assistant-choose-player :exit t)
      ("g" music-assistant-refresh)
      ("?" describe-mode :exit t)
      ("q" music-assistant-quit :exit t))

    ;; Portal uses the existing SPC , dispatcher and its normal-state keys.
    ;; Leave the transient map before prompts or native page input take over.
    (defhydra hydra-portal (:hint nil :foreign-keys run)
      "
  ╭─── Portal ───────────────────────────────────────────────╮
   Navigate              Scroll             Find / Zoom
   _H_/_L_: back/forward   _j_/_k_: down/up     _/_/_?_: find
   _r_: reload            _h_/_l_: left/right  _n_/_N_: next/prev
   _o_: address/search    _d_/_u_: half page   _+_/_-_: zoom
   _t_: new page          _gg_/_G_: top/end    _0_: reset zoom
   _b_: open bookmark     _f_: link hints     _i_: enter page
   _B_: bookmark page
  ╰────────────────────── _q_: quit menu ────────────────────╯"
      ("H" portal-web-back)
      ("L" portal-web-forward)
      ("r" portal-web-reload)
      ("j" portal-web-scroll-down)
      ("k" portal-web-scroll-up)
      ("h" portal-web-scroll-left)
      ("l" portal-web-scroll-right)
      ("d" portal-web-scroll-half-down)
      ("u" portal-web-scroll-half-up)
      ("C-d" portal-web-scroll-half-down)
      ("C-u" portal-web-scroll-half-up)
      ("gg" portal-web-scroll-top)
      ("G" portal-web-scroll-bottom)
      ("/" portal-web-find :exit t)
      ("?" portal-web-find-backward :exit t)
      ("n" portal-web-find-next)
      ("N" portal-web-find-previous)
      ("+" portal-web-zoom-in)
      ("=" portal-web-zoom-in)
      ("-" portal-web-zoom-out)
      ("0" portal-web-zoom-reset)
      ("o" portal-web-load-url :exit t)
      ("t" portal-open-url :exit t)
      ("b" portal-web-bookmark-open :exit t)
      ("B" portal-web-bookmark-set :exit t)
      ("f" portal-web-hints :exit t)
      ("i" portal-input-focus :exit t)
      ("q" nil :exit t))

    ;; ── Org-Mode Hydra ──────────────────────────────────────────
    (defhydra hydra-org (:hint nil :foreign-keys run)
      "
  ╭─── Org ────────────────────────────────────────────────╮
   Navigate          Heading           Misc
   _n_: next heading   _H_: promote        _t_: cycle TODO
   _p_: prev heading   _L_: demote         _T_: set TODO keyword
   _u_: up heading     _K_: move up        _x_: toggle checkbox
   _N_: next visible   _J_: move down      _,_: set priority
   _P_: prev visible   _h_: promote tree   _:_: set tags
                      _l_: demote tree    _d_: deadline
                                         _s_: schedule
  ╰──────────────────────────── _q_: quit ─────────────────╯"
      ("n" org-next-visible-heading)
      ("p" org-previous-visible-heading)
      ("u" outline-up-heading)
      ("N" org-forward-heading-same-level)
      ("P" org-backward-heading-same-level)
      ("H" org-do-promote)
      ("L" org-do-demote)
      ("h" org-promote-subtree)
      ("l" org-demote-subtree)
      ("K" org-move-subtree-up)
      ("J" org-move-subtree-down)
      ("t" org-todo)
      ("T" org-todo :exit t)
      ("x" org-toggle-checkbox)
      ("," org-priority)
      (":" org-set-tags-command :exit t)
      ("d" org-deadline :exit t)
      ("s" org-schedule :exit t)
      ("q" nil :exit t))

    ;; ── Park Hydra ───────────────────────────────────────────────
    ;; SPC , in the parked-questions list (SPC c u l), dispatched by
    ;; `mr-x/mode-hydra'.  Same actions as the list's C-c keys, as
    ;; single letters.  Persistent: j/k still move between questions;
    ;; asking exits, dropping and redrawing stay.
    (defhydra hydra-park (:hint nil :foreign-keys run)
      "
  ╭─── Parked questions ─────────────────────────────────────╮
   At point                 All listed
   _h_: ask here              _H_: ask all here
   _f_: ask in a fork         _F_: ask all in one fork
   _d_: drop                  _g_: redraw
  ╰──────────────────────────────── _q_: quit ────────────────╯"
      ("h" syzygy-park-list-ask-here :exit t)
      ("f" syzygy-park-list-ask-fork :exit t)
      ("H" syzygy-park-list-ask-all-here :exit t)
      ("F" syzygy-park-list-ask-all-fork :exit t)
      ("d" syzygy-park-list-drop)
      ("g" syzygy-park-list-revert)
      ("q" nil :exit t))

    ;; ── Agent Shell Manager Hydra ─────────────────────────────
    (defhydra hydra-agent (:hint nil :foreign-keys run)
      "
  ╭─── Agent Shell Manager ──────────────────────────────────────────╮
   Navigate          Actions            Settings
   _j_: next           _c_: new shell       _m_: set mode
   _k_: prev           _i_: interrupt       _M_: set model
   _RET_: select       _K_: kill            _n_: set label
   _v_/_<S-return>_: peek   _r_: restart         _l_: toggle logging
   _p_: preview        _d_: delete killed   _t_: view traffic

   Frame/Filter
   _F_: toggle frame   _f_: cycle filter    _g_: refresh
  ╰──────────────────────────────── _q_: quit ────────────────────────╯"
      ("j" next-line)
      ("k" previous-line)
      ("RET" agent-shell-manager-select :exit t)
      ("v" agent-shell-manager-peek)
      ("<S-return>" agent-shell-manager-peek)
      ("p" agent-shell-manager-toggle-preview)
      ("c" agent-shell-manager-new)
      ("i" agent-shell-manager-interrupt)
      ("K" agent-shell-manager-kill)
      ("r" agent-shell-manager-restart)
      ("d" agent-shell-manager-delete-killed)
      ("m" agent-shell-manager-set-mode)
      ("M" agent-shell-manager-set-model)
      ("n" agent-shell-manager-set-label)
      ("l" agent-shell-manager-toggle-logging)
      ("t" agent-shell-manager-view-traffic :exit t)
      ("F" agent-shell-manager-toggle-frame)
      ("f" agent-shell-manager-cycle-filter)
      ("g" agent-shell-manager-refresh)
      ("q" nil :exit t))

    ;; ── Org-Agenda Hydra ──────────────────────────────────────
    (defun mr-x/agenda-next-section ()
      "Jump to next section header (org-agenda-structure face)."
      (interactive)
      (forward-line 1)
      (let ((found nil))
        (while (and (not found) (not (eobp)))
          (when (eq (get-text-property (point) 'face) 'org-agenda-structure)
            (setq found t))
          (unless found (forward-line 1)))
        (unless found (message "No more sections"))))

    (defun mr-x/agenda-prev-section ()
      "Jump to previous section header (org-agenda-structure face)."
      (interactive)
      (forward-line -1)
      (let ((found nil))
        (while (and (not found) (not (bobp)))
          (when (eq (get-text-property (point) 'face) 'org-agenda-structure)
            (setq found t))
          (unless found (forward-line -1)))
        (unless found (message "No more sections"))))

    (defun mr-x/agenda-next-header ()
      "Jump to next category header (org-super-agenda-header face)."
      (interactive)
      (forward-line 1)
      (let ((found nil))
        (while (and (not found) (not (eobp)))
          (when (eq (get-text-property (point) 'face) 'org-super-agenda-header)
            (setq found t))
          (unless found (forward-line 1)))
        (unless found (message "No more headers"))))

    (defun mr-x/agenda-prev-header ()
      "Jump to previous category header (org-super-agenda-header face)."
      (interactive)
      (forward-line -1)
      (let ((found nil))
        (while (and (not found) (not (bobp)))
          (when (eq (get-text-property (point) 'face) 'org-super-agenda-header)
            (setq found t))
          (unless found (forward-line -1)))
        (unless found (message "No more headers"))))

    (defhydra hydra-org-agenda (:hint nil :foreign-keys run)
      "
  ╭─── Agenda Cheatsheet ───────────────────────────────────────╮
   Navigate              Actions               Clock
   _j_/_k_: line up/down    _t_: cycle TODO         _I_: clock in
   _g j_/_g k_: item ↑/↓   _p_: schedule date      _O_: clock out
   _TAB_: goto entry      _H_/_L_: date earlier/    _R_: clock report
   _RET_: switch to            later
   _._: goto today        _u_: undo              Filter
   _g d_: goto date        _C_: capture            _s s_: filter
                                                _S_: clear filters
   Views                  Bulk                  _*_: mark all
   _d a_: archive          _m_: toggle mark        _%_: mark regexp
   _d d_: kill entry       _x_: bulk action        _M_: unmark all
   _r_/_g r_: refresh
  ╰──────────────────────────── _q_: quit ──────────────────────╯"
      ("j" org-agenda-next-line)
      ("k" org-agenda-previous-line)
      ("g j" org-agenda-next-item)
      ("g k" org-agenda-previous-item)
      ("TAB" org-agenda-goto :exit t)
      ("RET" org-agenda-switch-to :exit t)
      ("." org-agenda-goto-today)
      ("g d" org-agenda-goto-date)
      ("t" org-agenda-todo)
      ("p" org-agenda-date-prompt)
      ("H" org-agenda-do-date-earlier)
      ("L" org-agenda-do-date-later)
      ("u" org-agenda-undo)
      ("C" org-agenda-capture :exit t)
      ("I" org-agenda-clock-in)
      ("O" org-agenda-clock-out)
      ("R" org-agenda-clockreport-mode)
      ("s s" org-agenda-limit-interactively)
      ("S" org-agenda-filter-remove-all)
      ("*" org-agenda-bulk-mark-all)
      ("%" org-agenda-bulk-mark-regexp)
      ("M" org-agenda-bulk-unmark-all)
      ("m" org-agenda-bulk-toggle)
      ("x" org-agenda-bulk-action)
      ("d a" org-agenda-archive-default-with-confirmation)
      ("d d" org-agenda-kill)
      ("r" org-agenda-redo)
      ("g r" org-agenda-redo)
      ("q" nil :exit t))

    (with-eval-after-load 'evil
      (evil-define-key 'motion org-agenda-mode-map
        (kbd ",") 'hydra-org-agenda/body
        (kbd "j") 'evil-next-line
        (kbd "k") 'evil-previous-line))

    ;; ── Dired Hydra ──────────────────────────────────────────────
    (defhydra hydra-dired (:hint nil :foreign-keys run)
      "
  ╭─── Dired ──────────────────────────────────────────────────╮
   Navigate           Mark                File Operations
   _h_: up directory    _m_: mark             _C_: copy
   _l_: open file       _u_: unmark           _R_: rename/move
   _o_: sort toggle     _U_: unmark all       _D_: delete
   _g r_: refresh       _t_: toggle marks     _+_: new directory
   _g j_: next dir                          _S_: symlink
   _g k_: prev dir     View                 _Z_: compress
   _(_: hide details    _M_: chmod
   _I_: insert subdir  Misc                 _!_: shell command
   _i_: edit (wdired)  _Y_: copy filename    _&_: async shell cmd
                      _W_: browse URL       _=_: diff
  ╰──────────────────────────── _q_: quit ─────────────────────╯"
      ("h" dired-up-directory)
      ("l" dired-find-file :exit t)
      ("o" dired-sort-toggle-or-edit)
      ("g r" revert-buffer)
      ("g j" dired-next-dirline)
      ("g k" dired-prev-dirline)
      ("(" dired-hide-details-mode)
      ("I" dired-maybe-insert-subdir)
      ("i" dired-toggle-read-only :exit t)
      ("m" dired-mark)
      ("u" dired-unmark)
      ("U" dired-unmark-all-marks)
      ("t" dired-toggle-marks)
      ("C" dired-do-copy :exit t)
      ("R" dired-do-rename :exit t)
      ("D" dired-do-delete :exit t)
      ("+" dired-create-directory :exit t)
      ("S" dired-do-symlink :exit t)
      ("Z" dired-do-compress)
      ("M" dired-do-chmod :exit t)
      ("!" dired-do-shell-command :exit t)
      ("&" dired-do-async-shell-command :exit t)
      ("Y" dired-copy-filename-as-kill)
      ("W" browse-url-of-dired-file :exit t)
      ("=" dired-diff :exit t)
      ("q" nil :exit t))

    ;; ── Ibuffer Hydra (evil-collection cheatsheet) ───────────────
    ;; Heads mirror evil-collection's ibuffer bindings (verified against the
    ;; live session): o = sort prefix, s = filter prefix, * = mark-by prefix.
    ;; Prompting heads (filters, jump, eval) exit so minibuffer input isn't
    ;; intercepted by hydra heads; y/n confirmations (D/V) are safe to stay.
    (defhydra hydra-ibuffer (:hint nil :foreign-keys run)
      "
  ╭─── Ibuffer ────────────────────────────────────────────────╮
   Navigate           Mark                 Operations
   _J_: jump to buffer  _m_: mark              _D_: delete
   _TAB_: next group    _u_: unmark            _S_: save
   _S-TAB_: prev group  _U_: unmark all        _V_: revert
   _{_/_}_: prev/next    _t_: toggle marks      _R_: rename uniquely
      marked          _d_: mark for delete   _O_: occur
   _g r_: refresh       _x_: kill marked       _=_: diff with file
   _`_: switch format   _._: mark old          _E_: eval in buffers
                      _* u_: mark unsaved     _!_: shell command
   Sort               _* m_: mark modified
   _o a_: name
   _o v_: recency      View                 Filter
   _o s_: size          _RET_: visit           _s n_: by name
   _o m_: major mode    _g o_: other window    _s m_: by mode
   _o f_: file          _C-o_: other window    _s f_: by filename
   _o i_: invert           (no select)       _s c_: by content
   _,_: cycle sort                           _s /_: disable filters
                                            _s g_: filters→group
  ╰──────────────────────────── _q_: quit ─────────────────────╯"
      ("J" ibuffer-jump-to-buffer :exit t)
      ("TAB" ibuffer-forward-filter-group)
      ("S-TAB" ibuffer-backward-filter-group)
      ("{" ibuffer-backwards-next-marked)
      ("}" ibuffer-forward-next-marked)
      ("g r" ibuffer-update)
      ("`" ibuffer-switch-format)
      ("m" ibuffer-mark-forward)
      ("u" ibuffer-unmark-forward)
      ("U" ibuffer-unmark-all-marks)
      ("t" ibuffer-toggle-marks)
      ("d" ibuffer-mark-for-delete)
      ("x" ibuffer-do-kill-on-deletion-marks)
      ("." ibuffer-mark-old-buffers)
      ("* u" ibuffer-mark-unsaved-buffers)
      ("* m" ibuffer-mark-modified-buffers)
      ("D" ibuffer-do-delete)
      ("S" ibuffer-do-save)
      ("V" ibuffer-do-revert)
      ("R" ibuffer-do-rename-uniquely)
      ("O" ibuffer-do-occur :exit t)
      ("=" ibuffer-diff-with-file :exit t)
      ("E" ibuffer-do-eval :exit t)
      ("!" ibuffer-do-shell-command-file :exit t)
      ("o a" ibuffer-do-sort-by-alphabetic)
      ("o v" ibuffer-do-sort-by-recency)
      ("o s" ibuffer-do-sort-by-size)
      ("o m" ibuffer-do-sort-by-major-mode)
      ("o f" ibuffer-do-sort-by-filename/process)
      ("o i" ibuffer-invert-sorting)
      ("," ibuffer-toggle-sorting-mode)
      ("RET" ibuffer-visit-buffer :exit t)
      ("g o" ibuffer-visit-buffer-other-window :exit t)
      ("C-o" ibuffer-visit-buffer-other-window-noselect)
      ("s n" ibuffer-filter-by-name :exit t)
      ("s m" ibuffer-filter-by-used-mode :exit t)
      ("s f" ibuffer-filter-by-filename :exit t)
      ("s c" ibuffer-filter-by-content :exit t)
      ("s /" ibuffer-filter-disable)
      ("s g" ibuffer-filters-to-filter-group)
      ("q" nil :exit t))

    ;; ── Info-Mode Hydra (evil-collection cheatsheet) ─────────────
    (defhydra hydra-info (:hint nil :color pink :foreign-keys run)
      "
  ╭─── Info (evil-collection) ──────────────────────────────────╮
   Scroll                  Traverse              Go to
   _C-u_/_C-d_: half page    _gj_/_gk_: next/prev     _d_: directory
   _DEL_: scroll up          node               _u_: up (parent)
   Follow                  _C-j_/_C-k_: fwd/back    _gt_: top of manual
   _RET_/_C-]_: follow link   node               _gT_: table of contents
   _TAB_/_S-TAB_: next/prev _C-o_/_C-t_: hist back    _gG_: goto node
     link                  _C-i_: hist forward    _gm_/_J_: menu item
   _gf_: follow xref                            g1‥g9: nth menu item
                          History               Search
                          _gL_: full history      _s_: search
   Help                                        _S_: search (case)
   _M-h_: Info help                              _i_/_I_: index / virtual
   _g?_: summary                                _a_: apropos
                                               _g,_: index next
  ╰──────────────────────────── _q_: quit ──────────────────────╯"
      ("C-u" evil-scroll-up)
      ("C-d" evil-scroll-down)
      ("DEL" Info-scroll-down)
      ("gj" Info-next)
      ("gk" Info-prev)
      ("C-j" Info-forward-node)
      ("C-k" Info-backward-node)
      ("u" Info-up)
      ("C-o" Info-history-back)
      ("C-t" Info-history-back)
      ("C-i" Info-history-forward)
      ("RET" Info-follow-nearest-node :exit t)
      ("C-]" Info-follow-nearest-node :exit t)
      ("TAB" Info-next-reference)
      ("S-TAB" Info-prev-reference)
      ("gf" Info-follow-reference :exit t)
      ("d" Info-directory)
      ("gt" Info-top-node)
      ("gT" Info-toc :exit t)
      ("gG" Info-goto-node :exit t)
      ("gm" Info-menu :exit t)
      ("J" Info-menu :exit t)
      ("gL" Info-history :exit t)
      ("s" Info-search :exit t)
      ("S" Info-search-case-sensitively :exit t)
      ("i" Info-index :exit t)
      ("I" Info-virtual-index :exit t)
      ("a" info-apropos :exit t)
      ("g," Info-index-next)
      ("M-h" Info-help :exit t)
      ("g?" Info-summary :exit t)
      ("q" nil :exit t))

    (with-eval-after-load 'evil
      (evil-define-key 'normal Info-mode-map (kbd ",") #'hydra-info/body))

    ;; ── Ediff Hydra ──────────────────────────────────────────────
    ;; Fires via SPC , while in the *Ediff Control Panel* (evil is in normal
    ;; state there, so the leader works — same entry point as every other mode
    ;; hydra). Every head is a command taken straight from ediff's own keymap
    ;; (ediff-util.el) and verified to run cleanly from the control buffer.
    ;; Note: q quits the HYDRA (consistent with the other hydras); Q quits EDIFF.
    (defhydra hydra-ediff (:hint nil :foreign-keys run)
      "
  ╭─── Ediff ──────────────────────────────────────────╮
   Navigate          Copy              View
   _n_: next diff      _a_: A→B           _|_: toggle split
   _p_: prev diff      _b_: B→A           _h_: toggle hilite
   _j_: jump to N      _*_: fine diffs    _~_: swap A/B
                     _!_: recompute     _z_: recenter
  ╰──────── _Q_: quit ediff ──────────── _q_: quit hydra ─╯"
      ("n" ediff-next-difference)
      ("p" ediff-previous-difference)
      ("j" ediff-jump-to-difference)
      ("a" ediff-copy-A-to-B)
      ("b" ediff-copy-B-to-A)
      ("*" ediff-make-or-kill-fine-diffs)
      ("!" ediff-update-diffs)
      ("|" ediff-toggle-split)
      ("h" ediff-toggle-hilit)
      ("~" ediff-swap-buffers)
      ("z" ediff-recenter)
      ("Q" ediff-quit :exit t)
      ("q" nil :exit t))

    ;; Wire them into leader keys after general loads
    (with-eval-after-load 'general
      (mr-x/leader-def
        "W" '(hydra-window/body :wk "Window hydra")
        "z" '(hydra-zoom/body :wk "Zoom hydra")
        "c h" '(hydra-agent/body :wk "Agent hydra"))
      ;; Info hydra available in Info-mode via SPC ,
      (general-define-key
       :states '(normal visual)
       :keymaps 'Info-mode-map
       :prefix "SPC"
       "," '(hydra-info/body :wk "Info hydra"))
      ;; Org hydra available in org-mode via SPC o
      (general-define-key
       :states '(normal visual)
       :keymaps 'org-mode-map
       :prefix "SPC"
       "o" '(hydra-org/body :wk "Org hydra"))))

  ;; Side-by-side diffs with vdiff + hydra
  (use-package vdiff
    :ensure t
    :after hydra
    :config
    (evil-define-key 'normal vdiff-mode-map "\\" vdiff-mode-prefix-map)
    (evil-define-key 'normal vdiff-mode-map "q" #'vdiff-quit)
    (evil-define-key 'normal vdiff-mode-map "?" #'vdiff-hydra/body)
    ;; Background-only faces so syntax highlighting shows through (delta-style)
    (set-face-attribute 'vdiff-addition-face nil :background "#2e3b2e" :foreground 'unspecified :inherit nil)
    (set-face-attribute 'vdiff-subtraction-face nil :background "#3b2626" :foreground 'unspecified :inherit nil)
    (set-face-attribute 'vdiff-change-face nil :background "#3b3520" :foreground 'unspecified :inherit nil))

  ;; difftastic — structural (AST-aware) diffs. Needs the `difft' binary
  ;; (brew install difftastic). Bound to SPC g D.
  (use-package difftastic
    :ensure t
    :after magit
    :commands (difftastic-magit-diff difftastic-magit-show difftastic-dired-diff))

  ;; Browse GitHub repositories and remote files without cloning.
  ;; Uses the existing `gh' CLI login.  M-x consult-gh-search-repos searches;
  ;; M-x consult-gh-user-repos lists your repos; M-x consult-gh-dired browses.
  (use-package consult-gh
    :ensure t
    :after consult
    :commands (consult-gh-search-repos consult-gh-repo-list
               consult-gh-user-repos consult-gh-find-file consult-gh-dired)
    :custom
    (consult-gh-repo-action #'consult-gh--repo-browse-files-action)
    (consult-gh-file-action #'consult-gh--files-view-action))

  ;; Forge - GitHub/GitLab PR and issue management
  (use-package forge
    :ensure t
    :after magit
    :init
    (setq forge-add-default-bindings t)
    :config
    (setq forge-pull-notifications t)
    ;; omphalos.io — the self-hosted Forgejo forge on the homelab.
    ;; Token lives in ~/.authinfo (machine omphalos.io/api/v1, login marcos^forge).
    (add-to-list 'forge-alist
                 '("omphalos.io" "omphalos.io/api/v1" "omphalos.io"
                   forge-forgejo-repository))

    ;; `forge-topics-mode' names itself through `(:eval (forge-topics-buffer-desc))',
    ;; which reads the buffer-local `forge--buffer-topics-spec'.  A topics
    ;; buffer that has the mode but no spec makes every redisplay of its
    ;; window log "Error during redisplay: (eval (forge-topics-buffer-desc) t)
    ;; signaled (wrong-type-argument ... nil)".  One such buffer lived for
    ;; days in the 2026-09-30 daemon run (691 log lines) and died with the
    ;; crash before it could be inspected; nothing in this config re-enters
    ;; the mode, so its origin is unknown.  Show a placeholder instead and
    ;; report the buffer once, so the next one says where it came from.
    (defvar mr-x/forge--specless-reported nil
      "Topics buffers already reported by `forge-topics-buffer-desc@mr-x/specless-guard'.")
    (define-advice forge-topics-buffer-desc (:around (fn) mr-x/specless-guard)
      (if (bound-and-true-p forge--buffer-topics-spec)
          (funcall fn)
        (unless (memq (current-buffer) mr-x/forge--specless-reported)
          (push (current-buffer) mr-x/forge--specless-reported)
          (message "forge: %S has no topics spec (size %d, repo %S, frames %S)"
                   (buffer-name) (buffer-size)
                   (bound-and-true-p forge-buffer-repository)
                   (mapcar (lambda (w) (frame-parameter (window-frame w) 'name))
                           (get-buffer-window-list nil nil t))))
        "Topics?")))

  ;; Highlight source syntax in raw patches (including Forgejo review diffs),
  ;; falling back to the hunk when full file/revision context is unavailable.
  (setq diff-font-lock-syntax 'hunk-also)

  ;; Gruvbox's inverse-video refinement makes large replacements neon.
  ;; Keep word-change backgrounds subdued and let syntax supply text colors.
  (custom-set-faces
   '(diff-refine-added ((t (:foreground unspecified :background "#3d5c3d"
                            :inverse-video nil))))
   '(diff-refine-removed ((t (:foreground unspecified :background "#5c3030"
                              :inverse-video nil)))))

  ;; Native Forgejo reviews.  GNU maintains the source branches; give each
  ;; branch its own Elpaca checkout because they share the same remote URL.
  (use-package keymap-popup
    :ensure (:repo ("https://git.savannah.gnu.org/git/elpa/gnu.git" . "keymap-popup")
             :branch "externals/keymap-popup" :depth 1))

  (use-package forgejo
    :ensure (:repo ("https://git.savannah.gnu.org/git/elpa/gnu.git" . "forgejo")
             :branch "externals/forgejo" :depth 1
             :files (:defaults "lisp/*.el"))
    :after forge
    :demand t
    :init
    (setq forgejo-db-dir (expand-file-name "var/forgejo" user-emacs-directory))
    :config
    ;; Forgejo instances we talk to; credentials stay in auth-source.
    ;; Deliberately explicit rather than derived from `forge-alist'.
    ;; `:after forge' puts this block on forge's after-load hook, which was
    ;; registered before Forge's own `:config' ran, so a snapshot of
    ;; `forge-alist' taken here only ever saw the built-in defaults and left
    ;; omphalos.io unconfigured.
    (setq forgejo-hosts '(("https://omphalos.io")))
    (require 'forgejo-vc)
    (require 'forgejo-pull)
    (require 'forgejo-review-navigation)
    (require 'forgejo-merge)
    ;; Let the package's review keys win over Evil's editing commands.
    ;; Unassigned keys still fall through to Evil navigation.
    (dolist (map '(forgejo-pull-list-mode-map forgejo-pull-view-mode-map
                   forgejo-view-diff-map forgejo-review-thread-map))
      (evil-make-overriding-map (symbol-value map) 'normal t)))

  ;; Rainbow parens in the review panes and walkthrough cards: they fontify
  ;; with mode hooks delayed, so the prog-mode hook never turns it on there.
  ;; diff-haven, the review viewer, lives in its own repository.  A machine
  ;; without the checkout starts cleanly and has no review commands.
  ;; Quick Ask draws its card with the viewer and pr-workflow requires it, so
  ;; those fail too without the checkout; say so once at startup.
  (let ((dir (expand-file-name "~/src/diff-haven")))
    (if (file-directory-p dir)
        (add-to-list 'load-path dir)
      (display-warning
       'diff-haven
       (format "%s is missing: reviews, the PR commands and Quick Ask will not work until it is cloned"
               (abbreviate-file-name dir)))))
  ;; The review's two frames open on named monitors.  The package knows
  ;; display UUIDs only; the names live here, and the monitor script turns
  ;; them into the UUIDs macOS currently uses (LUPA's changes per dock port).
  ;; Set before the package loads: `defcustom' keeps a value already set.
  ;; Never signals: no script or no answer gives nil, and the frame stays
  ;; where it opened.  The review waits on it, so it gets one second.
  (defun mr-x/review-monitor-targets (&rest names)
    "Display UUIDs for the monitors NAMES, in order, from monitor-mode.sh.
Waits at most a second, then gives up.  Only lines shaped like a UUID
count; stderr is kept apart.  Nil on any failure; never signals."
    (let ((out (generate-new-buffer " *review-monitor-targets*"))
          (err (generate-new-buffer " *review-monitor-targets-stderr*"))
          process)
      (unwind-protect
          (condition-case nil
              (let ((deadline (+ (float-time) 1.0)))
                (setq process
                      (make-process
                       :name "review-monitor-targets" :buffer out :stderr err
                       :noquery t :connection-type 'pipe :sentinel #'ignore
                       :command (cl-list* (expand-file-name "~/.dotfiles/macos/scripts/monitor-mode.sh")
                                          "uuid" names)))
                (while (and (process-live-p process) (< (float-time) deadline))
                  (accept-process-output process (max 0.01 (- deadline (float-time)))))
                (when (and (eq (process-status process) 'exit)
                           (eq 0 (process-exit-status process)))
                  (seq-filter
                   (lambda (line)
                     (string-match-p "\\`[[:xdigit:]]\\{8\\}\\(?:-[[:xdigit:]]\\{4\\}\\)\\{3\\}-[[:xdigit:]]\\{12\\}\\'"
                                     line))
                   (split-string (with-current-buffer out (buffer-string)) "\n" t "[ \t\r]+"))))
            (error nil))
        (when (and process (process-live-p process)) (delete-process process))
        (when-let* ((stderr (get-buffer-process err))) (delete-process stderr))
        (kill-buffer out)
        (kill-buffer err))))
  (defvar diff-haven-session-targets)
  (defvar diff-haven-panel-targets)
  (setq diff-haven-session-targets (lambda () (mr-x/review-monitor-targets "romulus" "remus"))
        diff-haven-panel-targets (lambda () (mr-x/review-monitor-targets "lupa")))
  ;; Names from before the 2026-12 rename that an older agent-pr still uses
  ;; live in lisp/review-author-agent.el.  Remove with that file.
  (with-eval-after-load 'diff-haven-author-agent
    (require 'review-author-agent))

  ;; Personal cold-cache guard recovery; the reusable viewer has no such policy.
  (with-eval-after-load 'diff-haven-thread-agent
    (require 'mr-x-review-cold-cache))

  (with-eval-after-load 'diff-haven-session
    (add-hook 'diff-haven-session-fontify-hook
              (lambda () (when (fboundp 'rainbow-delimiters-mode) (rainbow-delimiters-mode 1)))))

  ;; Fix requests go to the author with C-c C-r.  When the author is not
  ;; running, the reviewer picks what to do in the popup picker; "another
  ;; chat" picks with major-pane's picker.  A message held for the author
  ;; comes back when that session is resumed here at the desk: through
  ;; agent-recall (SPC c / r and its embark resume) or an agent-shell
  ;; bookmark.  The review's own hidden resume, the phone's resume and a
  ;; workspace restore ask nothing.  The resume hooks are installed with
  ;; agent-recall and the bookmarks, not with the review commands, so a
  ;; held message is offered before any review has been opened; they load
  ;; the viewer only when something is held.
  (defun mr-x/review-fix--held-p (session-id)
    "Whether a message is held for SESSION-ID, without loading the review viewer.
The state directory is `diff-haven-author-agent-state-directory' when
it is bound, else its documented default."
    (and (stringp session-id)
         (file-exists-p
          (expand-file-name (format "%s.held" (replace-regexp-in-string "[^A-Za-z0-9_.-]" "_" session-id))
                            (if (boundp 'diff-haven-author-agent-state-directory)
                                diff-haven-author-agent-state-directory
                              "~/.local/state/review-authors/")))))

  (defun mr-x/review-fix-choose (prompt choices)
    "Ask PROMPT in the popup picker; return the symbol of the choice, or nil.
CHOICES is a list of (LABEL . SYMBOL).  A typed answer counts when it
names one label, or begins only one.  For `diff-haven-fix-choose-function'."
    (unless (fboundp 'mr-x/select-or-input) (require 'mr-x-popup))
    (let ((answer (mr-x/select-or-input (string-trim prompt) (mapcar #'car choices)
                                        :header "FIX REQUESTS")))
      (when (stringp answer)
        (let* ((typed (string-trim answer))
               (hits (and (not (string-empty-p typed))
                          (seq-filter (lambda (c) (string-prefix-p typed (car c) t)) choices))))
          (or (cdr (assoc-string typed choices t))
              (and (= (length hits) 1) (cdar hits)))))))

  (defun mr-x/review-fix-other-chat (text)
    "Pick an open chat and submit TEXT there; non-nil once it is submitted.
For `diff-haven-fix-other-chat-function'.  The completing-read picker, so
the choice is made before this returns; a lone chat, which major-pane's
picker hands over without asking, is confirmed by name.  A chat still
starting or mid-turn refuses, and nothing is delivered."
    ;; Its buffer list is not autoloaded.
    (require 'major-pane)
    (let ((major-pane-picker-style 'consult)
          (single (= 1 (length (major-pane--buffer-list))))
          (delivered nil))
      (major-pane-pick-buffer
       (lambda (buffer)
         (when (or (not single)
                   (y-or-n-p (format "Send the fix requests to %s? " (buffer-name buffer))))
           (if-let* ((why (diff-haven-fix-submit buffer text)))
               (message "Not sent to %s: %s" (buffer-name buffer) why)
             (setq delivered t)))))
      delivered))

  (defun mr-x/review-fix--offer-after-resume (session-id)
    "Offer the fix requests held for SESSION-ID, once the resume has returned."
    (when (mr-x/review-fix--held-p session-id)
      (require 'diff-haven-fix)
      (when (diff-haven-fix-held session-id)
        (run-at-time
         0 nil
         (lambda ()
           (diff-haven-fix-offer-held
            session-id
            (seq-find (lambda (b)
                        (let ((state (buffer-local-value 'agent-shell--state b)))
                          (member session-id (list (map-nested-elt state '(:session :id))
                                                   (map-elt state :resume-session-id)))))
                      (seq-filter (lambda (b) (local-variable-p 'agent-shell--state b)) (buffer-list)))))))))

  (defun mr-x/review-fix-offer-on-recall-resume (original session-id &rest args)
    "Resume SESSION-ID through ORIGINAL with ARGS; then offer what is held for it.
Around `agent-recall--start-resume', outermost.  The phone's resume and
SYZYGY's strict path bind `syzygy-recall--starting-session-id' first, so
only a resume started at the desk offers."
    (let ((desk (not (bound-and-true-p syzygy-recall--starting-session-id))))
      (prog1 (apply original session-id args)
        (when desk (mr-x/review-fix--offer-after-resume session-id)))))

  (defun mr-x/review-fix-offer-on-bookmark-resume (original session-id project-path agent &optional no-focus)
    "Resume SESSION-ID through ORIGINAL; then offer what is held for it.
Around `agent-shell-bookmark--resume'.  A bookmark jump resumes with
focus; the hidden resumes (`syzygy-recall-resume-entry', so the review's
fork and a workspace restore) pass NO-FOCUS and ask nothing."
    (prog1 (funcall original session-id project-path agent no-focus)
      (unless (or no-focus (bound-and-true-p syzygy-recall--starting-session-id))
        (mr-x/review-fix--offer-after-resume session-id))))

  (with-eval-after-load 'diff-haven-fix
    (setq diff-haven-fix-choose-function #'mr-x/review-fix-choose
          diff-haven-fix-other-chat-function #'mr-x/review-fix-other-chat))
  (with-eval-after-load 'agent-recall
    (advice-add 'agent-recall--start-resume :around #'mr-x/review-fix-offer-on-recall-resume
                '((depth . -90))))
  (with-eval-after-load 'agent-shell-bookmark
    (advice-add 'agent-shell-bookmark--resume :around #'mr-x/review-fix-offer-on-bookmark-resume))

  ;; Review agents' safety.  Installed with the libraries themselves, never
  ;; with the lazily loaded workflow below: any review library can load
  ;; first (Quick Ask, a held fix request, `diff-haven-session-resume'), and
  ;; whichever does, its agents are configured.  Questions about a review go
  ;; to a fork of the agent that wrote it; the agent-shell side stays lazy,
  ;; so opening a review does not start an agent.  The author mode reads the
  ;; author's handoff and names who answers; the thread mode holds every
  ;; answering agent to read-only tools (registering one also installs that,
  ;; whatever the mode).  The hidden answering agents (fork, replacement)
  ;; start on direct ACP, like Quick Ask's, so they stay off the phone; a
  ;; replacement is only ever started in an asking mode, Claude Code's when
  ;; the preferred agent has none.  The hidden-session filters live with
  ;; agent-shell's attention and manager packages.
  (defun mr-x/review-replacement-agent-config ()
    "The Claude Code agent config, for a review's replacement agent.
For `diff-haven-author-agent-replacement-config-function': used when the
preferred agent has no asking mode."
    (unless (fboundp 'agent-shell-anthropic-make-claude-code-config)
      (require 'agent-shell-anthropic))
    (agent-shell-anthropic-make-claude-code-config))

  (with-eval-after-load 'diff-haven-author-agent
    (setq diff-haven-author-agent-start-wrapper #'mr-x/agent-shell-direct-acp-call
          diff-haven-author-agent-replacement-config-function #'mr-x/review-replacement-agent-config)
    (diff-haven-author-agent-mode 1))
  (with-eval-after-load 'diff-haven-thread-agent
    (diff-haven-thread-agent-mode 1))
  ;; End of review agents' safety.

  ;; Review comments: a floating compose box at the commented line, like
  ;; Quick Ask's card.  The package ships only the window style; the box
  ;; and the Evil state are this config's.  C-c C-t switches the two.
  ;; Installed with the comment library, so it holds however a review opens.
  (defun mr-x/review-comment--box-poshandler (info)
    "Below the line, or above it when the box would run off the bottom."
    (let* ((below (posframe-poshandler-point-bottom-left-corner info))
           (pos (if (> (+ (cdr below) (plist-get info :posframe-height))
                       (plist-get info :parent-frame-height))
                    (posframe-poshandler-point-bottom-left-corner-upward info)
                  below))
           (right (- (plist-get info :parent-frame-width) (plist-get info :posframe-width) 4)))
      (cons (max 0 (min (car pos) right)) (cdr pos))))

  (defun mr-x/review-comment--show-box (buffer window position)
    "Show BUFFER as a box at POSITION in WINDOW; centred when POSITION is nil."
    (if (not (and (require 'posframe nil t) (posframe-workable-p)))
        (diff-haven-comment--show-window buffer window position)
      (let* ((show (lambda ()
                     (posframe-show buffer
                                    :position (or position (point))
                                    :poshandler (if position #'mr-x/review-comment--box-poshandler
                                                  #'posframe-poshandler-frame-center)
                                    :width (min 86 (- (frame-width) 4))
                                    :height 8 :min-height 8
                                    :border-width 1 :border-color "#504945"
                                    :background-color "#282828"
                                    :accept-focus t :cursor 'box
                                    :respect-header-line t)))
             ;; posframe resolves an integer position in the selected window.
             (frame (if (window-live-p window)
                        (with-selected-window window (funcall show))
                      (funcall show))))
        ;; posframe-show resets `cursor-type'; evil sets it back.
        (with-current-buffer buffer
          (when (bound-and-true-p evil-local-mode) (evil-refresh-cursor)))
        (when (frame-live-p frame) (select-frame-set-input-focus frame)))))

  (defun mr-x/review-comment--hide-box (buffer)
    "Hide BUFFER's box, and its window when the box fell back to one."
    (when (fboundp 'posframe-hide) (ignore-errors (posframe-hide buffer)))
    ;; Without a workable posframe the box was shown as a window.
    (diff-haven-comment--hide-window buffer))

  (with-eval-after-load 'diff-haven-comment
    (add-to-list 'diff-haven-comment-compose-styles
                 '(box mr-x/review-comment--show-box mr-x/review-comment--hide-box))
    (setq diff-haven-comment-compose-style 'box)
    (add-hook 'diff-haven-comment-compose-mode-hook
              (lambda () (when (fboundp 'evil-insert-state) (evil-insert-state)))))

  ;;; Review chat keys (Cmd+i, Cmd+Shift+i, c, the chat's Evil keys, SPC c 1/2)
  ;; Everything here runs before the package is loaded: it reads the
  ;; package's variables only through `bound-and-true-p', and loads nothing.
  (defun mr-x/review--session-here ()
    "The open review when the selected frame or the current buffer belongs to it, else nil.
The frames are the review's compare frame and files frame; the buffers
are a pane, the files panel and the chat.  Void variables mean the
package is not loaded, so there is no review."
    (when-let* ((session (bound-and-true-p diff-haven-session--current)))
      (and (or (memq (selected-frame) (list (diff-haven-session-frame session)
                                            (diff-haven-session-panel-frame session)))
               (eq session (bound-and-true-p diff-haven-pane--session))
               (eq session (bound-and-true-p diff-haven-panel--session))
               (eq session (bound-and-true-p diff-haven-thread-view--session)))
           session)))

  (defun mr-x/review--chat-available-p (session)
    "Whether SESSION's review has a place for its chat: it needs a files panel."
    (and (fboundp 'diff-haven-thread-view-available-p)
         (diff-haven-thread-view-available-p session)))

  (defun mr-x/chat-toggle (&optional arg)
    "Cmd+i: in a review, show the review chat with the cursor in its input, or hide it.
Hiding returns the cursor to where it was.  Anywhere else, and in a
review with no files panel for the chat, this is `major-pane-toggle'
with the same prefix ARG."
    (interactive "P")
    (if-let* ((session (mr-x/review--session-here))
              ((mr-x/review--chat-available-p session)))
        (cond
         ;; Until the view library loads its predicate may be unreachable: hidden.
         ((not (and (fboundp 'diff-haven-thread-view-shown-p)
                    (diff-haven-thread-view-shown-p session)))
          (diff-haven-thread-view-focus))
         ;; In the chat itself: focus goes back to the code, then hide.
         ((derived-mode-p 'diff-haven-chat-mode)
          (diff-haven-thread-view-focus)
          (diff-haven-thread-view-toggle))
         (t (diff-haven-thread-view-toggle)))
      (major-pane-toggle arg)))

  (defun mr-x/chat-hop ()
    "Cmd+Shift+i: in a review, move the cursor between the code and the chat input.
The chat stays open; a hidden one is shown first."
    (interactive)
    (if-let* ((session (mr-x/review--session-here)))
        (if (mr-x/review--chat-available-p session)
            (diff-haven-thread-view-focus)
          (message "This review has no chat area"))
      (message "Not in a review")))

  ;; `c' in a review pane: the author when this review has one, else the forge.
  ;; A git-range review is the author's whatever this says.
  (defun mr-x/review-default-destination (session)
    "Where a new draft of SESSION goes: `author' when it has one, else `forge'."
    (if (and (fboundp 'diff-haven-author-agent-available-p)
             (diff-haven-author-agent-available-p session))
        'author
      'forge))

  (with-eval-after-load 'diff-haven-comment
    (setq diff-haven-comment-default-destination #'mr-x/review-default-destination))

  ;; The review chat under Evil.  Normal state's RET is `evil-ret'; the chat's
  ;; RET sends.  `1' and `2' on a permission row need nothing here: the row's
  ;; text-property keymap is searched before Evil's emulation maps.
  (defun mr-x/review--sync-chat-prompt ()
    "Give the review chat's input line the agent-shell prompt, when there is one."
    (when (and (boundp 'mr-x/agent-shell-prompt) (stringp mr-x/agent-shell-prompt))
      (setq diff-haven-thread-view-prompt (string-trim-right mr-x/agent-shell-prompt))))

  (with-eval-after-load 'diff-haven-panel
    (mr-x/review--sync-chat-prompt))

  (with-eval-after-load 'diff-haven-thread-view
    (require 'mr-x-review-chat)
    (evil-define-key* '(normal insert) diff-haven-chat-mode-map (kbd "RET") #'diff-haven-thread-view-send)
    (evil-define-key* 'normal diff-haven-chat-mode-map (kbd "f") #'diff-haven-thread-view-fix-from-answer))

  ;; A review agent's `ask' permission request joins the SPC c 1 / 2 queue,
  ;; like Quick Ask's.  Allow once and deny only: SPC c 3 finds no
  ;; `allow_always' option on it and refuses.
  (defvar mr-x/review--queued-permissions nil
    "Queue entries offered for a review's requests, as (SESSION ENTRY-ID . QUEUE-ENTRY).")

  (defun mr-x/review--queue-permission (session id permission)
    "Offer a review agent's PERMISSION request, thread entry ID of SESSION, to SPC c 1 / 2."
    (when (and (boundp 'mr-x/pending-permissions-queue)
               (fboundp 'mr-x/pending-permissions-update-legacy))
      ;; Forget records whose queue entry agent-shell's own cleanup removed.
      (setq mr-x/review--queued-permissions
            (seq-filter (lambda (i) (memq (cddr i) mr-x/pending-permissions-queue))
                        mr-x/review--queued-permissions))
      (let* ((tool-call (map-elt permission :tool-call))
             (options (map-elt permission :options))
             (entry (list :respond
                          (lambda (option-id)
                            (when-let* ((option (seq-find (lambda (o) (equal (map-elt o :option-id) option-id))
                                                          options)))
                              (diff-haven-thread-permission-resolve session id (map-elt option :kind))))
                          :options (seq-filter (lambda (o) (member (map-elt o :kind) '("allow_once" "reject_once")))
                                               options)
                          :tool-call tool-call :tool-call-id nil
                          :perm-id (or (map-elt tool-call :permission-request-id) (list 'diff-haven-review id))
                          :buffer nil)))
        (push entry mr-x/pending-permissions-queue)
        (push (cons session (cons id entry)) mr-x/review--queued-permissions)
        (mr-x/pending-permissions-update-legacy)
        (message "Review permission: %s [SPC c 1=allow 2=deny]" (map-elt tool-call :title)))))

  (defun mr-x/review--dequeue-permission (session id _permission)
    "Take the request ID of SESSION out of the SPC c 1 / 2 queue: it was answered or ended."
    (when-let* ((item (seq-find (lambda (i) (and (eq (car i) session) (eql (cadr i) id)))
                                mr-x/review--queued-permissions)))
      (setq mr-x/review--queued-permissions (delq item mr-x/review--queued-permissions))
      (when (boundp 'mr-x/pending-permissions-queue)
        (setq mr-x/pending-permissions-queue (delq (cddr item) mr-x/pending-permissions-queue))
        (mr-x/pending-permissions-update-legacy))))

  (with-eval-after-load 'diff-haven-thread-agent
    (add-hook 'diff-haven-thread-permission-queued-functions #'mr-x/review--queue-permission)
    (add-hook 'diff-haven-thread-permission-ended-functions #'mr-x/review--dequeue-permission))
  ;;; End review chat keys

  ;; PR/review commands are entry points even before Magit or Forge loads.
  ;; Do not require this from Forgejo's :config: the workflow itself requires
  ;; Forge, so doing both would create a recursive load on first invocation.
  ;; Its :config only loads the review libraries; their configuration is
  ;; above, with each library.
  (use-package pr-workflow
    :ensure nil
    :commands (hydra-pr/body mr-x/review mr-x/pr-list mr-x/pr-diff mr-x/pr-merge
               mr-x/pr-review-session mr-x/review-git-range diff-haven-session-resume)
    :config
    (require 'diff-haven-author-agent)
    (require 'diff-haven-thread-agent)
    ;; Fix requests go to the author with C-c C-r; the glue is above.
    (require 'diff-haven-fix)
    ;; The review inbox's forge providers come in through the inbox's own
    ;; setup below, so they are in place whichever of the two loads first.
    (require 'diff-haven-inbox))

  ;; The review inbox (SPC i) is the package's own command: local branches
  ;; and paused reviews need neither Forge nor forgejo.  Once it loads, the
  ;; PR workflow brings the Forgejo and GitHub providers
  ;; (lisp/review-inbox.el); without Forge or forgejo the inbox still opens,
  ;; and one message says why those rows are missing.
  (defvar vertico-resize)
  (defun mr-x/review-inbox-steady-height (read &rest args)
    "Call READ, the inbox picker, with the list held at its full height.
The picker opens on a whole list, but a slow forge can still answer
later; without this the list would grow under the cursor."
    (let ((vertico-resize nil))
      (apply read args)))

  (defun mr-x/review-inbox-bootstrap ()
    "Load the inbox's forge providers and set its page and known projects.
The page: the author's handoff first, then the files.  The known projects
are read each time the inbox asks, so a project added to projectile shows
up without reloading anything.  A paused review whose pull request is
merged or closed becomes finished on its own; its record is kept.  The
picker keeps one height while it is open."
    (setq diff-haven-inbox-finish-closed t)
    (advice-add 'diff-haven-inbox-consult-read :around #'mr-x/review-inbox-steady-height)
    (condition-case err
        (progn
          (require 'pr-workflow)
          (require 'review-inbox)
          (setq diff-haven-inbox-page-function #'mr-x/review-inbox-page
                diff-haven-inbox-directories #'mr-x/review-inbox-known-projects)
          (with-eval-after-load 'evil
            (mr-x/review-inbox-evil-keys)))
      (error
       (message "Review inbox: Forgejo and GitHub pull requests are unavailable (%s); local branches and paused reviews still list"
                (error-message-string err)))))

  (use-package diff-haven-inbox
    :ensure nil
    :commands (diff-haven-inbox)
    :config (mr-x/review-inbox-bootstrap))



(setq ediff-split-window-function 'split-window-horizontally)
(setq ediff-window-setup-function 'ediff-setup-windows-plain)

;; Fix doom-gruvbox ediff faces (theme sets everything to the same red)
(custom-set-faces
 '(ediff-current-diff-A ((t (:background "#3b2626"))))  ; red = old/removed
 '(ediff-current-diff-B ((t (:background "#2e3b2e"))))  ; green = new/added
 '(ediff-current-diff-C ((t (:background "#3b3520"))))  ; yellow = ancestor
 '(ediff-fine-diff-A ((t (:background "#5c3030"))))     ; brighter red for word-level
 '(ediff-fine-diff-B ((t (:background "#3d5c3d"))))     ; brighter green for word-level
 '(ediff-even-diff-A ((t (:background "#3c3836"))))
 '(ediff-even-diff-B ((t (:background "#3c3836"))))
 '(ediff-odd-diff-A ((t (:background "#32302f"))))
 '(ediff-odd-diff-B ((t (:background "#32302f")))))

;; diff-ansi for beautiful delta-powered diffs
(use-package diff-ansi
  :ensure (:host codeberg :repo "ideasman42/emacs-diff-ansi")
  :config
  (setq diff-ansi-tool 'delta)
  ;; Optional: extra delta args for side-by-side
  (setq diff-ansi-tool-delta-args '("--side-by-side" "--width" "180")))


  ;; Load project-dashboard from lisp directory
  (add-to-list 'load-path (expand-file-name "lisp" user-emacs-directory))
  (add-to-list 'load-path (expand-file-name "lisp/project-dashboard" user-emacs-directory))

  (use-package projectile
    :ensure t
    :init
    (projectile-mode +1)
    :config
    (setq projectile-completion-system 'default)
    ;; Configure project search paths
    (setq projectile-project-search-path '("~/roaming" "~/work"))
    ;; Set default action when switching projects (overridden below after project-dashboard loads)
    (setq projectile-switch-project-action #'projectile-dired)
    ;; Use alien indexing (git ls-files, fd, etc.) for fast uncached lookups
    (setq projectile-indexing-method 'alien)
    ;; No caching needed with alien — new files show up immediately
    (setq projectile-enable-caching nil)
    :bind (:map projectile-mode-map
                ("C-c p" . projectile-command-map)))


  ;; Add dev environment keybindings to projectile-command-map
  (with-eval-after-load 'projectile
    ;; In ~/home-lab these run Casa's dev server; anywhere else, rec's.
    (define-key projectile-command-map (kbd "C-d") #'mr-x/spawn-project-dev)
    (define-key projectile-command-map (kbd "C-r") #'mr-x/restart-project-dev)
    (define-key projectile-command-map (kbd "C-R") #'mr-x/clear-and-restart-project-dev)
    ;; Load project-dashboard
    (require 'project-dashboard)
    ;; `a' in a dashboard (and the Embark `a' action) asks for a launch
    ;; preset, same as SPC c P, instead of a bare default shell.
    (setq project-dashboard-agent-shell-function #'mr-x/agent-shell-start-preset)
    ;; Use project dashboard when switching projects (for other projectile commands)
    (setq projectile-switch-project-action #'project-dashboard--projectile-switch-action))

  ;; Per-project named commands: each repo declares its own vocabulary in its
  ;; .dir-locals.el (push/deploy/seed-db/whatever), SPC p RET picks by name and
  ;; runs it in a compilation buffer at the project root.
  ;; Render ANSI colors in compilation buffers (lightsctl swatches, npm, pytest…)
  (add-hook 'compilation-filter-hook #'ansi-color-compilation-filter)
  (defvar mr-x/project-commands nil
    "Alist of (NAME . SHELL-COMMAND) for this project, set via .dir-locals.el.")
  (put 'mr-x/project-commands 'safe-local-variable #'listp)

  (defun mr-x/project-command ()
    "Pick one of this project's named commands and run it at the project root."
    (interactive)
    (if-let* ((cmds mr-x/project-commands)
              (name (completing-read "Command: " (mapcar #'car cmds) nil t)))
        (let ((default-directory (projectile-project-root)))
          (compile (cdr (assoc name cmds))))
      (user-error "No project commands here (set mr-x/project-commands in .dir-locals.el)")))

  (with-eval-after-load 'projectile
    (define-key projectile-command-map (kbd "RET") #'mr-x/project-command))

  ;; dedicated vterm for project
      (defun mr-x/spawn-project-terminal-frame ()
      "Spawn a new frame with a vterm in the current project directory.
    Use SPC c r from this frame to send regions to your agent-shell."

      (interactive)
      (let* ((project-root (or (projectile-project-root) default-directory))
    	 (frame (make-frame `((name . ,(format "Terminal: %s"
    					       (file-name-nondirectory
  						(directory-file-name project-root))))))))
        (select-frame-set-input-focus frame)
        (let ((default-directory project-root))

  	(multi-vterm))
        (delete-other-windows)))

  (defun mr-x/spawn-dev-environment ()
    "Spawn a new frame with two horizontal vterms for rec dev and queue.
Creates a frame named 'Dev: rec' with:
  - Top: vterm running `pnpm run dev` (named *rec: dev*)
  - Bottom: vterm running `pnpm queue:dev` (named *rec: queue*)
If the buffers already exist, kills them first."
    (interactive)
    (let* ((project-root "~/roaming/projects/rec/")
           (project-name "rec")
           (dev-buf-name (format "*%s: dev*" project-name))
           (queue-buf-name (format "*%s: queue*" project-name)))
      ;; Kill existing buffers if they exist
      (when (get-buffer dev-buf-name) (kill-buffer dev-buf-name))
      (when (get-buffer queue-buf-name) (kill-buffer queue-buf-name))
      (let ((frame (make-frame `((name . ,(format "Dev: %s" project-name))))))
        (select-frame-set-input-focus frame)
        (let ((default-directory project-root))
          ;; Create first vterm for dev server
          (multi-vterm)
          (rename-buffer dev-buf-name)
          (let ((dev-buf (current-buffer)))
            ;; Split horizontally (top/bottom)
            (split-window-below)
            ;; Create second vterm for queue in bottom window
            (other-window 1)
            (multi-vterm)
            (rename-buffer queue-buf-name)
            ;; Send commands to both vterms
            (vterm-send-string "pnpm queue:dev")
            (vterm-send-return)
            ;; Switch to dev buffer and send its command
            (select-window (get-buffer-window dev-buf))
            (vterm-send-string "pnpm run dev")
            (vterm-send-return)))
        (message "Dev environment spawned for %s" project-name))))

  (defun mr-x/restart-dev-environment ()
    "Restart rec project dev processes by sending C-c and re-running commands."
    (interactive)
    (let ((dev-buf (get-buffer "*rec: dev*"))
          (queue-buf (get-buffer "*rec: queue*")))
      (when dev-buf
        (with-current-buffer dev-buf
          (vterm-send-C-c)
          (run-at-time "0.5 sec" nil
            (lambda (buf)
              (with-current-buffer buf
                (vterm-send-string "pnpm run dev")
                (vterm-send-return)))
            dev-buf)))
      (when queue-buf
        (with-current-buffer queue-buf
          (vterm-send-C-c)
          (run-at-time "0.5 sec" nil
            (lambda (buf)
              (with-current-buffer buf
                (vterm-send-string "pnpm queue:dev")
                (vterm-send-return)))
            queue-buf)))
      (message "Restarting rec dev environment")))

  (defun mr-x/clear-and-restart-dev-environment ()
    "Clear both dev terminals and restart dev processes."
    (interactive)
    (let ((dev-buf (get-buffer "*rec: dev*"))
          (queue-buf (get-buffer "*rec: queue*")))
      (when dev-buf
        (with-current-buffer dev-buf
          (vterm-send-C-c)
          (run-at-time "0.3 sec" nil
            (lambda (buf)
              (with-current-buffer buf
                (vterm-send-string "clear")
                (vterm-send-return)
                (run-at-time "0.3 sec" nil
                  (lambda (buf2)
                    (with-current-buffer buf2
                      (vterm-send-string "pnpm run dev")
                      (vterm-send-return)))
                  buf)))
            dev-buf)))
      (when queue-buf
        (with-current-buffer queue-buf
          (vterm-send-C-c)
          (run-at-time "0.3 sec" nil
            (lambda (buf)
              (with-current-buffer buf
                (vterm-send-string "clear")
                (vterm-send-return)
                (run-at-time "0.3 sec" nil
                  (lambda (buf2)
                    (with-current-buffer buf2
                      (vterm-send-string "pnpm queue:dev")
                      (vterm-send-return)))
                  buf)))
            queue-buf)))
      (message "Clearing and restarting rec dev environment")))

  ;; Casa (home-lab): one vterm, because services/casa/dev.sh runs the fake
  ;; backend and Vite together on Marcos's reserved ports 5173/8774 (it stops
  ;; an agent's copy squatting on them).
  (defconst mr-x/casa-dev-root "~/home-lab/")
  (defconst mr-x/casa-dev-buffer "*casa: dev*")
  (defconst mr-x/casa-dev-command "services/casa/dev.sh")

  (defun mr-x/casa-project-p ()
    "Non-nil when the current project is the home-lab checkout."
    (let ((root (ignore-errors (projectile-project-root))))
      (and root (string= (file-truename root) (file-truename mr-x/casa-dev-root)))))

  (defun mr-x/casa-dev--start (frame)
    "Show a fresh `mr-x/casa-dev-buffer' running Casa's dev server as FRAME's only window.
The vterm is built off-screen and marked raised: vterm buffers are popups
here (`mr-x/popup-buffer-p'), and a popup lands in a side window, which
`delete-other-windows' refuses to leave alone."
    (when (get-buffer mr-x/casa-dev-buffer)
      (let ((kill-buffer-query-functions nil)) (kill-buffer mr-x/casa-dev-buffer)))
    (with-selected-frame frame
      (let* ((default-directory mr-x/casa-dev-root)
             (buf (save-window-excursion (multi-vterm) (current-buffer))))
        (with-current-buffer buf
          (rename-buffer mr-x/casa-dev-buffer)
          (setq-local popper-popup-status 'raised))
        (let ((win (or (window-main-window frame) (frame-first-window frame))))
          (when (window-parameter win 'window-side) (setq win (frame-first-window frame)))
          (select-window win)
          (delete-other-windows-internal win)
          (set-window-buffer win buf))
        (with-current-buffer buf
          (vterm-send-string mr-x/casa-dev-command)
          (vterm-send-return))
        buf)))

  (defun mr-x/spawn-casa-dev ()
    "Show Casa's dev server in the frame 'Dev: casa' (made if missing), running."
    (interactive)
    (let ((frame (or (seq-find (lambda (f) (equal (frame-parameter f 'name) "Dev: casa")) (frame-list))
                     (make-frame '((name . "Dev: casa"))))))
      (select-frame-set-input-focus frame)
      (mr-x/casa-dev--start frame)
      (message "Casa dev: http://localhost:5173/")))

  (defun mr-x/restart-casa-dev (&optional clear)
    "Stop Casa's dev server with C-c and start it again; CLEAR the screen first if non-nil."
    (interactive)
    (let ((buf (get-buffer mr-x/casa-dev-buffer)))
      (if (not buf)
          (mr-x/spawn-casa-dev)
        (with-current-buffer buf
          (vterm-send-C-c)
          ;; dev.sh's trap needs a moment to stop both halves and free the ports.
          (run-at-time "1 sec" nil
            (lambda (b)
              (with-current-buffer b
                (when clear (vterm-send-string "clear") (vterm-send-return))
                (vterm-send-string mr-x/casa-dev-command)
                (vterm-send-return)))
            buf))
        (message "Restarting Casa dev"))))

  (defun mr-x/spawn-project-dev ()
    "Casa's dev server in home-lab, else the rec dev environment."
    (interactive)
    (if (mr-x/casa-project-p) (mr-x/spawn-casa-dev) (mr-x/spawn-dev-environment)))

  (defun mr-x/restart-project-dev ()
    "Restart Casa's dev server in home-lab, else rec's."
    (interactive)
    (if (mr-x/casa-project-p) (mr-x/restart-casa-dev) (mr-x/restart-dev-environment)))

  (defun mr-x/clear-and-restart-project-dev ()
    "Clear and restart Casa's dev server in home-lab, else rec's."
    (interactive)
    (if (mr-x/casa-project-p) (mr-x/restart-casa-dev t) (mr-x/clear-and-restart-dev-environment)))


(use-package ox-hugo
  :ensure t
  :after (ox))

(use-package simple-httpd
  :ensure t)



(defvar mr-x/keymap-explorer-dir
  (expand-file-name "~/.dotfiles/macos/keymap-explorer/"))
(defvar mr-x/keymap-explorer-port 8080)
(defvar mr-x/keymap-explorer--process nil)

(defun mr-x/keymap-explorer--port-busy-p ()
  (ignore-errors
    (delete-process
     (open-network-stream "keymap-probe" nil "127.0.0.1"
                          mr-x/keymap-explorer-port))
    t))

(defun mr-x/keymap-explorer-serve (&optional open)
  "Start the keymap explorer live-server in the background.
With prefix arg OPEN, also open it in the browser."
  (interactive "P")
  (let ((url (format "http://localhost:%d/" mr-x/keymap-explorer-port)))
    (cond
     ((process-live-p mr-x/keymap-explorer--process)
      (message "Keymap explorer already up: %s" url))
     ((mr-x/keymap-explorer--port-busy-p)
      (message "Port %d already in use; leaving it alone"
               mr-x/keymap-explorer-port))
     (t
      (let ((default-directory mr-x/keymap-explorer-dir))
        (setq mr-x/keymap-explorer--process
              (make-process
               :name "keymap-explorer"
               :buffer " *keymap-explorer-server*"
               :command (list (or (executable-find "live-server")
                                  "/opt/homebrew/bin/live-server")
                              (format "--port=%d" mr-x/keymap-explorer-port)
                              "--no-browser" "--quiet")
               :noquery t)))
      (message "Keymap explorer up: %s" url)))
    (when open (browse-url url))))

(defun mr-x/keymap-explorer-open ()
  "Open the keymap explorer in the default browser.
Starts the live-server first if nothing is listening yet."
  (interactive)
  (unless (or (process-live-p mr-x/keymap-explorer--process)
              (mr-x/keymap-explorer--port-busy-p))
    (mr-x/keymap-explorer-serve)
    (sleep-for 0.5))
  (browse-url (format "http://localhost:%d/" mr-x/keymap-explorer-port)))

(defun mr-x/keymap-explorer-stop ()
  "Stop the keymap explorer live-server started by Emacs."
  (interactive)
  (when (process-live-p mr-x/keymap-explorer--process)
    (delete-process mr-x/keymap-explorer--process))
  (setq mr-x/keymap-explorer--process nil)
  (message "Keymap explorer stopped"))

;; Always up: start a few idle seconds after the daemon boots.
(when (daemonp)
  (run-with-idle-timer 5 nil #'mr-x/keymap-explorer-serve))

;; Remember last position in files (like a real bookmark)
(save-place-mode 1)
(setq bookmark-set-fringe-mark nil)


(use-package pdf-tools
  :ensure t
  :mode ("\\.pdf\\'" . pdf-view-mode)
  :config
  (pdf-tools-install)
  (evil-define-key 'normal pdf-view-mode-map (kbd "SPC") nil)  ;; compiles the epdfinfo server
  ;; Auto-refresh PDF buffers when the file changes on disk (e.g. after LaTeX recompile)
  (add-hook 'pdf-view-mode-hook #'auto-revert-mode))

;; Extend save-place to remember PDF page positions
(use-package saveplace-pdf-view
  :ensure t
  :after pdf-tools)

(use-package org-noter
  :ensure (:host github :repo "org-noter/org-noter")
  :after pdf-tools)

;;; Book Reading Feature
;;; Quick access to currently reading books via org-roam + pdf-tools

(defvar mr-x/books-directory "~/Documents/Books/"
  "Directory where PDF books are stored.")

(defun mr-x/org-roam-get-reading-books ()
  "Return list of org-roam nodes tagged with 'reading'."
  (seq-filter
   (lambda (node)
     (member "reading" (org-roam-node-tags node)))
   (org-roam-node-list)))

(defun mr-x/book-format-candidate (node)
  "Format NODE as 'Title - Author' for completion display."
  (let* ((title (org-roam-node-title node))
         (author (or (cdr (assoc "AUTHOR" (org-roam-node-properties node)))
                     "Unknown")))
    (cons (format "%s - %s" title author) node)))

(defun mr-x/info-reading-bookmarks ()
  "Return alist of (display . bookmark-name) for Info reading bookmarks."
  (require 'bookmark)
  (bookmark-maybe-load-default-file)
  (mapcar
   (lambda (bm)
     (let* ((name (car bm))
            (manual (string-remove-prefix "info-reading/" name))
            (node (bookmark-prop-get name 'info-node)))
       (cons (format "%s @ %s [Info]" manual (or node "Top")) name)))
   (seq-filter
    (lambda (bm) (string-prefix-p "info-reading/" (car bm)))
    bookmark-alist)))

(defun mr-x/select-reading-book ()
  "Select a currently reading book or Info manual."
  (interactive)
  (let* ((books (mr-x/org-roam-get-reading-books))
         (book-candidates (mapcar #'mr-x/book-format-candidate books))
         (info-candidates (mr-x/info-reading-bookmarks))
         (all-candidates (append book-candidates info-candidates)))
    (if (null all-candidates)
        (user-error "Nothing currently being read. Use SPC r n to add a book")
      (let* ((choice (completing-read "Select: " all-candidates nil t))
             (value (cdr (assoc choice all-candidates))))
        (cond
         ((org-roam-node-p value) (mr-x/book-open-pdf value))
         ((stringp value) (bookmark-jump value)))))))

(defun mr-x/book-open-pdf (node)
  "Open the PDF for org-roam NODE at the saved page."
  (let* ((props (org-roam-node-properties node))
         (pdf-path (cdr (assoc "PDF_PATH" props)))
         (page (string-to-number (or (cdr (assoc "CURRENT_PAGE" props)) "1"))))
    (if (and pdf-path (file-exists-p (expand-file-name pdf-path)))
        (progn
          (find-file (expand-file-name pdf-path))
          (pdf-view-goto-page page))
      (user-error "PDF not found: %s" pdf-path))))

(defun mr-x/book-open-notes ()
  "Open the org-roam note for a reading book."
  (interactive)
  (let* ((books (mr-x/org-roam-get-reading-books))
         (candidates (mapcar #'mr-x/book-format-candidate books)))
    (if (null candidates)
        (user-error "No books currently being read")
      (let* ((choice (completing-read "Open notes for: " candidates nil t))
             (node (cdr (assoc choice candidates))))
        (find-file (org-roam-node-file node))))))

(defun mr-x/book-new ()
  "Create a new book note by selecting a PDF interactively."
  (interactive)
  (let* ((pdf (read-file-name "Select book PDF: " mr-x/books-directory nil t nil
                               (lambda (f) (or (directory-name-p f)
                                               (string-suffix-p ".pdf" f t)))))
         (pdf-path (abbreviate-file-name pdf))
         (default-title (file-name-sans-extension (file-name-nondirectory pdf)))
         (title (read-string (format "Book title [%s]: " default-title) nil nil default-title))
         (author (read-string "Author: "))
         (total-pages (let ((n (string-trim
                                (shell-command-to-string
                                 (format "mdls -name kMDItemNumberOfPages -raw %s"
                                         (shell-quote-argument (expand-file-name pdf)))))))
                        (if (string-match-p "^[0-9]+$" n) n
                          (number-to-string (read-number "Total pages: "))))))
    (org-roam-capture-
     :node (org-roam-node-create :title title)
     :templates
     `(("b" "book" plain
        "* Summary\n\n%?"
        :if-new (file+head
                 "${slug}.org"
                 ,(format ":PROPERTIES:\n:AUTHOR: %s\n:PDF_PATH: %s\n:CURRENT_PAGE: 1\n:TOTAL_PAGES: %s\n:NOTER_DOCUMENT: %s\n:END:\n#+title: ${title}\n#+filetags: reading\n"
                          author pdf-path total-pages pdf-path))
        :unnarrowed t)))))

(defun mr-x/book-update-progress ()
  "Save reading progress in current buffer (PDF or Info)."
  (interactive)
  (cond
   ((derived-mode-p 'Info-mode)
    (let* ((manual (file-name-sans-extension
                    (file-name-nondirectory Info-current-file)))
           (bm-name (format "info-reading/%s" manual)))
      (bookmark-set bm-name)
      (message "Saved progress: %s @ %s" manual Info-current-node)))
   ((derived-mode-p 'pdf-view-mode)
    (let* ((current-page (pdf-view-current-page))
           (pdf-file (expand-file-name (buffer-file-name)))
           (books (mr-x/org-roam-get-reading-books))
           (node (seq-find
                  (lambda (n)
                    (let ((p (cdr (assoc "PDF_PATH" (org-roam-node-properties n)))))
                      (and p (string= (expand-file-name p) pdf-file))))
                  books)))
      (unless node
        (user-error "No reading note found for this PDF"))
      (let ((org-file (org-roam-node-file node)))
        (with-current-buffer (find-file-noselect org-file)
          (goto-char (point-min))
          (org-entry-put (point) "CURRENT_PAGE" (number-to-string current-page))
          (save-buffer))
        (message "Progress saved: page %d" current-page))))
   (t (user-error "Not in a PDF or Info buffer"))))

(defun mr-x/book-mark-finished ()
  "Mark a reading book or Info manual as finished."
  (interactive)
  (let* ((books (mr-x/org-roam-get-reading-books))
         (book-candidates (mapcar #'mr-x/book-format-candidate books))
         (info-candidates (mr-x/info-reading-bookmarks))
         (all-candidates (append book-candidates info-candidates)))
    (if (null all-candidates)
        (user-error "Nothing currently being read")
      (let* ((choice (completing-read "Mark finished: " all-candidates nil t))
             (value (cdr (assoc choice all-candidates))))
        (cond
         ((org-roam-node-p value)
          (let ((file (org-roam-node-file value)))
            (with-current-buffer (find-file-noselect file)
              (goto-char (point-min))
              (when (re-search-forward "^#\\+filetags:.*\\breading\\b" nil t)
                (replace-match
                 (replace-regexp-in-string
                  "\\breading\\b" "read" (match-string 0)))
                (save-buffer)
                (message "Marked '%s' as finished!"
                         (org-roam-node-title value))))))
         ((stringp value)
          (bookmark-delete value)
          (message "Removed Info bookmark: %s"
                   (string-remove-prefix "info-reading/" value))))))))

(with-eval-after-load 'pdf-tools
  (defhydra hydra-pdf (:hint nil :color pink :foreign-keys run)
    "
PDF View
─────────────────────────────────────────────────
_j_/_k_: next/prev page     _+_/_-_: zoom in/out
_J_/_K_: scroll down/up     _0_: reset zoom
_g_: goto page               _f_: fit page
_G_: last page               _w_: fit width
                             _H_: fit height

_s_: search    _d_: dark mode     _o_: org-noter
_r_: revert    _a_: annotations   _c_: copy region

_q_: quit
"
    ("j" pdf-view-next-page)
    ("k" pdf-view-previous-page)
    ("J" pdf-view-scroll-up-or-next-page)
    ("K" pdf-view-scroll-down-or-previous-page)
    ("g" pdf-view-goto-page)
    ("G" pdf-view-last-page)
    ("+" pdf-view-enlarge)
    ("-" pdf-view-shrink)
    ("0" pdf-view-scale-reset)
    ("f" pdf-view-fit-page-to-window)
    ("w" pdf-view-fit-width-to-window)
    ("H" pdf-view-fit-height-to-window)
    ("s" isearch-forward :color blue)
    ("d" pdf-view-midnight-minor-mode)
    ("o" org-noter :color blue)
    ("a" pdf-annot-list-annotations :color blue)
    ("r" revert-buffer)
    ("c" pdf-view-kill-ring-save :color blue)
    ("q" nil :color blue))

  (evil-define-key 'normal pdf-view-mode-map (kbd ",") #'hydra-pdf/body))


(use-package sicp
  :ensure t)


  (use-package markdown-mode
    :ensure t
    ;; Don't register .md here - poly-markdown-mode handles it (with code block highlighting)
    :custom
    (markdown-command "pandoc --syntax-highlighting=none")
    :config
    ;; Gruvbox-styled markdown faces (matches preview CSS)
    (custom-set-faces
     ;; Headings - orange
     '(markdown-header-face-1 ((t (:foreground "#fe8019" :weight bold :height 1.4))))
     '(markdown-header-face-2 ((t (:foreground "#fe8019" :weight bold :height 1.3))))
     '(markdown-header-face-3 ((t (:foreground "#fe8019" :weight bold :height 1.2))))
     '(markdown-header-face-4 ((t (:foreground "#fabd2f" :weight bold :height 1.1))))
     '(markdown-header-face-5 ((t (:foreground "#fabd2f" :weight bold))))
     '(markdown-header-face-6 ((t (:foreground "#928374" :weight bold))))
     ;; Code - aqua
     '(markdown-code-face ((t (:foreground "#8ec07c" :background "#3c3836"))))
     '(markdown-inline-code-face ((t (:foreground "#8ec07c" :background "#3c3836"))))
     '(markdown-pre-face ((t (:foreground "#8ec07c" :background "#3c3836"))))
     ;; Links - blue
     '(markdown-link-face ((t (:foreground "#83a598"))))
     '(markdown-url-face ((t (:foreground "#83a598" :underline t))))
     ;; Bold/Italic - yellow/purple
     '(markdown-bold-face ((t (:foreground "#fabd2f" :weight bold))))
     '(markdown-italic-face ((t (:foreground "#d3869b" :slant italic))))
     ;; Lists - green
     '(markdown-list-face ((t (:foreground "#b8bb26"))))
     ;; Blockquote - gray
     '(markdown-blockquote-face ((t (:foreground "#928374" :slant italic))))
     ;; Markup characters - dimmed
     '(markdown-markup-face ((t (:foreground "#665c54"))))))

  ;; Syntax highlighting in markdown code blocks
  (use-package polymode
    :ensure t)
  
  (use-package poly-markdown
    :ensure t
    :after (polymode markdown-mode)
    :mode ("\\.md\\'" . poly-markdown-mode)
    :config
    ;; Suppress org-element parser errors in polymode indirect buffers
    ;; (org-mode chokes on markdown ** syntax in ```org code blocks)
    (add-to-list 'warning-suppress-types '(org-element)))

  (use-package markdown-xwidget
    :ensure (:host github
             :repo "cfclrk/markdown-xwidget"
             :files (:defaults "resources"))
    :no-require t ; asset bundle only; never load the xwidget renderer
    :after markdown-mode
    :demand t
    :bind (:map markdown-mode-map
           ("C-c C-c x" . mr-x/markdown-portal-preview-mode)
           ("C-c C-c m" . mr-x/markdown-mermaid-toggle-look))
    :config
    (require 'json)
    (defgroup mr-x/markdown-preview nil
      "Markdown and Mermaid previews in Portal." :group 'markdown)
    (defcustom mr-x/markdown-mermaid-theme "base"
      "Mermaid theme used by Portal previews."
      :type 'string :group 'mr-x/markdown-preview)
    (defvar mr-x/markdown-preview-directory
      (expand-file-name "var/markdown-previews" user-emacs-directory))
    (defvar mr-x/markdown-preview-assets-ready nil)
    (defun mr-x/markdown-preview-resource (relative)
      "Return bundled RELATIVE asset within Portal's readable preview tree."
      (let ((destination (expand-file-name "assets" mr-x/markdown-preview-directory)))
        (unless (and (file-directory-p destination)
                     (member destination mr-x/markdown-preview-assets-ready))
          (make-directory destination t)
          (copy-directory
           (expand-file-name "resources" (file-name-directory (locate-library "markdown-xwidget")))
           destination nil t t)
          (push destination mr-x/markdown-preview-assets-ready))
        (expand-file-name relative destination)))
    (defun mr-x/markdown-preview-css-paths (custom-css)
      "Keep styles inside the preview tree, where Portal can read them."
      (let ((copy (mr-x/markdown-preview-resource (file-name-nondirectory custom-css))))
        (copy-file custom-css copy t)
        (list (mr-x/markdown-preview-resource "github_css/dark.css")
              (mr-x/markdown-preview-resource "highlight_css/gruvbox-dark-medium.css")
              copy)))
    (defun mr-x/markdown-preview-base-header ()
      "Read the bundled HTML template without loading its old renderer."
      (let ((header (with-temp-buffer
                      (insert-file-contents (mr-x/markdown-preview-resource "header.html"))
                      (buffer-string))))
        (dolist (entry '(("mathjax-js" . "tex-mml-chtml.js")
                         ("highlight-js" . "highlight.min.js")
                         ("mermaid-js" . "mermaid.min.js")))
          (setq header (string-replace
                        (concat "{{ " (car entry) " }}")
                        (browse-url-file-url (mr-x/markdown-preview-resource (cdr entry))) header)))
        (string-replace "{{ mermaid-theme }}" "base" header)))

    ;; Global Mermaid defaults.  These are deliberately separate defcustoms:
    ;; `M-x customize-option' can change them without editing package code, and
    ;; diagram-local YAML frontmatter still wins when one diagram needs a
    ;; different look, theme, or layout.
    (defcustom mr-x/markdown-mermaid-look "classic"
      "Default Mermaid drawing style used by Markdown Portal previews.
The `mr-x/markdown-mermaid-toggle-look' command switches this between
`classic' and `handDrawn'.  Diagram-local frontmatter can override it."
      :type '(choice (const "classic") (const "handDrawn"))
      :group 'mr-x/markdown-preview)

    (defcustom mr-x/markdown-mermaid-font-family
      "Iosevka, ui-monospace, SFMono-Regular, Menlo, monospace"
      "Font stack used inside Mermaid diagrams."
      :type 'string
      :group 'mr-x/markdown-preview)

    (defcustom mr-x/markdown-mermaid-hand-drawn-seed 17
      "Stable Mermaid roughness seed used by the hand-drawn look."
      :type 'integer
      :group 'mr-x/markdown-preview)

    (defcustom mr-x/markdown-mermaid-theme-variables
      '((background . "#282828")
        (primaryColor . "#3c3836")
        (primaryTextColor . "#ebdbb2")
        (primaryBorderColor . "#d79921")
        (secondaryColor . "#504945")
        (secondaryTextColor . "#fbf1c7")
        (secondaryBorderColor . "#b8bb26")
        (tertiaryColor . "#665c54")
        (tertiaryTextColor . "#fbf1c7")
        (tertiaryBorderColor . "#83a598")
        (lineColor . "#83a598")
        (textColor . "#ebdbb2")
        (mainBkg . "#3c3836")
        (nodeBorder . "#d79921")
        (clusterBkg . "#32302f")
        (clusterBorder . "#665c54")
        (titleColor . "#fe8019")
        (edgeLabelBackground . "#282828"))
      "Gruvbox Mermaid theme variables passed to the `base' theme.
Add or replace entries here to restyle every preview; use `classDef' in
a diagram when only particular nodes should change."
      :type '(alist :key-type symbol :value-type string)
      :group 'mr-x/markdown-preview)

    (defcustom mr-x/markdown-mermaid-flowchart-options
      '((htmlLabels . t)
        (wrappingWidth . 340)
        (padding . 14)
        (nodeSpacing . 45)
        (rankSpacing . 62)
        (curve . "basis")
        (useMaxWidth . t))
      "Mermaid `flowchart' layout options.
Mermaid's stock `wrappingWidth' of 200 pixels wraps every label into a
ragged column roughly twenty monospace characters wide, so it is raised
here.  Diagram-local `%%{init: {\"flowchart\": {...}}}%%' still wins."
      :type '(alist :key-type symbol :value-type sexp)
      :group 'mr-x/markdown-preview)

    (defcustom mr-x/markdown-mermaid-theme-css
      (concat
       ;; Mermaid measures HTML labels in a probe element that inherits the
       ;; preview's GitHub font stack, then renders them in `fontFamily'.
       ;; When the two disagree the computed node boxes are too tall or too
       ;; short (labels visibly clip).  Pin one font everywhere labels live.
       ".nodeLabel, .nodeLabel p, .edgeLabel, .edgeLabel p,"
       " .cluster-label, .cluster-label p, .label, .labelText,"
       " foreignObject div, foreignObject span {\n"
       "  font-family: " mr-x/markdown-mermaid-font-family " !important;\n"
       "  font-size: 15px !important;\n"
       "  line-height: 1.45 !important;\n"
       "}\n"
       ".titleText { fill: #fe8019 !important; font-size: 1.35rem !important; font-weight: 800 !important; }\n"
       ".cluster-label text, .cluster-label span { color: #fabd2f !important; fill: #fabd2f !important; font-size: 1.08rem !important; font-weight: 750 !important; }\n"
       ;; Mermaid sizes a cluster's title band for one line, so a wrapped
       ;; subgraph title is drawn clipped through the cluster border.  Keep
       ;; those titles on a single line; nodes still wrap normally.
       ".cluster-label, .cluster-label p, .cluster-label div,"
       " .cluster-label .nodeLabel {\n"
       "  white-space: nowrap !important;\n"
       "  text-align: center !important;\n"
       "}\n"
       ".nodeLabel { font-weight: 600; }\n"
       ;; Multi-line labels read as prose when centred.  Left-align node
       ;; bodies; edge labels are short and stay centred.
       ".nodeLabel, .nodeLabel p { text-align: left !important; }\n"
       ".nodeLabel p { margin: 0 !important; }\n"
       ".nodeLabel p + p { margin-top: 3px !important; }\n"
       ".edgeLabel, .edgeLabel p { text-align: center !important; }\n"
       ;; A Markdown-string label writes one <p> per line, so the first line
       ;; of a multi-line node becomes its heading for free.
       ".nodeLabel p:first-child:not(:only-child) {\n"
       "  color: #fabd2f !important;\n"
       "  font-weight: 800 !important;\n"
       "  letter-spacing: 0.01em !important;\n"
       "}\n"
       ;; Card classes.  Declared once here so any diagram can just write
       ;; `:::card-accent' without repeating a classDef palette.
       ".node.card-accent > rect, .node.card-accent > polygon,"
       " .node.card-accent > path {\n"
       "  fill: #3c3836 !important;\n"
       "  stroke: #fe8019 !important;\n"
       "  stroke-width: 2px !important;\n"
       "}\n"
       ".node.card-accent .nodeLabel p:first-child { color: #fe8019 !important; }\n"
       ".node.card-muted > rect, .node.card-muted > polygon,"
       " .node.card-muted > path {\n"
       "  fill: #32302f !important;\n"
       "  stroke: #665c54 !important;\n"
       "  stroke-width: 1.5px !important;\n"
       "}\n"
       ".node.card-muted .nodeLabel, .node.card-muted .nodeLabel p { color: #a89984 !important; }\n"
       ".node.card-muted .nodeLabel p:first-child { color: #bdae93 !important; }\n"
       ".node.card-warn > rect, .node.card-warn > polygon,"
       " .node.card-warn > path {\n"
       "  fill: #422b21 !important;\n"
       "  stroke: #fb4934 !important;\n"
       "  stroke-width: 2px !important;\n"
       "}\n"
       ".node.card-warn .nodeLabel p:first-child { color: #fb4934 !important; }\n"
       ".node.card-ghost > rect, .node.card-ghost > polygon,"
       " .node.card-ghost > path {\n"
       "  fill: transparent !important;\n"
       "  stroke: #665c54 !important;\n"
       "  stroke-width: 1.5px !important;\n"
       "  stroke-dasharray: 5 4 !important;\n"
       "}\n"
       ".node.card-ghost .nodeLabel, .node.card-ghost .nodeLabel p { color: #928374 !important; }")
      "Extra Mermaid CSS for diagram titles, group headings, and labels.
Also defines the site-wide `card-accent', `card-muted', `card-warn', and
`card-ghost' node classes, applied in a diagram with `:::card-accent'."
      :type 'string
      :group 'mr-x/markdown-preview)

    (defcustom mr-x/markdown-mermaid-full-width nil
      "When non-nil, let Mermaid diagrams use the full preview viewport.
Regular Markdown prose keeps the preview’s readable 980-pixel column."
      :type 'boolean
      :group 'mr-x/markdown-preview)

    (defcustom mr-x/markdown-mermaid-gutter 24
      "Horizontal viewport gutter in pixels around Mermaid blocks."
      :type 'natnum
      :group 'mr-x/markdown-preview)

    (defcustom mr-x/markdown-mermaid-inline-max-width 1100
      "Maximum width in pixels for an inline Mermaid diagram.
Set `mr-x/markdown-mermaid-full-width' non-nil to ignore this cap."
      :type 'natnum
      :group 'mr-x/markdown-preview)

    ;; Custom CSS files for markdown preview
    (defvar mr-x/markdown-gruvbox-css-file
      (expand-file-name "etc/markdown-gruvbox-claude.css" user-emacs-directory))
    (defvar mr-x/agent-recall-css-file
      (expand-file-name "etc/agent-recall-transcript.css" user-emacs-directory))
    (defvar mr-x/agent-recall-js-file
      (expand-file-name "etc/agent-recall-transcript.js" user-emacs-directory))
    (defvar mr-x/markdown-mermaid-viewer-css-file
      (expand-file-name "etc/markdown-mermaid-viewer.css"
                        user-emacs-directory))
    (defvar mr-x/markdown-mermaid-viewer-js-file
      (expand-file-name "etc/markdown-mermaid-viewer.js"
                        user-emacs-directory))

    (defun mr-x/markdown-mermaid-config ()
      "Return the editable site-wide Mermaid configuration as an alist."
      (let ((theme-variables (copy-tree mr-x/markdown-mermaid-theme-variables)))
        (setf (alist-get 'fontFamily theme-variables)
              mr-x/markdown-mermaid-font-family)
        `((theme . ,mr-x/markdown-mermaid-theme)
          (look . ,mr-x/markdown-mermaid-look)
          (handDrawnSeed . ,mr-x/markdown-mermaid-hand-drawn-seed)
          (startOnLoad . t)
          (flowchart . ,mr-x/markdown-mermaid-flowchart-options)
          (themeVariables . ,theme-variables)
          (themeCSS . ,mr-x/markdown-mermaid-theme-css))))

    ;; The phone renders the same diagrams with the same engine, so it
    ;; reads this same config rather than keeping a second copy of the
    ;; palette.  Exporting here means the JSON is refreshed whenever
    ;; the preview configuration loads; `syzygy-export-mermaid-config' is also a
    ;; command for a manual refresh after a Customize edit.
    (when (require 'syzygy-mermaid nil t)
      (syzygy-export-mermaid-config))

    (defun mr-x/markdown-mermaid-layout-style ()
      "Return inline sizing and viewer CSS for Mermaid preview blocks."
      (let* ((gutter mr-x/markdown-mermaid-gutter)
             (double-gutter (* 2 gutter))
             (max-width mr-x/markdown-mermaid-inline-max-width)
             (half-max-width (format "%g" (/ max-width 2.0)))
             (viewer-css
              (with-temp-buffer
                (insert-file-contents mr-x/markdown-mermaid-viewer-css-file)
                (buffer-string))))
        (concat
         "\n<style id=\"mr-x-mermaid-layout\">\n"
         ;; GitHub's `.markdown-body { margin: 0; }' has greater specificity
         ;; than the bundled template's `body { margin: 0 auto; }'.  Restore the
         ;; centering the package intended before sizing the diagram block.
         "body.markdown-body {\n"
         "  margin-left: auto !important;\n"
         "  margin-right: auto !important;\n"
         "}\n"
         "pre:has(> code.mermaid) {\n"
         "  box-sizing: border-box !important;\n"
         (if mr-x/markdown-mermaid-full-width
             (concat
              (format "  width: calc(100vw - %dpx) !important;\n"
                      double-gutter)
              (format
               "  margin-left: calc(50%% - 50vw + %dpx) !important;\n"
               gutter))
           (concat
            (format
             "  width: min(%dpx, calc(100vw - %dpx)) !important;\n"
             max-width double-gutter)
            (format
             (concat "  margin-left: calc(50%% - min(%spx, "
                     "calc(50vw - %dpx))) !important;\n")
             half-max-width gutter)))
         "  max-width: none !important;\n"
         "  margin-top: 16px !important;\n"
         "  margin-right: 0 !important;\n"
         "  margin-bottom: 16px !important;\n"
         "  overflow-x: auto !important;\n"
         "}\n"
         "pre > code.mermaid {\n"
         "  display: block !important;\n"
         "  width: 100% !important;\n"
         "}\n"
         "pre > code.mermaid > svg {\n"
         "  display: block !important;\n"
         "  width: 100% !important;\n"
         "  max-width: none !important;\n"
         "  height: auto !important;\n"
         "  margin: 0 auto !important;\n"
         "}\n"
         viewer-css
         "\n</style>\n")))

    (defun mr-x/markdown-mermaid-viewer-script ()
      "Return the Mermaid inspection UI as an inline script element."
      (concat
       "\n<script id=\"mr-x-mermaid-viewer-script\">\n"
       (with-temp-buffer
         (insert-file-contents mr-x/markdown-mermaid-viewer-js-file)
         (buffer-string))
       "\n</script>\n"))

    (defun mr-x/markdown-mermaid-header-html ()
      "Return the bundled header with the editable Mermaid config.
Replace the package's initializer so Mermaid is initialized exactly once."
      (let* ((header-html
              (mr-x/markdown-preview-base-header))
             (initializer-regexp
              "mermaid\\.initialize({\\(?:.\\|\n\\)*?});")
             (initializer
              (concat "mermaid.initialize("
                      (json-encode (mr-x/markdown-mermaid-config))
                      ");")))
        (unless (string-match initializer-regexp header-html)
          (error "The bundled Mermaid initializer was not found"))
        (replace-match initializer t t header-html)))

    (defun mr-x/markdown--remove-html-class (attributes class-name)
      "Remove CLASS-NAME from HTML ATTRIBUTES.
Return (NEW-ATTRIBUTES . REMOVED-P), preserving every other attribute."
      (let ((case-fold-search t)
            (class-regexp
             "\\([[:space:]]+class=\\)\\([\"']\\)\\([^\"']*\\)\\2"))
        (if (not (string-match class-regexp attributes))
            (cons attributes nil)
          (let* ((attribute-begin (match-beginning 0))
                 (attribute-end (match-end 0))
                 (attribute-prefix (match-string 1 attributes))
                 (quote-mark (match-string 2 attributes))
                 (class-value (match-string 3 attributes))
                 (classes (split-string class-value "[[:space:]]+" t))
                 (removed (member class-name classes))
                 (remaining (delete class-name (copy-sequence classes))))
            (if (not removed)
                (cons attributes nil)
              (cons
               (concat
                (substring attributes 0 attribute-begin)
                (when remaining
                  (concat attribute-prefix
                          quote-mark
                          (string-join remaining " ")
                          quote-mark))
                (substring attributes attribute-end))
               t))))))

    (defun mr-x/markdown--add-html-class (attributes class-name)
      "Add CLASS-NAME to HTML ATTRIBUTES unless it is already present."
      (let ((case-fold-search t)
            (class-regexp
             "\\([[:space:]]+class=\\)\\([\"']\\)\\([^\"']*\\)\\2"))
        (if (not (string-match class-regexp attributes))
            (concat attributes " class=\"" class-name "\"")
          (let* ((value-begin (match-beginning 3))
                 (value-end (match-end 3))
                 (class-value (match-string 3 attributes))
                 (classes (split-string class-value "[[:space:]]+" t)))
            (if (member class-name classes)
                attributes
              (concat
               (substring attributes 0 value-begin)
               (string-join (append classes (list class-name)) " ")
               (substring attributes value-end)))))))

    (defun mr-x/markdown-normalize-pandoc-mermaid-html (html)
      "Move Pandoc's Mermaid class to the code element in HTML.
Pandoc emits `<pre class=\"mermaid\"><code>...', while Mermaid.js and
the preview discover `<code class=\"mermaid\">...'."
      (let ((opening-regexp
             "<pre\\([^>]*\\)>\\([[:space:]]*\\)<code\\([^>]*\\)>"))
        (replace-regexp-in-string
         opening-regexp
         (lambda (opening)
           (save-match-data
             ;; Match again because callback match data otherwise indexes HTML,
             ;; not this isolated opening-tag string.
             (string-match opening-regexp opening)
             (let* ((pre-attributes (match-string 1 opening))
                    (between (match-string 2 opening))
                    (code-attributes (match-string 3 opening))
                    (pre-result
                     (mr-x/markdown--remove-html-class
                      pre-attributes "mermaid")))
               (if (not (cdr pre-result))
                   opening
                 (format "<pre%s>%s<code%s>"
                         (car pre-result)
                         between
                         (mr-x/markdown--add-html-class
                          code-attributes "mermaid"))))))
         html t t)))

    (defun mr-x/markdown-normalize-pandoc-mermaid-file (file)
      "Apply the Pandoc Mermaid compatibility transform to HTML FILE."
      (with-temp-buffer
        (insert-file-contents file)
        (let* ((source-coding buffer-file-coding-system)
               (original (buffer-string))
               (normalized
                (mr-x/markdown-normalize-pandoc-mermaid-html original)))
          (unless (equal original normalized)
            (erase-buffer)
            (insert normalized)
            (let ((coding-system-for-write source-coding))
              (write-region (point-min) (point-max) file nil 'silent)))))
      file)

    (defun mr-x/markdown-preview-header-html (&optional transcript-p)
      "Build preview header HTML, adding transcript behavior when TRANSCRIPT-P."
      (let ((header-html
             (concat (mr-x/markdown-mermaid-header-html)
                     (mr-x/markdown-mermaid-layout-style)
                     (mr-x/markdown-mermaid-viewer-script))))
        (if transcript-p
            (concat header-html
                    "\n<script>\n"
                    "window.addEventListener('load', function() {\n"
                    (with-temp-buffer
                      (insert-file-contents mr-x/agent-recall-js-file)
                      (buffer-string))
                    "\n});\n</script>")
          header-html)))

    (defun mr-x/markdown-mermaid-export-source (source)
      "Export Mermaid SOURCE as a standalone themed inspector page."
      (when (string-empty-p (string-trim source))
        (user-error "Mermaid source is empty"))
      (make-directory mr-x/markdown-preview-directory t)
      (let* ((digest (substring (secure-hash 'sha256 source) 0 16))
             (output
              (expand-file-name
               (format "agent-shell-mermaid-%s.html" digest)
               mr-x/markdown-preview-directory)))
        (with-temp-buffer
          (markdown-mode)
          (insert "```mermaid\n" source)
          (unless (string-suffix-p "\n" source)
            (insert "\n"))
          (insert "```\n")
          (setq-local markdown-css-paths
                      (mr-x/markdown-preview-css-paths mr-x/markdown-gruvbox-css-file))
          ;; `markdown-standalone' switches to its output buffer before it
          ;; reads this variable, so keep the header dynamically bound rather
          ;; than buffer-local to this synthetic source buffer.
          (let ((markdown-xhtml-header-content
                 (mr-x/markdown-preview-header-html)))
            ;; Avoid making `markdown-export' save this buffer as source.
            (set-buffer-modified-p nil)
            (markdown-export output)))
        (mr-x/markdown-normalize-pandoc-mermaid-file output)))

    (defun mr-x/agent-recall-transcript-p ()
      "Return non-nil if current buffer is an agent-shell transcript.
Matches by path via agent-recall when available, otherwise sniffs the
\"# Agent Shell Transcript\" header line every transcript starts with,
so cleaned/copied transcripts outside .agent-shell/transcripts/ still
get the transcript preview styling."
      (or (and (buffer-file-name)
               (fboundp 'agent-recall--transcript-file-p)
               (agent-recall--transcript-file-p (buffer-file-name)))
          (save-excursion
            (goto-char (point-min))
            (looking-at-p "# Agent Shell Transcript"))))

    (defun mr-x/markdown-mermaid-toggle-look (&optional persist)
      "Toggle Mermaid previews between classic and hand-drawn rendering.
With PERSIST non-nil (as when called interactively), save the new default
through Customize.  An active Portal preview refreshes immediately.
Diagram-local frontmatter with its own `look' remains authoritative."
      (interactive (list t))
      (let ((next-look (if (equal mr-x/markdown-mermaid-look "classic")
                           "handDrawn"
                         "classic")))
        (if persist
            (customize-save-variable 'mr-x/markdown-mermaid-look next-look)
          (setq mr-x/markdown-mermaid-look next-look))
        (when (bound-and-true-p mr-x/markdown-portal-preview-mode)
          (setq markdown-xhtml-header-content
                (mr-x/markdown-preview-header-html
                 (mr-x/agent-recall-transcript-p)))
          (markdown-live-preview-export))
        (when (fboundp 'syzygy-export-mermaid-config)
          (syzygy-export-mermaid-config))
        (message "Mermaid look: %s%s"
                 next-look
                 (if persist " (saved)" ""))
        next-look))

    (defun mr-x/markdown-mermaid-pop-out (source)
      "Export Mermaid SOURCE and open its inspector in a new Portal view."
      (let ((output (mr-x/markdown-mermaid-export-source source)))
        (portal-open-url (concat (browse-url-file-url output) "#mr-x-mermaid-view=0"))
        output))

    (defun mr-x/markdown-portal-preview-buffer-p (buffer-name _action)
      "Match WebKit previews belonging to an active Markdown preview."
      (when-let* ((buffer (get-buffer buffer-name)))
        (with-current-buffer buffer
          (and (derived-mode-p 'portal-web-mode)
               (buffer-live-p markdown-live-preview-source-buffer)
               (buffer-local-value 'mr-x/markdown-portal-preview-mode
                                   markdown-live-preview-source-buffer)))))

    ;; Markdown restores the renderer's temporary window layout before its
    ;; final display-buffer call.  Apply placement at that final display too.
    (add-to-list 'display-buffer-alist
                 '(mr-x/markdown-portal-preview-buffer-p
                   (display-buffer-same-window)))

    (defun mr-x/markdown-portal-preview-file (file)
      "Render generated HTML FILE in Portal and return its preview buffer."
      (mr-x/markdown-normalize-pandoc-mermaid-file file)
      (portal-render-html file)
      (current-buffer))

    (defvar-local mr-x/markdown-portal-original-settings nil)
    (defun mr-x/markdown-portal-standalone (original &rest args)
      "Carry the source buffer's preview header into generated HTML."
      ;; markdown-standalone copies CSS paths but reads the header after
      ;; switching buffers.  Keep our settings local without losing scripts.
      (let* ((header (and (bound-and-true-p mr-x/markdown-portal-preview-mode)
                          markdown-xhtml-header-content))
             (output (apply original args)))
        (when header
          (with-current-buffer output
            (save-excursion
              (goto-char (point-min))
              (unless (search-forward "id=\"mr-x-mermaid-layout\"" nil t)
                (goto-char (point-min))
                (when (search-forward "</head>" nil t)
                  (goto-char (match-beginning 0))
                  (insert header))))))
        output))
    (advice-add 'markdown-standalone :around #'mr-x/markdown-portal-standalone)

    (defun mr-x/markdown-portal-restore-settings ()
      "Restore this source buffer's settings after previewing."
      (dolist (entry mr-x/markdown-portal-original-settings)
        (if (nth 1 entry)
            (set (make-local-variable (car entry)) (nth 2 entry))
          (kill-local-variable (car entry))))
      (setq mr-x/markdown-portal-original-settings nil))

    (define-minor-mode mr-x/markdown-portal-preview-mode
      "Preview Markdown on save in Portal, including Mermaid and math."
      :lighter " Portal"
      (if mr-x/markdown-portal-preview-mode
          (unless mr-x/markdown-portal-original-settings
            (setq mr-x/markdown-portal-original-settings
                  (mapcar (lambda (symbol)
                            (list symbol (local-variable-p symbol) (symbol-value symbol)))
                          '(markdown-css-paths markdown-xhtml-header-content
                            markdown-live-preview-window-function
                            markdown-live-preview-delete-export markdown-split-window-direction)))
            (condition-case err
                (progn
                  (setq-local markdown-css-paths
                              (mr-x/markdown-preview-css-paths
                               (if (mr-x/agent-recall-transcript-p)
                                   mr-x/agent-recall-css-file mr-x/markdown-gruvbox-css-file)))
                  (setq-local markdown-xhtml-header-content
                              (mr-x/markdown-preview-header-html (mr-x/agent-recall-transcript-p)))
                  (setq-local markdown-live-preview-window-function #'mr-x/markdown-portal-preview-file)
                  ;; Native loading is asynchronous; keep its file on disk.
                  (setq-local markdown-live-preview-delete-export nil)
                  (setq-local markdown-split-window-direction 'any)
                  (markdown-live-preview-mode 1))
              (error
               (setq mr-x/markdown-portal-preview-mode nil)
               (mr-x/markdown-portal-restore-settings)
               (signal (car err) (cdr err)))))
        (markdown-live-preview-mode -1)
        (mr-x/markdown-portal-restore-settings)))

    ;; Redirect preview HTML files to a dedicated directory
    (defvar mr-x/markdown-preview-directory
      (expand-file-name "var/markdown-previews" user-emacs-directory)
      "Directory for markdown preview HTML files.")
    
    (defun mr-x/markdown-export-file-name-redirect (orig-fn &optional extension)
      "Redirect markdown export files to `mr-x/markdown-preview-directory'."
      (when-let ((original (funcall orig-fn extension)))
        (unless (file-exists-p mr-x/markdown-preview-directory)
          (make-directory mr-x/markdown-preview-directory t))
        (expand-file-name (file-name-nondirectory original)
                          mr-x/markdown-preview-directory)))
    
    (advice-add 'markdown-export-file-name :around
                #'mr-x/markdown-export-file-name-redirect))

    ;; Export markdown to gruvbox-themed PDF via pandoc
    (defun my/md-to-pdf ()
      "Export current markdown buffer to gruvbox PDF."
      (interactive)
      (let* ((input (buffer-file-name))
             (output (concat (file-name-sans-extension input) ".pdf"))
             (script (expand-file-name "~/roaming/futura-renaissance/pax-paints/to-pdf.sh")))
        (save-buffer)
        (shell-command (format "%s %s %s" script (shell-quote-argument input) (shell-quote-argument output)))
        (message "Exported: %s" output)))




;; Cache treesit-auto's remap alist — without this, the expensive
;; treesit-language-available-p gets called for all 53 languages on
;; EVERY file open (~0.7s each), destroying org-agenda perf (87 files).
;; See: https://github.com/renzmann/treesit-auto/issues/135
(defvar my/treesit-remap-cache nil)
(defun my/cache-treesit-remap (fn &rest args)
  (or my/treesit-remap-cache
      (setq my/treesit-remap-cache (apply fn args))))
(advice-add #'treesit-auto--build-major-mode-remap-alist
            :around #'my/cache-treesit-remap)

(use-package treesit-auto
  :ensure t
  :custom
  (treesit-auto-install 'prompt)  ;; Ask before installing grammars
  :config
  (treesit-auto-add-to-auto-mode-alist 'all)
  (global-treesit-auto-mode))

(use-package yasnippet
  :ensure t
  :config
  (setq yas-snippet-dirs '("~/.emacs.d/snippets"))
  (define-key yas-minor-mode-map (kbd "<tab>") yas-maybe-expand)
  (define-key yas-minor-mode-map (kbd "TAB") yas-maybe-expand)
  (yas-global-mode 1))

(use-package yasnippet-snippets
  :ensure t
  :after yasnippet)

(use-package emmet-mode
  :ensure t
  :hook ((web-mode . emmet-mode)
         (html-mode . emmet-mode)
         (mhtml-mode . emmet-mode)
         (css-mode . emmet-mode)
         (tsx-ts-mode . emmet-mode))
  :config
  (setq emmet-move-cursor-between-quotes t
        emmet-expand-jsx-className? t))

;; Corfu for in-buffer completion
;; TAB-and-Go completion style:
;;   RET   → just inserts a newline, ignores the popup
;;   TAB   → cycles through candidates
;;   C-g   → dismisses the popup
;;   Keep typing → popup filters/dismisses naturally
(use-package corfu
  :ensure t
  :custom
  (corfu-cycle t)                ;; Enable cycling for `corfu-next/previous'
  (corfu-auto t)                 ;; Enable auto completion
  (corfu-auto-prefix 2)          ;; Minimum length of prefix
  (corfu-auto-delay 0.2)         ;; Delay before auto completion
  (corfu-quit-at-boundary nil)   ;; Never quit at completion boundary
  (corfu-quit-no-match t)        ;; Quit when there is no match
  (corfu-preview-current 'insert) ;; TAB-and-Go: cycling inserts the candidate
                                  ;; as a preview; keep typing to accept,
                                  ;; C-g to undo.  RET stays unbound on purpose
                                  ;; so it always sends/newlines in agent-shell.
  (corfu-on-exact-match nil)     ;; Configure handling of exact matches
  (corfu-preselect 'prompt)      ;; Don't preselect first candidate
  :bind (:map corfu-map
         ("TAB" . corfu-next)
         ([tab] . corfu-next)
         ("S-TAB" . corfu-previous)
         ([backtab] . corfu-previous))
  :init
  (global-corfu-mode)
  (keymap-unset corfu-map "RET"))

;; Cape - extra completion-at-point backends for Corfu
(use-package cape
  :ensure t
  :config
  (require 'cape-keyword)
  ;; Hide image files from cape-file candidates (typing in agent-shell
  ;; buffers otherwise pops screenshot names from the cwd — noisy, and slow
  ;; in image-heavy dirs).  completion-ignored-extensions won't do it:
  ;; orderless bypasses it, so filter at the capf instead.
  (defvar mr-x/image-file-ext-re
    (rx "." (or "png" "jpg" "jpeg" "gif" "webp" "svg" "heic" "bmp" "tiff" "ico") eos)
    "Extensions hidden from cape-file completion candidates.")
  (defun mr-x/cape-file-no-images ()
    "`cape-file', minus image files."
    (cape-wrap-predicate
     #'cape-file
     (lambda (cand)
       (let ((case-fold-search t))
         (not (string-match-p mr-x/image-file-ext-re
                              (if (symbolp cand) (symbol-name cand) cand)))))))
  ;; Same problem from the history side: agent-shell prompts that carried an
  ;; inline image keep the display prop in comint-input-ring, and corfu
  ;; renders the actual image in the popup (ugly + slow).  cape-history hands
  ;; the ring strings over raw, so strip properties before corfu sees them.
  (defun mr-x/cape-history-no-props ()
    "`cape-history', with text properties stripped from candidates."
    (pcase (cape-history)
      (`(,beg ,end ,table . ,plist)
       `(,beg ,end ,(mapcar #'substring-no-properties table) ,@plist))))
  ;; (add-hook 'completion-at-point-functions #'cape-dabbrev)  ;; heavy: scans all buffers
  (add-hook 'completion-at-point-functions #'mr-x/cape-file-no-images)
  (add-hook 'completion-at-point-functions #'cape-keyword)
  ;; (add-hook 'completion-at-point-functions #'cape-line)    ;; heavy: scans all buffers
  ;; (add-hook 'completion-at-point-functions #'cape-dict)    ;; heavy: reads system dictionary
  (add-hook 'completion-at-point-functions #'mr-x/cape-history-no-props)
  (add-hook 'completion-at-point-functions #'cape-elisp-block)
  (add-hook 'completion-at-point-functions #'cape-elisp-symbol)
  (add-hook 'completion-at-point-functions #'cape-abbrev))

;; LSP Mode for Language Server Protocol support
(use-package lsp-mode
  :ensure t
  :commands (lsp lsp-deferred)
  :hook ((typescript-ts-mode . lsp-deferred)
         (tsx-ts-mode . lsp-deferred)
         (js-ts-mode . lsp-deferred)
         (web-mode . lsp-deferred)
         ;; bash-language-server (brew); it runs shellcheck and shfmt
         ;; itself when they are on PATH.
         (sh-mode . lsp-deferred)
         (bash-ts-mode . lsp-deferred))
  :init
  (setq lsp-keymap-prefix "C-c l")
  ;; Set this before LSP starts so servers negotiate semantic tokens.
  ;; Tree-sitter still supplies syntax colors where no token is returned.
  (defun mr-x/enable-lsp-semantic-highlighting ()
    "Use language-server symbol colors in the current buffer."
    (setq-local lsp-semantic-tokens-enable t))
  (dolist (hook '(python-mode-hook python-ts-mode-hook
                  typescript-mode-hook typescript-ts-mode-hook
                  tsx-ts-mode-hook js-mode-hook js-ts-mode-hook
                  js2-mode-hook js2-jsx-mode-hook
                  lua-mode-hook lua-ts-mode-hook))
    (add-hook hook #'mr-x/enable-lsp-semantic-highlighting -10))
  :config
  ;; Performance tuning (gc-cons-threshold is set globally above)
  (setq read-process-output-max (* 1024 1024)) ;; 1mb
  (setq lsp-idle-delay 0.500)
  
  ;; UI settings
  (setq lsp-lens-enable nil)              ;; No code lens
  (setq lsp-headerline-breadcrumb-enable nil)  ;; No breadcrumbs
  (setq lsp-modeline-code-actions-enable nil)
  (setq lsp-modeline-diagnostics-enable t)
  (setq lsp-signature-auto-activate t)
  (setq lsp-signature-render-documentation nil)
  (setq lsp-eldoc-enable-hover t)
  (setq lsp-completion-provider :none)  ;; Let Corfu handle completion
  (setq lsp-enable-snippet t)
  (setq lsp-auto-guess-root t))         ;; take the git/project root, never ask

;; Luau: install the macOS binary from JohnnyMorganz/luau-lsp releases
;; in ~/.local/bin.  A .luaurc opts a project's .lua files into Luau;
;; .luau files opt in directly.  Ordinary Lua configs keep their own mode.
(add-to-list 'auto-mode-alist '("\\.luau\\'" . lua-ts-mode))

(with-eval-after-load 'lsp-mode
  (lsp-register-custom-settings
   '(("luau-lsp.platform.type" "standard")
     ("luau-lsp.sourcemap.enabled" nil t)))
  (lsp-register-client
   (make-lsp-client
    :new-connection
    (lsp-stdio-connection
     (lambda ()
       (list (or (executable-find "luau-lsp")
                 (expand-file-name "~/.local/bin/luau-lsp"))
             "lsp")))
    :activation-fn (lsp-activate-on "luau")
    :server-id 'luau-lsp
    :synchronize-sections '("luau-lsp"))))

(defun mr-x/luau-lsp-maybe-start ()
  "Start Luau LSP for local .luau files or projects with a .luaurc."
  (when (and buffer-file-name
             (not (file-remote-p buffer-file-name))
             (or (string-suffix-p ".luau" buffer-file-name)
                 (locate-dominating-file buffer-file-name ".luaurc")))
    (require 'lsp-mode)
    (setq-local lsp-language-id-configuration
                (cons (cons major-mode "luau") lsp-language-id-configuration))
    (setq-local lsp-enabled-clients '(luau-lsp))
    (lsp-deferred)))

(add-hook 'lua-mode-hook #'mr-x/luau-lsp-maybe-start)
(add-hook 'lua-ts-mode-hook #'mr-x/luau-lsp-maybe-start)

;; Python LSP via basedpyright (lsp-pyright supports both pyright and basedpyright)
(use-package lsp-pyright
  :ensure t
  :custom
  (lsp-pyright-langserver-command "basedpyright")
  :hook ((python-mode . (lambda () (require 'lsp-pyright) (lsp-deferred)))
         (python-ts-mode . (lambda () (require 'lsp-pyright) (lsp-deferred)))))

;; LSP UI for better LSP experience
(use-package lsp-ui
  :ensure t
  :commands (lsp-ui-mode lsp-ui-imenu)
  :hook (lsp-mode . lsp-ui-mode)
  :config
  (setq lsp-ui-sideline-enable nil)       ;; No sideline
  (setq lsp-ui-doc-enable t)              ;; Keep documentation
  (setq lsp-ui-doc-show-with-cursor nil)  ;; Don't show automatically
  (setq lsp-ui-doc-show-with-mouse t)     ;; Show on mouse hover
  (setq lsp-ui-doc-position 'at-point)
  (setq lsp-ui-peek-enable t))

(use-package consult-lsp
  :ensure t
  :after (lsp-mode consult))

;; Treemacs, used only for the LSP symbol tree (SPC ; I t), not as a file
;; browser. lsp-treemacs-symbols draws one icon per symbol kind.
(use-package treemacs
  :ensure t
  :commands (treemacs))

(use-package treemacs-evil
  :ensure t
  :after (treemacs evil))

(use-package treemacs-nerd-icons
  :ensure t
  :after treemacs
  :config
  (treemacs-load-theme "nerd-icons"))

(use-package lsp-treemacs
  :ensure t
  :after lsp-mode
  :commands (lsp-treemacs-symbols)
  :config
  (advice-add 'lsp-treemacs-symbols :around
              #'mr-x/lsp-treemacs-symbols-respect-pane))

;; lsp-treemacs-symbols hardcodes display-buffer-in-side-window, so the
;; tree took the frame's left edge and pushed the major pane inward (or
;; narrowed it on tall frames, pane above).  Open it as a right split of
;; the code window instead; the pane keeps its edge and size.
(defun mr-x/lsp-treemacs--work-window ()
  "Most relevant code window: not the major pane, a side window or dedicated."
  (let ((ordinary (lambda (w)
                    (not (or (window-parameter w 'major-pane)
                             (window-parameter w 'window-side)
                             (window-dedicated-p w))))))
    (if (funcall ordinary (selected-window))
        (selected-window)
      (car (sort (seq-filter ordinary (window-list nil 'nomini))
                 (lambda (a b) (> (window-use-time a) (window-use-time b))))))))

(defun mr-x/lsp-treemacs--display-in-work-area (orig buffer alist)
  "Show the symbol tree as a right split of the code window.
Other side-window callers go through ORIG with BUFFER and ALIST unchanged."
  (if (not (equal (buffer-name buffer) lsp-treemacs-symbols-buffer-name))
      (funcall orig buffer alist)
    (or (get-buffer-window buffer)
        (let ((code (mr-x/lsp-treemacs--work-window)))
          (if (not code)
              (funcall orig buffer alist)
            (let ((win (split-window code (- treemacs-width) 'right)))
              (set-window-buffer win buffer)
              ;; Dedicated, so treemacs's q (bury-buffer) deletes the split.
              (set-window-dedicated-p win t)
              (window-preserve-size win t t)
              win))))))

(defun mr-x/lsp-treemacs-symbols-respect-pane (orig &rest args)
  "Run ORIG with ARGS, placing the symbol tree beside the code, not the pane."
  (cl-letf* ((side (symbol-function 'display-buffer-in-side-window))
             ((symbol-function 'display-buffer-in-side-window)
              (lambda (buffer alist)
                (mr-x/lsp-treemacs--display-in-work-area side buffer alist))))
    (prog1 (apply orig args)
      (when-let ((buf (get-buffer lsp-treemacs-symbols-buffer-name)))
        ;; Evil's per-buffer map only.  local-set-key would write into the
        ;; shared treemacs-mode-map and clobber the file tree's o prefix.
        (with-current-buffer buf
          (evil-local-set-key 'treemacs (kbd "o")
                              #'mr-x/lsp-treemacs-show-symbol))))))

(defun mr-x/lsp-treemacs-show-symbol ()
  "Jump the code to the symbol at point, keeping the cursor in the tree.
Bound to o in the symbol tree only; the file tree keeps its o prefix."
  (interactive)
  (let ((tree (selected-window)))
    (treemacs-RET-action)
    (select-window tree)))

;; Optional: Kind icon for completion candidates
(use-package kind-icon
  :ensure t
  :after corfu
  :custom
  (kind-icon-default-face 'corfu-default)
  (kind-icon-default-style '(:padding 0 :stroke 0 :margin 0 :radius 0 :height 0.8 :scale 1.0))
  :config
  (add-to-list 'corfu-margin-formatters #'kind-icon-margin-formatter))


(use-package rainbow-delimiters
  :ensure t
  :hook (prog-mode . rainbow-delimiters-mode))

;; color literals (#555, rgb(...)) render with their color as background
(use-package rainbow-mode
  :ensure t
  :hook ((js-ts-mode web-mode css-mode) . rainbow-mode))

(electric-indent-mode -1)

;; Flycheck for syntax checking
(use-package flycheck
  :ensure t
  :hook ((emacs-lisp-mode . flycheck-mode)
         (emacs-lisp-mode . (lambda ()
                              ;; Disable checkdoc nagging about docstrings
                              (setq-local flycheck-disabled-checkers '(emacs-lisp-checkdoc)))))
  :config
  (setq flycheck-indication-mode 'right-fringe)
  (setq flycheck-emacs-lisp-load-path 'inherit))

(use-package suggest
  :ensure t
  :defer t)

(use-package elisp-demos
  :ensure t
  :config
  (advice-add 'describe-function-1 :after #'elisp-demos-advice-describe-function-1))


(use-package js-comint
  :ensure t
  :commands (run-js js-comint-repl js-comint-send-region
             js-comint-send-buffer js-comint-send-last-sexp
             js-comint-load-file)
  :hook (js-comint-mode . mr-x/js-comint-setup)
  :config
  (defun mr-x/js-comint-completion-at-point ()
    "Complete only when probes cannot disturb multiline Node input."
    (when (and comint-last-prompt
               (equal (buffer-substring-no-properties
                       (car comint-last-prompt) (cdr comint-last-prompt))
                      js-comint-prompt)
               (let ((input (js-comint--current-input)))
                 (and input (not (string-match-p "\n" input)))))
      (js-comint--capf)))

  (defun mr-x/js-comint-input-mode ()
    "Set up editor highlighting in comint's indirect input buffer."
    (if (treesit-ready-p 'javascript t)
        (progn
          (js-ts-mode)
          (setq-local treesit-font-lock-level 4)
          (treesit-font-lock-recompute-features))
      (js-mode))
    ;; Comint suppresses major-mode hooks in this buffer, including the
    ;; prog-mode hook that normally enables rainbow-delimiters.
    (rainbow-delimiters-mode 1))

  (defun mr-x/js-comint-setup ()
    "Set up JavaScript highlighting for REPL input and output."
    ;; js-comint borrows js-mode's font-lock rules without its parser setup.
    ;; Initialize the patterns and invalidate the cache when input changes.
    (js--update-quick-match-re)
    (add-hook 'before-change-functions #'js--flush-caches nil t)
    ;; Keep submitted input syntax-colored instead of replacing it with bold.
    (setq-local comint-highlight-input nil)
    ;; Both completion probes and filename fallbacks are unsafe/misleading
    ;; while Node is accumulating a multiline JavaScript expression.
    (setq-local completion-at-point-functions
                '(mr-x/js-comint-completion-at-point))
    (setq-local comint-indirect-setup-function #'mr-x/js-comint-input-mode)
    (comint-fontify-input-mode 1)))

;; Modern TypeScript setup with tree-sitter and LSP

;; .js, .mjs, .cjs and .jsx all get the same JavaScript highlighting and
;; LSP, in buffers and diffs.
(add-to-list 'auto-mode-alist '("\\.[cm]?jsx?\\'" . js-ts-mode))

;; Use built-in tree-sitter modes for TypeScript/TSX (Emacs 29+)
;; These provide better syntax highlighting and structural editing
(use-package typescript-ts-mode
  :mode (("\\.[cm]?ts\\'" . typescript-ts-mode)
         ("\\.tsx\\'" . tsx-ts-mode))
  :config
  (setq typescript-indent-level 2))

;; Tree-sitter grammar sources for TS/TSX. Both grammars live in
;; subdirectories of the same repo, so each needs an explicit source
;; dir (4th element) — a bare URL fails to build. With treesit-auto's
;; 'prompt setting, opening a .ts/.tsx file offers to compile these;
;; or run M-x treesit-install-language-grammar manually.
(add-to-list 'treesit-language-source-alist
             '(typescript "https://github.com/tree-sitter/tree-sitter-typescript" "master" "typescript/src"))
(add-to-list 'treesit-language-source-alist
             '(tsx "https://github.com/tree-sitter/tree-sitter-typescript" "master" "tsx/src"))

;; Add LSP support for TypeScript
(add-hook 'typescript-ts-mode-hook #'lsp-deferred)
(add-hook 'tsx-ts-mode-hook #'lsp-deferred)
(add-hook 'js-ts-mode-hook #'lsp-deferred)

;; Configure LSP for TypeScript
(with-eval-after-load 'lsp-mode
  ;; TypeScript/JavaScript specific settings
  (setq lsp-typescript-preferences-import-module-specifier "relative"
        lsp-typescript-preferences-quote-style "single"
        lsp-typescript-format-enable t
        lsp-javascript-format-enable t
        lsp-typescript-tsserver-log-verbosity "off"
        lsp-javascript-display-return-type-hints t
        lsp-typescript-display-return-type-hints t))

;; Optional: Prettier formatting for TypeScript/JavaScript
(use-package prettier
  :ensure t
  :hook ((typescript-ts-mode . prettier-mode)
         (tsx-ts-mode . prettier-mode)
         (js-ts-mode . prettier-mode)
         (json-ts-mode . prettier-mode)
         (css-mode . prettier-mode))
  :config
  (setenv "NODE_PATH" "/opt/homebrew/lib/node_modules")

  (setq prettier-enabled-parsers '(typescript tsx javascript json css scss)))

;; Web-mode for legacy support and template files
(use-package web-mode
  :ensure t
  :mode (("\\.html?\\'" . web-mode)
         ("\\.phtml\\'" . web-mode)
         ("\\.php\\'" . web-mode)
         ("\\.[agj]sp\\'" . web-mode)
         ("\\.as[cp]x\\'" . web-mode)
         ("\\.erb\\'" . web-mode)
         ("\\.mustache\\'" . web-mode)
         ("\\.djhtml\\'" . web-mode)
         ("\\.vue\\'" . web-mode))
  :config
  (setq web-mode-markup-indent-offset 2
        web-mode-css-indent-offset 2
        web-mode-code-indent-offset 2
        web-mode-enable-auto-pairing t
        web-mode-enable-css-colorization t)
  ;; Preserve rainbow-delimiters in embedded JS: /[^/]+/ must be one token.
  (require 'mr-x-web-mode))

;; Optional: Tailwind CSS LSP support
(use-package lsp-tailwindcss
  ;; not on MELPA (:ensure t can't resolve it) — pin the upstream repo
  :ensure (:host github :repo "merrickluo/lsp-tailwindcss")
  :init
  (setq lsp-tailwindcss-add-on-mode t)
  ;; resolve the server on PATH (nvm on some machines, brew on others) rather
  ;; than hardcoding a brew path — exec-path-from-shell makes it findable.
  (when-let ((server (executable-find "tailwindcss-language-server")))
    (setq lsp-tailwindcss-server-path server))
  :config
  (add-to-list 'lsp-tailwindcss-major-modes 'tsx-ts-mode)
  (add-to-list 'lsp-tailwindcss-major-modes 'typescript-ts-mode))




  ;; Add the tree-sitter grammar source
(add-to-list 'treesit-language-source-alist
             '(prisma "https://github.com/victorhqc/tree-sitter-prisma"))

;; Kotlin tree-sitter grammar + mode
(add-to-list 'treesit-language-source-alist
             '(kotlin "https://github.com/fwcd/tree-sitter-kotlin"))

(use-package kotlin-ts-mode
  :ensure (:host gitlab :repo "bricka/emacs-kotlin-ts-mode")
  :mode "\\.kt\\'")

;; Install the mode from GitHub
(use-package prisma-ts-mode
  :ensure (:host github :repo "nverno/prisma-ts-mode")
  :mode "\\.prisma\\'")







(use-package dotenv-mode
  :ensure t
  :mode ("\\.env\\..*\\'" . dotenv-mode))


(use-package auctex
  :ensure (auctex :pre-build (("./autogen.sh")
                              ("./configure"
                               "--without-texmf-dir"
                               "--with-packagelispdir=."
                               "--with-packagedatadir=.")
                              ("make"))
                  :build (:not elpaca--compile-info)
                  :files ("*.el" "doc" "etc" "images" "latex" "style"))
  :mode ("\\.tex\\'" . LaTeX-mode)
  :config
  (setq TeX-auto-save t
        TeX-parse-self t
        TeX-PDF-mode t)
  (setq-default TeX-engine 'default)
  (setq TeX-view-program-selection '((output-pdf "PDF Tools")))
  (setq TeX-source-correlate-start-server t)
  ;; Auto-revert PDF buffer after AUCTeX compilation
  (add-hook 'TeX-after-compilation-finished-functions #'TeX-revert-document-buffer))

;; Compile .tex on save with latexmk
(defun mr-x/latex-compile-on-save ()
  "Compile current LaTeX file with latexmk in the background."
  (let ((tex-file (buffer-file-name)))
    (when (and tex-file (string-suffix-p ".tex" tex-file))
      (let ((default-directory (file-name-directory tex-file)))
        (start-process "latexmk" "*latexmk*"
                       "/Library/TeX/texbin/latexmk" "-pdf"
                       "-interaction=nonstopmode"
                       (file-name-nondirectory tex-file))))))

;; Hook into both built-in latex-mode and AUCTeX's LaTeX-mode
(dolist (hook '(latex-mode-hook LaTeX-mode-hook))
  (add-hook hook
            (lambda ()
              (add-hook 'after-save-hook #'mr-x/latex-compile-on-save nil t))))



  ;;; Agent Shell - Native Emacs buffer for Claude Code
  ;; ACP (Agent Client Protocol) implementation for Emacs
  ;; Permission keys (1/2/3/0) only activate when a permission is pending;
  ;; otherwise they pass through to evil's digit-argument for motion counts (e.g., 13j).


;; The ask-user MCP server (~/src/ask-user-mcp) ships no Emacs Lisp: it
;; asks through `mr-x/ask' and `mr-x/select-or-input' from
;; lisp/mr-x-popup.el, loaded with the Org configuration above.

  (use-package acp
    :ensure (:host github :repo "xenodium/acp.el"))

  ;; Shell infrastructure for agent-shell
  (use-package shell-maker
    :ensure t)

  ;; Agent-shell ecosystem tangles to its own file
  (load (expand-file-name "agent-shell-config" user-emacs-directory))



  (use-package ledger-mode
    :ensure t
    :mode ("\\.dat\\'"
	   "\\.ledger\\'")
    :bind (:map ledger-mode-map
		("C-x C-s" . my/ledger-save))
    :preface
    (defvar my/ledger-finances-dir "~/roaming/personal/finances/"
      "Directory containing year-based ledger transaction files.")

    (defun my/ledger-current-year-file ()
      "Return path to current year's transaction file."
      (expand-file-name
       (format "%s-transactions.dat" (format-time-string "%Y"))
       my/ledger-finances-dir))

    (defun my/ledger-save ()
      "Automatically clean the ledger buffer at each save."
      (interactive)
      (save-excursion
	(when (buffer-modified-p)
	  (with-demoted-errors (ledger-mode-clean-buffer))
	  (save-buffer))))

    (defun my/ledger-get-accounts ()
      "Extract account names from current and previous year ledger files."
      (require 'ledger-mode)
      (let ((files (list (my/ledger-current-year-file)))
            (prev-year-file
             (expand-file-name
              (format "%s-transactions.dat"
                      (number-to-string (1- (string-to-number (format-time-string "%Y")))))
              my/ledger-finances-dir)))
        (when (file-exists-p prev-year-file)
          (push prev-year-file files))
        (with-temp-buffer
          (dolist (f files)
            (when (file-exists-p f)
              (goto-char (point-max))
              (insert-file-contents f nil nil nil t)))
          (let ((delay-mode-hooks t))
            (ledger-mode))
          (ledger-accounts-list-in-buffer))))

    (defun my/ledger-quick-add ()
      "Quickly add a ledger transaction from anywhere in Emacs.
Prompts for payee, amount, expense account, and payment source.
Appends to the current year's transaction file."
      (interactive)
      (require 'ledger-mode)
      (let* ((accounts (my/ledger-get-accounts))
             (date (format-time-string "%Y/%m/%d"))
             (payee (read-string "Payee: "))
             (amount (read-string "Amount: $"))
             (expense-account (completing-read "Expense account: " accounts nil nil "Expenses:"))
             (payment-source (completing-read "Payment source: " accounts nil nil))
             (file (my/ledger-current-year-file))
             (transaction (format "%s %s\n    %s  $%s\n    %s\n"
                                  date payee expense-account amount payment-source)))
        (with-temp-buffer
          (when (file-exists-p file)
            (insert-file-contents file)
            (goto-char (point-max)))
          (unless (or (bobp) (looking-back "\n\n" nil))
            (insert "\n"))
          (insert transaction)
          (write-region (point-min) (point-max) file))
        (when-let ((buf (find-buffer-visiting file)))
          (with-current-buffer buf
            (revert-buffer t t t)))
        (message "Added: %s %s | %s $%s -> %s"
                 date payee expense-account amount payment-source)))

    (defun my/ledger-simplefin-sync ()
      "Sync transactions from SimpleFIN into ledger."
      (interactive)
      (unless (y-or-n-p "Pull transactions from SimpleFIN? ")
        (user-error "Sync cancelled"))
      (let* ((script (expand-file-name "~/.dotfiles/macos/scripts/simplefin-sync.py"))
             (buf (get-buffer-create "*simplefin-sync*")))
        (with-current-buffer buf
          (erase-buffer)
          (insert "Syncing from SimpleFIN...\n\n"))
        (display-buffer buf)
        (set-process-sentinel
         (start-process "simplefin-sync" buf "python3" script)
         (lambda (proc _event)
           (when (eq (process-status proc) 'exit)
             (let ((file (my/ledger-current-year-file)))
               (when-let ((visited (find-buffer-visiting file)))
                 (with-current-buffer visited
                   (revert-buffer t t t))))
             (with-current-buffer (process-buffer proc)
               (goto-char (point-max))
               (insert "\nDone.")))))))

    (defun my/ledger-report-run (name cmd)
      "Run a ledger report CMD and display in buffer NAME."
      (let ((buf (get-buffer-create (format "*ledger: %s*" name)))
            (file (my/ledger-current-year-file)))
        (with-current-buffer buf
          (erase-buffer)
          (insert (format "── %s ──\n\n" name))
          (call-process-shell-command
           (format "ledger -f %s %s" (shell-quote-argument file) cmd)
           nil buf t)
          (goto-char (point-min)))
        (display-buffer buf)))

    (defun my/ledger-report-balance ()
      "Show all account balances."
      (interactive)
      (my/ledger-report-run "Balances" "balance"))

    (defun my/ledger-report-expenses ()
      "Show expenses sorted by amount."
      (interactive)
      (my/ledger-report-run "Expenses" "balance Expenses --sort \"-amount\""))

    (defun my/ledger-report-monthly ()
      "Show monthly spending breakdown."
      (interactive)
      (my/ledger-report-run "Monthly Spending" "register Expenses --monthly --collapse"))

    (defun my/ledger-report-subscriptions ()
      "Show subscription spending."
      (interactive)
      (my/ledger-report-run "Subscriptions" "balance Expenses:Subscriptions"))

    (defun my/ledger-report-register ()
      "Show full transaction register."
      (interactive)
      (my/ledger-report-run "Register" "register"))

    (defun my/ledger-report-net-worth ()
      "Show net worth (Assets + Liabilities)."
      (interactive)
      (my/ledger-report-run "Net Worth" "balance Assets Liabilities")))


(with-eval-after-load 'transient
  (require 'trakt-sync))

(use-package page-break-lines
  :ensure t)

(use-package posframe
  :ensure t)

(use-package ytr
  :vc (:url "https://github.com/xenodium/ytr" :rev :newest)
  :commands (ytr)
  :hook (ytr-mode . evil-emacs-state))

(use-package lights
  :ensure nil
  :commands (lights)
  :init
  (with-eval-after-load 'general
    (mr-x/leader-def
      "L" '(lights :wk "lights"))))

(use-package voicelog
  :ensure nil
  :commands (voicelog)
  :init
  (with-eval-after-load 'general
    (mr-x/leader-def
      "V" '(voicelog :wk "voice log"))))

(defconst mr-x/mon-script "~/.dotfiles/macos/scripts/monitor-mode.sh")

(defun mr-x/mon--run (&rest args)
  "Run monitor-mode.sh with ARGS asynchronously, echoing output when done."
  (let ((buf (generate-new-buffer " *mon*")))
    (set-process-sentinel
     (apply #'start-process "mon" buf (expand-file-name mr-x/mon-script) args)
     (lambda (proc _event)
       (unless (process-live-p proc)
         (let ((out (with-current-buffer (process-buffer proc)
                      (string-trim (buffer-string)))))
           (message "mon %s: %s" (string-join args " ")
                    (if (string-empty-p out) "done" out))
           (kill-buffer (process-buffer proc))))))))

(defun mr-x/mon (command)
  "Run a monitor-mode COMMAND — same args as the `mon' shell alias."
  (interactive
   (list (completing-read "mon: "
                          '("nemesis" "pollux" "pollux nemesis"
                            "nemesis pollux" "pollux work" "status"
                            "toggle romulus" "toggle remus"
                            "romulus pollux" "romulus nemesis" "romulus work"
                            "remus pollux" "remus nemesis" "remus work"
                            "lupa pollux" "lupa work" "reset"
                            "flip" "flip normal" "flip flipped"
                            "solo romulus" "solo remus" "solo off"
                            "kill romulus" "kill remus" "kill lupa"))))
  (apply #'mr-x/mon--run (split-string command)))

(defun mr-x/mon-kill (display)
  "Drop DISPLAY from POLLUX, or bring it back if it is already dropped."
  (interactive
   (list (completing-read "mon kill: " '("romulus" "remus" "lupa") nil t)))
  (mr-x/mon--run "kill" display))

(defun mr-x/mon-solo (target)
  "POLLUX on one Dell and nothing else; TARGET off reconnects what that dropped."
  (interactive
   (list (completing-read "mon solo: " '("romulus" "remus" "off") nil t)))
  (mr-x/mon--run "solo" target))

(defun mr-x/mon-flip ()
  "Toggle which way the Dells face on NEMESIS: normal (west) <-> flipped (east)."
  (interactive)
  (mr-x/mon--run "flip"))

(defun mr-x/mon-toggle-romulus ()
  "Flip ROMULUS between POLLUX and NEMESIS."
  (interactive)
  (mr-x/mon--run "toggle" "romulus"))

(defun mr-x/mon-toggle-remus ()
  "Flip REMUS between POLLUX and NEMESIS."
  (interactive)
  (mr-x/mon--run "toggle" "remus"))

(defun mr-x/mon-nemesis ()
  "ROMULUS + REMUS -> NEMESIS."
  (interactive)
  (mr-x/mon--run "nemesis"))

(defun mr-x/mon-pollux ()
  "ROMULUS + REMUS + LUPA -> POLLUX."
  (interactive)
  (mr-x/mon--run "pollux"))

(defun mr-x/mon-pollux-nemesis ()
  "ROMULUS -> POLLUX, REMUS -> NEMESIS."
  (interactive)
  (mr-x/mon--run "pollux" "nemesis"))

(defun mr-x/mon-status ()
  "Echo which machine each monitor points at."
  (interactive)
  (mr-x/mon--run "status"))
