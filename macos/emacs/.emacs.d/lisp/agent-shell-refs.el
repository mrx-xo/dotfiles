;;; agent-shell-refs.el --- Reference/quote context attachments for agent-shell -*- lexical-binding: t -*-

;;; Commentary:
;; Select text from Claude's response (or anywhere in the agent-shell buffer),
;; hit a keybinding to "attach" it as context.  Attached refs are silently
;; prepended to your next prompt on send, then cleared.
;;
;; Three visual feedback channels:
;;   1. Modeline segment — 📎N when refs are queued
;;   2. Pulse — region flashes on capture
;;   3. Input preview — truncated snippets bar above the input line
;;      (overlay before-string; clear with the ref commands, not backspace)
;;
;; Keybindings (configured externally):
;;   - Capture:  visual-mode binding → agent-shell-refs-capture
;;   - Preview:  agent-shell-refs-preview (show all in popup)
;;   - Clear:    agent-shell-refs-clear
;;   - Remove:   agent-shell-refs-remove (pick one to drop)

;;; Code:

(require 'cl-lib)
(require 'pulse)

;;; --- Data ---

(defvar-local agent-shell-refs--list nil
  "List of references attached to this agent-shell buffer.
Each entry is a plist (:type TYPE :text TEXT :source SOURCE :line LINE).
An optional :preview-label replaces the snippet on the pending chip.
Legacy entries may be bare strings; treat those as :type `quote'.
Always go through the `agent-shell-refs--ref-*' accessors.")

;;; --- Types ---
;; One registry drives every visual channel (modeline, headerline,
;; capture message).  Adding a ref type = one entry here plus, if it
;; needs to be auto-detected, a clause in `agent-shell-refs--detect-type'.

(defvar agent-shell-refs-types
  '((quote  . (:label "quote"  :nerd-fn nerd-icons-mdicon
               :nerd-name "nf-md-comment_quote" :fallback "❝"))
    (code   . (:label "code"   :nerd-fn nerd-icons-mdicon
               :nerd-name "nf-md-code_braces" :fallback "{}"))
    (file   . (:label "file"   :nerd-fn nerd-icons-mdicon
               :nerd-name "nf-md-file_outline" :fallback "▯"))
    (output . (:label "output" :nerd-fn nerd-icons-mdicon
               :nerd-name "nf-md-console_line" :fallback ">_"))
    (image  . (:label "image"  :nerd-fn nerd-icons-mdicon
               :nerd-name "nf-md-image_outline" :fallback "▣"))
    (text   . (:label "text"   :nerd-fn nerd-icons-mdicon
               :nerd-name "nf-md-text" :fallback "≡")))
  "Alist of ref TYPE symbol → display spec.
Order matters: the modeline count groups render in this order.")

(defvar agent-shell-refs-output-modes
  '(vterm-mode eat-mode term-mode eshell-mode comint-mode compilation-mode)
  "Major modes whose buffers hold command output.
A capture from a buffer derived from one of these is an `output' ref.")

(defun agent-shell-refs--ref-type (ref)
  "Type symbol of REF (legacy string refs count as `quote')."
  (if (stringp ref) 'quote (or (plist-get ref :type) 'quote)))

(defun agent-shell-refs--ref-text (ref)
  "Captured text of REF."
  (if (stringp ref) ref (plist-get ref :text)))

(defun agent-shell-refs--ref-source (ref)
  "Where REF came from: a file path or buffer name, or nil for legacy refs."
  (and (listp ref) (plist-get ref :source)))

(defun agent-shell-refs--type-icon (type &rest icon-args)
  "Icon string for TYPE from `agent-shell-refs-types'.
ICON-ARGS (e.g. :face, :height) go to the nerd-icons function.
Falls back to the type's plain-text glyph without nerd-icons, and to
the `quote' spec for unknown types."
  (let ((spec (or (alist-get type agent-shell-refs-types)
                  (alist-get 'quote agent-shell-refs-types))))
    (if (and (require 'nerd-icons nil t)
             (fboundp (plist-get spec :nerd-fn)))
        (apply (plist-get spec :nerd-fn) (plist-get spec :nerd-name) icon-args)
      (plist-get spec :fallback))))

(defun agent-shell-refs--detect-type ()
  "Classify a capture happening in the current buffer."
  (cond
   ((derived-mode-p 'agent-shell-mode) 'quote)
   ((derived-mode-p 'image-mode) 'image)
   ((apply #'derived-mode-p agent-shell-refs-output-modes) 'output)
   ((derived-mode-p 'prog-mode) 'code)
   ((buffer-file-name) 'file)
   (t 'text)))

(defun agent-shell-refs--buffer-lang ()
  "Fence language tag for the current buffer, from its major mode."
  (replace-regexp-in-string "\\(?:-ts\\)?-mode\\'" ""
                            (symbol-name major-mode)))

;;; --- Faces ---

(defface agent-shell-refs-modeline-face
  '((t :inherit font-lock-constant-face))
  "Face for the refs modeline indicator."
  :group 'agent-shell)

(defface agent-shell-refs-headerline-face
  '((t :inherit header-line :slant italic))
  "Face for ref snippets in the headerline."
  :group 'agent-shell)

(defface agent-shell-refs-headerline-clip-face
  '((t :inherit font-lock-comment-face))
  "Face for the 📎 icon in the headerline."
  :group 'agent-shell)

(defface agent-shell-refs-headerline-separator-face
  '((t :inherit font-lock-comment-face))
  "Face for the │ separator between snippets."
  :group 'agent-shell)

(defface agent-shell-refs-headerline-more-face
  '((t :inherit font-lock-comment-face :slant italic))
  "Face for the +N more indicator."
  :group 'agent-shell)

;;; --- Capture ---

(defvar agent-shell-refs-capture-target-functions nil
  "Abnormal hook run by the capture commands before they queue a ref.
Each function takes one argument, GO, non-nil when the command goes on
to write about the ref (the \"and go\" commands).  A function that has
taken the selection itself, somewhere other than an agent-shell
conversation, returns non-nil and the command stops there; the hook
runs until one does.")

(defun agent-shell-refs--target-taken-p (go)
  "Non-nil when a function of `agent-shell-refs-capture-target-functions' took it.
GO is passed on: non-nil for the commands that go on to write."
  (run-hook-with-args-until-success 'agent-shell-refs-capture-target-functions go))

(defun agent-shell-refs--selection ()
  "Bounds of the text to capture as (BEG . END), or nil.
The active region, or evil's visual selection: that one is still a
selection when `transient-mark-mode' has been left buffer-locally nil,
which makes `use-region-p' deny a highlighted `V' line."
  (cond
   ((use-region-p) (cons (region-beginning) (region-end)))
   ((and (bound-and-true-p evil-local-mode)
         (fboundp 'evil-visual-state-p)
         (evil-visual-state-p)
         (markerp evil-visual-beginning)
         (markerp evil-visual-end)
         (< evil-visual-beginning evil-visual-end))
    (cons (marker-position evil-visual-beginning)
          (marker-position evil-visual-end)))))

(defun agent-shell-refs-capture (&optional shell-buf sel)
  "Capture the current region as a typed reference and pulse it.
In an `image-mode' buffer no region is needed — the image's file path
becomes the ref.

The ref is queued on SHELL-BUF, or on the conversation
`agent-shell-refs--find-shell-buffer' resolves when SHELL-BUF is nil.
SEL is a (BEG . END) selection taken earlier, for callers that put a
picker between the selection and the capture and so cannot count on
the region still being active."
  (interactive)
  ;; Explicit targets (SHELL-BUF or SEL) come from a caller that already
  ;; chose; only an open-ended capture asks the hook first.
  (unless (and (not shell-buf) (not sel)
               (agent-shell-refs--target-taken-p nil))
    (agent-shell-refs--capture shell-buf sel)))

(defun agent-shell-refs--capture (shell-buf sel)
  "Queue the SEL selection of the current buffer as a ref on SHELL-BUF.
Either may be nil; see `agent-shell-refs-capture'."
  (let* ((type (agent-shell-refs--detect-type))
         (image-p (eq type 'image))
         (sel (or sel (agent-shell-refs--selection))))
    (unless (or image-p sel)
      (user-error "No region selected"))
    (let* ((text (if image-p
                     (or (buffer-file-name)
                         (user-error "Image buffer has no file"))
                   (buffer-substring-no-properties (car sel) (cdr sel))))
           (ref (list :type type
                      :text text
                      :source (if (buffer-file-name)
                                  (abbreviate-file-name (buffer-file-name))
                                (buffer-name))
                      :lang (when (eq type 'code)
                              (agent-shell-refs--buffer-lang))
                      :line (unless image-p
                              (line-number-at-pos (car sel)))))
           (shell-buf (or shell-buf (agent-shell-refs--find-shell-buffer))))
      (unless shell-buf
        (user-error "No agent-shell buffer found"))
      (with-current-buffer shell-buf
        (push ref agent-shell-refs--list))
      ;; Pulse feedback + drop the region (images have neither)
      (unless image-p
        (pulse-momentary-highlight-region (car sel) (cdr sel) 'highlight)
        (deactivate-mark)
        (when (and (fboundp 'evil-visual-state-p) (evil-visual-state-p))
          (evil-exit-visual-state)))
      ;; Message carries the type's icon so you see what got classified
      (let ((count (with-current-buffer shell-buf
                     (length agent-shell-refs--list))))
        (message "%s Referenced (%d attached)"
                 (agent-shell-refs--type-icon type) count))
      ;; Update modeline + input preview
      (with-current-buffer shell-buf
        (agent-shell-refs--update-input-preview)
        (force-mode-line-update)))))

;;; --- Clear / Remove ---

(defun agent-shell-refs--input-start ()
  "Position right after the last prompt, where the live input begins, or nil."
  (save-excursion
    (goto-char (point-max))
    (when (re-search-backward comint-prompt-regexp nil t)
      (match-end 0))))

(defun agent-shell-refs--strip-input-markers (&optional n)
  "Delete `[ref N]' reply markers from the live input, keeping typed text.
With N, delete only markers for ref N; otherwise delete them all.
Only the text after the last prompt is touched; sent turns keep theirs.
Marker lines go whole, inline markers take their leading space, and the
blank lines `agent-shell-refs-insert-marker' laid out around them
collapse, so the reply reads as if it was typed without refs."
  (when-let* ((beg (agent-shell-refs--input-start)))
    (let ((num (if n (number-to-string n) "[0-9]+")))
      (save-excursion
        (save-restriction
          (narrow-to-region beg (point-max))
          (goto-char (point-min))
          (when (re-search-forward (format "\\[ref %s\\]" num) nil t)
            (pcase-dolist (`(,re . ,rep)
                           `((,(format "^[ \t]*\\[ref %s\\]:?[ \t]*\n?" num) . "")
                             (,(format "[ \t]*\\[ref %s\\]:?" num) . "")
                             ("\n\\{3,\\}" . "\n\n")
                             ;; edges only when no marker layout survives
                             ,@(unless n
                                 '(("\\`[ \t\n]+" . "")
                                   ("\n+\\'" . "")))))
              (goto-char (point-min))
              (while (re-search-forward re nil t)
                (replace-match rep t t)))))))))

