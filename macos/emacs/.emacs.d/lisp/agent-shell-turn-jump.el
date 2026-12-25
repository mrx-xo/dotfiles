;;; agent-shell-turn-jump.el --- Jump between user turns in a chat -*- lexical-binding: t; -*-

;;; Commentary:

;; `comint-previous-prompt' only knows prompts typed at the shell.  A
;; prompt sent from the phone is rendered by SYZYGY live mode as an
;; output block, so comint skips it, and a chat driven mostly from the
;; phone has nowhere to jump at all.
;;
;; These commands treat both as one list of user turns: typed prompts
;; from `agent-shell-prompt-ranges' and phone turns from
;; `syzygy-live-phone-turn-starts'.
;;
;; NOTE: loaded from agent-shell-config.el; must NOT hard-require
;; agent-shell (Elpaca hasn't activated packages in batch mode).

;;; Code:

(require 'map)

(declare-function agent-shell-prompt-ranges "agent-shell-prompt")
(declare-function syzygy-live-phone-turn-starts "syzygy-live")
(declare-function evil-set-jump "evil-jumps")

(defun agent-shell-turn-jump--starts ()
  "Return where each user turn starts in the current buffer, ascending.
A typed prompt starts at its input, a phone turn at its device label."
  (sort (append
         (when (fboundp 'agent-shell-prompt-ranges)
           (mapcar (lambda (range)
                     (let ((input-start (map-elt range :input-start)))
                       (if (markerp input-start)
                           (marker-position input-start)
                         input-start)))
                   (agent-shell-prompt-ranges)))
         (when (fboundp 'syzygy-live-phone-turn-starts)
           (syzygy-live-phone-turn-starts)))
        #'<))

(defun agent-shell-turn-jump--move (turn-count backward)
  "Move point TURN-COUNT user turns away, BACKWARD when non-nil.
Stops on the furthest turn when fewer remain."
  (let* ((origin (point))
         (starts (agent-shell-turn-jump--starts))
         (remaining (if backward
                        (nreverse (seq-filter (lambda (start) (< start origin))
                                              starts))
                      (seq-filter (lambda (start) (> start origin)) starts)))
         (target (or (nth (1- turn-count) remaining)
                     (car (last remaining)))))
    (unless target
      (user-error (if backward "No earlier turn" "No later turn")))
    (when (fboundp 'evil-set-jump)
      (evil-set-jump))
    (goto-char target)))

;;;###autoload
(defun agent-shell-turn-jump-previous (&optional turn-count)
  "Move to the previous user turn, typed here or sent from the phone.
With a prefix argument, move TURN-COUNT turns."
  (interactive "p")
  (agent-shell-turn-jump--move (or turn-count 1) t))

;;;###autoload
(defun agent-shell-turn-jump-next (&optional turn-count)
  "Move to the next user turn, typed here or sent from the phone.
With a prefix argument, move TURN-COUNT turns."
  (interactive "p")
  (agent-shell-turn-jump--move (or turn-count 1) nil))

(provide 'agent-shell-turn-jump)
;;; agent-shell-turn-jump.el ends here
