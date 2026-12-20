;;; agent-shell-context-limit.el --- Session-size limit on the context indicator -*- lexical-binding: t -*-

;;; Commentary:
;; agent-shell colours its context indicator by percentage of the model's
;; window: green below 60 percent.  On a large window that is hundreds of
;; thousands of tokens, long after a conversation has become expensive to
;; carry: every turn rereads the whole context, and coming back to it after
;; the hour-long cache lifetime rewrites all of it.
;;
;; This adds an absolute limit.  Once a conversation holds
;; `agent-shell-context-limit-tokens' or more, the indicator turns to the
;; error face and gains a trailing ↻, the cue to finish the thought and
;; start a fresh conversation.  Below the limit the indicator is untouched.
;;
;; The companion guard for idle sessions is the UserPromptSubmit hook
;; macos/scripts/cold-cache-guard-hook.py.
;;
;; Loaded from agent-shell-config.el, so it must not require agent-shell.

;;; Code:

(require 'map)

(declare-function agent-shell--state "agent-shell")
(declare-function agent-shell--format-number-compact "agent-shell-usage")

(defcustom agent-shell-context-limit-tokens 120000
  "Context size, in tokens, past which a conversation should be switched.
The context indicator is marked from this size on.  nil disables the mark."
  :type '(choice (const :tag "No limit" nil) natnum)
  :group 'agent-shell)

(defconst agent-shell-context-limit-mark " ↻"
  "Suffix added to the context indicator past the limit.")

(defun agent-shell-context-limit--mark (indicator context-used)
  "Return INDICATOR, marked when CONTEXT-USED has reached the limit.
INDICATOR is the string from `agent-shell--context-usage-indicator', or nil
when there is nothing to show."
  (if (and indicator
           agent-shell-context-limit-tokens
           (numberp context-used)
           (>= context-used agent-shell-context-limit-tokens))
      (propertize
       (concat (substring-no-properties indicator) agent-shell-context-limit-mark)
       'face 'agent-shell-error
       'help-echo (concat
                   (format "Past the %s session limit: start a fresh conversation"
                           (if (fboundp 'agent-shell--format-number-compact)
                               (agent-shell--format-number-compact
                                agent-shell-context-limit-tokens)
                             agent-shell-context-limit-tokens))
                   (when-let* ((detail (get-text-property 0 'help-echo indicator))
                               ((stringp detail)))
                     (concat "\n" detail))))
    indicator))

(defun agent-shell-context-limit--advice (indicator)
  "Mark INDICATOR for the current agent-shell buffer's context size."
  (agent-shell-context-limit--mark
   indicator
   (ignore-errors
     (map-elt (map-elt (agent-shell--state) :usage) :context-used))))

(advice-add 'agent-shell--context-usage-indicator
            :filter-return #'agent-shell-context-limit--advice)

(provide 'agent-shell-context-limit)
;;; agent-shell-context-limit.el ends here
