;;; minibuffer-message-guard.el --- Keep background messages out of prompts -*- lexical-binding: t; -*-

;;; Commentary:
;; Standard messages remain logged in *Messages*, but must not become inline
;; minibuffer overlays while reading input.  An idle minibuffer window still
;; contains a minibuffer, so test active-minibuffer-window, not minibufferp.

;;; Code:

(defun mr-x/suppress-message-in-minibuffer (_message)
  "Protect the active prompt without muting another frame's echo area."
  (when-let* ((prompt (active-minibuffer-window)))
    ;; `set-minibuffer-message' also targets minibuffer-only popups
    ;; when the message comes from a different frame.
    (or (eq prompt (minibuffer-window))
        (eq (frame-parameter (window-frame prompt) 'minibuffer) 'only))))

;; Run before set-minibuffer-message, which would create the inline overlay.
(add-hook 'set-message-functions #'mr-x/suppress-message-in-minibuffer -90)

(provide 'minibuffer-message-guard)
;;; minibuffer-message-guard.el ends here
