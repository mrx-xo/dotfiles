;;; quick-ask-permission.el --- Quick Ask answers its agent's permission requests  -*- lexical-binding: t -*-

;; The hidden agent behind Quick Ask used to stall on any tool call that
;; needed permission: agent-shell drew the prompt in a buffer nobody sees,
;; and the Quick Ask box kept saying "thinking".  Now a Quick Ask agent
;; may read and search on its own, and anything else asks in the box,
;; answered from any window with C-c 1/2/3 while the box is visible.

;; Loaded from the Quick Ask block of emacs.org, after its waiting keymap.
;; It does not require agent-shell (see AGENTS.md): the advice waits for
;; `agent-shell--on-request' to be defined.

(require 'cl-lib)
(require 'map)
(require 'subr-x)

(defvar agent-shell-permission-responder-function)
(defvar mr-x/quick-ask--shell-buffer)
(declare-function diff-haven-panel-ask-permission "diff-haven-panel" (title detail &optional queued keys))
(declare-function mr-x/quick-ask--refit "agent-shell-config" (buf))

(defgroup quick-ask-permission nil
  "Permission requests from the hidden Quick Ask agent."
  :group 'tools)

(defvar quick-ask-permission-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c 1") #'quick-ask-permission-allow)
    (define-key map (kbd "C-c 2") #'quick-ask-permission-deny)
    (define-key map (kbd "C-c 3") #'quick-ask-permission-always)
    map)
  "Bindings under C-c for the visible Quick Ask request and its key labels.")

(defvar quick-ask-permission-queued-functions nil
  "Called with a permission request when the Quick Ask box starts showing it.
A function may offer other ways to answer it; see `quick-ask-permission-drop'.")

(defcustom quick-ask-permission-auto-allow-kinds '("read" "search" "think")
  "Tool kinds a Quick Ask agent runs without asking.
Kinds come from the Agent Client Protocol: read, edit, delete, move,
search, execute, think, fetch and other."
  :type '(repeat string) :group 'quick-ask-permission)

(defvar quick-ask-permission--shell-buffer nil
  "The agent-shell buffer whose request is being handled, while it is.")

(defvar-local quick-ask-permission--pending nil
  "Permission requests waiting in this Quick Ask box, oldest first.")

(defconst quick-ask-permission--actions
  '((quick-ask-permission-allow "allow" fg "allow_once")
    (quick-ask-permission-deny "deny" dim "reject_once")
    (quick-ask-permission-always "always" dim "allow_always"))
  "Each action's command, label, face token and required permission option.")