(defun agent-shell-refs--renumber-input-markers (n)
  "Shift live-input markers above ref N down by one, after N was removed."
  (when-let* ((beg (agent-shell-refs--input-start)))
    (save-excursion
      (goto-char beg)
      (while (re-search-forward "\\[ref \\([0-9]+\\)\\]" nil t)
        (let ((m (string-to-number (match-string 1))))
          (when (> m n)
            (replace-match (number-to-string (1- m)) t t nil 1)))))))

(defun agent-shell-refs-clear ()
  "Clear all attached references and their `[ref N]' markers in the input."
  (interactive)
  (let ((buf (agent-shell-refs--find-shell-buffer)))
    (when buf
      (with-current-buffer buf
        (setq agent-shell-refs--list nil)
        (agent-shell-refs--strip-input-markers)
        (agent-shell-refs--update-input-preview)
        (force-mode-line-update))
      (message "%s Refs cleared" (agent-shell-refs--pill-icon)))))

(defun agent-shell-refs-remove ()
  "Pick a reference to remove."
  (interactive)
  (let ((buf (agent-shell-refs--find-shell-buffer)))
    (unless buf (user-error "No agent-shell buffer"))
    (with-current-buffer buf
      (unless agent-shell-refs--list
        (user-error "No refs attached"))
      ;; Number in queue order, like the chips and `[ref N]' markers
      (let* ((candidates (cl-loop for ref in (reverse agent-shell-refs--list)
                                  for i from 1
                                  collect (cons (format "%d: %s %s" i
                                                        (agent-shell-refs--type-icon
                                                         (agent-shell-refs--ref-type ref))
                                                        (agent-shell-refs--truncate
                                                         (agent-shell-refs--ref-text ref) 60))
                                                ref)))
             (choice (completing-read "Remove ref: " candidates nil t))
             (ref (cdr (assoc choice candidates)))
             (n (1+ (cl-position ref candidates :key #'cdr :test #'eq))))
        (setq agent-shell-refs--list (delq ref agent-shell-refs--list))
        (agent-shell-refs--strip-input-markers n)
        (agent-shell-refs--renumber-input-markers n)
        (agent-shell-refs--update-input-preview)
        (force-mode-line-update)
        (message "%s Removed (%d remaining)" (agent-shell-refs--pill-icon)
                 (length agent-shell-refs--list))))))

;;; --- Preview ---

(defun agent-shell-refs-preview ()
  "Show all attached refs in a temporary buffer."
  (interactive)
  (let ((buf (agent-shell-refs--find-shell-buffer)))
    (unless buf (user-error "No agent-shell buffer"))
    (let ((refs (buffer-local-value 'agent-shell-refs--list buf)))
      (if (null refs)
          (message "%s No refs attached" (agent-shell-refs--pill-icon))
        (with-current-buffer (get-buffer-create "*agent-shell-refs*")
          (let ((inhibit-read-only t))
            (erase-buffer)
            (cl-loop for ref in (reverse refs)
                     for i from 1
                     do (insert (format "── Ref %d [%s]%s ──\n%s\n\n" i
                                        (or (plist-get
                                             (alist-get (agent-shell-refs--ref-type ref)
                                                        agent-shell-refs-types)
                                             :label)
                                            "quote")
                                        (if-let* ((src (agent-shell-refs--ref-source ref)))
                                            (format " %s" src)
                                          "")
                                        (agent-shell-refs--ref-text ref))))
            (goto-char (point-min))
            (special-mode))
          (display-buffer (current-buffer)
                          '((display-buffer-below-selected)
                            (window-height . 0.3))))))))

;;; --- Modeline ---

(defvar agent-shell-refs-modeline-icon-height 0.9
  "Height of the modeline type icons, relative to the mode-line text.
Matches `syzygy-park-modeline-icon-height' so neighbouring indicators
line up.  The icons keep their nerd-icons font; replacing the whole
segment's face would drop it and fall back to the tiny patched glyph.")

(defun agent-shell-refs--modeline-indicator ()
  "Return modeline string with per-type ref counts, or empty if none.
One icon+count group per type present, in `agent-shell-refs-types'
order: quotes, then code, files, output, images, text."
  (if (and (derived-mode-p 'agent-shell-mode)
           agent-shell-refs--list)
      (propertize (concat " "
                          (string-join
                           (cl-loop for (type . _) in agent-shell-refs-types
                                    for n = (cl-count type agent-shell-refs--list
                                                      :key #'agent-shell-refs--ref-type)
                                    when (> n 0)
                                    collect (concat
                                             (agent-shell-refs--type-icon
                                              type :face 'agent-shell-refs-modeline-face
                                              :height agent-shell-refs-modeline-icon-height)
                                             (propertize (format " %d" n)
                                                         'face 'agent-shell-refs-modeline-face)))
                           " "))
                  'help-echo (format "%d reference(s) attached — click to preview"
                                     (length agent-shell-refs--list))
                  'mouse-face 'mode-line-highlight
                  'local-map (let ((map (make-sparse-keymap)))
                               (define-key map [mode-line mouse-1]
                                           #'agent-shell-refs-preview)
                               map))
    ""))

(defvar agent-shell-refs--modeline-construct
  '(:eval (agent-shell-refs--modeline-indicator))
  "Mode-line construct for refs indicator.")

(put 'agent-shell-refs--modeline-construct 'risky-local-variable t)

;;; --- Input preview ---
;; A display-only bar above the current input line showing which refs are
;; queued, BEFORE you send.  It lives in a `before-string' above the
;; prompt and never changes the text shell-maker sends.  One ref is laid
;; out exactly like many: bar above, hued `[ref N]' markers below.
;; (The header-line is unavailable: agent-shell owns it for its config bar.)

(defvar-local agent-shell-refs--preview-overlay nil
  "Overlay rendering the queued-refs bar above the input line.")

(defun agent-shell-refs--truncate (text max-len)
  "Truncate TEXT to MAX-LEN chars, collapsing whitespace, adding … if needed."
  (let ((clean (replace-regexp-in-string "[\n\r\t ]+" " " (string-trim text))))
    (if (<= (length clean) max-len)
        clean
      (concat (substring clean 0 (- max-len 1)) "…"))))

(defun agent-shell-refs--preview-bar-string ()
  "Build the queued-refs pill bar shown above the input line.
Chips reuse the sent-block pill styling (see `agent-shell-refs--pill'),
so a queued ref reads the same before and after it's sent."
  (when agent-shell-refs--list
    (let* ((refs (reverse agent-shell-refs--list))
           (total (length refs))
           (max-shown 3)
           (shown (seq-take refs max-shown))
           (remaining (- total max-shown))
           (chips (cl-loop for ref in shown
                           for i from 1
                           collect (agent-shell-refs--preview-chip ref i)))
           (bar (string-join chips " ")))
      (if (> remaining 0)
          (concat bar "  "
                  (propertize (format "+%d more" remaining)
                              'face 'agent-shell-refs-headerline-more-face))
        bar))))

(defun agent-shell-refs--input-line-start ()
  "Position at the start of the current input's prompt line, or nil.
Uses the same last-prompt search the submit advice relies on, so the
preview sits on whatever line you're about to type into."
  (save-excursion
    (goto-char (point-max))
    (when (re-search-backward comint-prompt-regexp nil t)
      (line-beginning-position))))

(defun agent-shell-refs--update-input-preview ()
  "Refresh the queued-refs preview overlay at the current input."
  (when (overlayp agent-shell-refs--preview-overlay)
    (delete-overlay agent-shell-refs--preview-overlay)
    (setq agent-shell-refs--preview-overlay nil))
  ;; One ref gets the same treatment as many: the chip bar above the
  ;; prompt and a hued `[ref 1]' marker below it.  The hue, not the
  ;; count, is what ties a marker to its chip.
  (let ((line-start (and agent-shell-refs--list
                         (agent-shell-refs--input-line-start))))
    (when line-start
      (let ((ov (make-overlay line-start line-start)))
        (overlay-put ov 'before-string
                     (concat (agent-shell-refs--preview-bar-string) "\n"))
        (overlay-put ov 'agent-shell-refs-preview t)
        (setq agent-shell-refs--preview-overlay ov)))))

;;; --- Submit hook ---

(defun agent-shell-refs--quote-block (text)
  "TEXT as a markdown-quoted block."
  (format "> %s" (replace-regexp-in-string "\n" "\n> " text)))

(defun agent-shell-refs--fence-block (text &optional lang)
  "TEXT as a fenced block tagged LANG.
The fence is one backtick longer than the longest run inside TEXT, so
captured markdown cannot close it early."
  (let ((longest 2) (pos 0))
    (while (string-match "`+" text pos)
      (setq longest (max longest (- (match-end 0) (match-beginning 0)))
            pos (match-end 0)))
    (let ((fence (make-string (1+ longest) ?`)))
      (concat fence (or lang "") "\n"
              (replace-regexp-in-string "\n+\\'" "" text)
              "\n" fence))))

(defun agent-shell-refs--format-one (ref index)
  "Format a single REF, numbered INDEX, for the send block.
The \"Ref N\" header is what `[ref N]' markers in the typed message
refer back to, so the numbering here must match the queue order shown
in the preview chips."
  (let* ((text (agent-shell-refs--ref-text ref))
         (source (agent-shell-refs--ref-source ref))
         (where (concat source
                        (if-let* ((line (and (listp ref) (plist-get ref :line))))
                            (format ":%d" line)
                          ""))))
    (pcase (agent-shell-refs--ref-type ref)
      ;; Code and output go in a fence: quote-prefixing every line makes
      ;; them harder to read and to copy from.
      ('code (concat (format "Ref %d — code from %s:\n" index where)
                     (agent-shell-refs--fence-block
                      text (plist-get ref :lang))))
      ('output (concat (format "Ref %d — output from %s:\n" index source)
                       (agent-shell-refs--fence-block text)))
      ('text (concat (format "Ref %d — text from %s:\n" index source)
                     (agent-shell-refs--quote-block text)))
      ('image (format "Ref %d — attached image: %s"
                      index (expand-file-name text)))
      ('file (concat (format "Ref %d — from %s%s:\n" index source
                             (if-let* ((line (plist-get ref :line)))
                                 (format ":%d" line)
                               ""))
                     (agent-shell-refs--quote-block text)))
      ;; quote / unknown: plain quoted block, as before
      (_ (concat (format "Ref %d:\n" index)
                 (agent-shell-refs--quote-block text))))))

