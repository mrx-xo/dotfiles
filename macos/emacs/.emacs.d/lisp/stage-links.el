;;; stage-links.el --- Visit Stage links in existing Brave -*- lexical-binding: t; -*-

(require 'subr-x)
(require 'url-parse)

(defvar mr-x/stage-visit-script
  (expand-file-name "~/.dotfiles/macos/scripts/agent-stage-visit")
  "Helper for explicit visits to Stage, distinct from background publishing.")

(defvar mr-x/stage-visit-process nil
  "Pending Stage visit; repeated presses must not launch another one.")

(defun mr-x/stage-link-p (target)
  "Whether TARGET is a Stage link on this machine.
Ask the shared browser classifier for loopback and Tailscale links.  A
failed inspection signals instead of opening a possible duplicate tab."
  (when (and (stringp target) (string-match-p "\\`https?://" target))
    (let* ((url (url-generic-parse-url target))
           (host (url-host url)))
      (when (and host
                 (or (member host '("127.0.0.1" "localhost" "::1" "[::1]"))
                     (string-suffix-p ".ts.net" host)))
        (with-temp-buffer
          (let ((status (call-process "/usr/bin/python3" nil (list t t) nil
                                      mr-x/stage-visit-script "--classify" target)))
            (cond ((eq status 0) t)
                  ((eq status 3) nil)
                  (t (user-error "Stage link inspection failed: %s"
                                 (string-trim (buffer-string)))))))))))

(defun mr-x/stage-visit (url)
  "Visit Stage URL in an existing Brave tab, or create its missing tab."
  (if (process-live-p mr-x/stage-visit-process)
      (message "Stage is already opening; wait for that visit to finish")
    (let ((buffer (generate-new-buffer " *stage-visit*")))
      (message "Opening Stage in Brave…")
      (condition-case err
          (setq mr-x/stage-visit-process
                (make-process
                 :name "stage-visit" :buffer buffer :noquery t :connection-type 'pipe
                 :command (list "/usr/bin/python3" mr-x/stage-visit-script url)
                 :sentinel
                 (lambda (process _event)
                   (when (memq (process-status process) '(exit signal))
                     (let ((output (when (buffer-live-p (process-buffer process))
                                     (with-current-buffer (process-buffer process)
                                       (string-trim (buffer-string))))))
                       (if (zerop (process-exit-status process))
                           (message "%s" (or (and output (not (string-empty-p output)) output)
                                             "Stage opened in Brave"))
                         (message "Stage visit failed: %s" (or output "browser helper failed"))))
                     (when (eq process mr-x/stage-visit-process)
                       (setq mr-x/stage-visit-process nil))
                     (when (buffer-live-p buffer) (kill-buffer buffer))))))
        (error (kill-buffer buffer) (signal (car err) (cdr err)))))))

(provide 'stage-links)
;;; stage-links.el ends here
