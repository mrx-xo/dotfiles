;;; major-pane.el --- Toggle agent-shell side panel -*- lexical-binding: t; -*-

;;; Commentary:
;; Cmd+i to toggle agent-shell: above on tall frames, left on wide ones.
;; `major-pane-set-placement' overrides placement per frame or restores auto.
;; C-u Cmd+i to toggle full-frame mode with layout restore.
;; When no agent-shell buffer exists, shows a launcher menu.
;; Includes a buffer picker (consult or hydra+posframe) for choosing
;; among multiple agent-shell conversations, with per-action config.
;;
;; IMPORTANT — routing conversations into the pane:
;;   Many code paths display agent-shell buffers (agent-shell itself,
;;   agent-recall resume, plain pop-to-buffer callers).  To make ALL of
;;   them land in the major-pane with state kept in sync, add
;;   `major-pane-display-buffer-action' to `display-buffer-alist' in
;;   your USER CONFIG (e.g. emacs.org), not in this file:
;;
;;     (add-to-list 'display-buffer-alist
;;                  '("Claude Agent @" (major-pane-display-buffer-action)))
;;
;;   Keeping `agent-shell-display-action' set to a matching
;;   display-buffer-in-direction action is a harmless fallback; the
;;   alist entry takes precedence whenever it matches.

;;; Code:

(require 'seq)
(require 'cl-lib)

(defgroup major-pane nil
  "Toggle agent-shell side panel."
  :group 'agent-shell)

;;; Customization

(defcustom major-pane-width 0.30
  "Width of the agent-shell side panel as a fraction of the frame."
  :type 'float
  :group 'major-pane)

(defcustom major-pane-height 0.35
  "Height of an above/below agent-shell panel as a fraction of the frame."
  :type 'float
  :group 'major-pane)

(defcustom major-pane-direction 'auto
  "Default placement of the agent-shell panel.
`auto' chooses above on frames taller than wide (in pixels), otherwise
left.  `major-pane-set-placement' can override this for each frame."
  :type '(choice (const auto) (const left) (const right)
                 (const above) (const below))
  :group 'major-pane)

(defcustom major-pane-modes '(agent-shell-mode)
  "Major modes whose buffers count as pane conversations.
Derived modes match too.  The authoritative membership signal —
`major-pane-buffer-pattern' is only a mode-free fallback (fake
buffers in tests/labs, buffers created before their mode is set)."
  :type '(repeat symbol)
  :group 'major-pane)