(defun agent-shell-refs--format-for-send (refs)
  "Format REFS list into a context block string."
  (concat "<referenced-context>\n"
          (string-join
           (cl-loop for ref in (reverse refs)
                    for i from 1
                    collect (agent-shell-refs--format-one ref i))
           "\n\n")
          "\n</referenced-context>\n\n"))

;;; --- Reply markers ---
;; `[ref N]' typed (or inserted via `agent-shell-refs-insert-marker') in
;; the prompt pairs a piece of the message with queued Ref N.  The marker
;; is literal buffer text — the model must see it — styled by font-lock
;; below so it reads as a chip, not markup.

(defun agent-shell-refs-insert-marker (n &optional shell-buf)
  "Jump to the shell prompt and insert a reply marker for ref N.
The prompt is SHELL-BUF's, or that of the conversation
`agent-shell-refs--find-shell-buffer' resolves when SHELL-BUF is nil."
  (interactive "NReply to ref: ")
  (let ((buf (or shell-buf (agent-shell-refs--find-shell-buffer))))
    (unless buf (user-error "No agent-shell buffer"))
    (let ((count (length (buffer-local-value 'agent-shell-refs--list buf))))
      (when (zerop count)
        (user-error "No refs queued — capture one first"))
      (when (or (< n 1) (> n count))
        (user-error "No ref %d (only %d queued)" n count)))
    (if-let* ((win (get-buffer-window buf t)))
        (progn
          (select-frame-set-input-focus (window-frame win))
          (select-window win))
      (pop-to-buffer buf))
    (goto-char (point-max))
    ;; Layout, whether or not the prompt already has text:
    ;;   <prompt or typed text>
    ;;   [ref N]:
    ;;   <blank>
    ;;   <reply starts here>
    (insert (format "\n[ref %d]:\n\n" n))
    (agent-shell-refs--update-input-preview)))

(defface agent-shell-refs-marker-face
  '((t :inherit agent-shell-refs-pill-face))
  "Face for `[ref N]' reply markers typed at the prompt.
The chip shape comes from the pill face; the colour comes from the
ref's hue (see `agent-shell-refs--hue'), applied on the display string."
  :group 'agent-shell)

