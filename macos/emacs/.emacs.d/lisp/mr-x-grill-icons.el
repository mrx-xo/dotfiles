;;; mr-x-grill-icons.el --- Icons for grilling-round markers -*- lexical-binding: t; -*-

;;; Commentary:

;; The `grill-me' skill (~/skills/grill-me) makes the model emit rounds of
;; questions with two plain-text markers at line start:
;;
;;   Q1 · Where should the skill live?
;;     Rec: ~/skills
;;
;; The text stays plain on purpose: a Nerd Font glyph has no substitute
;; character, so a viewer without the font would show an empty box.  This
;; file draws the icons on top, in Emacs only, and only when the glyph can
;; be displayed.  Everywhere else (terminal agents, the phone, a raw
;; transcript) the plain markers are the fallback.
;;
;; Icons are overlays owned by this file, so they never touch text
;; properties that agent-shell's markdown renderer manages.  They are
;; drawn after each markdown render pass and refreshed through jit-lock.  Size and colours come from a sandbox pass on 2026-11-30: the
;; Mono Nerd Font squeezes icons into one cell, so they are scaled up.

;;; Code:

(defgroup mr-x/grill-icons nil
  "Icons for grilling-round markers in agent chats."
  :group 'faces)

(defface mr-x/grill-icons-question-face
  '((t :foreground "#fabd2f" :weight bold))
  "Face for a grilling question marker (Q1, Q2, ...) and its icon."
  :group 'mr-x/grill-icons)

(defface mr-x/grill-icons-rec-face
  '((t :foreground "#83a598"))
  "Face for the icon drawn over a grilling `Rec:' marker."
  :group 'mr-x/grill-icons)

(defvar mr-x/grill-icons-scale 2.0
  "Height of the icons relative to the surrounding text.")

(defvar mr-x/grill-icons-raise 0.0
  "Vertical offset of the icons, as a fraction of line height.
Negative moves the icon down.")

(defvar mr-x/grill-icons-markers
  '((question "^[ \t]*\\(Q[0-9]+\\) ·"          #xF0625 mr-x/grill-icons-question-face prefix)
    (rec      "^[ \t]*\\(Rec:\\)\\(?: \\|$\\)" #xF060D mr-x/grill-icons-rec-face      replace))
  "Grilling markers: (NAME REGEXP CODEPOINT FACE PLACEMENT).
Group 1 of REGEXP is the marker.  PLACEMENT `prefix' keeps the marker
and draws the icon before it; `replace' draws the icon instead of it.
Icons: nf-md-help_circle_outline and nf-md-subdirectory_arrow_right.")

(defun mr-x/grill-icons--icon (codepoint face)
  "Return CODEPOINT as a scaled string in FACE."
  (let ((icon (propertize (string codepoint)
                          'face `(:inherit ,face :height ,mr-x/grill-icons-scale))))
    (if (zerop mr-x/grill-icons-raise)
        icon
      (propertize icon 'display `(raise ,mr-x/grill-icons-raise)))))

(defun mr-x/grill-icons--clear (beg end)
  "Remove this file's overlays between BEG and END."
  (remove-overlays beg end 'mr-x/grill-icon t))

(defun mr-x/grill-icons-fontify (beg end)
  "Draw grilling icons on whole lines between BEG and END.
A marker whose glyph cannot be displayed is left as plain text."
  (save-excursion
    (save-match-data
      (let ((beg (progn (goto-char beg) (line-beginning-position)))
            (end (progn (goto-char end) (line-end-position))))
        (mr-x/grill-icons--clear beg end)
        (pcase-dolist (`(,_name ,regexp ,codepoint ,face ,placement)
                       mr-x/grill-icons-markers)
          (when (char-displayable-p codepoint)
            (goto-char beg)
            (while (re-search-forward regexp end t)
              (let ((ov (make-overlay (match-beginning 1) (match-end 1)))
                    (icon (mr-x/grill-icons--icon codepoint face)))
                (overlay-put ov 'mr-x/grill-icon t)
                (overlay-put ov 'evaporate t)
                (if (eq placement 'replace)
                    (overlay-put ov 'display icon)
                  (overlay-put ov 'before-string (concat icon " "))
                  (overlay-put ov 'face face))))))
        `(jit-lock-bounds ,beg . ,end)))))

(define-minor-mode mr-x/grill-icons-mode
  "Draw icons over grilling-round markers in this buffer."
  :lighter nil
  (if mr-x/grill-icons-mode
      (jit-lock-register #'mr-x/grill-icons-fontify)
    (jit-lock-unregister #'mr-x/grill-icons-fontify)
    (mr-x/grill-icons--clear (point-min) (point-max)))
  (when (bound-and-true-p jit-lock-mode)
    (jit-lock-refontify)))

(defun mr-x/grill-icons--after-markdown (&rest _)
  "Draw icons in the region agent-shell just rendered.
Runs after `agent-shell-markdown-replace-markup', which is called with
the buffer narrowed to one message body.  jit-lock alone misses streamed
replies: agent-shell rewrites the body without refontifying it, so the
icons are drawn here, where the final text of each chunk is known."
  (when (bound-and-true-p mr-x/grill-icons-mode)
    (mr-x/grill-icons-fontify (point-min) (point-max))))

(defun mr-x/grill-icons-setup ()
  "Turn on `mr-x/grill-icons-mode' in agent-shell buffers, live and future."
  (add-hook 'agent-shell-mode-hook #'mr-x/grill-icons-mode)
  (advice-add 'agent-shell-markdown-replace-markup :after
              #'mr-x/grill-icons--after-markdown)
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (derived-mode-p 'agent-shell-mode)
        (mr-x/grill-icons-mode 1)))))

(provide 'mr-x-grill-icons)
;;; mr-x-grill-icons.el ends here
