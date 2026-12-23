;;; mr-x-review-alerts.el --- Quiet Diff Haven readiness alerts -*- lexical-binding: t; -*-

;;; Commentary:
;; The review store owns readiness.  SketchyBar reads a count, even while
;; Emacs is starting.  Only a new verified publication can schedule a banner.
;;; Code:
(require 'diff-haven-rereview)
(require 'agent-shell-notify)

(declare-function diff-haven-inbox "diff-haven-inbox")
(defvar agent-shell-attention-notify-function)

(defvar mr-x-review-alerts-directory (locate-user-emacs-file "var/review-alerts/"))
(defvar mr-x-review-alerts--ready nil "Alist of review keys and ready revisions.")
(defvar mr-x-review-alerts--pending nil "Revisions in the current notification window.")
(defvar mr-x-review-alerts--timer nil)
(defvar mr-x-review-alerts--opening nil)

(defun mr-x-review-alerts--publish (count)
  "Update SketchyBar without requiring a running bar to save COUNT."
  (condition-case err
      (progn
        (make-directory mr-x-review-alerts-directory t)
        (let ((temp (make-temp-file (expand-file-name "count-" mr-x-review-alerts-directory))))
          (with-temp-file temp (insert (number-to-string count) "\n"))
          (rename-file temp (expand-file-name "count" mr-x-review-alerts-directory) t))
        (when-let* ((bar (executable-find "sketchybar")))
          (make-process :name "review-count" :command (list bar "--trigger" "review_ready_update")
                        :noquery t :buffer nil :sentinel #'ignore)))
    (error (message "Diff Haven count unavailable (%s)" (error-message-string err)))))

(defun mr-x-review-alerts--head (record)
  (when (and record (eq (diff-haven-rereview-status record) 'ready))
    (plist-get (plist-get (plist-get record :extensions) :rereview) :after)))

(defun mr-x-review-alerts--restore ()
  "Rebuild the count from saved reviews without replaying banners."
  (setq mr-x-review-alerts--ready
        (cl-loop for record in (diff-haven-store-list)
                 for head = (mr-x-review-alerts--head record)
                 when head collect (cons (plist-get record :key) head)))
  (mr-x-review-alerts--publish (length mr-x-review-alerts--ready)))

(defun mr-x-review-alerts--dropped (key)
  (when (assoc key mr-x-review-alerts--ready)
    (setq mr-x-review-alerts--ready (assoc-delete-all key mr-x-review-alerts--ready))
    (mr-x-review-alerts--publish (length mr-x-review-alerts--ready))))

(defun mr-x-review-alerts--saved (record)
  "Update just RECORD's slot.  Most autosaves need no external work."
  (let ((key (plist-get record :key)))
    (if-let* ((head (mr-x-review-alerts--head record)))
        (let ((old (assoc key mr-x-review-alerts--ready)))
          (if old (setcdr old head)
            (push (cons key head) mr-x-review-alerts--ready)
            (mr-x-review-alerts--publish (length mr-x-review-alerts--ready))))
      (mr-x-review-alerts--dropped key))))

(defun mr-x-review-alerts--focused-p (key)
  "Is the reviewer looking at this exact PR's diff or files panel?"
  (let ((s diff-haven-session--current)
        (frame (selected-frame)))
    (and s (equal key (diff-haven-comment--key s))
         (eq t (frame-visible-p frame)) (eq t (frame-focus-state frame))
         (or (eq frame (diff-haven-session-panel-frame s))
             (and (eq frame (diff-haven-session-frame s))
                  (or (diff-haven-session-own-frame s)
                      (memq (window-buffer (frame-selected-window frame))
                            (list (diff-haven-session-old-buffer s)
                                  (diff-haven-session-new-buffer s)
                                  (diff-haven-session-panel s)))))))))

(defun mr-x-review-alerts--id (key head)
  "Opaque identifier for a single PR revision, safe in a click action."
  (secure-hash 'sha256 (concat key "\0" head)))

(defun mr-x-review-alerts--queue (key request)
  "Remember this revision once, even when quiet or after a daemon restart."
  (let* ((head (plist-get request :after))
         (id (mr-x-review-alerts--id key head))
         (marker (expand-file-name id mr-x-review-alerts-directory)))
    (unless (file-exists-p marker)
      (make-directory mr-x-review-alerts-directory t)
      (write-region "" nil marker nil 'silent)
      (unless (or (mr-x-review-alerts--focused-p key)
                  (funcall agent-shell-notify-display-asleep-function))
        (push (cons key head) mr-x-review-alerts--pending)
        (unless mr-x-review-alerts--timer
          (setq mr-x-review-alerts--timer
                (run-at-time 10 nil #'mr-x-review-alerts--flush)))))))

(defun mr-x-review-alerts--flush ()
  "Send one banner for the still-relevant revisions in this window."
  (let ((pending mr-x-review-alerts--pending))
    (setq mr-x-review-alerts--timer nil mr-x-review-alerts--pending nil)
    (when (and pending (not (funcall agent-shell-notify-display-asleep-function)))
      (let ((records
             (cl-loop for (key . head) in pending
                      for record = (diff-haven-store-load key)
                      when (and (equal head (mr-x-review-alerts--head record))
                                (not (mr-x-review-alerts--focused-p key)))
                      collect record)))
        (cond
         ((cdr records)
          (mr-x-review-alerts--banner (format "Diff Haven · %d PRs ready for re-review" (length records))
                                      "Click to open the review inbox." nil))
         (records
          (let* ((record (car records))
                 (recipe (plist-get record :recipe))
                 (request (plist-get (plist-get record :extensions) :rereview))
                 (n (plist-get request :count)))
            (mr-x-review-alerts--banner
             (format "Diff Haven · %s PR #%d ready for re-review"
                     (or (plist-get recipe :repo) (plist-get recipe :name)) (plist-get recipe :number))
             (format "%s %s. Click to review." diff-haven-fix-agent-name
                     (if n (format "updated %d file%s" n (if (= n 1) "" "s")) "published changes"))
             (mr-x-review-alerts--id (plist-get record :key) (plist-get request :after))))))))))

(defun mr-x-review-alerts--banner (title body id)
  "Deliver a silent clickable banner.  Only ID crosses into the command."
  (let ((notifier (executable-find "terminal-notifier"))
        (client (executable-find "emacsclient")))
    (if (and notifier client)
        (let* ((form (format "(progn (require 'pr-workflow) (mr-x-review-alerts-click %S))" id))
               (command (mapconcat #'shell-quote-argument (list client "--eval" form) " ")))
          (make-process :name "review-banner" :noquery t :buffer nil
                        :command (list notifier "-title" title "-message" body
                                       "-group" (concat "diff-haven-" (or id "group"))
                                       "-execute" command)
                        :sentinel (lambda (p _)
                                    (when (and (memq (process-status p) '(exit signal))
                                               (not (zerop (process-exit-status p))))
                                      (message "Diff Haven banner failed. SPC i opens the inbox.")))))
      (agent-shell-notify--deliver-plain title "SPC i opens the review inbox."))))

(defun mr-x-review-alerts--open (id)
  "Open the exact ready ID, or the inbox for grouped or stale clicks."
  (let ((record (and id (seq-find
                         (lambda (r)
                           (when-let* ((head (mr-x-review-alerts--head r)))
                             (equal id (mr-x-review-alerts--id (plist-get r :key) head))))
                         (diff-haven-store-list)))))
    (if record (diff-haven-store-restore record) (diff-haven-inbox))))

(defun mr-x-review-alerts-click (&optional id)
  "Handle a deliberate click on a banner or the SketchyBar item."
  (interactive)
  (cond
   ((or mr-x-review-alerts--opening (active-minibuffer-window))
    (message "Finish the open prompt first"))
   (t
    (let ((mr-x-review-alerts--opening t))
      (select-frame-set-input-focus (selected-frame))
      (message "Opening Diff Haven…")
      (mr-x-review-alerts--open id)))))

(defun mr-x-review-alerts--turn (emit &rest args)
  "Keep the generic Finished banner from duplicating a published review.
Scope this to the completion event because its first subscriber may
already have cleared the ticket when the attention subscriber runs."
  (if (and (eq (plist-get args :event) 'turn-complete)
           (plist-get diff-haven-rereview--turn :published)
           (equal (alist-get :stop-reason (plist-get args :data)) "end_turn"))
      (let ((agent-shell-attention-notify-function nil)) (apply emit args))
    (apply emit args)))

(defun mr-x-review-alerts-install ()
  "Connect the main Mac session only.  Tests and sandbox frames stay local."
  (when (and (eq system-type 'darwin) (not noninteractive) (equal (daemonp) "server"))
    (add-hook 'diff-haven-store-saved-functions #'mr-x-review-alerts--saved)
    (add-hook 'diff-haven-store-dropped-functions #'mr-x-review-alerts--dropped)
    (setq diff-haven-rereview-ready-function #'mr-x-review-alerts--queue)
    (advice-add 'agent-shell--emit-event :around #'mr-x-review-alerts--turn)
    (mr-x-review-alerts--restore)))

(provide 'mr-x-review-alerts)
;;; mr-x-review-alerts.el ends here