(defvar agent-shell-refs-marker-icon-height 0.85
  "Height of the marker icon relative to the chip text.
The outline bubble is a heavy glyph; slightly smaller reads as the
lighter twin of the filled bubble in the chips above the prompt.")

(defun agent-shell-refs--marker-icon (hue)
  "The reply-marker icon in HUE: the outline twin of the chip bubble."
  (if (and (require 'nerd-icons nil t) (fboundp 'nerd-icons-mdicon))
      (nerd-icons-mdicon "nf-md-comment_quote_outline"
                         :face (list :foreground hue)
                         :height agent-shell-refs-marker-icon-height)
    (propertize "❞" 'face (list :foreground hue))))

(defun agent-shell-refs--marker-display (n)
  "Display string for marker N: an outline bubble in ref N's hue, no digit.
The colour is what ties the marker to its chip above the prompt, so the
number is redundant on screen.  It stays in the literal `[ref N]' text."
  (let* ((hue (agent-shell-refs--hue n))
         (s (concat " " (agent-shell-refs--marker-icon hue) " ")))
    (add-face-text-property 0 (length s) (list :foreground hue) t s)
    s))

(defun agent-shell-refs--marker-facespec ()
  "Font-lock facespec for the `[ref N]' match just made.
Tags the text with `agent-shell-refs-marker' so our unfontifier can
strip the `display' prop again -- `display' is deliberately NOT in
`font-lock-extra-managed-props' because agent-shell stores inline
screenshots as `display' text props and font-lock would wipe them."
  (let ((n (string-to-number (match-string-no-properties 1))))
    (list 'face 'agent-shell-refs-marker-face
          'display (agent-shell-refs--marker-display n)
          'agent-shell-refs-marker t)))

(defvar agent-shell-refs--marker-keywords
  '(("\\[ref \\([0-9]+\\)\\]" 0 (agent-shell-refs--marker-facespec) t))
  "Font-lock spec rendering `[ref N]' markers as `<type icon> N' chips.
The literal `[ref N]' text stays in the buffer -- the model reads it --
only its display changes.  Override flag is t so the marker face beats
the bold green `comint-highlight-input' once the marker is sent text.")

(defun agent-shell-refs--unfontify-region (beg end)
  "Default unfontify plus removal of our marker `display' props only."
  (font-lock-default-unfontify-region beg end)
  (let ((pos beg))
    (while (< pos end)
      (let ((next (next-single-property-change pos 'agent-shell-refs-marker nil end)))
        (when (get-text-property pos 'agent-shell-refs-marker)
          (remove-list-of-text-properties
           pos next '(display agent-shell-refs-marker)))
        (setq pos next)))))

(defun agent-shell-refs--setup-buffer ()
  "Per-buffer wiring for marker chips; runs from `agent-shell-mode-hook'."
  (setq-local font-lock-unfontify-region-function
              #'agent-shell-refs--unfontify-region))

;;; --- Sent-block pills ---
;; After a send, the echoed <referenced-context> block is folded into one
;; clickable pill per ref (icon + snippet).  TAB/RET/mouse-1 on a pill
;; unfolds just that ref, dimmed, without touching what was sent.

(defvar agent-shell-refs-pill-snippet-length 22
  "Max chars of a ref shown in its sent pill.")

(defface agent-shell-refs-pill-face
  '((t :foreground "#fabd2f" :background "#1d2021" :weight bold
       :box (:line-width -1 :color "#3c3836")))
  "Face for the folded-ref pills shown in place of the sent block.
Bold on purpose: thin yellow strokes on a dark chip read washed-out.
Chip bg is one step above the ~#101112 the main config uses for
agent-shell buffers — gruvbox's #3c3836 there reads as a light slab."
  :group 'agent-shell)

(defface agent-shell-refs-pill-hover-face
  '((t))
  "Mouse-hover face for sent-ref pills — intentionally empty.
The pill string still carries it as `mouse-face' so it shadows the
`highlight' mouse-face comint stamps on sent input; with focus-follows-
mouse the pointer often rests on the buffer and a visible hover face
made pills look permanently washed out."
  :group 'agent-shell)

(defface agent-shell-refs-sent-block-face
  '((t :foreground "#7c6f64" :slant italic :weight normal))
  "Face for an unfolded ref inside the sent context block.
Fully specified so it overrides the bold green `comint-highlight-input'
the input text carries underneath."
  :group 'agent-shell)

(defvar agent-shell-refs-hues
  '("#fabd2f" "#8ec07c" "#d3869b" "#83a598")
  "Foreground hues for refs, in capture order, cycling past the end.
Ref N wears hue N on its queued chip, its folded sent pill, and its
`[ref N]' reply marker, so the colour alone links a reply to its ref.
Gruvbox yellow, aqua, purple, blue: four the eye keeps apart on the
dark chip background; the fifth ref wraps back to yellow.")

(defun agent-shell-refs--hue (n)
  "Hue for ref N (1-based), cycling through `agent-shell-refs-hues'."
  (nth (mod (1- n) (length agent-shell-refs-hues)) agent-shell-refs-hues))

(defun agent-shell-refs--pill-icon (&optional hue)
  "Speech-bubble icon for pills in HUE; plain fallback without nerd-icons."
  (let ((face (and hue (list :foreground hue))))
    (if (require 'nerd-icons nil t)
        (nerd-icons-mdicon "nf-md-comment_quote" :face face)
      (if face (propertize "❝" 'face face) "❝"))))

(defun agent-shell-refs--chip-icon (type &optional hue)
  "TYPE's icon for a chip or pill, coloured HUE.
The icon says what kind of ref it is; the hue says which number."
  (let ((face (and hue (list :foreground hue))))
    (if (require 'nerd-icons nil t)
        (agent-shell-refs--type-icon type :face face)
      (let ((s (copy-sequence (agent-shell-refs--type-icon type))))
        (if face (propertize s 'face face) s)))))

(defun agent-shell-refs--sent-type (chunk)
  "Ref type of CHUNK, one ref's text in a sent block, from its header."
  (cond
   ((string-match-p "\\`Ref [0-9]+ — attached image: " chunk) 'image)
   ((string-match-p "\\`Ref [0-9]+ — code from " chunk) 'code)
   ((string-match-p "\\`Ref [0-9]+ — output from " chunk) 'output)
   ((string-match-p "\\`Ref [0-9]+ — text from " chunk) 'text)
   ((string-match-p "\\`Ref [0-9]+ — from " chunk) 'file)
   (t 'quote)))

(defun agent-shell-refs--hue-string (s hue)
  "Colour pill string S with HUE ahead of the pill face, return S."
  (when hue
    (add-face-text-property 0 (length s) (list :foreground hue) nil s))
  s)

(defun agent-shell-refs--mirror-face-props (s)
  "Copy each `face' span of string S onto `font-lock-face', return S.
The sent-input region carries both properties, so pills must too or
font-lock-driven redisplay would drop their styling."
  (let ((pos 0))
    (while (< pos (length s))
      (let ((next (or (next-single-property-change pos 'face s) (length s))))
        (put-text-property pos next 'font-lock-face
                           (get-text-property pos 'face s) s)
        (setq pos next))))
  s)

(defun agent-shell-refs--pill (ref ov &optional type)
  "Pill string for REF toggling the visibility of overlay OV.
TYPE picks the icon and defaults to `quote'.
Lives in an overlay `before-string', so only mouse-1 can reach it."
  (let* ((map (make-sparse-keymap))
         (cmd (lambda ()
                (interactive)
                (overlay-put ov 'invisible
                             (if (overlay-get ov 'invisible)
                                 nil
                               'agent-shell-refs))
                (force-window-update (overlay-buffer ov)))))
    (define-key map [mouse-1] cmd)
    ;; "N · text" is the numbered send header; N picks the hue so the
    ;; sent pill matches the queued chip and the reply marker
    (let* ((hue (and (string-match "\\`\\([0-9]+\\) · " ref)
                     (agent-shell-refs--hue
                      (string-to-number (match-string 1 ref)))))
           (s (concat " " (agent-shell-refs--chip-icon (or type 'quote) hue) " "
                      (agent-shell-refs--truncate
                       ref agent-shell-refs-pill-snippet-length)
                      " ▸ ")))
      (agent-shell-refs--hue-string s hue)
      ;; append: icon keeps its nerd-font family, pill colors fill the rest
      (add-face-text-property 0 (length s) 'agent-shell-refs-pill-face t s)
      (agent-shell-refs--mirror-face-props s)
      (propertize s
                  'keymap map
                  'mouse-face 'agent-shell-refs-pill-hover-face
                  'help-echo "click: toggle referenced context"
                  'agent-shell-refs-pill t))))

(defun agent-shell-refs-chip (type label index)
  "Render a TYPE icon and LABEL in the color of attachment INDEX.
Callers with a source location can keep the line range intact."
  (let* ((hue (agent-shell-refs--hue index))
         (s (concat " " (agent-shell-refs--chip-icon type hue)
                    (format " %d · " index) label " ▸ ")))
    (agent-shell-refs--hue-string s hue)
    (add-face-text-property 0 (length s) 'agent-shell-refs-pill-face t s)
    s))

(defun agent-shell-refs--preview-chip (ref index)
  "A sent-style pill chip for the queued REF plist, numbered INDEX.
Mirrors `agent-shell-refs--pill' visually so a ref looks identical
before and after send; carries no keymap since there's nothing to
toggle until it's been sent.  INDEX is the number `[ref N]' markers
and `agent-shell-refs-insert-marker' address."
  (agent-shell-refs-chip (agent-shell-refs--ref-type ref)
                         (or (and (listp ref) (plist-get ref :preview-label))
                             (agent-shell-refs--truncate (agent-shell-refs--ref-text ref)
                                                         agent-shell-refs-pill-snippet-length))
                         index))

(defconst agent-shell-refs--reply-quote-regexp
  "^\\(Ref \\([1-9][0-9]*\\):\n\\(\\(?:> [^\n]*\n\\)+\\)\\)\\(\\[ref \\2\\]\\):"
  "A self-contained quote and its matching reply marker in a plain prompt.")

(defun agent-shell-refs-style-replies (text)
  "Fold quoted replies in TEXT, leaving the actual question intact.
Quick Ask and review chat save plain questions and redraw from them.
Recognize only a complete quote followed by its own reply marker."
  (save-match-data
    (let ((pos 0) (out text))
      (while (string-match agent-shell-refs--reply-quote-regexp text pos)
        (when (eq out text) (setq out (copy-sequence text)))
        (let* ((n (string-to-number (match-string 2 text)))
               (quote (save-match-data
                        (replace-regexp-in-string "^> " "" (match-string 3 text))))
               (chip (save-match-data (agent-shell-refs--preview-chip quote n)))
               (marker (save-match-data (agent-shell-refs--marker-display n))))
          (add-text-properties (match-beginning 1) (1- (match-end 1))
                               (list 'display chip 'help-echo quote 'rear-nonsticky t) out)
          (add-text-properties (match-beginning 4) (match-end 4)
                               (list 'display marker 'rear-nonsticky t) out)
          (setq pos (match-end 0))))
      out)))

(defun agent-shell-refs-insert-quote (text start count)
  "Insert TEXT as a quoted reply at point in a draft starting at START.
Continue numbering after COUNT source attachments and any earlier quotes."
  (let ((n count))
    (save-excursion
      (save-match-data
        (while (re-search-backward agent-shell-refs--reply-quote-regexp start t)
          (setq n (max n (string-to-number (match-string 2)))))))
    (cl-incf n)
    (insert (if (or (= start (point)) (bolp)) "" "\n")
            (agent-shell-refs-style-replies
             (concat (agent-shell-refs--format-one text n) (format "\n[ref %d]:\n\n" n))))))

(defun agent-shell-refs--pillify-block-at (tag-beg)
  "Overlay-fold the raw refs block whose opening tag starts at TAG-BEG.
Everything is derived by parsing the block text, so this works no matter
who wrote or rewrote the region.  Idempotent: wipes our overlays in the
block first, then rebuilds.  Returns non-nil on success.

Overlays only — no buffer text and no text properties.  shell-maker
re-reads raw buffer text for history and failed-command echoes, so
inserted pill text would leak into future prompts, and font-lock owns
the `face' property on input regions."
  (save-excursion
    (goto-char tag-beg)
    (when (looking-at "<referenced-context>\n")
      (let* ((body-beg (match-end 0))
             (block-end (and (re-search-forward "^</referenced-context>\n?\n?" nil t)
                             (match-end 0)))
             (body-end (and block-end (match-beginning 0))))
        (when block-end
          (dolist (ov (overlays-in tag-beg block-end))
            (when (overlay-get ov 'agent-shell-refs-ov)
              (delete-overlay ov)))
          ;; spec t already hides any non-nil `invisible'; only extend a list
          (when (listp buffer-invisibility-spec)
            (add-to-invisibility-spec 'agent-shell-refs))
          (cl-flet ((hide (b e)
                      (let ((ov (make-overlay b e nil t nil)))
                        (overlay-put ov 'agent-shell-refs-ov t)
                        (overlay-put ov 'invisible 'agent-shell-refs)
                        (overlay-put ov 'evaporate t)
                        ov)))
            ;; the tag line is replaced (`display'), not made invisible:
            ;; Emacs won't render a before-string that starts a fully
            ;; invisible run, so a hidden-tag-with-pill shows nothing
            (let ((tag-ov (let ((ov (make-overlay tag-beg body-beg nil t nil)))
                            (overlay-put ov 'agent-shell-refs-ov t)
                            (overlay-put ov 'evaporate t)
                            ov))
                  (pos body-beg)
                  (pills nil)
                  ;; Numbered blocks split at the next "Ref N" header,
                  ;; so a blank line inside fenced code stays in its
                  ;; ref.  Legacy unnumbered blocks split at any blank.
                  (boundary (if (save-excursion
                                  (goto-char body-beg)
                                  (looking-at-p "Ref [0-9]+\\(?: — \\|:\\)"))
                                "\n\n\\(?:Ref [0-9]+\\(?: — \\|:\\)\\)"
                              "\n\n")))
              (while (< pos body-end)
                (let* ((chunk-end (or (save-excursion
                                        (goto-char pos)
                                        (when (re-search-forward boundary body-end t)
                                          (match-beginning 0)))
                                      ;; last chunk runs to the newline
                                      ;; before the closing tag
                                      (1- body-end)))
                       ;; +1 grabs the trailing newline so an unfolded
                       ;; ref ends its own line
                       (rend (min (1+ chunk-end) block-end))
                       (ov (hide pos rend))
                       ;; "Ref 1:" / "Ref 1 — " send headers become a
                       ;; "1 · " prefix in the pill, matching the queued
                       ;; chips; legacy unnumbered blocks pass through
                       (chunk (buffer-substring-no-properties pos chunk-end))
                       (ref (replace-regexp-in-string
                             "\\`Ref \\([0-9]+\\)\\(?: — \\|:[ \n]*\\)" "\\1 · "
                             ;; quote prefixes and fence lines are send
                             ;; markup, not part of the snippet
                             ;; the type icon already says where a ref
                             ;; came from, so its "from PATH:" header
                             ;; line yields to the snippet, as on the
                             ;; queued chip
                             (replace-regexp-in-string
                              "\\`\\(Ref [0-9]+\\) — \\(?:[a-z]+ \\)?from [^\n]*\n"
                              "\\1:\n"
                              (replace-regexp-in-string
                               "^\\(?:> ?\\|```+.*$\\)" "" chunk)))))
                  (overlay-put ov 'face 'agent-shell-refs-sent-block-face)
                  (push (agent-shell-refs--pill
                         ref ov (agent-shell-refs--sent-type chunk))
                        pills)
                  ;; keep the separator blank line hidden
                  (when (< rend (min (+ chunk-end 2) block-end))
                    (hide rend (min (+ chunk-end 2) block-end)))
                  (setq pos (+ chunk-end 2))))
              ;; closing tag + trailing blank line
              (hide body-end block-end)
              ;; Pill row visually replaces the opening tag line.  Any
              ;; `[ref N]:' markers after the block stay visible as hued
              ;; chips (font-lock), one ref or many, so the colour maps
              ;; each reply to its pill.
              (overlay-put tag-ov 'display
                           (concat (mapconcat #'identity (nreverse pills) " ")
                                   "\n"))
              t)))))))

(defun agent-shell-refs--block-covered-p (beg end)
  "Non-nil if every char in BEG..END is under one of our overlays."
  (let ((pos beg) (ok t))
    (while (and ok (< pos end))
      (unless (seq-some (lambda (ov) (overlay-get ov 'agent-shell-refs-ov))
                        (overlays-at pos))
        (setq ok nil))
      (setq pos (max (1+ pos) (min (next-overlay-change pos) end))))
    ok))

(defun agent-shell-refs-repair ()
  "Fold every raw refs block in sent-input regions of this buffer.
Skips blocks already fully covered by healthy overlays (preserving
their fold state) and deletes stray zero-length pill overlays left
behind when someone rewrote the text under them."
  (interactive)
  ;; stray empties first (their text was deleted from under them)
  (dolist (ov (overlays-in (point-min) (point-max)))
    (when (and (or (overlay-get ov 'agent-shell-refs-ov)
                   (eq (overlay-get ov 'invisible) 'agent-shell-refs))
               (= (overlay-start ov) (overlay-end ov)))
      (delete-overlay ov)))
  (save-excursion
    (goto-char (point-min))
    (while (search-forward "<referenced-context>" nil t)
      (let ((tag-beg (match-beginning 0)))
        ;; sent input only; agent echoes and tool output carry `output' field
        (when (and (not (eq (get-text-property tag-beg 'field) 'output))
                   (not (save-excursion
                          (goto-char tag-beg)
                          (when (looking-at "<referenced-context>\n")
                            (let ((be (save-excursion
                                        (re-search-forward
                                         "^</referenced-context>\n?\n?" nil t))))
                              (and be (agent-shell-refs--block-covered-p
                                       tag-beg be)))))))
          (agent-shell-refs--pillify-block-at tag-beg)))))
  (force-window-update (current-buffer)))

(defun agent-shell-refs--around-submit (orig-fun &rest args)
  "Advice around `shell-maker-submit' to prepend attached refs.
After the submit goes through, `agent-shell-refs-repair' folds the
echoed block into pills — immediately, and again on short timers in
case agent-shell rewrites the echoed input region asynchronously."
  (let ((had-refs nil))
    (when (and (derived-mode-p 'agent-shell-mode)
               agent-shell-refs--list)
      (setq had-refs t)
      (let ((refs-text (agent-shell-refs--format-for-send agent-shell-refs--list)))
        ;; Find prompt start and prepend refs
        (save-excursion
          (goto-char (point-max))
          (when (re-search-backward comint-prompt-regexp nil t)
            (goto-char (match-end 0))
            (insert refs-text))))
      ;; Clear refs
      (setq agent-shell-refs--list nil)
      (agent-shell-refs--update-input-preview)
      (force-mode-line-update))
    (prog1 (apply orig-fun args)
      (when had-refs
        (let ((buf (current-buffer)))
          (agent-shell-refs-repair)
          (dolist (delay '(0.5 2 5))
            (run-at-time delay nil
                         (lambda ()
                           (when (buffer-live-p buf)
                             (with-current-buffer buf
                               (agent-shell-refs-repair)))))))))))

(defun agent-shell-refs--around-busy-submit (orig-fun &rest args)
  "Advice around `agent-shell--busy-submit' to prepend attached refs.
The router receives prompt text directly, so transform its `:prompt'
argument instead of editing the live prompt.  Consume refs only after
the router accepts the submission."
  (if (not (and (derived-mode-p 'agent-shell-mode)
                agent-shell-refs--list))
      (apply orig-fun args)
    (let* ((prompt (plist-get args :prompt))
           (refs-text (agent-shell-refs--format-for-send
                       agent-shell-refs--list))
           (send-args (copy-sequence args)))
      (setq send-args (plist-put send-args :prompt
                                 (concat refs-text prompt)))
      (prog1 (apply orig-fun send-args)
        (setq agent-shell-refs--list nil)
        (agent-shell-refs--update-input-preview)
        (force-mode-line-update)
        (let ((buf (current-buffer)))
          (agent-shell-refs-repair)
          (dolist (delay '(0.5 2 5))
            (run-at-time delay nil
                         (lambda ()
                           (when (buffer-live-p buf)
                             (with-current-buffer buf
                               (agent-shell-refs-repair)))))))))))

;;; --- Find shell buffer ---

(defun agent-shell-refs--find-shell-buffer ()
  "Find the appropriate agent-shell buffer for capturing refs.
If we're in an agent-shell buffer, use it.  Otherwise, find the
project's shell buffer."
  (cond
   ((derived-mode-p 'agent-shell-mode) (current-buffer))
   ((and (fboundp 'agent-shell-project-buffers)
         (seq-first (agent-shell-project-buffers))))
   ((and (fboundp 'agent-shell--shell-buffer)
         (ignore-errors (agent-shell--shell-buffer :no-create t))))))

;;; --- Setup / teardown ---

(defun agent-shell-refs-setup ()
  "Enable refs system: modeline segment, submit advice, marker styling."
  (interactive)
  ;; Modeline
  (unless (member 'agent-shell-refs--modeline-construct mode-line-misc-info)
    (setq mode-line-misc-info
          (append mode-line-misc-info
                  (list 'agent-shell-refs--modeline-construct))))
  ;; Submit advice
  (advice-add 'shell-maker-submit :around #'agent-shell-refs--around-submit)
  (advice-add 'agent-shell--busy-submit :around
              #'agent-shell-refs--around-busy-submit)
  ;; [ref N] marker pills — remove first so re-running setup can't stack
  ;; duplicate keywords; refresh live buffers so it applies immediately
  (font-lock-remove-keywords 'agent-shell-mode agent-shell-refs--marker-keywords)
  (font-lock-add-keywords 'agent-shell-mode agent-shell-refs--marker-keywords)
  (add-hook 'agent-shell-mode-hook #'agent-shell-refs--setup-buffer)
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (derived-mode-p 'agent-shell-mode)
        (agent-shell-refs--setup-buffer)
        ;; mode-level keywords only reach NEW buffers; patch live ones too
        (font-lock-remove-keywords nil agent-shell-refs--marker-keywords)
        (font-lock-add-keywords nil agent-shell-refs--marker-keywords)
        (font-lock-flush)))))

(defun agent-shell-refs-teardown ()
  "Disable refs system."
  (interactive)
  (setq mode-line-misc-info
        (delq 'agent-shell-refs--modeline-construct mode-line-misc-info))
  (advice-remove 'shell-maker-submit #'agent-shell-refs--around-submit)
  (advice-remove 'agent-shell--busy-submit
                 #'agent-shell-refs--around-busy-submit)
  (remove-hook 'agent-shell-mode-hook #'agent-shell-refs--setup-buffer)
  (font-lock-remove-keywords 'agent-shell-mode agent-shell-refs--marker-keywords))

(provide 'agent-shell-refs)

;;; agent-shell-refs.el ends here