(defcustom major-pane-title-max-words 4
  "Most words kept when a conversation adopts the agent's session title.
Trailing filler words (\"and\", \"the\", \"for\" ...) left by the cut are
dropped too.  nil keeps the whole title.  A name you type is never cut."
  :type '(choice (const :tag "No limit" nil) natnum)
  :group 'major-pane)

(defcustom major-pane-sync-labels-to-agent t
  "When non-nil, a name you type for a conversation becomes its session title.
The agent stores the title with the session, so its own session list
(and a resume picker) shows your name.  Placeholder names are not sent.
Needs an agent that can rename sessions (`session/set_title')."
  :type 'boolean
  :group 'major-pane)

(defconst major-pane--title-filler-words
  '("a" "an" "and" "as" "at" "by" "for" "from" "in" "into" "of" "on" "or"
    "the" "to" "via" "with" "-" "--" "—" "–" "&" "+" "|" "/" ":")
  "Words a shortened title should not end on.")

(defun major-pane--shorten-title (title)
  "Return TITLE cut to `major-pane-title-max-words' words.
Trailing filler words and punctuation are dropped after the cut."
  (let ((words (split-string title "[ \t\n]+" t)))
    (if (or (null major-pane-title-max-words)
            (<= (length words) major-pane-title-max-words))
        title
      (let ((kept (seq-take words major-pane-title-max-words)))
        (while (and (cdr kept)
                    (member (downcase (car (last kept)))
                            major-pane--title-filler-words))
          (setq kept (butlast kept)))
        (string-trim-right (string-join kept " ") "[,;:.—–-]+")))))

(defcustom major-pane-buffer-pattern "Agent @ "
  "Regex fallback identifying agent conversation buffers by name.
agent-shell names buffers \"<Agent> Agent @ <project>\" for every
agent type (Claude, Goose, ...), so this matches them all."
  :type 'string
  :group 'major-pane)

(defcustom major-pane-launcher-buffer-name "*Agent Shell*"
  "Name of the launcher buffer."
  :type 'string
  :group 'major-pane)

(defcustom major-pane-picker-style 'consult
  "Picker style for choosing agent-shell buffers.
Can be a symbol applied globally:
  - `consult' -- use completing-read (works with ivy/vertico/etc.)
  - `hydra' -- use hydra + posframe popup

Or an alist mapping action symbols to styles for per-action config:
  ((send-region . consult)
   (swap-buffer . hydra)
   (t . consult))
The key t serves as the fallback default."
  :type '(choice (const consult)
                 (const hydra)
                 (repeat (cons (choice symbol (const t))
                               (choice (const consult) (const hydra)))))
  :group 'major-pane)

(defcustom major-pane-picker-max-visible 8
  "Maximum items visible in the hydra picker before scrolling."
  :type 'integer
  :group 'major-pane)

(defcustom major-pane-prompt-label-on-start nil
  "Whether a new conversation asks for a name.
nil never asks.  t asks for every new conversation, including ones
started by a timer or another process (phone, restore, fork).
`launch' asks only inside a keyboard launch, one that let-binds
`major-pane-launch-prompt-label'.  The prompt is pre-filled with
`major-pane--default-label'; Enter keeps that as a provisional name."
  :type '(choice (const :tag "Never" nil)
                 (const :tag "Every new conversation" t)
                 (const :tag "Keyboard launches only" launch))
  :group 'major-pane)

(defvar major-pane-launch-prompt-label nil
  "Non-nil while a keyboard launch is creating a conversation.
Let-bind it around a launch command so that, with
`major-pane-prompt-label-on-start' set to `launch', the new
conversation asks for a name.")

;;; Faces
;;
;; All pane chrome styling lives here.  Tweak with `customize-face',
;; `set-face-attribute', or a theme — render code never hardcodes colors.

(defface major-pane-banner
  '((t :background "#458588" :foreground "#fbf1c7" :weight bold :box nil))
  "Base face for the banner row (remapped over `tab-line' in the pane).
Gruvbox neutral blue with cream ink."
  :group 'major-pane)

(defface major-pane-banner-model
  '((t :foreground "#fbf1c7" :weight bold))
  "Face for the model name segment in the banner."
  :group 'major-pane)

(defface major-pane-banner-info
  '((t :foreground "#ebdbb2"))
  "Face for informational banner segments (effort, mode, context, cost)."
  :group 'major-pane)

(defface major-pane-banner-alert
  '((t :foreground "#fb4934" :weight bold))
  "Face for alarming banner segments (e.g. Bypass permission mode)."
  :group 'major-pane)

(defface major-pane-banner-separator
  '((t :foreground "#d5c4a1"))
  "Face for the ➤ separators between banner segments."
  :group 'major-pane)

(defface major-pane-tab-bar
  '((t :background "#1d2021" :box nil))
  "Base face for the tab row (remapped over `header-line' in the pane)."
  :group 'major-pane)

(defface major-pane-tab-active
  '((t :background "#201e1d" :foreground "#fbf1c7" :weight bold
       :box (:line-width (6 . -4) :color "#fabd2f")))
  "Face for the active conversation tab.
Dimmed body wrapped in a 4px gruvbox-yellow box (no underline).  The
adjacent dividers also go yellow, except where an orange anchor rail
owns the left edge (see `major-pane--render-tabs'), so the selected tab
reads as one solid outlined unit."
  :group 'major-pane)

(defface major-pane-tab-inactive
  '((t :foreground "#7c6f64"
       :box (:line-width (6 . -1) :color "#1d2021")))
  "Face for inactive conversation tabs.
Flat on `major-pane-tab-bar'; the invisible box matches the bar so
tabs get side padding without a visible border."
  :group 'major-pane)

(defface major-pane-tab-attention-busy
  '((t :inherit major-pane-tab-inactive
       :foreground "#fbf1c7"
       :background "#6b3010"
       :box (:line-width (6 . -1) :color "#6b3010")))
  "Face for a tab whose agent is generating — the \"pill\".
Dark ember orange: a low simmer while the convo cooks.  Live status,
not an unseen flag — it survives activation and is replaced by
done/perms when the turn resolves.  Gruvbox-faded scheme: orange =
cooking, green = ready, red = needs you (see
sandbox lisp/major-pane-tab-schemes-test.el for the shootout)."
  :group 'major-pane)

(defface major-pane-tab-active-busy
  '((t :inherit major-pane-tab-active :background "#5c1e02"))
  "Face for the active tab while its agent is generating.
Dimmed orange interior; inherits the active tab's yellow box.  Without
this the active face would stomp the busy color."
  :group 'major-pane)

(defface major-pane-tab-active-done
  '((t :inherit major-pane-tab-active :background "#50500d"))
  "Face for the active tab with a not-yet-engaged finished turn.
Dimmed olive interior; inherits the active tab's yellow box.  Stays
flagged until the user enters insert state in the buffer."
  :group 'major-pane)

(defface major-pane-tab-active-perms
  '((t :inherit major-pane-tab-active :background "#6b120e"))
  "Face for the active tab while a permission request is pending.
Dimmed red interior; inherits the active tab's yellow box.  Stays red
until the prompt is actually answered, even while you're looking at it."
  :group 'major-pane)

(defface major-pane-tab-attention-done
  '((t :inherit major-pane-tab-inactive
       :foreground "#fbf1c7" :weight bold
       :background "#79740e"
       :underline (:color "#b8bb26" :position 0)
       :box (:line-width (6 . -1) :color "#79740e")))
  "Face for an inactive tab that finished a turn while unfocused.
The \"full\" treatment in green: faded gruvbox green + bright green
underline + bold — a response is ready, CI-green style.  Cleared when
the tab becomes active."
  :group 'major-pane)

(defface major-pane-tab-attention-perms
  '((t :inherit major-pane-tab-inactive
       :foreground "#fbf1c7" :weight bold
       :background "#9d0006"
       :underline (:color "#fb4934" :position 0)
       :box (:line-width (6 . -1) :color "#9d0006")))
  "Face for an inactive tab waiting on a permission response.
The \"full\" treatment in red: faded gruvbox red + bright red underline
+ bold — the agent needs you.  Cleared when the tab becomes active."
  :group 'major-pane)

(defface major-pane-tab-attention-done-marker
  '((t :inherit major-pane-dim :foreground "#b8bb26" :weight bold))
  "Face for the ‹N / N› overflow counter when a hidden convo has a
finished turn (green, matching the done tab)."
  :group 'major-pane)

(defface major-pane-tab-attention-perms-marker
  '((t :inherit major-pane-dim :foreground "#fb4934" :weight bold))
  "Face for the ‹N / N› overflow counter when a hidden convo is
waiting on a permission response (red) — outranks orange."
  :group 'major-pane)

(defface major-pane-tab-attention-busy-marker
  '((t :inherit major-pane-dim :foreground "#99551d"))
  "Face for the ‹N / N› overflow counter when a hidden convo is
generating (dim orange) — outranked by done and perms."
  :group 'major-pane)

(defvar-local major-pane--tab-attention nil
  "Attention state for this conversation, or nil when there's nothing new.
`perms' — waiting on a permission response (full red, outranks all).
`done'  — a turn finished, response ready (full orange).
`busy'  — the agent is generating (orange pill; live status).
`busy' is set on `input-submitted'/`permission-response' for any
registered buffer; `done'/`perms' only for a non-active buffer, and
are cleared when the buffer becomes the active tab (`busy' is not).")

(defvar-local major-pane--done-at nil
  "Time this conversation entered the `done' state, or nil.
Drives the done-state decay: fresh finishers animate the ping, older
ones fade to plain green, then to nothing (see `major-pane--done-tier').")

(defface major-pane-tab-separator
  '((t :foreground "#000000" :background "#000000"))
  "Face for the divider between conversation tabs.
The default divider is a pixel-width space, which draws the
:background; the :foreground covers glyph dividers (e.g. │) set via
`major-pane-tab-divider'."
  :group 'major-pane)

(defface major-pane-tab-separator-active
  '((t :foreground "#fabd2f" :background "#fabd2f"))
  "Face for dividers flanking the active tab.
Gruvbox yellow, matching the active tab's box, so the selected tab
reads as one continuous yellow-outlined unit.  An anchored active tab
keeps its left divider dark because its orange rail owns that boundary
(see `major-pane--render-tabs')."
  :group 'major-pane)

(defface major-pane-tab-anchor-rail
  '((t :background "#fe8019"))
  "Face for the left edge rail on anchored tabs.
Gruvbox orange — the rig's \"user\" accent (phone UI prompt rail,
LIVE badge), and bright against the dark burnt-orange busy
backgrounds (#5c1e02/#99551d), so the rail stays legible on every
attention state."
  :group 'major-pane)

(defface major-pane-tab-hover
  '((t :background "#2b2827" :foreground "#fbf1c7"
       :box (:line-width (6 . -1) :color "#2b2827")))
  "Hover face for a plain inactive tab — a subtle darkening.
Stateful tabs use `major-pane-tab-hover-busy'/`-done'/`-perms' instead,
so hover dims each into a deeper shade of its own color, not gray.  The
active tab has no hover (see `major-pane--render-tab')."
  :group 'major-pane)

(defface major-pane-tab-hover-busy
  '((t :inherit major-pane-tab-inactive :foreground "#fbf1c7"
       :background "#4a2109" :box (:line-width (6 . -1) :color "#4a2109")))
  "Hover face for a busy tab — a darker orange."
  :group 'major-pane)

(defface major-pane-tab-hover-done
  '((t :inherit major-pane-tab-inactive :foreground "#fbf1c7" :weight bold
       :background "#54500a" :box (:line-width (6 . -1) :color "#54500a")))
  "Hover face for a done tab — a darker green."
  :group 'major-pane)

(defface major-pane-tab-hover-perms
  '((t :inherit major-pane-tab-inactive :foreground "#fbf1c7" :weight bold
       :background "#6b0004" :box (:line-width (6 . -1) :color "#6b0004")))
  "Hover face for a perms tab — a darker red."
  :group 'major-pane)

(defface major-pane-icon
  '((t :foreground "#458588"))  ; = major-pane-banner background — keep in sync
  "Face remapped over `nerd-icons-silver' to recolor the robot icon in-pane.
Covers both the in-buffer robot and the doom-modeline mode icon (both
inherit `nerd-icons-silver').  Foreground intentionally matches
`major-pane-banner's background so the icon reads as part of the chrome."
  :group 'major-pane)

(defface major-pane-conversation
  '((t :background "#101112"))
  "Face remapped over `default' in registered conversations.
A shade below the frame's #1d2021 so pane members read as a distinct
surface.  Applied on register and removed on unregister (kill, eject),
so ejected or excluded agent-shell buffers keep the frame background."
  :group 'major-pane)

(defface major-pane-launcher-title
  '((t :weight bold :height 1.3))
  "Face for the launcher panel title."
  :group 'major-pane)

(defface major-pane-launcher-key
  '((t :inherit font-lock-keyword-face))
  "Face for the [n]/[N]/[b] key hints in the launcher panel."
  :group 'major-pane)

(defface major-pane-dim
  '((t :inherit font-lock-comment-face))
  "Face for de-emphasized text (launcher hints, picker overflow,
dimmed buffer names next to labels)."
  :group 'major-pane)

(defface major-pane-picker-title
  '((t :foreground "#83a598" :weight bold :height 1.2))
  "Face for the hydra picker posframe title."
  :group 'major-pane)

(defface major-pane-picker-selected
  '((t :background "#504945" :foreground "#fbf1c7" :weight bold))
  "Face for the selected row in the hydra picker."
  :group 'major-pane)

(defface major-pane-picker-item
  '((t :foreground "#928374"))
  "Face for unselected rows in the hydra picker."
  :group 'major-pane)

(defface major-pane-picker-hint
  '((t :foreground "#665c54" :slant italic))
  "Face for the keybinding hint line in the hydra picker."
  :group 'major-pane)

(defface major-pane-picker-frame
  '((t :background "#1d2021"))
  "Face whose background colors the hydra picker posframe."
  :group 'major-pane)

(defface major-pane-picker-border
  '((t :background "#282828"))
  "Face whose background colors the hydra picker posframe border."
  :group 'major-pane)

;;; State

(cl-defstruct (major-pane-state (:constructor major-pane--make-state))
  "The major-pane container.  Single source of truth for identity.
Geometry lives in `major-pane-direction', `major-pane-width' and
`major-pane-height', with a frame-local placement override."
  (mode          'hidden) ; hidden | side | full
  (conversations nil)     ; ordered list of live agent-shell buffers
  (active        nil)     ; buffer currently displayed in the major-pane
  (saved-winconf nil)     ; window-configuration saved when entering full
  (last-window   nil))    ; window that had focus before the pane was shown

(defvar major-pane--state (major-pane--make-state)
  "The one and only major-pane.")

(defvar major-pane-home-frame nil
  "When set to a frame, the pane is soft-locked to it.
Conversations spawned from other frames land in the home frame's
pane, and `major-pane-toggle' from another frame jumps to the pane
instead of relocating it.  nil (default) lets the pane follow the
user across client frames.  Set with `major-pane-set-home-frame'.")

(defun major-pane--home-frame ()
  "Return the live home frame, or nil.  Auto-clears a dead one."
  (when major-pane-home-frame
    (if (frame-live-p major-pane-home-frame)
        major-pane-home-frame
      (setq major-pane-home-frame nil))))

;;;###autoload
(defun major-pane-set-home-frame (&optional clear)
  "Soft-lock the pane to the selected frame; with prefix CLEAR, unlock.
While locked: convos spawned on other frames land in the home pane,
and `major-pane-toggle' elsewhere jumps to it instead of stealing it."
  (interactive "P")
  (if clear
      (progn (setq major-pane-home-frame nil)
             (message "major-pane: home frame cleared — pane roams freely"))
    (setq major-pane-home-frame (selected-frame))
    (message "major-pane: pane locked to this frame (C-u to unlock)")))

(defun major-pane--in-pane-p (buffer)
  "Non-nil when BUFFER is the active conversation in a visible major-pane."
  (and (not (eq 'hidden (major-pane-state-mode major-pane--state)))
       (eq buffer (major-pane-state-active major-pane--state))))

(defvar-local major-pane--excluded nil
  "When non-nil, this buffer is invisible to `major-pane-toggle'.
The symbol `ejected' means the user sent it out of the pane with
`major-pane-eject-conversation' (and it can be adopted back);
any other non-nil value marks a deliberately hidden background
session (see `major-pane-exclude-buffer').")

(defvar major-pane-launch-ejected nil
  "When non-nil, conversation buffers created now are born ejected.
Let-bind around a launch (see `major-pane-new-ejected-chat') and the
mode hook marks the new buffer `ejected' instead of registering it —
identical to running `major-pane-eject-conversation' at birth, minus
the register/unregister churn.")


;;; Conversations lifecycle

(defun major-pane--conversation-p (buffer)
  "Non-nil when BUFFER is eligible for the conversations list.
Membership: any mode in `major-pane-modes' (derived modes included),
or the `major-pane-buffer-pattern' name fallback; the
`major-pane--excluded' flag vetoes either."
  (and (buffer-live-p buffer)
       (not (buffer-local-value 'major-pane--excluded buffer))
       (or (apply #'provided-mode-derived-p
                  (buffer-local-value 'major-mode buffer)
                  major-pane-modes)
           (string-match-p major-pane-buffer-pattern (buffer-name buffer)))))

(defvar-local major-pane--bg-cookie nil
  "Face-remap cookie for the `major-pane-conversation' background.")

(defun major-pane--apply-conversation-background (buffer)
  "Remap BUFFER's `default' face to `major-pane-conversation'."
  (with-current-buffer buffer
    (unless major-pane--bg-cookie
      (setq major-pane--bg-cookie
            (face-remap-add-relative 'default 'major-pane-conversation)))))

(defun major-pane--remove-conversation-background (buffer)
  "Restore BUFFER's normal `default' face."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when major-pane--bg-cookie
        (face-remap-remove-relative major-pane--bg-cookie)
        (setq major-pane--bg-cookie nil)))))

(defun major-pane--register-conversation (buffer)
  "Append BUFFER to the conversations list if eligible.
Does nothing when BUFFER is already registered or excluded."
  (when (and (major-pane--conversation-p buffer)
             (not (memq buffer (major-pane-state-conversations major-pane--state))))
    (setf (major-pane-state-conversations major-pane--state)
          (append (major-pane-state-conversations major-pane--state) (list buffer)))
    (major-pane--apply-conversation-background buffer)))

(defun major-pane--unregister-conversation ()
  "Remove the current buffer from the conversations list.
If the buffer was active, promote the next neighbor (or previous
if it was last).  When no conversations remain, clear active."
  (let* ((buf (current-buffer))
         (convos (major-pane-state-conversations major-pane--state))
         (pos (cl-position buf convos :test #'eq)))
    (when pos
      (setf (major-pane-state-conversations major-pane--state)
            (delq buf convos))
      (major-pane--remove-conversation-background buf)
      (major-pane-set-buffer-label buf nil)
      (setq major-pane--anchored (delq buf major-pane--anchored))
      (when (eq buf (major-pane-state-active major-pane--state))
        (let ((remaining (major-pane-state-conversations major-pane--state)))
          (setf (major-pane-state-active major-pane--state)
                (when remaining
                  (nth (min pos (1- (length remaining))) remaining))))))))

(defun major-pane--on-agent-shell-mode ()
  "Hook run when `agent-shell-mode' starts.
Registers the buffer, sets up unregister on kill, and optionally
prompts for a label.  With `major-pane-launch-ejected' bound, the
buffer is marked ejected instead of registered (no label prompt)."
  (if major-pane-launch-ejected
      (setq-local major-pane--excluded 'ejected)
    (major-pane--register-conversation (current-buffer))
    (when (not (eq 'hidden (major-pane-state-mode major-pane--state)))
      (setf (major-pane-state-active major-pane--state) (current-buffer))))
  ;; Kill hook even when born ejected: adopting registers the buffer,
  ;; and killing it after that must still unregister.
  (add-hook 'kill-buffer-hook #'major-pane--unregister-conversation nil t)
  ;; Decide now, while the launch's let-bindings are still in effect;
  ;; ask on the next tick so the new conversation is displayed first.
  (when (and (major-pane--prompt-label-p)
             (not major-pane-launch-ejected))
    (let ((buf (current-buffer)))
      (run-at-time 0 nil
                   (lambda ()
                     (when (buffer-live-p buf)
                       (major-pane--prompt-start-label
                        buf (major-pane--default-label buf))))))))

;; Register on every mode in `major-pane-modes' — derived modes fire the
;; parent's hook too, so agent-shell derivatives are covered by the one
;; entry; genuinely foreign modes added to the list get their own hook.
(dolist (mode major-pane-modes)
  (add-hook (intern (format "%s-hook" mode)) #'major-pane--on-agent-shell-mode))

;;; Labels

(defvar major-pane--labels (make-hash-table :test #'eq)
  "Hash table mapping buffer objects to user-assigned display labels.
Owned by this package; other packages (e.g. agent-shell-manager)
should read/write this table for consistent labels everywhere.")

(defvar-local major-pane--label-provisional nil
  "Non-nil when this conversation's label is a placeholder default.
A provisional label may be replaced automatically; a typed one never is.")

(defun major-pane-set-buffer-label (buffer label &optional provisional)
  "Set BUFFER's display LABEL, or clear it with nil or an empty string.
With PROVISIONAL non-nil, mark LABEL as a placeholder that may be
replaced automatically later (see `major-pane-label-provisional-p')."
  (let ((clear (or (null label) (equal label ""))))
    (if clear
        (remhash buffer major-pane--labels)
      (puthash buffer label major-pane--labels))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (setq major-pane--label-provisional (and provisional (not clear) t))))
    (major-pane--push-label-to-agent buffer)))

(defun major-pane-label-provisional-p (buffer)
  "Return non-nil when BUFFER's label is a provisional placeholder."
  (and (buffer-live-p buffer)
       (gethash buffer major-pane--labels)
       (buffer-local-value 'major-pane--label-provisional buffer)))

(defun major-pane--prompt-label-p ()
  "Return non-nil when a conversation being created now should ask for a name."
  (pcase major-pane-prompt-label-on-start
    ('nil nil)
    ('launch major-pane-launch-prompt-label)
    (_ t)))

(defun major-pane--default-label (buffer)
  "Return a default name for BUFFER: its project name and the first free number."
  (let* ((dir (buffer-local-value 'default-directory buffer))
         (root (or (when-let ((proj (with-current-buffer buffer
                                      (project-current nil dir))))
                     (project-root proj))
                   dir))
         ;; "~/.dotfiles" reads better as "dotfiles 1" than ".dotfiles 1".
         (base (string-trim-left
                (file-name-nondirectory (directory-file-name root)) "\\.+"))
         (taken (let (labels)
                  (maphash (lambda (buf label)
                             (unless (eq buf buffer) (push label labels)))
                           major-pane--labels)
                  labels))
         (n 1))
    (while (member (format "%s %d" base n) taken)
      (setq n (1+ n)))
    (format "%s %d" base n)))

(defun major-pane--prompt-start-label (buffer default)
  "Ask for BUFFER's name, offering DEFAULT.
A typed name is final.  Enter, a blank answer, or \\[keyboard-quit]
keep DEFAULT as a provisional name."
  (let* ((input (condition-case nil
                    (read-string (format "Name (Enter = %s): " default)
                                 nil nil default)
                  (quit nil)))
         (name (and input (string-trim input))))
    (if (or (null name) (string-empty-p name) (equal name default))
        (major-pane-set-buffer-label buffer default 'provisional)
      (major-pane-set-buffer-label buffer name))))

(defun major-pane--title-note-event (&rest args)
  "Name a conversation after the agent's session title, provisionally.
Advice on `agent-shell--emit-event'.  On `session-title-changed', a
conversation with no name or a provisional one (the Enter-on-default
`dotfiles 3') takes the agent's title, cut to
`major-pane-title-max-words', still marked provisional so a
later title updates it again.  A name you typed is never touched."
  (when (eq (plist-get args :event) 'session-title-changed)
    (let* ((buf (current-buffer))
           (title (major-pane--shorten-title
                   (string-trim (or (alist-get :title (plist-get args :data)) "")))))
      (when (and (not (string-empty-p title))
                 major-pane--state
                 (memq buf (major-pane-state-conversations major-pane--state))
                 (or (null (gethash buf major-pane--labels))
                     (major-pane-label-provisional-p buf)))
        (major-pane-set-buffer-label buf title 'provisional)
        (force-mode-line-update t)))))

(with-eval-after-load 'agent-shell
  (advice-add 'agent-shell--emit-event :after #'major-pane--title-note-event))

;;; Typed names become the agent's session title (the other direction)

(defvar agent-shell--state)
(declare-function agent-shell--send-request "agent-shell")
(declare-function agent-shell--set-session-title "agent-shell")
(declare-function acp-make-session-set-title-request "acp")

(defvar-local major-pane--pushed-title nil
  "(SESSION-ID . NAME) last sent to the agent, so each name goes once.
Without it, an agent that answers with its own spelling of the title
would be sent the name again on every answer.")

(defun major-pane--send-agent-title (title)
  "Ask the current buffer's agent to rename its session to TITLE."
  (agent-shell--send-request
   :state agent-shell--state
   :client (alist-get :client agent-shell--state)
   :request (acp-make-session-set-title-request
             :session-id (alist-get :id (alist-get :session agent-shell--state))
             :title title)
   :on-success (lambda (response)
                 (agent-shell--set-session-title
                  (or (alist-get 'title response) title)))
   :on-failure (lambda (err _raw)
                 (message "Could not send the name to the agent: %s"
                          (or (alist-get 'message err) err)))))

(defun major-pane--push-label-to-agent (buffer)
  "Send BUFFER's typed name to its agent as the session title.
Does nothing for placeholder or missing names, before the session
exists, for agents that cannot rename sessions, when the title already
matches, or when this name was already sent for this session."
  (when (and major-pane-sync-labels-to-agent
             (buffer-live-p buffer)
             (not (major-pane-label-provisional-p buffer)))
    (when-let* ((label (gethash buffer major-pane--labels)))
      (with-current-buffer buffer
        (let* ((state (bound-and-true-p agent-shell--state))
               (session (alist-get :session state))
               (id (alist-get :id session)))
          (when (and id
                     (alist-get :supports-session-set-title state)
                     (not (equal label (alist-get :title session)))
                     (not (equal major-pane--pushed-title (cons id label))))
            (setq major-pane--pushed-title (cons id label))
            (major-pane--send-agent-title label)))))))

(defun major-pane--label-push-event (&rest args)
  "Send a typed name once the agent can take it.
Advice on `agent-shell--emit-event'.  A name typed when the chat opens
predates the session, so it goes when the session is ready, restored,
or first titled."
  (when (memq (plist-get args :event)
              '(init-finished session-restored session-title-changed))
    (major-pane--push-label-to-agent (current-buffer))))

(with-eval-after-load 'agent-shell
  (advice-add 'agent-shell--emit-event :after #'major-pane--label-push-event))

(defun major-pane--display-name (buf)
  "Return display name for buffer BUF.
Shows label + dimmed buffer name if labeled, otherwise just buffer
name.  Ejected conversations get a dim ⏏ suffix."
  (let ((label (gethash buf major-pane--labels)))
    (concat
     (if label
         (concat label "  " (propertize (buffer-name buf) 'face 'major-pane-dim))
       (buffer-name buf))
     (when (eq 'ejected (buffer-local-value 'major-pane--excluded buf))
       (propertize "  ⏏ ejected" 'face 'major-pane-dim)))))

;;;###autoload
(defun major-pane-set-label ()
  "Set a display label for an agent-shell buffer.
When called from an agent-shell buffer, labels that buffer.
Otherwise, prompts to select which buffer to label.
Empty input clears the label."
  (interactive)
  (let* ((bufs (major-pane--buffer-list))
         (buf (cond
               ((null bufs) (user-error "No agent-shell buffers"))
               ((memq (current-buffer) bufs) (current-buffer))
               ((= 1 (length bufs)) (car bufs))
               (t (major-pane--completing-read-buffer
                   "Label buffer: " bufs)))))
    (when buf
      (let* ((current-label (gethash buf major-pane--labels))
             (input (read-string
                     (format "Label for %s: " (buffer-name buf))
                     current-label)))
        (if (string-empty-p input)
            (progn (major-pane-set-buffer-label buf nil)
                   (message "Label cleared for %s" (buffer-name buf)))
          (major-pane-set-buffer-label buf input)
          (message "Labeled %s as \"%s\"" (buffer-name buf) input))))))

;;; Anchoring

(defvar major-pane--anchored nil
  "Anchored conversation buffers, in the order they were anchored.
Anchored convos sort to the left of the tab row and carry a blue
edge rail.  Session-scoped, like `major-pane--labels'.")

(defun major-pane--ordered-convos ()
  "Conversation list with anchored buffers first, in anchor order.
Tab rendering and cycling both consume this, so navigation follows
the visual order."
  (let ((convos (major-pane-state-conversations major-pane--state)))
    (append (cl-remove-if-not (lambda (b) (memq b convos))
                              major-pane--anchored)
            (cl-remove-if (lambda (b) (memq b major-pane--anchored))
                          convos))))

;;;###autoload
(defun major-pane-anchor-toggle ()
  "Toggle the current (or active) conversation as anchored.
Anchored convos hold the left side of the tab row in anchor order,
marked by a blue edge rail."
  (interactive)
  (let ((buf (if (memq (current-buffer)
                       (major-pane-state-conversations major-pane--state))
                 (current-buffer)
               (major-pane-state-active major-pane--state))))
    (cond
     ((null buf) (user-error "No conversation to anchor"))
     ((memq buf major-pane--anchored)
      (setq major-pane--anchored (delq buf major-pane--anchored))
      (message "%s unanchored" (buffer-name buf)))
     (t
      (setq major-pane--anchored (append major-pane--anchored (list buf)))
      (message "%s anchored left" (buffer-name buf))))
    (force-mode-line-update t)))

;;; Display

(defun major-pane--effective-direction (&optional frame)
  "Resolve FRAME's placement override or default to a concrete edge."
  (let* ((frame (or frame (selected-frame)))
         (placement (or (frame-parameter frame 'major-pane-placement)
                        major-pane-direction)))
    (if (eq placement 'auto)
        (if (> (frame-pixel-height frame) (frame-pixel-width frame))
            'above 'left)
      placement)))

(defun major-pane--geometry-alist (&optional opposite)
  "Display geometry for this frame's pane, or its work area if OPPOSITE."
  (let* ((direction (major-pane--effective-direction))
         (horizontal (memq direction '(left right)))
         (size (if horizontal major-pane-width major-pane-height)))
    `((direction . ,(if opposite
                        (cdr (assq direction '((left . right) (right . left)
                                               (above . below) (below . above))))
                      direction))
      (window . root)
      (,(if horizontal 'window-width 'window-height)
       . ,(if opposite (- 1.0 size) size)))))

(defun major-pane--create-window (buffer)
  "Display BUFFER along the selected frame's configured edge."
  (let* ((geometry (major-pane--geometry-alist))
         (win (display-buffer-in-direction buffer geometry)))
    (unless (window-live-p win)
      (user-error "Not enough room for the major-pane"))
    (set-window-parameter win 'major-pane t)
    (set-window-parameter win 'major-pane-direction (alist-get 'direction geometry))
    (set-window-dedicated-p win 'soft)
    win))

(defvar major-pane--placing nil
  "Non-nil while changing pane geometry; prevents recursive relocation.")

(defun major-pane--reposition (frame)
  "Move FRAME's visible pane if its configured edge changed.
Preserve the work area's windows, chat scroll position and focus.
Full-frame views defer movement until their saved layout is restored."
  (unless major-pane--placing
    (when-let* ((win (or (get-buffer-window major-pane-launcher-buffer-name frame)
                        (and (eq (major-pane-state-mode major-pane--state) 'side)
                             (let ((pane (major-pane--pane-window)))
                               (and pane (eq (window-frame pane) frame) pane)))))
                (direction (major-pane--effective-direction frame)))
      (unless (or (eq direction (window-parameter win 'major-pane-direction))
                  (eq win (frame-root-window frame)))
        (with-selected-frame frame
          (let ((major-pane--placing t)
                (configuration (current-window-configuration))
                (buffer (window-buffer win))
                (point (window-point win))
                (start (window-start win))
                (hscroll (window-hscroll win))
                (focused (eq win (selected-window))))
            (condition-case err
                (progn
                  (delete-window win)
                  (let ((new (major-pane--create-window buffer)))
                    (set-window-point new point)
                    (set-window-start new start t)
                    (set-window-hscroll new hscroll)
                    (when focused (select-window new)))
                  (major-pane--refresh-decorations))
              (error
               (set-window-configuration configuration)
               (signal (car err) (cdr err))))))))))

;;;###autoload
(defun major-pane-set-placement (placement)
  "Choose PLACEMENT for this frame: auto, left, right, above or below.
Manual choices survive resizing and hide/show until `auto' is chosen.
Move a visible pane immediately; hidden and full-frame panes use the
choice when next shown as a split.  Overrides last for this frame's lifetime."
  (interactive
   (list (intern (completing-read
                  "Pane placement: " '("auto" "left" "right" "above" "below")
                  nil t nil nil
                  (symbol-name (or (frame-parameter nil 'major-pane-placement)
                                   major-pane-direction))))))
  (unless (memq placement '(auto left right above below))
    (user-error "Unknown pane placement: %s" placement))
  (let ((previous (frame-parameter nil 'major-pane-placement)))
    (set-frame-parameter nil 'major-pane-placement placement)
    (condition-case err
        (major-pane--reposition (selected-frame))
      (error
       (set-frame-parameter nil 'major-pane-placement previous)
       (signal (car err) (cdr err)))))
  (message "Pane placement: %s%s" placement
           (if (eq placement 'auto)
               (format " (%s)" (major-pane--effective-direction)) "")))

(defun major-pane--frame-size-changed (frame)
  "Reconsider automatic placement when FRAME changes pixel dimensions."
  (let ((size (cons (frame-pixel-width frame) (frame-pixel-height frame))))
    (unless (equal size (frame-parameter frame 'major-pane-frame-size))
      (set-frame-parameter frame 'major-pane-frame-size size)
      (condition-case err
          (major-pane--reposition frame)
        (error (message "Pane placement unchanged: %s" (error-message-string err)))))))

(add-hook 'window-size-change-functions #'major-pane--frame-size-changed)

(defun major-pane--set-conversation-buffer (window buffer)
  "Show conversation BUFFER in WINDOW without losing pane protection.
`set-window-buffer' clears soft dedication when it changes buffers,
so every conversation swap must restore it before returning."
  (set-window-buffer window buffer)
  (set-window-parameter window 'major-pane t)
  (set-window-dedicated-p window 'soft))

;;;###autoload
(defun major-pane-work-buffer-p (buffer-name _action)
  "Match non-conversation BUFFER-NAME opened from the visible pane.
Use after specific popup and conversation rules in `display-buffer-alist'."
  (let ((buffer (get-buffer buffer-name)))
    (and (not (eq 'hidden (major-pane-state-mode major-pane--state)))
         (window-parameter (selected-window) 'major-pane)
         (memq (window-buffer (selected-window))
               (major-pane-state-conversations major-pane--state))
         buffer
         (not (memq buffer (major-pane-state-conversations major-pane--state)))
         (not (major-pane--conversation-p buffer)))))

;;;###autoload
(defun major-pane-display-work-buffer-action (buffer alist)
  "Display BUFFER in the work area beside the pane, using ALIST.
Reuse an ordinary window on this frame, preferring one already showing
BUFFER and then the most recently used.  If none exists, split beside
the pane instead of relying on Emacs's vertical split preference."
  (let* ((pane (selected-window))
         (windows
          (seq-filter (lambda (w)
                        (not (or (window-parameter w 'major-pane)
                                 (window-parameter w 'window-side)
                                 (window-dedicated-p w))))
                      (window-list nil 'nomini)))
         (main (or (seq-find (lambda (w) (eq (window-buffer w) buffer))
                            windows)
                   (car (sort windows (lambda (a b)
                                        (> (window-use-time a)
                                           (window-use-time b))))))))
    (if main
        (with-selected-window main
          (display-buffer-same-window
           buffer (cons '(inhibit-same-window . nil) alist)))
      (display-buffer-in-direction
       buffer (append `((window . ,pane))
                      (major-pane--geometry-alist t)
                      alist)))))

(defun major-pane--display (buffer)
  "Display BUFFER in the major-pane and return its window.
Normally the pane lands on the selected frame (moving here if it
lives elsewhere); when `major-pane-home-frame' is set and isn't the
selected frame, the pane lands on the home frame instead."
  (let ((home (major-pane--home-frame)))
    (if (and home (not (eq home (selected-frame))))
        (with-selected-frame home (major-pane--display-1 buffer))
      (major-pane--display-1 buffer))))

(defun major-pane--display-1 (buffer)
  "Display BUFFER in the major-pane on the selected frame; return its window."
  (major-pane--relocate-from-other-frame)
  (major-pane--create-window buffer))

;;;###autoload
(defun major-pane-display-buffer-action (buffer _alist)
  "Display-buffer action function: route BUFFER into the major-pane.
Reuses the pane window when one is visible, creates it otherwise,
and syncs pane state so chrome and `major-pane-toggle' stay correct.
Declines (returns nil) for `major-pane--excluded' buffers so
`display-buffer' falls through to its other actions.

Intended for `display-buffer-alist' (see Commentary):

  (add-to-list \\='display-buffer-alist
               \\='(\"Claude Agent @\" (major-pane-display-buffer-action)))"
  (unless (buffer-local-value 'major-pane--excluded buffer)
    (let* ((home (major-pane--home-frame))
           (existing (let ((w (seq-find (lambda (w)
                                          (window-parameter w 'major-pane))
                                        (major-pane--all-windows))))
                       (cond
                        ((null w) nil)
                        ;; reuse on the selected frame...
                        ((eq (window-frame w) (selected-frame)) w)
                        ;; ...or wherever it sits when locked to home
                        ((and home (eq (window-frame w) home)) w)
                        ;; otherwise a pane on another frame moves here
                        (t (major-pane--relocate-from-other-frame) nil))))
           (win (or existing
                    ;; Called directly, not via `display-buffer', so the
                    ;; alist entry pointing back here cannot recurse.
                    ;; With a home frame set, the pane is created THERE.
                    (let ((make (lambda () (major-pane--create-window buffer))))
                      (if (and home (not (eq home (selected-frame))))
                          (with-selected-frame home (funcall make))
                        (funcall make))))))
      (when win
        (unless (eq (window-buffer win) buffer)
          (set-window-buffer win buffer))
        (set-window-parameter win 'major-pane t)
        (set-window-dedicated-p win 'soft)
        ;; Mark the pane visible, but never demote a full-frame view —
        ;; in `full' mode the reused window is the full-frame one and
        ;; the swap behaves like a tab switch.
        (when (eq 'hidden (major-pane-state-mode major-pane--state))
          (setf (major-pane-state-mode major-pane--state) 'side))
        (setf (major-pane-state-active major-pane--state) buffer))
      win)))

;;; Pane chrome
;;
;; Two rows at the top of the major-pane window:
;;   tab-line   → agent-shell banner (green, shows model/mode/project)
;;   header-line → conversation tabs (clickable, active tab highlighted)
;; Emacs renders tab-line above header-line — this order is fixed in C.
;; Chrome renders ONLY on the in-pane buffer, never elsewhere.

(defun major-pane--tab-label (buffer)
  "Return tab title for BUFFER: label if set, else stripped directory."
  (let* ((label (gethash buffer major-pane--labels))
         (name (buffer-name buffer))
         (at (string-match " @ " name))
         (dir (if at (substring name (+ at 3)) name)))
    (or label dir)))

(defvar-local major-pane--icon-cookie nil
  "Face-remap cookie for the robot icon recolor, or nil.")

(defvar-local major-pane--banner-cookie nil
  "Face-remap cookie for the tab-line banner.")

(defvar-local major-pane--header-cookie nil
  "Face-remap cookie for the header-line (tab row) background.")

(defun major-pane--all-windows ()
  "All windows across all frames, minibuffers excluded.
There is ONE global pane for the whole daemon — every window scan
must be frame-agnostic or each client frame will conclude the pane
is missing and spawn its own."
  (apply #'append (mapcar (lambda (f) (window-list f 'nomini))
                          (frame-list))))

(defun major-pane--pane-window ()
  "Return the window marked as the major-pane on ANY frame, or nil.
Self-heals: if the marker was lost (e.g. after `set-window-configuration'),
re-marks the window showing the active conversation and restores protection."
  (when (not (eq 'hidden (major-pane-state-mode major-pane--state)))
    (let ((win (or (seq-find (lambda (w) (window-parameter w 'major-pane))
                             (major-pane--all-windows))
                   (when-let ((active (major-pane-state-active major-pane--state)))
                     (get-buffer-window active t)))))
      (when (and win (memq (window-buffer win)
                          (major-pane-state-conversations major-pane--state)))
        (set-window-parameter win 'major-pane t)
        (set-window-dedicated-p win 'soft))
      win)))

(defun major-pane--fallback-buffer (win)
  "Return a non-conversation buffer to show in WIN once the pane leaves it.
Prefers WIN's own history, then any live non-conversation buffer, then
*scratch*.  Plain `bury-buffer' would pick WIN's previous buffer, which
for a pane window is usually just another conversation."
  (let ((ok (lambda (b)
              (and (buffer-live-p b)
                   (not (minibufferp b))
                   (not (string-prefix-p " " (buffer-name b)))
                   (not (equal (buffer-name b) major-pane-launcher-buffer-name))
                   (not (memq b (major-pane-state-conversations major-pane--state)))
                   (not (with-current-buffer b (derived-mode-p 'agent-shell-mode)))))))
    (or (seq-find ok (mapcar #'car (window-prev-buffers win)))
        (seq-find ok (buffer-list (window-frame win)))
        (get-scratch-buffer-create))))

(defun major-pane--vacate-window (win)
  "Stop WIN being the pane: strip chrome and dedication, then remove it.
Deletes WIN, or, when it is its frame's only window, shows
`major-pane--fallback-buffer' in it instead."
  (set-window-parameter win 'major-pane nil)
  (set-window-parameter win 'tab-line-format nil)
  (set-window-parameter win 'header-line-format nil)
  (set-window-dedicated-p win nil)
  (if (eq win (frame-root-window (window-frame win)))
      (set-window-buffer win (major-pane--fallback-buffer win))
    (delete-window win)))

(defun major-pane--relocate-from-other-frame ()
  "Remove the pane window when it lives on a frame other than the selected one.
Strips chrome/dedication and deletes the window (or buries the buffer
when it is that frame's only window).  Returns non-nil when a
foreign-frame pane was removed — the caller then re-displays the pane
on the selected frame: the single global pane follows the user.
Refuses to move a pane that sits on `major-pane-home-frame'."
  (let ((win (major-pane--pane-window))
        (home (major-pane--home-frame)))
    (when (and win (not (eq (window-frame win) (selected-frame)))
               (not (and home (eq (window-frame win) home))))
      (major-pane--vacate-window win)
      t)))

(defun major-pane--banner-for-tab-line (fmt)
  "Adapt header-line FMT for tab-line: remap click maps from header-line to tab-line."
  (when (stringp fmt)
    (let ((s (copy-sequence fmt))
          (pos 0))
      (while (< pos (length s))
        (let* ((next (or (next-single-property-change pos 'local-map s) (length s)))
               (map (get-text-property pos 'local-map s)))
          (when map
            (let ((hl (cdr (assq 'header-line (cdr map)))))
              (when hl
                (put-text-property pos next 'local-map
                                   `(keymap (tab-line . ,hl)) s))))
          (setq pos next)))
      s)))

(defun major-pane--config-option-label (opts id)
  "Return the pretty name of config option ID's current value in OPTS.
Falls back to the raw value, or nil when the option is absent."
  (when-let* ((opt (seq-find (lambda (o) (equal (alist-get :id o) id)) opts))
              (val (alist-get :current-value opt)))
    (or (alist-get :name
                   (seq-find (lambda (choice)
                               (equal (alist-get :value choice) val))
                             (alist-get :options opt)))
        val)))

(defun major-pane--short-model-name (model-id)
  "Shorten MODEL-ID to its bare codename to save banner room.
Strips a provider prefix (\"claude-\", \"gpt-\") and any \"[..]\"
suffix, then keeps only the alphabetic name tokens — dropping version
and date numbers.  Works across backends:
\"claude-fable-5[1m]\" → \"fable\", \"sonnet[1m]\" → \"sonnet\",
\"claude-haiku-4-5-20251001\" → \"haiku\", \"gpt-5.6-sol\" → \"sol\",
\"gpt-5.6-sol-max\" → \"sol-max\", \"default\" → \"default\"."
  (let* ((s (replace-regexp-in-string "\\`\\(claude\\|gpt\\)-" "" model-id))
         (s (replace-regexp-in-string "\\[.*\\]\\'" "" s))
         ;; Keep only tokens carrying a letter — drops "5", "4-5",
         ;; "5.6", "20251001", leaving the codename(s).
         (tokens (seq-filter (lambda (tok) (string-match-p "[a-z]" tok))
                             (split-string s "-" t)))
         (short (string-join tokens "-")))
    (if (string-empty-p short) model-id short)))

(defvar major-pane-mode-words
  '(("bypassPermissions" . "full")  ; Claude
    ("agent-full-access" . "full")  ; Codex
    ("bypass" . "full")             ; OpenCode (rig agent in opencode.json)
    ("acceptEdits" . "accept edits")
    ("agent" . "auto")              ; Codex
    ("read-only" . "ask")           ; Codex
    ("default" . "manual"))         ; Claude
  "Permission-mode ids mapped to the one word the rig uses everywhere.
Keyed by the agent's mode ID, never its display name, so a vendor
recasing a label cannot silently drop a mode out of
`major-pane-alert-mode-words'.  Unlisted ids (\"auto\", \"plan\",
\"build\") read as their own lowercased id.  The launch-preset picker
and the SPC c m keys read this table too; acp-mobile's
MODE_SHORT_NAMES mirrors it.")

(defvar major-pane-alert-mode-words '("full")
  "Mode words rendered with the alert face in the banner: no guardrails.")

(defun major-pane-mode-word (mode-id)
  "The rig's word for permission MODE-ID; see `major-pane-mode-words'."
  (or (cdr (assoc mode-id major-pane-mode-words)) (downcase mode-id)))

(defun major-pane--fast-badge ()
  "Return a lightning glyph marking fast mode in the banner.
Uses the nerd-icons Material bolt (matching the in-pane robot's icon
font); falls back to plain text when nerd-icons is unavailable."
  (if (fboundp 'nerd-icons-mdicon)
      (nerd-icons-mdicon "nf-md-lightning_bolt")
    "fast"))

(defvar-local major-pane--banner-cache nil
  "Memo for `major-pane--format-banner': a cons of (KEY . STRING).
KEY is the `equal'-compared pair of inputs the banner derives from.")

(defun major-pane--format-banner ()
  "Return a banner: model + effort + permission mode + context + cost.

Memoized.  This is installed as a `:eval' in the pane window's
`tab-line-format', so it runs on *every redisplay* of that window --
including every keystroke while typing in the pane.  The banner is
pure derived state: it reads only `:config-options' and `:usage' off
`agent-shell--state', and everything shown (model, effort, mode,
collab, fast badge, context, cost) is computed from those two.  They
change a handful of times per session, not per keystroke.

Measured on a live daemon (2026-09-15, 20 pane buffers): a full
rebuild costs 0.04-0.06ms per call; a memo hit, including the
`copy-tree' and `equal' check, 0.01ms.  Small, but it runs on every
keystroke, and the other pane `:eval', `major-pane--render-tabs' on
the header-line, is still unmemoized.

The key is a `copy-tree' snapshot of the two values the body reads,
compared with `equal'.  The copy matters: agent-shell updates both
alists in place (`map-put!' in `agent-shell--save-usage' and
`agent-shell--update-usage-from-notification', `setf' `map-elt' in
`agent-shell--config-option-set-value'), so a key that merely held the
live objects would compare `equal' to itself after every mutation and
the banner would freeze.  Any real change misses the cache and
re-renders.  There is no stale-banner window."
  (let* ((state (buffer-local-value 'agent-shell--state (current-buffer)))
         (key (cons (copy-tree (alist-get :config-options state))
                    (copy-tree (alist-get :usage state)))))
    (if (and major-pane--banner-cache
             (equal (car major-pane--banner-cache) key))
        (cdr major-pane--banner-cache)
      (cdr (setq major-pane--banner-cache
                 (cons key (major-pane--format-banner-1 state)))))))

(defun major-pane--format-banner-1 (state)
  "Build the banner string from STATE.  See `major-pane--format-banner'."
  (let* ((opts (alist-get :config-options state))
         (model-opt (seq-find (lambda (o) (equal (alist-get :id o) "model")) opts))
         (model-val (major-pane--short-model-name
                     (or (alist-get :current-value model-opt) "?")))
         ;; Claude names it "effort"; Codex "reasoning_effort".
         (effort-val (or (major-pane--config-option-label opts "effort")
                         (major-pane--config-option-label opts "reasoning_effort")))
         (mode-val (when-let* ((m (alist-get :current-value
                                             (seq-find (lambda (o) (equal (alist-get :id o) "mode"))
                                                       opts))))
                     (major-pane-mode-word m)))
         ;; Codex carries Plan as a separate "collaboration_mode";
         ;; surface it (Claude folds Plan into `mode', so this is nil).
         (collab-val (let ((c (major-pane--config-option-label
                               opts "collaboration_mode")))
                       (unless (member c '(nil "Default")) c)))
         ;; Claude names it "fast"; Codex "fast-mode".  Badge shows
         ;; only while enabled, so the pane isn't cluttered with "Off".
         (fast-on (equal "On" (or (major-pane--config-option-label opts "fast")
                                  (major-pane--config-option-label
                                   opts "fast-mode"))))
         (usage (alist-get :usage state))
         (ctx-used (or (alist-get :context-used usage) 0))
         (ctx-size (or (alist-get :context-size usage) 0))
         (cost (or (alist-get :cost-amount usage) 0.0))
         (pct (if (> ctx-size 0) (/ (* 100.0 ctx-used) ctx-size) 0))
         ;; nil when no usage data yet — segment is omitted entirely.
         (ctx-str (when (> ctx-size 0)
                    (format "%s/%s (%.0f%%%%)"
                            (agent-shell--format-number-compact ctx-used)
                            (agent-shell--format-number-compact ctx-size)
                            pct))))
    (let ((sep (propertize " ➤ " 'face 'major-pane-banner-separator)))
      (concat
       ;; Icon carries its own nerd-icons face — keep it unwrapped so
       ;; the glyph's font family survives (propertize would clobber it).
       (when fast-on (concat " " (major-pane--fast-badge)))
       (propertize (format " %s" model-val) 'face 'major-pane-banner-model)
       (when effort-val
         (concat sep (propertize effort-val 'face 'major-pane-banner-info)))
       (when mode-val
         (concat sep
                 (propertize mode-val
                             'face (if (member mode-val
                                               major-pane-alert-mode-words)
                                       'major-pane-banner-alert
                                     'major-pane-banner-info))))
       (when collab-val
         (concat sep (propertize collab-val 'face 'major-pane-banner-info)))
       (when ctx-str
         (concat sep (propertize ctx-str 'face 'major-pane-banner-info)))
       (when (> cost 0)
         (concat sep
                 (propertize (format "$%.2f" cost)
                             'face 'major-pane-banner-info)))
       " "))))

(defvar major-pane-tab-divider nil
  "String drawn between conversation tabs.
When nil, a 2-pixel space colored by `major-pane-tab-separator's
background is used — a true thin divider with no glyph-cell padding.
Set to any string (e.g. a propertized │) for a glyph divider.")

(defun major-pane--tab-divider ()
  "Return the divider string drawn between tabs."
  (or major-pane-tab-divider
      (propertize " " 'display '(space :width (2))
                  'face 'major-pane-tab-separator)))

(defvar major-pane-spinner-styles
  '((braille    . ("⠋" "⠙" "⠹" "⠸" "⠼" "⠴" "⠦" "⠧" "⠇" "⠏"))
    (dot-orbit  . ("⠁" "⠂" "⠄" "⡀" "⢀" "⠠" "⠐" "⠈"))
    (line       . ("-" "\\" "|" "/"))
    (moon       . ("◐" "◓" "◑" "◒"))
    (arc        . ("◜" "◠" "◝" "◞" "◡" "◟"))
    (triangle   . ("◢" "◣" "◤" "◥"))
    (bar        . ("▁" "▃" "▅" "▇" "█" "▇" "▅" "▃"))
    (pulse      . ("●" "◉" "○" "◉"))
    (ellipsis   . (".  " ".. " "..." "   "))
    (corners    . ("◰" "◳" "◲" "◱"))
    (quarters   . ("◴" "◷" "◶" "◵"))
    (box-bounce . ("▖" "▘" "▝" "▗"))
    (star       . ("✶" "✸" "✹" "✺" "✹" "✷"))
    (toggle     . ("⊶" "⊷"))
    (hamburger  . ("☱" "☲" "☴" "☲"))
    (grow       . ("▏" "▎" "▍" "▌" "▋" "▊" "▉" "▊" "▋" "▌" "▍" "▎"))
    (dqpb       . ("d" "q" "p" "b")))
  "Named frame sets for the busy spinner.
Every frame within a style must be the same pixel width, or the tab
row jiggles on each tick.  (Emoji spinners — clocks, moons, globes —
are deliberately absent: they render at varying widths.)")

(defvar major-pane-spinner-frames
  (alist-get 'star major-pane-spinner-styles)
  "Animation frames shown on a busy tab.
Must all be the same pixel width so the tab row's pixel layout
doesn't shift between ticks.  Switch styles with
`major-pane-spinner-style'.")

(defvar major-pane-spinner-interval 0.15
  "Seconds between spinner frames while any tab is busy.")

(defvar major-pane--spinner-index 0
  "Current frame index into `major-pane-spinner-frames'.")

(defvar major-pane--spinner-timer nil
  "Repeating timer driving the busy spinner, nil when no tab is busy.
The timer exists ONLY while some conversation is mid-turn — redisplay
is forced on every tick, so an unconditional timer would redraw the
header line forever for nothing.")

(defun major-pane-spinner-style (style)
  "Switch the busy spinner to STYLE from `major-pane-spinner-styles'."
  (interactive
   (list (intern (completing-read "Spinner style: "
                                  (mapcar #'car major-pane-spinner-styles)
                                  nil t))))
  (let ((frames (alist-get style major-pane-spinner-styles)))
    (unless frames
      (user-error "No such spinner style: %s" style))
    (setq major-pane-spinner-frames frames
          major-pane--spinner-index 0))
  (force-mode-line-update t))

(defun major-pane--any-busy-p ()
  "Non-nil when any conversation's tab is in the `busy' state."
  (cl-some (lambda (b)
             (and (buffer-live-p b)
                  (eq (buffer-local-value 'major-pane--tab-attention b) 'busy)))
           (major-pane-state-conversations major-pane--state)))

(defun major-pane--spinner-frame ()
  "Return the current spinner frame string.
Empty string when the frame list is empty — this runs inside the
header-line's `:eval', where any signal makes Emacs drop the whole
tab row."
  (if (null major-pane-spinner-frames)
      ""
    (nth (% major-pane--spinner-index (length major-pane-spinner-frames))
         major-pane-spinner-frames)))

(defun major-pane--spinner-tick ()
  "Advance the spinner and redraw, or self-cancel if nothing is busy.
The self-cancel catches busy tabs that vanish without an agent-shell
event — killed buffers, demo resets — so the timer can't leak."
  (if (or (major-pane--any-busy-p) (major-pane--any-fresh-p))
      (progn (cl-incf major-pane--spinner-index)
             (force-mode-line-update t))
    (progn (major-pane--spinner-stop)
           ;; one last redraw so the final ping frame is cleared
           (force-mode-line-update t))))

(defun major-pane--spinner-stop ()
  "Cancel the spinner timer if it is running."
  (when major-pane--spinner-timer
    (cancel-timer major-pane--spinner-timer)
    (setq major-pane--spinner-timer nil)))

(defun major-pane--spinner-sync ()
  "Start the animation timer if any tab is busy or a fresh finisher, else stop.
The timer also drives the finished-tab ping, so it must stay alive
while a fresh finisher exists — not only while something is busy."
  (if (or (major-pane--any-busy-p) (major-pane--any-fresh-p))
      (unless major-pane--spinner-timer
        (setq major-pane--spinner-timer
              (run-with-timer 0 major-pane-spinner-interval
                              #'major-pane--spinner-tick)))
    (major-pane--spinner-stop)))

;;;; Done-state decay: ping the freshest finishers, fade with age -------------
;; A finished tab has an AGE (`major-pane--done-at').  Fresh finishers (< ping
;; window) animate a ping; the newest N ping at once, older fresh ones sit on
;; plain green.  Past the green window a tab expires back to a normal tab.
;; Engaging a tab (insert state) still clears it instantly, at any tier.

(defcustom major-pane-done-ping-seconds 120
  "Seconds a finished tab animates the ping (tier 1)."
  :type 'number :group 'major-pane)

(defcustom major-pane-done-green-seconds 1200
  "Seconds a finished tab keeps green `done' styling before going plain (tier 2)."
  :type 'number :group 'major-pane)

(defcustom major-pane-done-ping-count 3
  "How many of the freshest finishers animate the ping at once."
  :type 'integer :group 'major-pane)

(defcustom major-pane-done-ping-color "#d3869b"
  "Color of the finished-tab ping (gruvbox purple — a free channel:
red=perms, orange=pinned, yellow=active, green=done)."
  :type 'color :group 'major-pane)

(defconst major-pane--ping-frames 20
  "Frames in one ping breathe cycle.")

(defconst major-pane--ping-cache-version 2
  "Ping render-cache version.
Bump when the SVG geometry or image descriptor changes so a hot reload
cannot reuse frames built by older rendering code.")

(defvar major-pane--ping-cache (make-hash-table :test 'equal)
  "Cached ping images, keyed by render version and visual parameters.")

(defvar major-pane--ping-set nil
  "The freshest finishers animating the ping this render pass (newest first).")

(defun major-pane--done-tier (buf)
  "Return `fresh' or `recent' for a `done' BUF, or nil otherwise.
A tab past `major-pane-done-green-seconds' is EXPIRED here — its
attention is cleared so it renders as a plain tab again."
  (when (and (buffer-live-p buf)
             (eq (buffer-local-value 'major-pane--tab-attention buf) 'done))
    (let* ((at (buffer-local-value 'major-pane--done-at buf))
           (age (and at (float-time (time-subtract (current-time) at)))))
      (cond ((or (null age) (< age major-pane-done-ping-seconds)) 'fresh)
            ((< age major-pane-done-green-seconds) 'recent)
            (t (with-current-buffer buf
                 (setq major-pane--tab-attention nil
                       major-pane--done-at nil))
               nil)))))

(defun major-pane--any-fresh-p ()
  "Non-nil when any tab is a fresh finisher (within the ping window)."
  (cl-some #'major-pane--done-tier-fresh-p
           (major-pane-state-conversations major-pane--state)))

(defun major-pane--done-tier-fresh-p (buf)
  "Non-nil when BUF is a fresh finisher."
  (eq (major-pane--done-tier buf) 'fresh))

(defun major-pane--compute-ping-set ()
  "Refresh `major-pane--ping-set' with the newest fresh finishers."
  (let ((fresh (cl-remove-if-not
                #'major-pane--done-tier-fresh-p
                (major-pane-state-conversations major-pane--state))))
    (setq major-pane--ping-set
          (seq-take (sort fresh
                          (lambda (a b)
                            (time-less-p
                             (or (buffer-local-value 'major-pane--done-at b) 0)
                             (or (buffer-local-value 'major-pane--done-at a) 0))))
                    major-pane-done-ping-count))))

(defun major-pane--ping-underline-color (decoration)
  "Resolve DECORATION to the underline color baked into a ping image.
Nil uses the inactive-done face, `none' suppresses the bridge, and a
color string is used verbatim."
  (cond ((eq decoration 'none) nil)
        ((stringp decoration) decoration)
        (t (let ((underline (face-attribute 'major-pane-tab-attention-done
                                            :underline nil t)))
             (plist-get underline :color)))))

(defun major-pane--ping-image (frame &optional decoration)
  "Return the cached ping image for FRAME, or nil when SVG is unavailable.
Key includes the render parameters so changing a `defcustom' (size,
margin, color) transparently produces fresh frames.  DECORATION controls
the bottom-edge bridge; see `major-pane--ping-underline-color'."
  (when (image-type-available-p 'svg)
    (let* ((idx (% frame major-pane--ping-frames))
           (underline-color (major-pane--ping-underline-color decoration))
           (key (list major-pane--ping-cache-version
                      idx (frame-char-height) major-pane-ping-size
                      major-pane-ping-margin major-pane-done-ping-color
                      underline-color)))
      (or (gethash key major-pane--ping-cache)
          (puthash key (major-pane--ping-build idx decoration)
                   major-pane--ping-cache)))))

(defcustom major-pane-ping-margin 0.15
  "Fraction of the ping canvas kept clear at the edges."
  :type 'number :group 'major-pane)

(defcustom major-pane-ping-size 0.6
  "Ping drawing width as a fraction of the line height.
The SVG canvas itself spans the full line height so it can restore face
decorations that Emacs suppresses beneath a displayed image."
  :type 'number :group 'major-pane)

(defun major-pane--ping-build (idx &optional decoration)
  "Build the ping SVG for frame IDX: a dot with two expanding, fading rings.
The drawing is `major-pane-ping-size' of the line height, centered in a
full-height canvas; rings are inset by `major-pane-ping-margin'.
DECORATION controls the bottom-edge bridge; see
`major-pane--ping-underline-color'."
  (require 'svg)
  (let* ((h (max 8 (frame-char-height)))
         (w (max 8 (round (* h major-pane-ping-size))))
         (cx (/ w 2.0))
         (cy (/ h 2.0))
         (r (* cx (- 1.0 major-pane-ping-margin))) ; max ring radius, with margin
         (col major-pane-done-ping-color)
         (underline-color (major-pane--ping-underline-color decoration))
         (svg (svg-create w h)))
    (dolist (off '(0.0 0.5))            ; two staggered ripples read as continuous
      (let ((p (mod (+ (/ (float idx) major-pane--ping-frames) off) 1.0)))
        (svg-circle svg cx cy (max 0.1 (* r p)) :fill "none" :stroke-color col
                    :stroke-width 1.5 :stroke-opacity (- 1.0 p))))
    (svg-circle svg cx cy (/ r 3.0) :fill col)
    ;; A `display' image replaces the character glyph, and Emacs omits
    ;; that character's face underline even below a smaller image.  Its
    ;; decoration pass also covers the SVG's final logical row, so bridge
    ;; the hole on the penultimate row; the matching faces use :position 1.
    (when underline-color
      (svg-rectangle svg 0 (- h 2) w 1 :fill underline-color))
    ;; W is already in frame pixels; Emacs' default image scaling would
    ;; otherwise enlarge the SVG a second time on this high-DPI font.
    (svg-image svg :scale 1 :ascent 'center)))

(defun major-pane--render-tab (buf is-active)
  "Return the propertized tab string for BUF.
IS-ACTIVE selects the active/inactive face."
  (let ((map (make-sparse-keymap)))
    (define-key map [header-line mouse-1]
      (lambda () (interactive)
        (when (buffer-live-p buf)
          (setf (major-pane-state-active major-pane--state) buf)
          (let ((win (major-pane--pane-window)))
            (when win
              (major-pane--set-conversation-buffer win buf)
              (select-window win))))))
    ;; Attention flags survive activation on purpose: passing through a
    ;; buffer isn't engaging with it.  `done' clears on insert-state
    ;; entry (`major-pane--attention-clear-on-insert'), `perms' when the
    ;; prompt is answered, `busy' when the turn resolves.
    (let* ((attention (buffer-local-value 'major-pane--tab-attention buf))
           (ping-p (memq buf major-pane--ping-set))
           (anchored-p (memq buf major-pane--anchored))
           (spin (cond
                  ((eq attention 'busy)
                   (concat (major-pane--spinner-frame) " "))
                  ;; Fresh finisher (one of the newest N): animated ping.
                  (ping-p
                   (let ((img (major-pane--ping-image
                               major-pane--spinner-index
                               (cond
                                ;; Anchoring adds an orange underline after
                                ;; the tab is built, active or not.
                                (anchored-p
                                 (face-background
                                  'major-pane-tab-anchor-rail nil t))
                                (is-active 'none)))))
                     (if img
                         (concat (propertize " " 'display img) " ")
                       ;; SVG unavailable (batch/tests): static glyph fallback.
                       (concat (propertize "◉" 'face
                                           `(:foreground ,major-pane-done-ping-color))
                               " "))))
                  (t "")))
           (str (propertize
                 (format " %s%s "
                         spin
                         (major-pane--tab-label buf))
                 'face (cond (is-active
                              (pcase attention
                                ('busy 'major-pane-tab-active-busy)
                                ('done 'major-pane-tab-active-done)
                                ('perms 'major-pane-tab-active-perms)
                                (_ 'major-pane-tab-active)))
                             ((pcase attention
                                ('perms 'major-pane-tab-attention-perms)
                                ('done 'major-pane-tab-attention-done)
                                ('busy 'major-pane-tab-attention-busy)))
                             (t 'major-pane-tab-inactive))
                 ;; No hover on the active tab; stateful tabs dim into a
                 ;; darker shade of their own color instead of gray.  Emacs
                 ;; uses `mouse-face' *instead of* `face' while hovering, so
                 ;; a pinging tab must carry its raised underline here too.
                 'mouse-face (unless is-active
                               (let ((hover-face
                                      (pcase attention
                                        ('busy 'major-pane-tab-hover-busy)
                                        ('done 'major-pane-tab-hover-done)
                                        ('perms 'major-pane-tab-hover-perms)
                                        (_ 'major-pane-tab-hover))))
                                 (if ping-p
                                     `(:inherit ,hover-face
                                       :underline
                                       (:color
                                        ,(if anchored-p
                                             (face-background
                                              'major-pane-tab-anchor-rail nil t)
                                           (major-pane--ping-underline-color nil))
                                        :position 1))
                                   hover-face)))
                 'local-map map)))
      ;; Only a displayed ping needs the underline lifted one pixel to meet
      ;; the SVG's bridge.  Recent done tabs keep the base face at position 0.
      (when (and ping-p (not is-active) (not anchored-p))
        (add-face-text-property
         0 (length str)
         `(:underline (:color ,(major-pane--ping-underline-color nil)
                       :position 1))
         nil str))
      ;; syzygy-live dot RETIRED 2026-08-20: live mode became the default
      ;; (`syzygy-live-default'), so every tab wore the dot and it marked
      ;; nothing.  Kept for a possible polarity flip (dot = NOT live).
      ;; To re-enable: bind live via (buffer-local-value 'syzygy-live-mode
      ;; buf), add a trailing (if live " ●" "") to the format above, then:
      ;; (when live
      ;;   (add-face-text-property (- (length str) 2) (1- (length str))
      ;;                           '(:foreground "#fb4934") nil str))
      ;; Anchored: orange rail on the tab's left edge (doom-modeline
      ;; bar-style pixel space), outside the state face so attention
      ;; backgrounds start right after it, plus a matching underline
      ;; across the tab.  Underline color reads from the rail face so
      ;; the two can't drift apart.
      (if anchored-p
          (progn
            ;; A ping uses :position 1 to meet its bridge; otherwise retain
            ;; the anchored tab's original bottom-edge position 0.
            (add-face-text-property
             0 (length str)
             `(:underline (:color ,(face-background 'major-pane-tab-anchor-rail nil t)
                           :position ,(if ping-p 1 0)))
             nil str)
            (concat (propertize " " 'display '(space :width (6))
                                'face 'major-pane-tab-anchor-rail
                                'local-map map)
                    str))
        str))))

(defvar major-pane-attention-event-alist
  '((input-submitted . busy)
    (permission-response . busy)
    (elicitation-response . busy)
    (permission-request . perms)
    (elicitation-request . perms)
    (turn-complete . done))
  "Map agent-shell events to attention states (`busy'/`perms'/`done').
`input-submitted' starts a turn; `permission-response' and
`elicitation-response' resume one after the user answers, so they land
on `busy'.  An agent's question (`elicitation-request') waits on you
exactly like a permission request, so both are `perms'.")

(defvar major-pane-attention-reason-alist
  '((permission-request . approval)
    (elicitation-request . question)
    (turn-complete . finished))
  "Map the events that need you to the reason shown for them.")

(defvar-local major-pane--attention-reason nil
  "Why this conversation needs you: `approval', `question' or `finished'.
nil when it needs nothing.  Set with `major-pane--tab-attention'.")

(defvar-local major-pane--attention-since nil
  "When this conversation started needing you, or nil.
Orders `major-pane-attention-queue', newest first.")

(defun major-pane--attention-note-event (&rest args)
  "Track the emitting shell buffer's turn lifecycle on its tab.
Advice on `agent-shell--emit-event': that function only runs with the
shell buffer current, so `current-buffer' is the conversation.  Maps
the event to a state via `major-pane-attention-event-alist'.  `busy'
is live status; `done'/`perms' are unengaged-response flags set even
on the active tab — visiting isn't engaging.  The one exception: if
the user is in the buffer in insert state when the event lands
(composing the next message), the response counts as seen and the flag
is skipped."
  (let* ((event (plist-get args :event))
         (entry (assq event major-pane-attention-event-alist))
         (buf (current-buffer))
         (engaged (and (eq buf (window-buffer (selected-window)))
                       (bound-and-true-p evil-state)
                       (eq evil-state 'insert))))
    (when (and entry
               (memq buf (major-pane-state-conversations major-pane--state)))
      (let ((new (cond ((eq (cdr entry) 'busy) 'busy)
                       (engaged nil) ; typing in it right now — seen
                       (t (cdr entry)))))
        (unless (eq major-pane--tab-attention new)
          (setq major-pane--tab-attention new
                ;; stamp the finish time so the ping/decay can age it
                major-pane--done-at (and (eq new 'done) (current-time))
                major-pane--attention-reason
                (and (memq new '(perms done))
                     (alist-get event major-pane-attention-reason-alist))
                major-pane--attention-since
                (and (memq new '(perms done)) (current-time)))
          (major-pane--spinner-sync)
          (force-mode-line-update t))))))

(with-eval-after-load 'agent-shell
  (advice-add 'agent-shell--emit-event :after #'major-pane--attention-note-event))

;; A turn started from the phone never passes through shell-maker, so
;; agent-shell emits neither `input-submitted' nor `turn-complete' for
;; it.  syzygy-live tracks that lifecycle itself and runs this hook, with
;; the conversation buffer current, on each start and finish.
(defvar syzygy-live--remote-turn-active)

(defun major-pane--attention-note-remote-turn ()
  "Mirror a phone-owned turn's start or finish onto this buffer's tab.
On `syzygy-live-turn-state-change-hook'.  A start counts as
`input-submitted', a finish as `turn-complete', so a phone turn spins,
turns green and joins the needs-me queue exactly like a desk turn."
  (major-pane--attention-note-event
   :event (if (bound-and-true-p syzygy-live--remote-turn-active)
              'input-submitted
            'turn-complete)))

;; `add-hook' on a not-yet-defined hook variable is fine, so this needs
;; no `require' and major-pane stays independent of SYZYGY.
(add-hook 'syzygy-live-turn-state-change-hook
          #'major-pane--attention-note-remote-turn)

;;; "Needs me next" queue
;;
;; One list of the conversations waiting on you: approvals and questions
;; first, then finished turns you have not engaged with.  It is a stack:
;; newest first in each group, so the chat that just finished (or just
;; asked) is the next one you visit.  A finished chat stays queued after its tab's green fades
;; (`major-pane-done-green-seconds'); only engaging (insert state,
;; `major-pane-mark-read') or a new turn removes it.

(defun major-pane--finished-unread-p (buffer)
  "Non-nil when BUFFER finished a turn you have not engaged with yet.
True whether or not the tab's green has faded."
  (and (buffer-live-p buffer)
       (eq (buffer-local-value 'major-pane--attention-reason buffer) 'finished)
       (not (memq (buffer-local-value 'major-pane--tab-attention buffer)
                  '(busy perms)))))

(defun major-pane--clear-finished ()
  "Mark the current conversation's finished turn as seen."
  (when (eq major-pane--tab-attention 'done)
    (setq major-pane--tab-attention nil))
  (setq major-pane--done-at nil
        major-pane--attention-reason nil
        major-pane--attention-since nil))

(defun major-pane--attention-newest-first (buffers)
  "Return BUFFERS sorted by `major-pane--attention-since', newest first."
  (sort (copy-sequence buffers)
        (lambda (a b)
          (let ((ta (buffer-local-value 'major-pane--attention-since a))
                (tb (buffer-local-value 'major-pane--attention-since b)))
            (cond ((and ta tb) (time-less-p tb ta))
                  (ta t)
                  (t nil))))))

(defun major-pane-attention-queue ()
  "Return the conversations that need you, in the order to visit them.
Waiting on an approval or a question first, then finished and not yet
engaged with; newest first within each group (a stack)."
  (let* ((convos (cl-remove-if-not #'buffer-live-p
                                   (major-pane-state-conversations major-pane--state)))
         (waiting (cl-remove-if-not
                   (lambda (b) (eq (buffer-local-value 'major-pane--tab-attention b)
                                   'perms))
                   convos))
         (finished (cl-remove-if-not #'major-pane--finished-unread-p convos)))
    (append (major-pane--attention-newest-first waiting)
            (major-pane--attention-newest-first finished))))

(defun major-pane--attention-reason-text (buffer)
  "Return a short phrase for why BUFFER needs you."
  (pcase (buffer-local-value 'major-pane--attention-reason buffer)
    ('approval "waiting: approval")
    ('question "waiting: question")
    ('finished "finished, unread")
    (_ (if (eq (buffer-local-value 'major-pane--tab-attention buffer) 'perms)
           "waiting"
         "needs you"))))

(defun major-pane--attention-walk (delta)
  "Visit the next conversation in the attention queue in direction DELTA.
From a conversation that is in the queue, step to its neighbour (wrapping);
from anywhere else, go to the head of the queue (or its tail for -1)."
  (let* ((queue (major-pane-attention-queue))
         (len (length queue))
         (here (cl-position (current-buffer) queue :test #'eq))
         (target (cond ((zerop len) nil)
                       (here (nth (mod (+ here delta) len) queue))
                       ((> delta 0) (car queue))
                       (t (car (last queue))))))
    (if (not target)
        (message "Nothing needs you")
      (major-pane--focus-conversation target)
      (message "%d/%d  %s  %s"
               (1+ (cl-position target queue :test #'eq)) len
               (major-pane--attention-reason-text target)
               (major-pane--display-name target)))))

;;;###autoload
(defun major-pane-attention-next ()
  "Go to the next conversation that needs you.
Approvals and questions first, then finished turns you have not read,
newest first.  Repeat to walk the whole queue."
  (interactive)
  (major-pane--attention-walk 1))

;;;###autoload
(defun major-pane-attention-previous ()
  "Go to the previous conversation that needs you."
  (interactive)
  (major-pane--attention-walk -1))

(defun major-pane--attention-clear-on-insert ()
  "Clear a conversation's `done' flag when the user enters insert state.
Insert state is the engagement signal: you're typing a reply, so the
response has actually been read — not just scrolled past.  Only `done'
clears here; `perms' means a prompt is still pending (typing doesn't
answer it) and `busy' is live status."
  (when (and (major-pane--finished-unread-p (current-buffer))
             major-pane--state
             (memq (current-buffer)
                   (major-pane-state-conversations major-pane--state)))
    (major-pane--clear-finished)
    (major-pane--spinner-sync)           ; may have been the last fresh finisher
    (force-mode-line-update t)))

(add-hook 'evil-insert-state-entry-hook #'major-pane--attention-clear-on-insert)

(defun major-pane-mark-read ()
  "Manually clear the `done' (green) flag on the current conversation.
Mirrors `major-pane--attention-clear-on-insert' but callable on demand,
for when you've read a response without entering insert state.  Operates
on the current buffer when it's a conversation, otherwise on the pane's
active conversation.  Only `done' clears — `perms' (pending prompt) and
`busy' (live turn) are left alone."
  (interactive)
  (let ((buf (if (and major-pane--state
                      (memq (current-buffer)
                            (major-pane-state-conversations major-pane--state)))
                 (current-buffer)
               (and major-pane--state
                    (major-pane-state-active major-pane--state)))))
    (if (not (buffer-live-p buf))
        (user-error "No conversation to mark read")
      (with-current-buffer buf
        (if (major-pane--finished-unread-p buf)
            (progn
              (major-pane--clear-finished)
              (major-pane--spinner-sync)
              (force-mode-line-update t)
              (message "Marked read: %s" (major-pane--display-name buf)))
          (message "Nothing to clear (%s)"
                   (or major-pane--tab-attention 'idle)))))))

(defun major-pane--attention-severity (buffers)
  "Highest attention severity among BUFFERS: `perms', `done', `busy', or nil.
`perms' (red) outranks `done' (orange) outranks `busy' (dim orange)."
  (let (sev)
    (dolist (b buffers sev)
      (pcase (and (buffer-live-p b)
                  (buffer-local-value 'major-pane--tab-attention b))
        ('perms (setq sev 'perms))
        ('done (unless (eq sev 'perms) (setq sev 'done)))
        ('busy (unless sev (setq sev 'busy)))))))

(defun major-pane--marker-face (severity)
  "Face for an overflow counter summarizing SEVERITY."
  (pcase severity
    ('perms 'major-pane-tab-attention-perms-marker)
    ('done 'major-pane-tab-attention-done-marker)
    ('busy 'major-pane-tab-attention-busy-marker)
    (_ 'major-pane-dim)))

;;; Visual demos
;;
;; Interactive-only harnesses for eyeballing tab styling without real
;; agent-shell sessions.  They HIJACK `major-pane--state' with fake
;; "demo @ …" buffers, so running one in a live pane replaces the real
;; conversation list until you re-register (restart / reopen a shell).
;; Kept in the shipped file (not sandbox-only) so they always track the
;; current faces, states, and render API — no drift.

(defun major-pane-attention-demo ()
  "Fabricate tabs with mixed attention states to preview the coloring.
Visual check — bypasses real agent-shell registration.  Enough tabs
that both sides overflow, so the ‹N / N› counters show their colors
too (red left = a hidden perms convo, orange right = a hidden done
convo)."
  (interactive)
  ;; name . attention  (active tab in the middle so both sides overflow)
  (let* ((spec '(("~/aaa-perms"  . perms)
                 ("~/bbb-done"   . done)
                 ("~/ccc-busy"   . busy)
                 ("~/ddd-done"   . done)
                 ("~/eee-active" . nil)
                 ("~/fff-perms"  . perms)
                 ("~/ggg-busy"   . busy)
                 ("~/hhh-done"   . done)))
         (bufs (mapcar (lambda (s)
                         (let ((b (get-buffer-create (format "demo @ %s" (car s)))))
                           (with-current-buffer b
                             (setq major-pane--tab-attention (cdr s)))
                           ;; real conversation backdrop (#101112) so the tab
                           ;; frame/underline read against production chrome,
                           ;; not the default gray
                           (major-pane--apply-conversation-background b)
                           b))
                       spec))
         (active (nth 4 bufs)))
    (setf (major-pane-state-conversations major-pane--state) bufs
          (major-pane-state-active major-pane--state) active
          (major-pane-state-mode major-pane--state) 'side)
    (switch-to-buffer active)
    (set-window-parameter (selected-window) 'major-pane t)
    (major-pane--enable-pane-chrome)
    (major-pane--spinner-sync)
    (force-mode-line-update t)))

(defun major-pane-attention-lifecycle-demo ()
  "Animate tabs through the turn lifecycle.
Visual check.  Four tabs, no overflow; ~/claude runs the full happy
path (pill → perms → pill → done) while ~/scratch runs a shorter one
(pill → done)."
  (interactive)
  (let* ((names '("~/zsh" "~/dotfiles" "~/claude" "~/scratch"))
         (bufs (mapcar (lambda (n)
                         (let ((b (get-buffer-create (format "demo @ %s" n))))
                           (with-current-buffer b
                             (setq major-pane--tab-attention nil))
                           ;; real conversation backdrop (#101112) so tabs read
                           ;; against production chrome, not the default gray
                           (major-pane--apply-conversation-background b)
                           b))
                       names))
         (target (nth 2 bufs))
         (other (nth 3 bufs)))
    (setf (major-pane-state-conversations major-pane--state) bufs
          (major-pane-state-active major-pane--state) (car bufs)
          (major-pane-state-mode major-pane--state) 'side)
    (switch-to-buffer (car bufs))
    (set-window-parameter (selected-window) 'major-pane t)
    (major-pane--enable-pane-chrome)
    (force-mode-line-update t)
    (message "lifecycle: idle — turns start in 2s")
    (dolist (step `((2  ,target busy  "claude: input-submitted → busy (pill)")
                    (2  ,other  busy  "scratch: input-submitted → busy (pill)")
                    (5  ,target perms "claude: permission-request → perms")
                    (7  ,other  done  "scratch: turn-complete → done")
                    (9  ,target busy  "claude: permission-response → busy (pill)")
                    (12 ,target done  "claude: turn-complete → done")))
      (run-at-time (nth 0 step) nil
                   (lambda (buf state msg)
                     (when (buffer-live-p buf)
                       (with-current-buffer buf
                         (setq major-pane--tab-attention state))
                       (major-pane--spinner-sync)
                       (force-mode-line-update t)
                       (message "lifecycle: %s" msg)))
                   (nth 1 step) (nth 2 step) (nth 3 step)))))

(defvar major-pane--tabs-cache nil
  "Memo for `major-pane--render-tabs': a cons of (KEY . STRING).
KEY is the snapshot built by `major-pane--render-tabs-key'.")

(defun major-pane--render-tabs-key (convos active avail)
  "Snapshot every input the tab row is rendered from, for the memo.
CONVOS is the ordered conversation list, ACTIVE the active buffer and
AVAIL the pane width in pixels.  Everything `major-pane--render-tab'
and `major-pane--render-tab-slice' read is here: per-buffer name,
label and attention, the anchored and ping sets, the spinner frame,
the divider and the char width.  `major-pane--anchored' is mutated in
place by `delq', so it is copied; a key that held the live list would
compare `equal' to itself after an unanchor."
  (list convos active avail
        (copy-sequence major-pane--anchored)
        (copy-sequence major-pane--ping-set)
        major-pane--spinner-index
        major-pane-tab-divider
        (frame-char-width)
        (mapcar (lambda (b)
                  (when (buffer-live-p b)
                    (list (buffer-name b)
                          (gethash b major-pane--labels)
                          (buffer-local-value 'major-pane--tab-attention b))))
                convos)))

(defun major-pane--render-tabs ()
  "Return the header-line string showing conversation tabs.
Memoized.  This is the pane window's `header-line-format' `:eval', so
it runs on every redisplay of that window, including every keystroke
while typing in the pane.  `major-pane--render-tabs-key' snapshots the
inputs; a matching key returns the previous string, anything else
rebuilds through `major-pane--render-tabs-1'.  The spinner index is
part of the key, so a busy or pinging tab still redraws every tick
while the keystrokes between ticks hit the cache.

Measured on a live daemon (2026-09-15, 18 tabs): a full rebuild costs
0.70ms per call, a memo hit 0.04ms."
  (major-pane--compute-ping-set)        ; which fresh finishers animate this pass
  (let* ((convos (major-pane--ordered-convos))
         (active (major-pane-state-active major-pane--state))
         (win (major-pane--pane-window))
         ;; all layout math in PIXELS — column math drifts as soon as
         ;; dividers or fillers aren't exact multiples of a char cell
         (avail (if win (window-body-width win t) most-positive-fixnum))
         (key (major-pane--render-tabs-key convos active avail)))
    (if (and major-pane--tabs-cache
             (equal (car major-pane--tabs-cache) key))
        (cdr major-pane--tabs-cache)
      (cdr (setq major-pane--tabs-cache
                 (cons key (major-pane--render-tabs-1 convos active avail)))))))

(defun major-pane--render-tabs-1 (convos active avail)
  "Build the tab row for CONVOS, ACTIVE highlighted, AVAIL pixels wide.
When the tabs overflow the pane width, shows a slice that always
keeps the active tab visible (expanded alternately left/right so it
stays roughly centered), with dim ‹N / N› overflow counters at the
edges.  The header-line cannot scroll, so slicing is the only way to
guarantee the active tab is on screen.  See `major-pane--render-tabs'
for the memo in front of this."
  (let* ((ai (cl-position active convos :test #'eq))
         (active-anchored-p (memq active major-pane--anchored))
         (sep (major-pane--tab-divider))
         ;; Dividers touching the active tab go yellow (same width as
         ;; `sep', so layout math is unaffected).  An anchored active tab's
         ;; orange rail owns its left boundary instead; handled while joining.
         (ysep (propertize " " 'display '(space :width (2))
                           'face 'major-pane-tab-separator-active))
         (sep-w (string-pixel-width sep))
         (tabs (mapcar (lambda (b) (major-pane--render-tab b (eq b active)))
                       convos))
         (total (+ (apply #'+ (mapcar #'string-pixel-width tabs))
                   (* sep-w (max 0 (1- (length tabs)))))))
    (if (<= total avail)
        ;; Join tabs, painting active-adjacent dividers yellow except where
        ;; an anchor rail owns the active tab's left boundary.
        (let ((parts nil) (n (length tabs)))
          (dotimes (i n)
            (push (nth i tabs) parts)
            (when (< i (1- n))
              (push (if (and ai
                             (or (= i ai)
                                 ;; The orange rail prepended to an anchored
                                 ;; active tab is already its outer left edge.
                                 ;; A yellow separator before that rail peeks
                                 ;; two pixels past the pin marker.
                                 (and (= i (1- ai))
                                      (not active-anchored-p))))
                        ysep
                      sep)
                    parts)))
          (apply #'concat (nreverse parts)))
      (major-pane--render-tab-slice tabs convos active avail sep sep-w))))

(defun major-pane--overflow-marker (count dir &optional face)
  "Return the overflow marker string for COUNT tabs in DIR (`left'/`right').
FACE colors the marker (default `major-pane-dim'); pass an attention
marker face to signal a hidden convo needs attention."
  (propertize (if (eq dir 'left) (format "‹%d " count) (format " %d›" count))
              'face (or face 'major-pane-dim)))

(defun major-pane--overflow-markers-px (lo hi n)
  "Pixels needed by the ‹N / N› markers for slice LO..HI of N tabs."
  (+ (if (> lo 0)
         (string-pixel-width (major-pane--overflow-marker lo 'left))
       0)
     (if (< hi (1- n))
         (string-pixel-width (major-pane--overflow-marker (- n 1 hi) 'right))
       0)))

(defun major-pane--render-tab-slice (tabs convos active avail sep sep-w)
  "Render an AVAIL-pixel-wide slice of TABS keeping ACTIVE visible.
Expands alternately right/left from the active tab, reserving only
the marker pixels actually needed.  Leftover space is filled with a
truncated preview of the next tab, and the N› counter is pinned to
the window's right edge so the row always spans the full width."
  (let* ((n (length tabs))
         (ai (or (cl-position active convos :test #'eq) 0))
         (char-w (frame-char-width))
         (lo ai) (hi ai)
         (width (string-pixel-width (nth ai tabs)))
         (grew t)
         filler)
    ;; expand alternately right then left while the slice + markers fit
    (while grew
      (setq grew nil)
      (when (< hi (1- n))
        (let ((w (+ (string-pixel-width (nth (1+ hi) tabs)) sep-w))
              (mk (major-pane--overflow-markers-px lo (1+ hi) n)))
          (when (<= (+ width w mk) avail)
            (setq hi (1+ hi) width (+ width w) grew t))))
      (when (> lo 0)
        (let ((w (+ (string-pixel-width (nth (1- lo) tabs)) sep-w))
              (mk (major-pane--overflow-markers-px (1- lo) hi n)))
          (when (<= (+ width w mk) avail)
            (setq lo (1- lo) width (+ width w) grew t)))))
    ;; fill leftover pixels with a truncated preview of the next tab
    (when (< hi (1- n))
      (let* ((mk (major-pane--overflow-markers-px lo hi n))
             (room-px (- avail width sep-w mk))
             (room-cols (floor room-px char-w)))
        (when (>= room-cols 4)
          (setq filler (truncate-string-to-width
                        (nth (1+ hi) tabs) room-cols nil nil "…")))))
    (let ((right-hidden (- n 1 hi)))
      (concat
       (when (> lo 0)
         (major-pane--overflow-marker
          lo 'left
          (major-pane--marker-face
           (major-pane--attention-severity (cl-subseq convos 0 lo)))))
       (mapconcat #'identity (cl-subseq tabs lo (1+ hi)) sep)
       (when filler (concat sep filler))
       (when (> right-hidden 0)
         (let ((marker (major-pane--overflow-marker
                        right-hidden 'right
                        (major-pane--marker-face
                         (major-pane--attention-severity
                          (cl-subseq convos (1+ hi) n))))))
           (concat
            ;; stretch glue: pin the counter to the right edge (pixel spec)
            (propertize " " 'display
                        `(space :align-to
                                (- right (,(string-pixel-width marker)))))
            marker)))))))

(defun major-pane--enable-pane-chrome ()
  "Set window parameter overrides on the pane window for chrome rendering.
Uses window parameters for `tab-line-format' and `header-line-format'
so chrome appears ONLY in the pane window, not in other windows
showing the same buffer."
  (let ((win (major-pane--pane-window)))
    (when win
      (set-window-parameter win 'tab-line-format
                            '(:eval (major-pane--format-banner)))
      (set-window-parameter win 'header-line-format
                            '(:eval (major-pane--render-tabs)))))
  ;; Tab-line banner face (buffer-local).
  (unless major-pane--banner-cookie
    (setq major-pane--banner-cookie
          (face-remap-add-relative 'tab-line 'major-pane-banner)))
  ;; Header-line (tab row) — match panel background.
  (unless major-pane--header-cookie
    (setq major-pane--header-cookie
          (face-remap-add-relative 'header-line 'major-pane-tab-bar)))
  ;; Recolor robot icon blue when in-pane.
  (when (and (featurep 'nerd-icons) (not major-pane--icon-cookie))
    (setq major-pane--icon-cookie
          (face-remap-add-relative 'nerd-icons-silver 'major-pane-icon))))

(defun major-pane--disable-pane-chrome ()
  "Clear icon recolor.  Window parameter overrides are cleared
automatically when the pane window is deleted."
  (when major-pane--banner-cookie
    (face-remap-remove-relative major-pane--banner-cookie)
    (setq major-pane--banner-cookie nil))
  (when major-pane--header-cookie
    (face-remap-remove-relative major-pane--header-cookie)
    (setq major-pane--header-cookie nil))
  (when major-pane--icon-cookie
    (face-remap-remove-relative major-pane--icon-cookie)
    (setq major-pane--icon-cookie nil)))

(defun major-pane--refresh-decorations (&rest _)
  "Reconcile tab-line and icon color based on in-pane state.
When tab-line switching changes the pane window's buffer, sync
`active' to match before toggling decorations."
  ;; Ensure active is always a valid conversation.  Catches stale refs,
  ;; killed buffers, and non-conversation buffers that leaked in.
  (let ((active (major-pane-state-active major-pane--state))
        (convos (major-pane-state-conversations major-pane--state)))
    (when (and active
               (not (and (buffer-live-p active) (memq active convos))))
      (setf (major-pane-state-active major-pane--state) (car convos))
      (setq active (car convos)))
    ;; If active lost its window (e.g. tab click swapped it),
    ;; find the conversation that took over.
    (when (and active
               (not (eq 'hidden (major-pane-state-mode major-pane--state)))
               (not (get-buffer-window active t)))
      (let ((new (seq-find (lambda (b) (get-buffer-window b t)) convos)))
        (when new
          (setf (major-pane-state-active major-pane--state) new)
          (setq active new)))))
  ;; Clear stale pane markers: if a window has the major-pane parameter
  ;; but is no longer showing a conversation buffer, strip all overrides
  ;; and release the dedication — the user deliberately took it over,
  ;; so let it behave like a normal window from here on.
  (let ((convos (major-pane-state-conversations major-pane--state)))
    (dolist (w (major-pane--all-windows))
      (when (and (window-parameter w 'major-pane)
                 (not (memq (window-buffer w) convos)))
        (set-window-parameter w 'major-pane nil)
        (set-window-parameter w 'tab-line-format nil)
        (set-window-parameter w 'header-line-format nil)
        (set-window-dedicated-p w nil))))
  ;; Toggle decorations per conversation buffer.
  (dolist (b (major-pane-state-conversations major-pane--state))
    (when (buffer-live-p b)
      (with-current-buffer b
        (if (major-pane--in-pane-p b)
            (major-pane--enable-pane-chrome)
          (major-pane--disable-pane-chrome))))))

(add-hook 'window-configuration-change-hook #'major-pane--refresh-decorations)
(add-hook 'window-buffer-change-functions #'major-pane--refresh-decorations)

;;; Tab switching

(defun major-pane--focus-conversation (buf)
  "Make BUF the active conversation, show it in the pane, and focus it.
Reuses the visible pane window when there is one; otherwise displays
the pane first."
  (let ((win (major-pane--visible-window)))
    (setf (major-pane-state-active major-pane--state) buf)
    (if win
        (progn (major-pane--set-conversation-buffer win buf)
               (select-window win))
      (select-window (major-pane--display buf)))))

(defun major-pane--cycle (delta)
  "Cycle the active conversation by DELTA (+1 = next, -1 = prev).
Only works when focus is in the pane.  Displays the new active
buffer in the pane window and focuses it."
  (unless (major-pane--in-pane-p (current-buffer))
    (user-error "Not in the major-pane"))
  (let* ((convos (major-pane--ordered-convos))
         (active (major-pane-state-active major-pane--state))
         (len (length convos))
         (pos (cl-position active convos :test #'eq)))
    (when (and pos (> len 1))
      (major-pane--focus-conversation
       (nth (mod (+ pos delta) len) convos)))))

(defun major-pane--cycle-done (delta)
  "Jump to the nearest conversation flagged `done' in direction DELTA.
Searches tab order starting from the active conversation, wrapping
around, and skipping the active tab itself.  Unlike plain cycling this
works from any window — the point is to chase green tabs, so it pulls
you into the pane (displaying it first if hidden)."
  (let* ((convos (major-pane--ordered-convos))
         (active (major-pane-state-active major-pane--state))
         (len (length convos))
         (pos (or (cl-position active convos :test #'eq) 0))
         (target (cl-loop for i from 1 below len
                          for buf = (nth (mod (+ pos (* delta i)) len) convos)
                          when (and (buffer-live-p buf)
                                    (eq (buffer-local-value 'major-pane--tab-attention buf)
                                        'done))
                          return buf)))
    (if target
        (major-pane--focus-conversation target)
      (message "No finished conversations waiting"))))

;;;###autoload
(defun major-pane-next-tab ()
  "Switch to the next conversation tab."
  (interactive)
  (major-pane--cycle 1))

;;;###autoload
(defun major-pane-prev-tab ()
  "Switch to the previous conversation tab."
  (interactive)
  (major-pane--cycle -1))

;;;###autoload
(defun major-pane-next-done-tab ()
  "Jump to the next conversation with a finished, unengaged turn (green)."
  (interactive)
  (major-pane--cycle-done 1))

;;;###autoload
(defun major-pane-prev-done-tab ()
  "Jump to the previous conversation with a finished, unengaged turn (green)."
  (interactive)
  (major-pane--cycle-done -1))

;;; Close

(defun major-pane--do-close (buf)
  "Remove BUF from conversations, kill it, and update the pane.
After killing, shows the next conversation or hides the pane."
  (let ((win (major-pane--pane-window)))
    ;; Release dedication first: killing a buffer shown in a dedicated
    ;; window deletes the window before we can show the next convo.
    (when (window-live-p win)
      (set-window-dedicated-p win nil))
    (when (buffer-live-p buf)
      (kill-buffer buf))
    (when (and win (window-live-p win))
      (if-let ((next (major-pane-state-active major-pane--state)))
          (progn (set-window-buffer win next)
                 (set-window-dedicated-p win 'soft))
        (setf (major-pane-state-mode major-pane--state) 'hidden)
        (major-pane--vacate-window win)))))

;;;###autoload
(defun major-pane-close-conversation ()
  "Close a conversation: remove it from the pane and kill its buffer.
When focus is in the pane, closes the active conversation.
Otherwise, prompts with the picker."
  (interactive)
  (if (major-pane--in-pane-p (current-buffer))
      (major-pane--do-close (current-buffer))
    (major-pane-pick-buffer #'major-pane--do-close 'close)))

;;;###autoload
(defun major-pane-close-all-conversations ()
  "Close all conversations: remove from the pane and kill their buffers."
  (interactive)
  (let ((convos (copy-sequence (major-pane-state-conversations major-pane--state)))
        (win (major-pane--pane-window)))
    (dolist (buf convos)
      (when (buffer-live-p buf)
        (kill-buffer buf)))
    (setf (major-pane-state-mode major-pane--state) 'hidden)
    (when (and win (window-live-p win))
      (major-pane--vacate-window win))))

;;; Eject / adopt
;;
;; Ejecting sends a conversation OUT of the pane into the main window
;; area: it is unregistered (tabs, toggle, pickers, and the
;; display-buffer routing all ignore it) and shown in a regular
;; window, where it behaves like any other buffer.  Adopting is the
;; inverse: the buffer re-registers and returns to the pane.

(defun major-pane--eject-target-window ()
  "Return a main-area window on the selected frame for an ejected buffer.
Prefers the most recently used non-pane window; when the pane is the
only window, splits a main area off beside it."
  (or (seq-find (lambda (w) (not (window-parameter w 'major-pane)))
                (sort (window-list (selected-frame) 'nomini)
                      (lambda (a b) (> (window-use-time a)
                                       (window-use-time b)))))
      (let* ((geometry (major-pane--geometry-alist t))
             (direction (alist-get 'direction geometry))
             (horizontal (memq direction '(left right)))
             (size (alist-get (if horizontal 'window-width 'window-height)
                              geometry))
             (root (frame-root-window))
             (total (if horizontal (window-total-width root)
                      (window-total-height root))))
        ;; Negative SIZE assigns that many columns/lines to the new work area.
        (split-window root (- (round (* total size))) direction))))

(defun major-pane--do-eject (buf &optional new-frame)
  "Unregister BUF from the pane and display it in a main window.
With non-nil NEW-FRAME, pop BUF out into a freshly created frame
instead of a main window on this frame.  The frame is tagged with
the `major-pane-eject-frame' parameter so adopting the buffer back
deletes it."
  (let* ((win (major-pane--pane-window))
         (was-shown (and (window-live-p win) (eq (window-buffer win) buf))))
    (with-current-buffer buf
      ;; Keep the label across eject so adopting back restores it
      ;; (unregister clears it).
      (let ((label (gethash buf major-pane--labels)))
        (major-pane--unregister-conversation)
        (when label (major-pane-set-buffer-label buf label)))
      (setq-local major-pane--excluded 'ejected)
      (major-pane--disable-pane-chrome))
    (when was-shown
      (set-window-dedicated-p win nil)
      (if-let ((next (major-pane-state-active major-pane--state)))
          (progn (set-window-buffer win next)
                 (set-window-dedicated-p win 'soft))
        ;; Last conversation left: retire the pane.
        (setf (major-pane-state-mode major-pane--state) 'hidden
              (major-pane-state-saved-winconf major-pane--state) nil)
        (set-window-parameter win 'major-pane nil)
        (set-window-parameter win 'tab-line-format nil)
        (set-window-parameter win 'header-line-format nil)
        (unless (eq win (frame-root-window (window-frame win)))
          (delete-window win))))
    (if new-frame
        (let ((frame (make-frame '((major-pane-eject-frame . t)))))
          (select-frame-set-input-focus frame)
          (switch-to-buffer buf))
      (select-window (major-pane--eject-target-window))
      (switch-to-buffer buf))))

;;;###autoload
(defun major-pane-eject-conversation (&optional new-frame)
  "Eject a conversation from the major-pane into the main window area.
The buffer is unregistered — pane tabs, `major-pane-toggle', the
pickers, and the display-buffer routing all ignore it from here on —
and shown in a regular (non-pane) window, creating one when the pane
is alone on the frame.  When focus is in the pane, ejects the active
conversation; otherwise prompts with the picker.  With a prefix
argument (\\[universal-argument]), NEW-FRAME, the conversation pops
out into a new frame of its own instead.  Bring it back with
`major-pane-adopt-conversation' (which also closes that frame)."
  (interactive "P")
  (if (major-pane--in-pane-p (current-buffer))
      (major-pane--do-eject (current-buffer) new-frame)
    (major-pane-pick-buffer (lambda (buf)
                              (major-pane--do-eject buf new-frame))
                            'eject)))

(defun major-pane--do-adopt (buf)
  "Re-register ejected BUF and display it in the pane.
Main windows that showed BUF switch back to their previous buffer.
Returns the pane window."
  (with-current-buffer buf
    (setq-local major-pane--excluded nil))
  (major-pane--register-conversation buf)
  (let ((win (major-pane-display-buffer-action buf nil)))
    ;; Don't leave the conversation duplicated in a main window, and
    ;; close frames that only existed to host the ejected buffer.
    (dolist (w (get-buffer-window-list buf nil t))
      (unless (window-parameter w 'major-pane)
        (let ((frame (window-frame w)))
          (if (and (frame-parameter frame 'major-pane-eject-frame)
                   (eq w (frame-root-window frame))
                   (cdr (frame-list)))
              (delete-frame frame)
            (switch-to-prev-buffer w)))))
    win))

;;;###autoload
(defun major-pane-adopt-conversation ()
  "Bring an ejected conversation back into the major-pane.
Inverse of `major-pane-eject-conversation'.  Only buffers ejected by
that command are offered — deliberately hidden background sessions
\(`major-pane-exclude-buffer') stay hidden.  When called from an
ejected buffer, adopts it directly; otherwise prompts."
  (interactive)
  (let* ((cands (seq-filter
                 (lambda (b)
                   (eq 'ejected (buffer-local-value 'major-pane--excluded b)))
                 (buffer-list)))
         (buf (cond
               ((memq (current-buffer) cands) (current-buffer))
               ((null cands) (user-error "No ejected agent-shell buffers"))
               ((= 1 (length cands)) (car cands))
               (t (major-pane--completing-read-buffer
                   "Adopt conversation: " cands)))))
    (let ((win (major-pane--do-adopt buf)))
      (when (window-live-p win)
        (select-window win)))))

;;; Buffer list

;;;###autoload
(defun major-pane-exclude-buffer (&optional buffer)
  "Hide BUFFER (default current) from the agent panel buffer list.
Marks BUFFER so `major-pane-toggle', the pickers, and
`major-pane--buffer-list' ignore it.  Useful for hidden
background agent-shell sessions (e.g. a Quick Ask session) that
should never show up as a switchable panel buffer."
  (interactive)
  (with-current-buffer (or buffer (current-buffer))
    (setq-local major-pane--excluded t)
    ;; Session creation runs the mode hook before Quick Ask can exclude it.
    ;; Remove any tab already registered by that hook as well as filtering
    ;; future picker results.
    (major-pane--unregister-conversation))
  (major-pane--refresh-decorations))

(defun major-pane--buffer-list ()
  "Return list of agent-shell buffers, excluding hidden ones.
Ejected conversations (`major-pane-eject-conversation') stay
listed — they are real conversations that just live outside the
pane, so the send pickers can still reach them.  Deliberately
hidden background sessions (`major-pane-exclude-buffer') are
dropped.  Uses `agent-shell-buffers' (MRU order) when available,
falls back to pattern matching against `buffer-list'."
  (seq-filter
   (lambda (b)
     (memq (buffer-local-value 'major-pane--excluded b) '(nil ejected)))
   (if (fboundp 'agent-shell-buffers)
       (agent-shell-buffers)
     (seq-filter
      (lambda (b)
        (string-match-p major-pane-buffer-pattern (buffer-name b)))
      (buffer-list)))))

(defun major-pane--completing-read-buffer (prompt bufs)
  "PROMPT user to select a buffer from BUFS using completing-read."
  (let* ((candidates (mapcar (lambda (buf)
                               (cons (major-pane--display-name buf) buf))
                             bufs))
         (selected (completing-read prompt
                                    (mapcar #'car candidates) nil t)))
    (cdr (assoc selected candidates))))

;;; Picker: configuration

(defun major-pane--picker-style-for (action)
  "Return the picker style (consult or hydra) for ACTION."
  (if (symbolp major-pane-picker-style)
      major-pane-picker-style
    (or (alist-get action major-pane-picker-style)
        (alist-get t major-pane-picker-style)
        'consult)))

;;; Picker: consult

(defun major-pane--pick-consult (bufs callback)
  "Pick a buffer from BUFS using completing-read, then call CALLBACK."
  (let ((buf (major-pane--completing-read-buffer "Agent buffer: " bufs)))
    (when buf
      (funcall callback buf))))

;;; Picker: hydra + posframe

(defvar major-pane--pick-hydra-bufs nil
  "Buffer list for the current hydra picker session.")
(defvar major-pane--pick-hydra-index 0
  "Current selection index in the hydra picker.")
(defvar major-pane--pick-hydra-callback nil
  "Callback to invoke when hydra picker confirms.")
(defvar major-pane--posframe-buf " *major-pane-picker*"
  "Buffer name for the hydra picker posframe.")

(defun major-pane--pick-hydra-render ()
  "Render the hydra picker posframe with virtual scroll."
  (let* ((bufs major-pane--pick-hydra-bufs)
         (total (length bufs))
         (max-vis major-pane-picker-max-visible)
         (half (/ max-vis 2))
         (start (if (<= total max-vis) 0
                  (min (max 0 (- major-pane--pick-hydra-index half))
                       (- total max-vis))))
         (end (min total (+ start max-vis)))
         (above start)
         (below (- total end))
         (pbuf (get-buffer-create major-pane--posframe-buf)))
    (with-current-buffer pbuf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (propertize "  Pick Buffer" 'face 'major-pane-picker-title)
                "\n\n")
        (when (> above 0)
          (insert (propertize (format "    ^ %d more" above)
                              'face 'major-pane-dim)
                  "\n"))
        (cl-loop for i from start below end
                 for b = (nth i bufs)
                 for display = (major-pane--display-name b)
                 for selected-p = (= i major-pane--pick-hydra-index)
                 for prefix = (if selected-p "  > " "    ")
                 do (insert (propertize (concat prefix display)
                                        'face (if selected-p
                                                  'major-pane-picker-selected
                                                'major-pane-picker-item))
                            "\n"))
        (when (> below 0)
          (insert (propertize (format "    v %d more" below)
                              'face 'major-pane-dim)
                  "\n"))
        (insert "\n"
                (propertize "  j next · k prev · RET confirm · q quit"
                            'face 'major-pane-picker-hint)
                "\n")))
    (when (require 'posframe nil t)
      (posframe-show pbuf
                     :position (point)
                     :internal-border-width 16
                     :internal-border-color (face-attribute
                                             'major-pane-picker-border
                                             :background nil 'default)
                     :background-color (face-attribute
                                        'major-pane-picker-frame
                                        :background nil 'default)
                     :min-width 45
                     :min-height 8))))

(defun major-pane--pick-hydra-cleanup ()
  "Clean up hydra picker state."
  (when (require 'posframe nil t)
    (posframe-hide major-pane--posframe-buf))
  (setq major-pane--pick-hydra-index 0
        major-pane--pick-hydra-bufs nil
        major-pane--pick-hydra-callback nil))

(defun major-pane--pick-hydra-next ()
  "Move to next item in hydra picker."
  (interactive)
  (setq major-pane--pick-hydra-index
        (mod (1+ major-pane--pick-hydra-index)
             (length major-pane--pick-hydra-bufs)))
  (major-pane--pick-hydra-render))

(defun major-pane--pick-hydra-prev ()
  "Move to previous item in hydra picker."
  (interactive)
  (setq major-pane--pick-hydra-index
        (mod (1- major-pane--pick-hydra-index)
             (length major-pane--pick-hydra-bufs)))
  (major-pane--pick-hydra-render))

(defun major-pane--pick-hydra-confirm ()
  "Confirm hydra picker selection."
  (interactive)
  (let ((buf (nth major-pane--pick-hydra-index
                  major-pane--pick-hydra-bufs))
        (cb major-pane--pick-hydra-callback))
    (major-pane--pick-hydra-cleanup)
    (when (and buf cb)
      (funcall cb buf))))

(defun major-pane--pick-hydra-abort ()
  "Cancel hydra picker."
  (interactive)
  (major-pane--pick-hydra-cleanup)
  (message "Cancelled."))

(with-eval-after-load 'hydra
  (defhydra major-pane-pick-hydra (:hint none
                                          :foreign-keys warn
                                          :body-pre (major-pane--pick-hydra-render)
                                          :post (major-pane--pick-hydra-cleanup))
    "pick"
    ("j" major-pane--pick-hydra-next)
    ("k" major-pane--pick-hydra-prev)
    ("RET" major-pane--pick-hydra-confirm :exit t)
    ("q" major-pane--pick-hydra-abort :exit t)
    ("<escape>" major-pane--pick-hydra-abort :exit t)))

(defun major-pane--pick-hydra (bufs callback)
  "Pick a buffer from BUFS using hydra + posframe, then call CALLBACK."
  (setq major-pane--pick-hydra-bufs bufs
        major-pane--pick-hydra-index 0
        major-pane--pick-hydra-callback callback)
  (if (fboundp 'major-pane-pick-hydra/body)
      (major-pane-pick-hydra/body)
    (message "Hydra not available, falling back to consult.")
    (major-pane--pick-consult bufs callback)))

;;; Picker: dispatcher

;;;###autoload
(defun major-pane-pick-buffer (callback &optional action)
  "Pick an agent-shell buffer and call CALLBACK with it.
Skips the picker when only one buffer exists.
ACTION is an optional symbol for per-action picker style lookup
against `major-pane-picker-style'."
  (let ((bufs (major-pane--buffer-list)))
    (cond
     ((null bufs)
      (user-error "No agent-shell buffers"))
     ((= 1 (length bufs))
      (funcall callback (car bufs)))
     (t
      (pcase (major-pane--picker-style-for (or action 'default))
        ('hydra (major-pane--pick-hydra bufs callback))
        (_ (major-pane--pick-consult bufs callback)))))))

;;;###autoload
(defun major-pane-swap-buffer ()
  "Swap which agent-shell buffer is displayed in the side panel.
Uses the configured picker style for the `swap-buffer' action."
  (interactive)
  (let ((win (major-pane--visible-window)))
    (major-pane-pick-buffer
     (lambda (buf)
       ;; Swapping to an ejected conversation adopts it back — showing
       ;; an unregistered buffer in the pane would break pane state.
       (if (eq 'ejected (buffer-local-value 'major-pane--excluded buf))
           (major-pane--do-adopt buf)
         (setf (major-pane-state-active major-pane--state) buf)
         (if win
             (major-pane--set-conversation-buffer win buf)
           (major-pane--display buf))))
     'swap-buffer)))

;;; Going to a conversation
;;
;; Public entry point for other packages (e.g. agent-send.el) that
;; need to focus a conversation without knowing whether it lives in
;; the pane or was ejected to the main area.

(defun major-pane--select-window (win)
  "Select WIN, raising its frame when it lives on another one.
Plain `select-window' only updates Emacs's internal selection; a
window on a different frame (e.g. the pane locked to
`major-pane-home-frame') also needs the OS window raised and given
input focus, or focus never visibly follows across frames."
  (unless (eq (window-frame win) (selected-frame))
    (select-frame-set-input-focus (window-frame win)))
  (select-window win))

;;;###autoload
(defun major-pane-goto-conversation (buf)
  "Focus conversation BUF wherever it lives.
A registered conversation becomes the active tab in the pane,
showing the pane when hidden.  An ejected conversation is focused
in its main-area window, creating one when the buffer is buried."
  (if (eq 'ejected (buffer-local-value 'major-pane--excluded buf))
      (let ((bwin (get-buffer-window buf t)))
        (if bwin
            (major-pane--select-window bwin)
          (select-window (major-pane--eject-target-window))
          (switch-to-buffer buf)))
    (setf (major-pane-state-active major-pane--state) buf)
    (let ((win (major-pane--visible-window)))
      (if win
          (progn (major-pane--set-conversation-buffer win buf)
                 (major-pane--select-window win))
        (when (eq 'hidden (major-pane-state-mode major-pane--state))
          (setf (major-pane-state-mode major-pane--state) 'side))
        (major-pane--select-window (major-pane--display buf))))))

;;; Title search

(defun major-pane--title-candidates (buffers)
  "Return an alist of (TITLE . BUFFER) for BUFFERS, in the same order.
TITLE is the tab title alone, with no buffer name, so matching never
reaches anything but the title.  A repeated title gets a \" <N>\"
suffix so every candidate stays selectable."
  (let ((seen (make-hash-table :test #'equal))
        candidates)
    (dolist (buffer buffers)
      (let* ((title (substring-no-properties (major-pane--tab-label buffer)))
             (count (1+ (gethash title seen 0))))
        (puthash title count seen)
        (push (cons (if (= count 1) title (format "%s <%d>" title count))
                    buffer)
              candidates)))
    (nreverse candidates)))

;;;###autoload
(defun major-pane-search-titles ()
  "Jump to a pane conversation by searching the tab titles.
Only the titles are matched, never the chat text, and candidates
are listed in tab order."
  (interactive)
  (let* ((buffers (seq-filter #'buffer-live-p (major-pane--ordered-convos)))
         (candidates (or (major-pane--title-candidates buffers)
                         (user-error "No conversations in the pane")))
         (table (lambda (string predicate action)
                  (if (eq action 'metadata)
                      '(metadata (category . major-pane-title)
                                 (display-sort-function . identity)
                                 (cycle-sort-function . identity))
                    (complete-with-action action candidates string predicate))))
         (title (completing-read "Pane title: " table nil t)))
    (major-pane-goto-conversation (cdr (assoc title candidates)))))

;;; Launcher mode

(defvar major-pane-launcher-mode-map
  (make-sparse-keymap)
  "Keymap for the agent-shell launcher buffer.")

(define-derived-mode major-pane-launcher-mode special-mode "AS-Launcher"
  "Mode for the agent-shell launcher panel."
  (setq cursor-type nil
        buffer-read-only t
        mode-line-format nil))

(with-eval-after-load 'evil
  (evil-define-key 'normal major-pane-launcher-mode-map
    (kbd "c") #'major-pane-launcher--new
    (kbd "p") #'major-pane-launcher--new-preset
    (kbd "b") #'major-pane-launcher--browse
    (kbd "q") #'major-pane-launcher--quit
    (kbd "<escape>") #'major-pane-launcher--quit))

;;; Launcher functions

(defun major-pane--show-launcher ()
  "Show the agent-shell launcher in the side panel."
  (let ((buf (get-buffer-create major-pane-launcher-buffer-name)))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "\n")
        (insert (propertize "  Agent Shell" 'face 'major-pane-launcher-title) "\n\n")
        (insert "  " (propertize "[c]" 'face 'major-pane-launcher-key) " new chat in dir\n")
        (insert "  " (propertize "[p]" 'face 'major-pane-launcher-key) " new chat in dir, with preset\n")
        (insert "  " (propertize "[b]" 'face 'major-pane-launcher-key) " browse chats\n\n")
        (insert (propertize "  [q] quit" 'face 'major-pane-dim) "\n"))
      (major-pane-launcher-mode)
      (goto-char (point-min)))
    (select-window (major-pane--display buf))))

(defun major-pane-launcher--quit ()
  "Close the launcher panel."
  (interactive)
  (when-let ((win (get-buffer-window major-pane-launcher-buffer-name)))
    (delete-window win))
  (when-let ((buf (get-buffer major-pane-launcher-buffer-name)))
    (kill-buffer buf)))

(defun major-pane--launch-in-pane (start-fn)
  "Call START-FN to create a new agent-shell, then show it in the pane."
  (major-pane-launcher--quit)
  (setf (major-pane-state-mode major-pane--state) 'side)
  (funcall start-fn))

(defun major-pane-launcher--read-dir (&optional directory)
  "Read a project/directory for a new agent-shell.
When DIRECTORY is supplied, prefill it and accept it with RET.
Uses `project-dashboard-projects' when available, merged with plain
file-name completion so any path is still reachable."
  (let* ((projects (when (bound-and-true-p project-dashboard-projects)
                     project-dashboard-projects))
         (table (if projects
                    (completion-table-merge
                     projects
                     #'completion-file-name-table)
                  #'completion-file-name-table))
         (initial (and directory (abbreviate-file-name (file-name-as-directory directory))))
         (choice (completing-read "Project/dir: " table nil nil initial nil initial))
         (entry (and projects (assoc choice projects))))
    (expand-file-name (if entry (cdr entry) choice))))

(defun major-pane-launcher--new ()
  "Start a new agent-shell chat with the default agent in a chosen dir."
  (interactive)
  (let ((dir (major-pane-launcher--read-dir)))
    (major-pane--launch-in-pane
     (lambda () (let ((default-directory dir))
                  (agent-shell))))))

(defun major-pane-launcher--new-preset ()
  "Start a new agent-shell chat in a chosen dir, from a chosen preset.
Presets come from `mr-x/agent-shell-presets' (model + permission mode
+ optional agent config), same set as `SPC c P'."
  (interactive)
  (unless (and (fboundp 'mr-x/agent-shell--read-preset)
               (fboundp 'mr-x/agent-shell--spawn-preset))
    (user-error "Agent-shell presets are not loaded"))
  (let* ((dir (major-pane-launcher--read-dir))
         (preset (funcall 'mr-x/agent-shell--read-preset)))
    (major-pane--launch-in-pane
     (lambda () (let ((default-directory dir))
                  (funcall 'mr-x/agent-shell--spawn-preset preset))))))

(defun major-pane-launcher--browse ()
  "Browse agent-shell chat history."
  (interactive)
  (major-pane-launcher--quit)
  (agent-recall-browse))

;;; Core

(defun major-pane--find-buffer ()
  "Return the active conversation, or the first in the list.
Only returns a buffer that is in the conversations list."
  (let ((active (major-pane-state-active major-pane--state)))
    (or (and (buffer-live-p active)
             (memq active (major-pane-state-conversations major-pane--state))
             active)
        (car (major-pane-state-conversations major-pane--state)))))

(defun major-pane--visible-window ()
  "Return the pane window if visible, or nil."
  (major-pane--pane-window))

;;;###autoload
(defun major-pane-capture-buffer (buffer)
  "Deliberately display BUFFER in the major-pane window.
The pane's protection deflects automatic takeovers (dedication +
display actions); this command is the intentional front door.  The
window sheds its chrome and dedication and behaves like a normal
window until the pane is next shown."
  (interactive "bCapture buffer into pane: ")
  (let ((win (major-pane--pane-window)))
    (unless win (user-error "No visible major-pane"))
    (set-window-dedicated-p win nil)
    (set-window-buffer win buffer)
    (select-window win)))

;;;###autoload
(defun major-pane-toggle (&optional arg)
  "Toggle agent-shell side panel and focus it.
With prefix ARG, toggle full-frame.  Hiding restores focus to
the window that was active before the pane was shown."
  (interactive "P")
  (let ((buf (major-pane--find-buffer))
        ;; A pane visible on ANOTHER frame doesn't count as "visible
        ;; here": remove it there and fall through to the show branch —
        ;; the single global pane follows the user across client frames.
        (win (let ((w (major-pane--visible-window)))
               (if (and w (not (eq (window-frame w) (selected-frame))))
                   (progn (major-pane--relocate-from-other-frame) nil)
                 w)))
        (launcher-win (get-buffer-window major-pane-launcher-buffer-name)))
    (cond
     ;; Launcher is open: close it
     (launcher-win
      (major-pane-launcher--quit))
     ;; No agent-shell buffer: show launcher
     ((not buf)
      (major-pane--show-launcher))
     ;; Home-locked elsewhere: jump to the pane instead of stealing it
     ((let ((home (major-pane--home-frame)))
        (and home (not (eq (selected-frame) home)) (not arg)))
      (let ((home (major-pane--home-frame)))
        (select-frame-set-input-focus home)
        (let ((w (major-pane--pane-window)))
          (if (and w (eq (window-frame w) home))
              (select-window w)
            (setf (major-pane-state-active major-pane--state) buf
                  (major-pane-state-mode major-pane--state) 'side)
            (select-window (major-pane--display buf))))))
     ;; C-u: full-frame toggle
     (arg
      (let ((wc (major-pane-state-saved-winconf major-pane--state)))
        (if wc
            ;; Restore from full → side
            (progn
              (set-window-configuration wc)
              (setf (major-pane-state-saved-winconf major-pane--state) nil
                    (major-pane-state-mode major-pane--state) 'side)
              (major-pane--reposition (selected-frame)))
          ;; Go full-frame
          (setf (major-pane-state-last-window major-pane--state) (selected-window))
          (setf (major-pane-state-saved-winconf major-pane--state)
                (current-window-configuration)
                (major-pane-state-active major-pane--state) buf
                (major-pane-state-mode major-pane--state) 'full)
          ;; The pane window is soft-dedicated; release it so our own
          ;; switch-to-buffer doesn't hit the dedication prompt, then
          ;; re-dedicate once the buffer is in place — otherwise the
          ;; full-frame window is ordinary and any same-window command
          ;; (dired-jump &c.) replaces the conversation.  Soft still
          ;; lets tab switching through (set-window-buffer).
          (when (window-dedicated-p (selected-window))
            (set-window-dedicated-p (selected-window) nil))
          (switch-to-buffer buf)
          (delete-other-windows)
          (set-window-dedicated-p (selected-window) 'soft))))
     ;; Visible: hide it
     (win
      (setf (major-pane-state-active major-pane--state) buf
            (major-pane-state-mode major-pane--state) 'hidden)
      (major-pane--vacate-window win)
      ;; Restore focus to the window that was active before showing.
      (let ((lw (major-pane-state-last-window major-pane--state)))
        (when (and lw (window-live-p lw))
          (select-window lw)))
      (setf (major-pane-state-last-window major-pane--state) nil))
     ;; Hidden: show it at this frame's configured edge.
     (t
      (setf (major-pane-state-last-window major-pane--state) (selected-window))
      (setf (major-pane-state-active major-pane--state) buf
            (major-pane-state-mode major-pane--state) 'side)
      (select-window (major-pane--display buf))))))

;;;###autoload
(defun major-pane-focus ()
  "Move focus to the major-pane window, showing the pane first if hidden.
Unlike `major-pane-toggle', never hides the pane.  If the launcher
is open, focus that instead."
  (interactive)
  (let ((win (major-pane--visible-window))
        (launcher-win (get-buffer-window major-pane-launcher-buffer-name)))
    (cond
     (launcher-win
      (select-window launcher-win))
     ((and win (eq (window-frame win) (selected-frame)))
      (select-window win))
     ;; Hidden, on another frame, or home-locked elsewhere: toggle's
     ;; show branch already handles all of these and ends focused.
     (t
      (major-pane-toggle)))))

;;;###autoload
(defun major-pane-show-no-focus ()
  "Show the major-pane without moving focus.
If already visible, do nothing.  If hidden, show it as a side
panel but keep the cursor in the current window."
  (interactive)
  (let ((buf (major-pane--find-buffer))
        (win (major-pane--visible-window)))
    (unless win
      (when buf
        (setf (major-pane-state-last-window major-pane--state) (selected-window))
        (setf (major-pane-state-active major-pane--state) buf
              (major-pane-state-mode major-pane--state) 'side)
        (major-pane--display buf)))))

;;;###autoload
(defun major-pane-new-chat ()
  "Start a new agent-shell chat and display it in the pane."
  (interactive)
  (setf (major-pane-state-mode major-pane--state) 'side)
  (agent-shell))

;;;###autoload
(defun major-pane-new-ejected-chat (&optional new-frame)
  "Start a new agent-shell chat that is born ejected.
The buffer never registers with the pane — tabs, `major-pane-toggle',
the pickers, and the display-buffer routing all ignore it, exactly as
if `major-pane-eject-conversation' had run at birth.  It lands in a
main-area window, or with a prefix argument (\\[universal-argument]),
NEW-FRAME, in a frame of its own.  Bring it into the pane anytime
with `major-pane-adopt-conversation' (which also closes that frame)."
  (interactive "P")
  (require 'agent-shell)
  (let* ((major-pane-launch-ejected t)
         (config (or (and (fboundp 'agent-shell--resolve-preferred-config)
                          (agent-shell--resolve-preferred-config))
                     (agent-shell-select-config :prompt "Start new agent: ")
                     (user-error "No agent config found")))
         (buf (agent-shell--start :config config :no-focus t :new-session t)))
    (if new-frame
        (let ((frame (make-frame '((major-pane-eject-frame . t)))))
          (select-frame-set-input-focus frame)
          (switch-to-buffer buf))
      (select-window (major-pane--eject-target-window))
      (switch-to-buffer buf))))

(provide 'major-pane)
;;; major-pane.el ends here
