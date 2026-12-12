;;; mr-x-review-cold-cache.el --- Recover personal cache-guard blocks -*- lexical-binding: t; -*-

;;; Commentary:
;; The personal UserPromptSubmit cold-cache guard blocks one costly turn.
;; Keep its question and offer an explicit retry in both review chat surfaces.
;; This policy belongs in dotfiles, not in the reusable Diff Haven package.
;; Pending retries live only as long as the review and its exact agent session.

;;; Code:
(require 'cl-lib)
(require 'map)
(require 'button)
(require 'diff-haven-thread-agent)

(defvar mr-x-review-cold-cache--pending nil
  "Live retry records.  Never serialize buffers or callbacks into the review.")
(defvar agent-shell--state)
(defvar mr-x/quick-ask--thread-session)

(defun mr-x-review-cold-cache--identity (buffer)
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (map-nested-elt (bound-and-true-p agent-shell--state) '(:session :id)))))

(defun mr-x-review-cold-cache--blocked-p (status text message)
  "Recognize the personal guard, not incidental discussion of it."
  (let ((output (concat text "\n" message)))
    (and (string-match-p "cold-cache guard: this conversation sat idle" output)
         (string-match-p "send the prompt again" output)
         (or (eq status 'failed)
             (string-match-p "UserPromptSubmit operation blocked by hook:" output)))))

(defun mr-x-review-cold-cache--attempt (item)
  "Send ITEM once; keep the original thread callbacks and agent."
  (let ((session (plist-get item :session))
        (id (plist-get item :id))
        (attempt (list nil))
        (text ""))
    (setf (plist-get item :attempt) attempt
          (plist-get item :state) 'sending)
    (funcall
     (plist-get item :send) (plist-get item :buffer) (plist-get item :prompt)
     (lambda (chunk)
       (when (and (eq attempt (plist-get item :attempt)) (not (car attempt)))
         (setq text (concat text chunk))
         (funcall (plist-get item :chunk) chunk)))
     (lambda (status &optional message)
       (when (and (eq attempt (plist-get item :attempt)) (not (car attempt)))
         (setcar attempt t)
         (if (and (diff-haven-thread-agent--streaming-p session id)
                  (mr-x-review-cold-cache--blocked-p status text message))
             (progn
               (setf (plist-get item :state) 'blocked)
               (cl-pushnew item mr-x-review-cold-cache--pending :test #'eq)
               (funcall (plist-get item :done) 'failed
                        (or message "Cold-cache guard paused this question.")))
           (setq mr-x-review-cold-cache--pending (delq item mr-x-review-cold-cache--pending))
           (funcall (plist-get item :done) status message)))))))

(defun mr-x-review-cold-cache--submit (original buffer prompt chunk done)
  "Wrap only questions owned by a review, leaving other agent turns alone."
  (let* ((session (cdr (assq buffer diff-haven-thread-agent--owned)))
         (answer (and session (diff-haven-thread-agent--streaming-answer session))))
    (if (not answer)
        (funcall original buffer prompt chunk done)
      (mr-x-review-cold-cache--attempt
       (list :session session :id (plist-get answer :id)
             :buffer buffer :identity (mr-x-review-cold-cache--identity buffer)
             :prompt prompt :send original :chunk chunk :done done
             :state nil :attempt nil)))))

(defun mr-x-review-cold-cache-continue (item)
  "Continue ITEM's saved question in precisely the session that was blocked."
  (unless (memq item mr-x-review-cold-cache--pending)
    (user-error "This question is no longer waiting to continue"))
  (if (eq (plist-get item :state) 'sending)
      (message "Already continuing with the author…")
    (let ((buffer (plist-get item :buffer))
          (session (plist-get item :session))
          (id (plist-get item :id)))
      (unless (and (buffer-live-p buffer)
                   (plist-get item :identity)
                   (equal (plist-get item :identity) (mr-x-review-cold-cache--identity buffer)))
        (user-error "The original author session is no longer available; the question is kept in the review"))
      (when (or (diff-haven-thread-busy-p session)
                (with-current-buffer buffer (shell-maker-busy)))
        (user-error "The author is busy; continue when its current answer finishes"))
      (unless (eq (plist-get (diff-haven-thread--entry session id) :state) 'failed)
        (user-error "This question is no longer blocked"))
      ;; Claim the action before notifying renderers or sending anything.
      (setf (plist-get item :state) 'sending)
      (diff-haven-thread-update session id :state 'streaming :text "" :error nil)
      (push (cons buffer session) diff-haven-thread-agent--owned)
      (message "Continuing with the author…")
      (condition-case err
          (mr-x-review-cold-cache--attempt item)
        (error
         (setf (plist-get item :state) 'blocked)
         (diff-haven-thread-agent--disown buffer)
         (diff-haven-thread-update session id :state 'failed :error (error-message-string err)))))))

(defun mr-x-review-cold-cache--actions (session)
  "Clickable actions for SESSION's blocked questions, shared by both views."
  (mapconcat
   (lambda (item)
     (let* ((entry (diff-haven-thread--entry session (plist-get item :id)))
            (question (diff-haven-thread--entry session (plist-get entry :question-id))))
       (with-temp-buffer
         (insert "\n")
         (insert-text-button
          "↻ Continue with author"
          'follow-link t
          'help-echo (format "Resend the saved question: %s" (plist-get question :text))
          'action (lambda (_) (mr-x-review-cold-cache-continue item)))
         (insert "\n")
         (buffer-string))))
   (seq-filter (lambda (item) (and (eq session (plist-get item :session))
                                  (eq (plist-get item :state) 'blocked)
                                  (eq (plist-get (diff-haven-thread--entry session (plist-get item :id)) :state)
                                      'failed)))
               mr-x-review-cold-cache--pending)
   ""))

(defun mr-x-review-cold-cache--body (original session width)
  (concat (funcall original session width) (mr-x-review-cold-cache--actions session)))

(defun mr-x-review-cold-cache--quick-ask (&rest _)
  "Add actions to the personal popup before it measures and displays itself."
  (when (bound-and-true-p mr-x/quick-ask--thread-session)
    (let ((actions (mr-x-review-cold-cache--actions mr-x/quick-ask--thread-session))
          (inhibit-read-only t))
      (unless (string-empty-p actions)
        (save-excursion
          ;; The heading is outside the editable follow-up field.
          (goto-char (point-min))
          (insert actions))))))

(defun mr-x-review-cold-cache--closed (session)
  (setq mr-x-review-cold-cache--pending
        (seq-remove (lambda (item) (eq (plist-get item :session) session))
                    mr-x-review-cold-cache--pending)))

(advice-add 'diff-haven-thread-agent--agent-shell-submit :around #'mr-x-review-cold-cache--submit)
(with-eval-after-load 'diff-haven-thread-view
  (advice-add 'diff-haven-thread-view--body :around #'mr-x-review-cold-cache--body))
(advice-add 'mr-x/quick-ask--draw-exchanges :after #'mr-x-review-cold-cache--quick-ask)
(add-hook 'diff-haven-session-quit-functions #'mr-x-review-cold-cache--closed)

(provide 'mr-x-review-cold-cache)
;;; mr-x-review-cold-cache.el ends here
