;;; mr-x-popup.el --- Composable popup UI system -*- lexical-binding: t -*-

;;; Commentary:
;; A two-layer popup system.
;;
;; 1. Foundation: a container (`mr-x/popup'), widgets
;;    (`mr-x/popup-text', `mr-x/popup-separator', `mr-x/popup-selection',
;;    `mr-x/popup-text-field', `mr-x/popup-raw') and two control
;;    primitives (`mr-x/popup-return', `mr-x/popup-cancel').
;; 2. Presets built only from the foundation: `mr-x/ask', `mr-x/select',
;;    `mr-x/select-or-input', `mr-x/confirm'.
;;
;; The container owns the buffer, the window, the blocking recursive edit
;; and cleanup.  Widgets own what they insert and the keys that act on it.
;;
;;   (mr-x/ask "Commit message?")
;;   (mr-x/select "Pick a color" '("Red" "Green" "Blue"))
;;   (mr-x/select-or-input "What did you watch?" titles :header "LOG WATCHED")
;;   (mr-x/confirm "Delete 3 files?" :yes "Delete" :no "Cancel")
;;
;;   (mr-x/popup (:header "Custom" :height 0.5)
;;     (mr-x/popup-text "Anything composed from widgets")
;;     (mr-x/popup-separator)
;;     (mr-x/popup-selection items :render-fn #'my-row))
;;
;; Design notes and troubleshooting: ~/docs/mr-x-popup.md.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(declare-function evil-normal-state "ext:evil-states")
(declare-function evil-insert-state "ext:evil-states")
(declare-function evil-normalize-keymaps "ext:evil-core")
(declare-function evil-make-overriding-map "ext:evil-core")
(declare-function evil-set-initial-state "ext:evil-core")
(declare-function evil-define-key* "ext:evil-core")
(declare-function evil-refresh-cursor "ext:evil-common")
(defvar evil-normal-state-cursor)
(defvar evil-motion-state-cursor)
(defvar evil-insert-state-cursor)

;;;; State

(defvar mr-x/popup--current nil
  "The popup buffer whose recursive edit is running, or nil.")

(defvar-local mr-x/popup--result nil
  "Value the popup returns.")

(defvar-local mr-x/popup--cancelled nil
  "Non-nil when the popup was cancelled.")

(defvar-local mr-x/popup--widgets nil
  "Selection and text-field widgets of this popup, in insertion order.")

(defvar-local mr-x/popup--focused nil
  "The widget that has focus.")

(defvar mr-x/popup--client nil
  "The emacsclient connection whose `--eval' is running, or nil.
A popup opened during that evaluation belongs to this client and is
dismissed when the client goes away.")

(defvar-local mr-x/popup--depth nil
  "`recursion-depth' at the moment this popup started to block.")

(defvar-local mr-x/popup--dismissed nil
  "Non-nil when `mr-x/popup--dismiss' asked this popup to close.")

(cl-defstruct (mr-x/popup--selection
               (:constructor mr-x/popup--selection-create))
  items render-fn on-select on-confirm (index 0) start end overlay highlight)

(cl-defstruct (mr-x/popup--field
               (:constructor mr-x/popup--field-create))
  on-submit placeholder overlay)

;;;; Faces

(defgroup mr-x-popup nil
  "Composable popup prompts."
  :group 'convenience)

(defface mr-x/popup-question '((t :inherit minibuffer-prompt :weight bold))
  "Question / primary text."
  :group 'mr-x-popup)

(defface mr-x/popup-description '((t :inherit font-lock-doc-face))
  "Description / context text."
  :group 'mr-x-popup)

(defface mr-x/popup-code '((t :inherit (fixed-pitch font-lock-constant-face)))
  "Inline `code` in popup text."
  :group 'mr-x-popup)

(defface mr-x/popup-separator '((t :inherit shadow))
  "Divider lines."
  :group 'mr-x-popup)

(defface mr-x/popup-selected '((t :inherit region :weight bold :extend t))
  "Highlighted option of the focused selection."
  :group 'mr-x-popup)

(defface mr-x/popup-selected-inactive '((t :inherit hl-line :extend t))
  "Highlighted option of a selection that does not have focus."
  :group 'mr-x-popup)

(defface mr-x/popup-option '((t :inherit default))
  "Unselected option."
  :group 'mr-x-popup)

(defface mr-x/popup-index '((t :inherit shadow))
  "The number in front of an option."
  :group 'mr-x-popup)

(defface mr-x/popup-marker '((t :inherit warning :weight bold))
  "The marker in front of the highlighted option and the text field."
  :group 'mr-x-popup)

(defface mr-x/popup-field-label '((t :inherit shadow))
  "Text field label."
  :group 'mr-x-popup)

(defface mr-x/popup-placeholder '((t :inherit shadow :slant italic))
  "Text field placeholder."
  :group 'mr-x-popup)

(defface mr-x/popup-cursor '((t :inherit minibuffer-prompt))
  "Face whose foreground colors the cursor inside a popup.
Keep it different from `mr-x/popup-marker', or the box cursor hides
the marker it sits on."
  :group 'mr-x-popup)

(defface mr-x/popup-header '((t :inherit warning :weight bold))
  "Header line text."
  :group 'mr-x-popup)

;;;; Control primitives

(defun mr-x/popup--buffer ()
  "Return the popup buffer a control primitive should act on."
  (cond ((buffer-live-p mr-x/popup--current) mr-x/popup--current)
        ((derived-mode-p 'mr-x/popup-mode) (current-buffer))
        (t (user-error "No popup is open"))))

(defun mr-x/popup-return (value)
  "Exit the popup and return VALUE to the caller of the container."
  (with-current-buffer (mr-x/popup--buffer)
    (setq mr-x/popup--result value
          mr-x/popup--cancelled nil))
  ;; What `exit-recursive-edit' does, without its command-loop-level check.
  (throw 'exit nil))

(defun mr-x/popup-cancel ()
  "Cancel the popup.
The container returns nil, or signals an error when it was opened with
`:on-cancel \\='error'."
  (interactive)
  (with-current-buffer (mr-x/popup--buffer)
    (setq mr-x/popup--result nil
          mr-x/popup--cancelled t))
  (message "Cancelled")
  (throw 'exit nil))

(defun mr-x/popup--reap ()
  "End the blocking popup if it was dismissed.
Only the innermost recursive edit can be left, so a dismissed popup
that has another popup or a minibuffer on top of it waits its turn:
every popup that closes calls this again, and it retries on a timer
while something else is on top."
  (let ((buf mr-x/popup--current))
    (when (and (buffer-live-p buf)
               (buffer-local-value 'mr-x/popup--dismissed buf))
      (if (<= (recursion-depth)
              (1+ (buffer-local-value 'mr-x/popup--depth buf)))
          (progn
            (with-current-buffer buf
              (setq mr-x/popup--result nil
                    mr-x/popup--cancelled t))
            (throw 'exit nil))
        (run-at-time 0.5 nil #'mr-x/popup--reap)))))

(defun mr-x/popup--dismiss (buffer)
  "Close the popup in BUFFER as if it had been cancelled.
This returns at once and the popup closes just after, so it is safe
to call from a process sentinel."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer (setq mr-x/popup--dismissed t))
    (run-at-time 0 nil #'mr-x/popup--reap)))

(defun mr-x/popup--follow-client (buffer client)
  "Dismiss the popup in BUFFER when CLIENT, its emacsclient, goes away.
A caller that stops waiting (an agent whose question timed out, or
whose session ended) kills its emacsclient.  Without this the popup
stays up, and its answer goes to a connection nobody reads."
  (when (processp client)
    (if (process-live-p client)
        (add-function :after (process-sentinel client)
                      (lambda (proc _event)
                        (unless (process-live-p proc)
                          (mr-x/popup--dismiss buffer))))
      ;; The request waited its turn behind another one and the client
      ;; left before the popup opened.
      (mr-x/popup--dismiss buffer))))

(define-advice server-eval-and-print (:around (fn expr proc) mr-x/popup-client)
  "Let a popup opened by `emacsclient --eval' know its client."
  (let ((mr-x/popup--client proc))
    (funcall fn expr proc)))

;;;; Focus

(defun mr-x/popup--focusable-p (widget)
  "Non-nil when WIDGET can take focus."
  (or (mr-x/popup--field-p widget)
      (mr-x/popup--selection-items widget)))

(defun mr-x/popup--evil-state (state)
  "Enter evil STATE (`normal' or `insert') when evil is active here."
  (when (bound-and-true-p evil-local-mode)
    (pcase state
      ('normal (evil-normal-state))
      ('insert (evil-insert-state)))
    ;; Evil caches which per-state maps are active.  A text field swaps
    ;; the local map, so the cache has to follow point.
    (evil-normalize-keymaps)))

(defun mr-x/popup--focus (widget)
  "Give WIDGET focus: move point into it and set the evil state."
  (setq mr-x/popup--focused widget)
  (dolist (w mr-x/popup--widgets)
    (when (mr-x/popup--selection-p w)
      (overlay-put (mr-x/popup--selection-highlight w) 'face
                   (if (eq w widget)
                       'mr-x/popup-selected
                     'mr-x/popup-selected-inactive))))
  (cond
   ((mr-x/popup--selection-p widget)
    (goto-char (mr-x/popup--selection-row-start widget))
    (mr-x/popup--evil-state 'normal))
   ((mr-x/popup--field-p widget)
    (goto-char (overlay-end (mr-x/popup--field-overlay widget)))
    (mr-x/popup--evil-state 'insert))))

(defun mr-x/popup-focus-next ()
  "Move focus to the next selection or text field, wrapping around."
  (interactive)
  (let* ((widgets (cl-remove-if-not #'mr-x/popup--focusable-p
                                    mr-x/popup--widgets))
         (rest (cdr (memq mr-x/popup--focused widgets)))
         (next (or (car rest) (car widgets))))
    (when next
      (mr-x/popup--focus next))))

(defun mr-x/popup-focus-field ()
  "Move focus to the first text field, if the popup has one."
  (interactive)
  (when-let* ((field (cl-find-if #'mr-x/popup--field-p mr-x/popup--widgets)))
    (mr-x/popup--focus field)))

;;;; Mode

(defvar mr-x/popup-mode-map
  (let ((map (make-keymap)))
    (suppress-keymap map t)
    (define-key map (kbd "C-g") #'mr-x/popup-cancel)
    (define-key map (kbd "q") #'mr-x/popup-cancel)
    (define-key map (kbd "TAB") #'mr-x/popup-focus-next)
    (define-key map (kbd "<tab>") #'mr-x/popup-focus-next)
    (define-key map (kbd "j") #'next-line)
    (define-key map (kbd "k") #'previous-line)
    (define-key map (kbd "<escape>") #'ignore)
    map)
  "Keymap for popup text that belongs to no widget.
Widgets lay their own keymaps over their text with overlays.")

(defun mr-x/popup--protect ()
  "Make everything outside the text fields read-only.
Safe to call again whenever popup text was redrawn.  Text properties do
this, not a `before-change-functions' guard: Emacs empties that hook
the first time a function on it signals, so a guard refuses one edit
and then stops guarding."
  (let ((fields (sort (cl-loop for w in mr-x/popup--widgets
                               when (mr-x/popup--field-p w)
                               collect (mr-x/popup--field-overlay w))
                      (lambda (a b) (< (overlay-start a) (overlay-start b)))))
        (pos (point-min)))
    (with-silent-modifications
      (dolist (ov (append fields (list nil)))
        (let ((stop (if ov (overlay-start ov) (point-max))))
          (when (< pos stop)
            (add-text-properties pos stop '(read-only t))
            (remove-list-of-text-properties pos stop
                                            '(rear-nonsticky front-sticky))
            ;; Typing at the very top must not slip in front of the text.
            (when (= pos (point-min))
              (put-text-property pos (1+ pos) 'front-sticky '(read-only)))
            ;; Typing at the start of a field must not inherit read-only
            ;; from the character before it.
            (when ov
              (put-text-property (1- stop) stop 'rear-nonsticky '(read-only))))
          (when ov
            (setq pos (overlay-end ov))))))))

(defun mr-x/popup--refresh-placeholders (&rest _)
  "Show each empty text field's placeholder; hide it once there is text."
  (dolist (w mr-x/popup--widgets)
    (when (mr-x/popup--field-p w)
      (let ((ov (mr-x/popup--field-overlay w))
            (placeholder (mr-x/popup--field-placeholder w)))
        (when (and placeholder (overlay-buffer ov))
          (overlay-put
           ov 'after-string
           (when (= (overlay-start ov) (overlay-end ov))
             ;; `cursor' keeps the cursor in front of the placeholder.
             (propertize placeholder
                         'face 'mr-x/popup-placeholder 'cursor t))))))))

(define-derived-mode mr-x/popup-mode fundamental-mode "Popup"
  "Major mode for popup buffers.
\\{mr-x/popup-mode-map}"
  (setq-local mode-line-format nil)
  ;; The popup's own cursor: a box on a list, a bar in a text field, in
  ;; the popup's color.  Evil applies these per state and puts the
  ;; previous buffer's cursor back when the popup closes.
  (let ((color (face-foreground 'mr-x/popup-cursor nil t)))
    (setq-local cursor-type 'bar)
    (setq-local evil-normal-state-cursor (delq nil (list 'box color)))
    (setq-local evil-motion-state-cursor (delq nil (list 'box color)))
    (setq-local evil-insert-state-cursor (delq nil (list 'bar color))))
  ;; A copy, so `local-set-key' inside `mr-x/popup-raw' stays in this
  ;; popup instead of leaking into every later one.
  (let ((map (copy-keymap mr-x/popup-mode-map)))
    ;; Under evil the popup's own keys must beat normal state's (q records
    ;; a macro there, x deletes), including keys a caller binds locally.
    (when (fboundp 'evil-make-overriding-map)
      (evil-make-overriding-map map nil))
    (use-local-map map))
  (add-hook 'after-change-functions #'mr-x/popup--refresh-placeholders nil t))

(with-eval-after-load 'evil
  (evil-set-initial-state 'mr-x/popup-mode 'normal))

;;;; Container

(defun mr-x/popup--close (buffer)
  "Remove BUFFER's window and kill BUFFER."
  (when (buffer-live-p buffer)
    (when-let* ((win (get-buffer-window buffer t)))
      (quit-window t win))
    (when (buffer-live-p buffer)
      (let ((kill-buffer-query-functions nil))
        (kill-buffer buffer)))))

(defun mr-x/popup--restore-cursor (frame color)
  "Give FRAME its cursor COLOR back and let evil redraw the cursor.
Cursor color belongs to the frame, not the buffer, and evil only knows
the colors it was told about, so the popup's color would otherwise
stay behind."
  (when (and color (frame-live-p frame))
    (set-frame-parameter frame 'cursor-color color))
  (when (fboundp 'evil-refresh-cursor)
    (with-current-buffer (window-buffer (selected-window))
      (ignore-errors (evil-refresh-cursor)))))

(defun mr-x/popup--fit-height (window fraction)
  "Give WINDOW the FRACTION of its frame's height, or as near as fits.
A plain `window-height' number makes `display-buffer' signal when the
frame cannot spare that much, which would lose the question."
  (let* ((target (round (* fraction
                           (window-total-height (frame-root-window window)))))
         (delta (window-resizable window (- target (window-total-height window)))))
    (unless (zerop delta)
      (ignore-errors (window-resize window delta)))))

(defun mr-x/popup--run (props build)
  "Open a popup described by plist PROPS, filled by calling BUILD.
Block until a control primitive fires, then return its result.
This is the function behind the `mr-x/popup' macro, and the one place
every blocking popup passes through."
  (let* ((header (plist-get props :header))
         (height (or (plist-get props :height) 0.4))
         (on-cancel (plist-get props :on-cancel))
         (buf (generate-new-buffer "*mr-x-popup*"))
         frame cursor-color)
    (unwind-protect
        (progn
          (with-current-buffer buf
            (mr-x/popup-mode)
            (setq mr-x/popup--depth (recursion-depth))
            (mr-x/popup--follow-client buf mr-x/popup--client)
            (when header
              (setq header-line-format
                    (propertize (concat " " header) 'face 'mr-x/popup-header)))
            (let ((inhibit-read-only t))
              (funcall build)
              ;; A text field that ends the popup should end the buffer too,
              ;; so there is no dead line below it to wander onto.
              (let ((last (car (last mr-x/popup--widgets))))
                (when (and (mr-x/popup--field-p last)
                           (= (overlay-end (mr-x/popup--field-overlay last))
                              (1- (point-max))))
                  (delete-region (1- (point-max)) (point-max)))))
            (mr-x/popup--protect)
            (mr-x/popup--refresh-placeholders))
          (let ((win (display-buffer
                      buf
                      ;; A new full-width window under the main area, even in
                      ;; a frame too short for `split-height-threshold';
                      ;; `display-buffer-at-bottom' would take over the
                      ;; bottom window there instead.
                      `((display-buffer-in-direction display-buffer-at-bottom)
                        (direction . bottom)
                        (window . main)
                        (window-height
                         . ,(lambda (win) (mr-x/popup--fit-height win height)))
                        (preserve-size . (nil . t))))))
            (setq frame (window-frame win)
                  cursor-color (frame-parameter frame 'cursor-color))
            (select-window win)
            (goto-char (point-min))
            (when-let* ((first (cl-find-if #'mr-x/popup--focusable-p
                                           mr-x/popup--widgets)))
              (mr-x/popup--focus first))
            (set-window-start win (point-min)))
          (let ((mr-x/popup--current buf)
                ;; The client owns this popup alone, not one opened
                ;; while it is up.
                (mr-x/popup--client nil)
                (blinking (bound-and-true-p blink-cursor-mode)))
            ;; A steady cursor while the popup is up.  Blinking is global
            ;; in Emacs, so it pauses everywhere until the popup closes.
            (when blinking (blink-cursor-mode -1))
            (unwind-protect
                ;; `abort-recursive-edit' and a stray quit count as
                ;; cancelling.
                (condition-case nil
                    (recursive-edit)
                  (quit (with-current-buffer buf
                          (setq mr-x/popup--result nil
                                mr-x/popup--cancelled t))))
              (when blinking (blink-cursor-mode 1))))
          (if (buffer-local-value 'mr-x/popup--cancelled buf)
              (when (eq on-cancel 'error)
                (error "Popup cancelled"))
            (buffer-local-value 'mr-x/popup--result buf)))
      (mr-x/popup--close buf)
      (mr-x/popup--restore-cursor frame cursor-color)
      ;; A dismissed popup underneath this one can close now.
      (run-at-time 0 nil #'mr-x/popup--reap))))

(defmacro mr-x/popup (props &rest body)
  "Open a popup, run BODY in its buffer to build it, block for the result.

PROPS is a plist of forms:
  :header     string for the header line (default: none)
  :height     window height as a fraction of the frame (default: 0.4)
  :on-cancel  nil returns nil on cancel; \\='error signals an error

BODY calls widgets (`mr-x/popup-text', `mr-x/popup-selection', ...).
The value is whatever was handed to `mr-x/popup-return'."
  (declare (indent 1) (debug (sexp body)))
  `(mr-x/popup--run (list ,@props) (lambda () ,@body)))

;;;; Widgets: text

(defun mr-x/popup--render-markdown (start end)
  "Style **bold**, *italic* and `code` between START and END.
The markup characters are removed."
  (let ((end (copy-marker end)))
    (save-excursion
      (goto-char start)
      (while (re-search-forward "\\*\\*\\(.+?\\)\\*\\*" end t)
        (replace-match (match-string 1) t t)
        (add-face-text-property (match-beginning 0) (point) '(:weight bold)))
      (goto-char start)
      (while (re-search-forward
              "\\(?:^\\|[[:space:](]\\)\\(\\*\\([^*\n]+?\\)\\*\\)\\(?:[[:space:].,;:!?)]\\|$\\)"
              end t)
        (let ((content (match-string 2))
              (m-start (match-beginning 1)))
          (replace-match content t t nil 1)
          (add-face-text-property m-start (+ m-start (length content))
                                  '(:slant italic))
          (goto-char (+ m-start (length content)))))
      (goto-char start)
      (while (re-search-forward "`\\([^`\n]+?\\)`" end t)
        (replace-match (match-string 1) t t)
        (add-face-text-property (match-beginning 0) (point)
                                'mr-x/popup-code)))
    (set-marker end nil)))

(cl-defun mr-x/popup-text (string &key (face 'mr-x/popup-question))
  "Insert STRING as a text block, rendering basic markdown.
FACE is the base face (default: `mr-x/popup-question')."
  (let ((start (point)))
    (insert string)
    (add-face-text-property start (point) face t)
    (mr-x/popup--render-markdown start (point))
    (insert "\n")))

(defun mr-x/popup-separator ()
  "Insert a horizontal divider line."
  (insert (propertize (make-string 40 ?─) 'face 'mr-x/popup-separator) "\n"))

(defmacro mr-x/popup-raw (&rest body)
  "Escape hatch: run BODY directly in the popup buffer.
For content no widget covers.  `local-set-key' here binds a key for
this popup only."
  (declare (indent 0) (debug (body)))
  `(progn ,@body))

;;;; Widgets: selection

(defun mr-x/popup--default-row (item index _selected-p)
  "Render ITEM at INDEX as a numbered row."
  (concat (propertize (format "%d. " (1+ index)) 'face 'mr-x/popup-index)
          (propertize (format "%s" item) 'face 'mr-x/popup-option)))

(defun mr-x/popup--gutter (row selected-p)
  "Put the selection gutter in front of every line of ROW.
The first line of the highlighted row gets the marker; all other lines
get blanks, so rows from any renderer line up."
  (concat (if selected-p
              (propertize "› " 'face 'mr-x/popup-marker)
            "  ")
          (replace-regexp-in-string "\n" "\n  " row t t)))

(defun mr-x/popup--selection-row-start (widget)
  "Return the buffer position of WIDGET's highlighted row."
  (or (text-property-any (mr-x/popup--selection-start widget)
                         (mr-x/popup--selection-end widget)
                         'mr-x-popup-index
                         (mr-x/popup--selection-index widget))
      (marker-position (mr-x/popup--selection-start widget))))

(defun mr-x/popup--selection-render (widget)
  "Draw WIDGET's rows again and place its highlight."
  (let* ((inhibit-read-only t)
         (start (mr-x/popup--selection-start widget))
         (end (mr-x/popup--selection-end widget))
         (render (or (mr-x/popup--selection-render-fn widget)
                     #'mr-x/popup--default-row))
         (index (mr-x/popup--selection-index widget))
         (old-length (- end start))
         (i 0))
    (save-excursion
      (goto-char start)
      ;; New rows go in before the old ones come out, so positions that
      ;; mark the start of whatever follows the list are not dragged along.
      (dolist (item (mr-x/popup--selection-items widget))
        (let ((row-start (point)))
          (insert (mr-x/popup--gutter (funcall render item i (= i index))
                                      (= i index))
                  "\n")
          (put-text-property row-start (point) 'mr-x-popup-index i))
        (cl-incf i))
      (let ((new-end (point)))
        (delete-region new-end (+ new-end old-length))
        (set-marker end new-end)))
    (move-overlay (mr-x/popup--selection-overlay widget) start end)
    (let* ((row (mr-x/popup--selection-row-start widget))
           (row-end (if (mr-x/popup--selection-items widget)
                        (or (next-single-property-change
                             row 'mr-x-popup-index nil end)
                            end)
                      row)))
      (move-overlay (mr-x/popup--selection-highlight widget) row row-end))
    (mr-x/popup--protect)
    (when (eq widget mr-x/popup--focused)
      (goto-char (mr-x/popup--selection-row-start widget)))))

(defun mr-x/popup--current-selection ()
  "Return the selection widget commands should act on, or nil."
  (if (mr-x/popup--selection-p mr-x/popup--focused)
      mr-x/popup--focused
    (cl-find-if (lambda (w)
                  (and (mr-x/popup--selection-p w)
                       (mr-x/popup--selection-items w)))
                mr-x/popup--widgets)))

(defun mr-x/popup--selection-move (delta)
  "Move the current selection's highlight by DELTA rows, wrapping."
  (when-let* ((w (mr-x/popup--current-selection))
              (items (mr-x/popup--selection-items w)))
    (setf (mr-x/popup--selection-index w)
          (mod (+ (mr-x/popup--selection-index w) delta) (length items)))
    (mr-x/popup--selection-render w)
    (when-let* ((fn (mr-x/popup--selection-on-select w)))
      (funcall fn (nth (mr-x/popup--selection-index w) items)
               (mr-x/popup--selection-index w)))))

(defun mr-x/popup-selection-next ()
  "Highlight the next item."
  (interactive)
  (mr-x/popup--selection-move 1))

(defun mr-x/popup-selection-previous ()
  "Highlight the previous item."
  (interactive)
  (mr-x/popup--selection-move -1))

(defun mr-x/popup--selection-confirm (widget)
  "Run WIDGET's confirm callback on its highlighted item."
  (when-let* ((items (mr-x/popup--selection-items widget)))
    (let ((index (mr-x/popup--selection-index widget)))
      (funcall (mr-x/popup--selection-on-confirm widget)
               (nth index items) index))))

(defun mr-x/popup-selection-confirm ()
  "Confirm the highlighted item."
  (interactive)
  (when-let* ((w (mr-x/popup--current-selection)))
    (mr-x/popup--selection-confirm w)))

(defun mr-x/popup-selection-click (event)
  "Confirm the item clicked on in mouse EVENT."
  (interactive "e")
  (let* ((pos (posn-point (event-start event)))
         (index (and pos (get-text-property pos 'mr-x-popup-index)))
         (w (and pos
                 (cl-some (lambda (ov) (overlay-get ov 'mr-x-popup-widget))
                          (overlays-at pos)))))
    (when (and index (mr-x/popup--selection-p w))
      (setf (mr-x/popup--selection-index w) index)
      (mr-x/popup--selection-render w)
      (mr-x/popup--selection-confirm w))))

(defun mr-x/popup-current-item ()
  "Return the highlighted item of the current selection, or nil.
For commands bound through a selection's `:keymap'."
  (when-let* ((w (mr-x/popup--current-selection)))
    (nth (mr-x/popup--selection-index w) (mr-x/popup--selection-items w))))

(defun mr-x/popup-selection-set-items (widget items)
  "Replace WIDGET's items with ITEMS and draw them.
WIDGET is the value `mr-x/popup-selection' returned."
  (setf (mr-x/popup--selection-items widget) items
        (mr-x/popup--selection-index widget) 0)
  (mr-x/popup--selection-render widget))

(defvar mr-x/popup-selection-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "j") #'mr-x/popup-selection-next)
    (define-key map (kbd "k") #'mr-x/popup-selection-previous)
    (define-key map (kbd "C-n") #'mr-x/popup-selection-next)
    (define-key map (kbd "C-p") #'mr-x/popup-selection-previous)
    (define-key map (kbd "<down>") #'mr-x/popup-selection-next)
    (define-key map (kbd "<up>") #'mr-x/popup-selection-previous)
    (define-key map (kbd "RET") #'mr-x/popup-selection-confirm)
    (define-key map (kbd "<return>") #'mr-x/popup-selection-confirm)
    (define-key map (kbd "<down-mouse-1>") #'ignore)
    (define-key map (kbd "<mouse-1>") #'mr-x/popup-selection-click)
    (define-key map (kbd "TAB") #'mr-x/popup-focus-next)
    (define-key map (kbd "<tab>") #'mr-x/popup-focus-next)
    (define-key map (kbd "i") #'mr-x/popup-focus-field)
    (define-key map (kbd "q") #'mr-x/popup-cancel)
    (define-key map (kbd "C-g") #'mr-x/popup-cancel)
    (define-key map (kbd "<escape>") #'ignore)
    map)
  "Default keys of a selection widget.
Laid over the list with an overlay `keymap', which outranks evil.")

(cl-defun mr-x/popup-selection (items &key render-fn keymap on-select
                                      on-confirm initial-index)
  "Insert a navigable list of ITEMS and return the widget.

RENDER-FN: (lambda (item index selected-p)) -> string for that row; it
  may span several lines.  Default: a numbered row.
KEYMAP: sparse keymap whose bindings win over the default j/k/RET keys.
ON-SELECT: (lambda (item index)) called when the highlight moves.
ON-CONFIRM: (lambda (item index)) called on RET.  Default: return ITEM.
INITIAL-INDEX: item that starts highlighted (default: 0).

ITEMS may be nil; fill the list later with
`mr-x/popup-selection-set-items'."
  (let* ((start (copy-marker (point)))
         (end (copy-marker (point)))
         (overlay (make-overlay (point) (point)))
         (highlight (make-overlay (point) (point)))
         (widget (mr-x/popup--selection-create
                  :items items
                  :render-fn render-fn
                  :on-select on-select
                  :on-confirm (or on-confirm
                                  (lambda (item _index)
                                    (mr-x/popup-return item)))
                  :index (if items
                             (max 0 (min (or initial-index 0)
                                         (1- (length items))))
                           0)
                  :start start :end end
                  :overlay overlay :highlight highlight)))
    (overlay-put overlay 'keymap
                 (if keymap
                     (make-composed-keymap keymap mr-x/popup-selection-map)
                   mr-x/popup-selection-map))
    (overlay-put overlay 'mr-x-popup-widget widget)
    (overlay-put highlight 'face 'mr-x/popup-selected)
    (setq mr-x/popup--widgets (append mr-x/popup--widgets (list widget)))
    (mr-x/popup--selection-render widget)
    (goto-char end)
    widget))

;;;; Widgets: text field

(defun mr-x/popup--current-field ()
  "Return the text field commands should act on, or nil."
  (if (mr-x/popup--field-p mr-x/popup--focused)
      mr-x/popup--focused
    (cl-find-if #'mr-x/popup--field-p mr-x/popup--widgets)))

(defun mr-x/popup--field-text (widget)
  "Return the trimmed text typed into WIDGET."
  (let ((ov (mr-x/popup--field-overlay widget)))
    (string-trim (buffer-substring-no-properties
                  (overlay-start ov) (overlay-end ov)))))

(defun mr-x/popup-field-submit ()
  "Submit the text field.
An empty field in a popup that also has a list confirms the highlighted
item instead."
  (interactive)
  (when-let* ((w (mr-x/popup--current-field)))
    (let ((text (mr-x/popup--field-text w))
          (selection (mr-x/popup--current-selection)))
      (if (and (string-empty-p text) selection)
          (mr-x/popup--selection-confirm selection)
        (funcall (mr-x/popup--field-on-submit w) text)))))

(defun mr-x/popup-field-newline ()
  "Insert a newline in the text field."
  (interactive)
  (insert "\n"))

(defun mr-x/popup-field-escape ()
  "Leave the text field for the list, or just leave insert state."
  (interactive)
  (if (mr-x/popup--current-selection)
      (mr-x/popup--focus (mr-x/popup--current-selection))
    (mr-x/popup--evil-state 'normal)))

(defvar mr-x/popup-field-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'mr-x/popup-field-submit)
    (define-key map (kbd "<return>") #'mr-x/popup-field-submit)
    (define-key map (kbd "C-c C-c") #'mr-x/popup-field-submit)
    (define-key map (kbd "C-j") #'mr-x/popup-field-newline)
    (define-key map (kbd "S-<return>") #'mr-x/popup-field-newline)
    (define-key map (kbd "TAB") #'mr-x/popup-focus-next)
    (define-key map (kbd "<tab>") #'mr-x/popup-focus-next)
    (define-key map (kbd "C-g") #'mr-x/popup-cancel)
    (define-key map (kbd "<escape>") #'mr-x/popup-field-escape)
    map)
  "Default keys of a text field.
Laid over the field with an overlay `keymap', which outranks evil.")

(defvar mr-x/popup--field-local-map (make-sparse-keymap)
  "Empty map that stands in for the mode map inside a text field.
The mode map suppresses self-insertion; this lets letters through.")

;; In normal state inside a field, q still cancels.  The field's high
;; keymap cannot bind it: in insert state q has to type a q.
(with-eval-after-load 'evil
  (evil-define-key* '(normal motion) mr-x/popup--field-local-map
    (kbd "q") #'mr-x/popup-cancel))

(cl-defun mr-x/popup-text-field (&key label placeholder on-submit keymap)
  "Insert a text input field and return the widget.

LABEL: text shown on the line above the field.
PLACEHOLDER: dimmed text shown while the field is empty.
ON-SUBMIT: (lambda (text)) called on RET.  Default: return TEXT.
KEYMAP: sparse keymap whose bindings win over the default field keys.

RET submits; C-j or S-RET adds a line."
  (when label
    (insert (propertize label 'face 'mr-x/popup-field-label) "\n"))
  (insert "\n")
  ;; An empty overlay in front of that newline.  It does not advance at
  ;; its start and does at its end, so typed text always lands inside it.
  (let* ((overlay (make-overlay (1- (point)) (1- (point)) nil nil t))
         (widget (mr-x/popup--field-create
                  :on-submit (or on-submit #'mr-x/popup-return)
                  :placeholder placeholder
                  :overlay overlay)))
    (overlay-put overlay 'keymap
                 (if keymap
                     (make-composed-keymap keymap mr-x/popup-field-map)
                   mr-x/popup-field-map))
    (overlay-put overlay 'local-map mr-x/popup--field-local-map)
    (overlay-put overlay 'before-string
                 (propertize "› " 'face 'mr-x/popup-marker))
    (overlay-put overlay 'mr-x-popup-widget widget)
    (setq mr-x/popup--widgets (append mr-x/popup--widgets (list widget)))
    widget))

;;;; Presets

(cl-defun mr-x/ask (question &key description header height on-cancel)
  "Ask QUESTION and return the typed string, or nil on cancel.

DESCRIPTION: optional context below the question.
HEADER: header-line text.
HEIGHT: window height as a fraction of the frame (default: 0.4).
ON-CANCEL: nil returns nil; \\='error signals an error."
  (mr-x/popup (:header header :height (or height 0.4) :on-cancel on-cancel)
    (mr-x/popup-text question)
    (when description
      (mr-x/popup-text description :face 'mr-x/popup-description))
    (mr-x/popup-separator)
    (mr-x/popup-text-field)))

(cl-defun mr-x/select (question items &key description header height
                                on-cancel render-fn)
  "Ask QUESTION and return the item picked from ITEMS, or nil on cancel.

DESCRIPTION, HEADER, HEIGHT, ON-CANCEL: as in `mr-x/ask'.
RENDER-FN: row renderer, passed to `mr-x/popup-selection'."
  (mr-x/popup (:header header :height (or height 0.4) :on-cancel on-cancel)
    (mr-x/popup-text question)
    (when description
      (mr-x/popup-text description :face 'mr-x/popup-description))
    (mr-x/popup-separator)
    (mr-x/popup-selection items :render-fn render-fn)))

(cl-defun mr-x/select-or-input (question items &key description header height
                                         on-cancel render-fn field-label)
  "Ask QUESTION; return the item picked from ITEMS or the string typed.
An empty text field confirms the highlighted item.

DESCRIPTION, HEADER, HEIGHT, ON-CANCEL, RENDER-FN: as in `mr-x/select'.
FIELD-LABEL: label of the text field (default: \"Or type:\")."
  (mr-x/popup (:header header :height (or height 0.4) :on-cancel on-cancel)
    (mr-x/popup-text question)
    (when description
      (mr-x/popup-text description :face 'mr-x/popup-description))
    (mr-x/popup-separator)
    (mr-x/popup-selection items :render-fn render-fn)
    (mr-x/popup-separator)
    (mr-x/popup-text-field :label (or field-label "Or type:"))))

(cl-defun mr-x/confirm (question &key description header height yes no)
  "Ask the yes-or-no QUESTION; return t or nil.  Cancelling means no.

DESCRIPTION, HEADER, HEIGHT: as in `mr-x/ask' (height default: 0.3).
YES, NO: labels of the two options (default: \"Yes\", \"No\").
The keys y and n answer directly."
  (let ((yes-label (or yes "Yes"))
        (no-label (or no "No")))
    (mr-x/popup (:header header :height (or height 0.3))
      (mr-x/popup-text question)
      (when description
        (mr-x/popup-text description :face 'mr-x/popup-description))
      (mr-x/popup-separator)
      (mr-x/popup-selection
       (list yes-label no-label)
       :render-fn (lambda (item _index _selected-p) item)
       :on-confirm (lambda (_item index) (mr-x/popup-return (= index 0)))
       :keymap (let ((map (make-sparse-keymap)))
                 (define-key map (kbd "y")
                             (lambda () (interactive) (mr-x/popup-return t)))
                 (define-key map (kbd "n")
                             (lambda () (interactive) (mr-x/popup-return nil)))
                 map)))))

;;;; Old entry point

(cl-defun mr-x/popup-prompt (question &optional description options
                                      &key header)
  "Ask QUESTION with the pre-v3 calling convention.
With OPTIONS this is `mr-x/select-or-input'; without, `mr-x/ask'.
DESCRIPTION and HEADER are passed along; the header defaults to
QUESTION, as it always did."
  (if options
      (mr-x/select-or-input question options
                            :description description
                            :header (or header question)
                            :height 0.6
                            :field-label "Or type a response:")
    (mr-x/ask question
              :description description
              :header (or header question)
              :height 0.6)))

(make-obsolete 'mr-x/popup-prompt
               "use `mr-x/ask', `mr-x/select' or `mr-x/select-or-input'."
               "2026-12-01")

(provide 'mr-x-popup)

;;; mr-x-popup.el ends here