(defun quick-ask-permission--visible-request ()
  "Return the displayed request, even when another window has focus."
  (when-let* ((box (get-buffer "*quick-ask*"))
              (request (car (buffer-local-value 'quick-ask-permission--pending box)))
              ((get-buffer-window box 'visible)))
    (with-current-buffer box
      (and (eq (bound-and-true-p mr-x/quick-ask--phase) 'waiting)
           (not (bound-and-true-p mr-x/quick-ask--hidden))
           (text-property-any (point-min) (point-max) 'quick-ask-permission t)
           request))))

(defun quick-ask-permission--option (request kind)
  (seq-find (lambda (option) (equal (map-elt option :kind) kind))
            (map-elt request :options)))

(defun quick-ask-permission--visible-prefix (_binding)
  "Offer only the displayed choices, leaving other C-c keys to their modes."
  (when-let* ((request (quick-ask-permission--visible-request)))
    (let ((map (make-sparse-keymap)))
      (map-keymap
       (lambda (key command)
         (when-let* ((action (assq command quick-ask-permission--actions))
                     ((quick-ask-permission--option request (nth 3 action))))
           (define-key map (vector key) command)))
       (lookup-key quick-ask-permission-map (kbd "C-c")))
      map)))

;; Resolve on key lookup so hiding, switching tabs or answering elsewhere
;; restores the underlying bindings without changing any buffer's local map.
(defvar quick-ask-permission--emulation-alist
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c")
                '(menu-item "" nil :filter quick-ask-permission--visible-prefix))
    (list (cons 'mr-x/quick-ask-open-mode map))))
(add-to-list 'emulation-mode-map-alists 'quick-ask-permission--emulation-alist)

(defun quick-ask-permission--session-p (buffer)
  "Non-nil when BUFFER is a hidden Quick Ask session."
  (and (buffer-live-p buffer)
       (local-variable-p 'mr-x/quick-ask--session-root buffer)
       (buffer-local-value 'mr-x/quick-ask--session-root buffer)))

(defun quick-ask-permission--popup (shell)
  "The Quick Ask box waiting on SHELL's answer, or nil."
  (let ((popup (get-buffer "*quick-ask*")))
    (and popup
         (eq shell (bound-and-true-p mr-x/quick-ask--shell-buffer))
         (local-variable-p 'mr-x/quick-ask--phase popup)
         (eq (buffer-local-value 'mr-x/quick-ask--phase popup) 'waiting)
         popup)))

(defun quick-ask-permission--answer (permission kind)
  "Answer PERMISSION with its option of KIND; nil when it has none."
  (when-let* ((option (quick-ask-permission--option permission kind)))
    (funcall (map-elt permission :respond) (map-elt option :option-id))
    t))

(defun quick-ask-permission--detail (permission)
  "What PERMISSION's tool call would touch: its command or file, short."
  (let* ((input (map-elt (map-elt permission :tool-call) :raw-input))
         (text (and (listp input)
                    (seq-find #'stringp (list (map-elt input 'command) (map-elt input 'file_path)
                                              (map-elt input 'path) (map-elt input 'url))))))
    (when text
      (let ((lines (split-string (string-trim text) "\n")))
        (truncate-string-to-width
         (concat (string-join (seq-take lines 4) "\n") (if (> (length lines) 4) "\n…" ""))
         400 nil nil "…")))))

(defun quick-ask-permission--keys (&optional permission)
  "The prompt's keycaps, (KEY LABEL TOKEN) each, from `quick-ask-permission-map'.
With PERMISSION, only the answers it has an option for."
  (cl-loop for (command label token kind) in quick-ask-permission--actions
           when (or (null permission) (quick-ask-permission--option permission kind))
           collect (let ((key (where-is-internal command quick-ask-permission-map t)))
                     (list (if key (key-description key) "") label token))))

(defun quick-ask-permission--draw ()
  "Show the oldest waiting request in this Quick Ask box, above its busy indicator."
  (let ((inhibit-read-only t))
    (save-excursion
      (when-let ((start (text-property-any (point-min) (point-max) 'quick-ask-permission t)))
        (delete-region start (or (next-single-property-change start 'quick-ask-permission)
                                 (point-max))))
      (when-let ((permission (car quick-ask-permission--pending)))
        (goto-char (if-let* ((anim (text-property-any (point-min) (point-max) 'diff-haven-ask-anim t)))
                       (progn (goto-char anim) (line-beginning-position))
                     (point-max)))
        (let ((start (point)))
          (diff-haven-panel-ask-permission (or (map-elt (map-elt permission :tool-call) :title) "a tool")
                                       (quick-ask-permission--detail permission)
                                       (length (cdr quick-ask-permission--pending))
                                       (quick-ask-permission--keys permission))
          (put-text-property start (point) 'quick-ask-permission t)))))
  (when (fboundp 'mr-x/quick-ask--refit)
    (ignore-errors (mr-x/quick-ask--refit (current-buffer)))))

(defun quick-ask-permission-respond (permission)
  "Answer PERMISSION when it comes from a Quick Ask agent; nil otherwise.
Reads of `quick-ask-permission-auto-allow-kinds' are allowed at once.
Anything else waits in the Quick Ask box, when one is waiting on this
agent; with no box, the request goes to agent-shell's usual prompt."
  (let ((shell quick-ask-permission--shell-buffer))
    (when (quick-ask-permission--session-p shell)
      (let ((kind (map-elt (map-elt permission :tool-call) :kind)))
        (or (and (member kind quick-ask-permission-auto-allow-kinds)
                 (quick-ask-permission--answer permission "allow_once"))
            (when-let ((popup (quick-ask-permission--popup shell)))
              (with-current-buffer popup
                (setq quick-ask-permission--pending
                      (append quick-ask-permission--pending (list permission)))
                (quick-ask-permission--draw))
              (run-hook-with-args 'quick-ask-permission-queued-functions permission)
              (unless (get-buffer-window popup t)
                (message "Quick Ask wants to run a tool: SPC Q to answer it"))
              t))))))

(defun quick-ask-permission--wrap (responder)
  "RESPONDER, asked only about requests Quick Ask leaves unanswered."
  (lambda (permission)
    (or (quick-ask-permission-respond permission)
        (and (functionp responder) (funcall responder permission)))))

(defun quick-ask-permission--around-request (orig &rest args)
  "Call ORIG with ARGS, Quick Ask answering first for its own agents.
The responder is wrapped for this one request, so a later `setq' of
`agent-shell-permission-responder-function' cannot drop Quick Ask."
  (let ((quick-ask-permission--shell-buffer (map-elt (plist-get args :state) :buffer))
        (agent-shell-permission-responder-function
         (quick-ask-permission--wrap (bound-and-true-p agent-shell-permission-responder-function))))
    (apply orig args)))

(defun quick-ask-permission-drop (permission)
  "Stop showing PERMISSION in the Quick Ask box: it was answered elsewhere."
  (when-let ((popup (get-buffer "*quick-ask*")))
    (with-current-buffer popup
      (when (memq permission quick-ask-permission--pending)
        (setq quick-ask-permission--pending (delq permission quick-ask-permission--pending))
        (quick-ask-permission--draw)))))

(defun quick-ask-permission--choose (kind)
  "Answer only the visible Quick Ask request, never the shared queue."
  (let ((request (or (quick-ask-permission--visible-request)
                     (user-error "No visible Quick Ask request"))))
    (with-current-buffer "*quick-ask*"
      (unless (quick-ask-permission--answer request kind)
        (user-error "Quick Ask: this request has no %s option" kind))
      (quick-ask-permission-drop request))))

(defun quick-ask-permission-allow ()
  "Allow the Quick Ask agent's waiting tool call once."
  (interactive)
  (quick-ask-permission--choose "allow_once"))

(defun quick-ask-permission-deny ()
  "Deny the Quick Ask agent's waiting tool call."
  (interactive)
  (quick-ask-permission--choose "reject_once"))

(defun quick-ask-permission-always ()
  "Always allow this kind of tool call for the Quick Ask agent."
  (interactive)
  (quick-ask-permission--choose "allow_always"))

(advice-add 'agent-shell--on-request :around #'quick-ask-permission--around-request)



(provide 'quick-ask-permission)
;;; quick-ask-permission.el ends here
