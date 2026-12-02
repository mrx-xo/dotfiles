;;; review-fix-test.el --- Fix request glue for the review viewer -*- lexical-binding: t; -*-
;; Closest existing cases: agent-shell-hidden-test.el covers the review's
;; hidden agents in the chat lists, quick-ask-review-test.el the Quick Ask
;; box.  Neither touches the popup picker, the chat picker or a resume, so
;; the handoff glue gets its own file.
(require 'ert)
(require 'cl-lib)
(require 'map)
(require 'diff-haven-fix)
(require 'mr-x-popup)
;; Loaded first, so the glue's own require does not replace the fakes below.
(require 'major-pane)

(defvar agent-shell--state nil)
(defvar syzygy-recall--starting-session-id nil)
(defvar major-pane-picker-style nil)

(defun review-fix-test--load-emacs-org-defuns (&rest names)
  "Evaluate the `defun' of each of NAMES from emacs.org."
  (with-temp-buffer
    (setq-local lexical-binding t)
    (insert-file-contents
     (expand-file-name "../emacs.org" (file-name-directory (or load-file-name buffer-file-name))))
    (dolist (name names)
      (goto-char (point-min))
      (search-forward (format "(defun %s " name))
      (goto-char (match-beginning 0))
      (eval (read (current-buffer)) t))))

(review-fix-test--load-emacs-org-defuns
 'mr-x/review-fix--held-p
 'mr-x/review-fix-choose
 'mr-x/review-fix-other-chat
 'mr-x/review-fix--offer-after-resume
 'mr-x/review-fix-offer-on-recall-resume
 'mr-x/review-fix-offer-on-bookmark-resume)

(defconst review-fix-test--choices
  '(("Resume the author and send now" . resume-and-send) ("Hold it for the author's next session" . hold)
    ("Send to another chat" . other-chat) ("Copy as text" . copy)))

(ert-deftest review-fix-choose-maps-the-popup-answer-back-to-its-symbol ()
  (let (asked answer)
    (cl-letf (((symbol-function 'mr-x/select-or-input)
               (lambda (question items &rest _) (setq asked (list question items)) answer)))
      (setq answer "Send to another chat")
      (should (eq (mr-x/review-fix-choose "Not running. " review-fix-test--choices) 'other-chat))
      (should (equal asked (list "Not running." (mapcar #'car review-fix-test--choices))))
      ;; A typed answer: one label it begins, case aside.
      (setq answer "copy")
      (should (eq (mr-x/review-fix-choose "Q " review-fix-test--choices) 'copy))
      (setq answer "hold")
      (should (eq (mr-x/review-fix-choose "Q " review-fix-test--choices) 'hold))
      ;; Unknown, empty or cancelled: nothing.
      (dolist (a '("anything" "" nil))
        (setq answer a)
        (should-not (mr-x/review-fix-choose "Q " review-fix-test--choices)))
      ;; Ambiguous: nothing.
      (setq answer "send")
      (should-not (mr-x/review-fix-choose "Q " '(("Send them now" . send) ("Send later" . later)))))))

(ert-deftest review-fix-other-chat-submits-to-the-picked-chat ()
  (let ((chat (generate-new-buffer " *chat*")) (other (generate-new-buffer " *other*")) sent styles)
    (unwind-protect
        (let ((diff-haven-thread-agent-send-function (lambda (&rest args) (push args sent))))
          (cl-letf (((symbol-function 'major-pane--buffer-list) (lambda () (list chat other)))
                    ((symbol-function 'major-pane-pick-buffer)
                     (lambda (callback &optional _action)
                       (push major-pane-picker-style styles)
                       (funcall callback chat))))
            (should (mr-x/review-fix-other-chat "Fix it."))
            (should (equal (mapcar (lambda (c) (list (car c) (nth 1 c))) sent) (list (list chat "Fix it."))))
            ;; The picker that answers before returning.
            (should (equal styles '(consult)))
            ;; Picked, but the chat refused it: not delivered.
            (let ((diff-haven-thread-agent-send-function (lambda (&rest _) (user-error "The agent is busy"))))
              (should-not (mr-x/review-fix-other-chat "Fix it."))))
          ;; No chat picked: not delivered.
          (cl-letf (((symbol-function 'major-pane--buffer-list) (lambda () (list chat other)))
                    ((symbol-function 'major-pane-pick-buffer) (lambda (&rest _) nil)))
            (setq sent nil)
            (should-not (mr-x/review-fix-other-chat "Fix it."))
            (should-not sent)))
      (kill-buffer chat) (kill-buffer other))))

(ert-deftest review-fix-other-chat-asks-before-using-the-only-chat ()
  ;; major-pane's picker hands over a lone chat without asking.
  (let ((chat (generate-new-buffer " *only chat*")) sent asked (answer nil))
    (unwind-protect
        (let ((diff-haven-thread-agent-send-function (lambda (&rest args) (push args sent))))
          (cl-letf (((symbol-function 'major-pane--buffer-list) (lambda () (list chat)))
                    ((symbol-function 'major-pane-pick-buffer) (lambda (callback &optional _) (funcall callback chat)))
                    ((symbol-function 'y-or-n-p) (lambda (prompt) (push prompt asked) answer)))
            (should-not (mr-x/review-fix-other-chat "Fix it."))
            (should-not sent)
            (should (string-match-p "only chat" (car asked)))
            (setq answer t)
            (should (mr-x/review-fix-other-chat "Fix it."))
            (should (= (length sent) 1))))
      (kill-buffer chat))))

(ert-deftest review-fix-other-chat-loads-major-pane-first ()
  ;; Its buffer list is not autoloaded: without major-pane loaded the call
  ;; would be a void function, not the picker's own "No agent-shell buffers".
  (let (required)
    (cl-letf (((symbol-function 'require) (lambda (feature &rest _) (push feature required) feature))
              ((symbol-function 'major-pane--buffer-list) (lambda () nil))
              ((symbol-function 'major-pane-pick-buffer) (lambda (&rest _) (user-error "No agent-shell buffers"))))
      (should-error (mr-x/review-fix-other-chat "Fix it.") :type 'user-error)
      (should (memq 'major-pane required)))))

(ert-deftest review-fix-held-gate-reads-the-state-directory-without-the-viewer ()
  (let ((dir (file-name-as-directory (make-temp-file "review-fix-gate" t))))
    (unwind-protect
        (progn
          (with-temp-file (expand-file-name "sid_x.held" dir) (insert "()"))
          (let ((diff-haven-author-agent-state-directory dir))
            (should (mr-x/review-fix--held-p "sid/x"))
            (should-not (mr-x/review-fix--held-p "sid-y"))
            (should-not (mr-x/review-fix--held-p nil)))
          ;; Unbound (the viewer not loaded): the documented default.
          (let ((value diff-haven-author-agent-state-directory) seen)
            (makunbound 'diff-haven-author-agent-state-directory)
            (unwind-protect
                (cl-letf (((symbol-function 'file-exists-p) (lambda (f) (push f seen) nil)))
                  (mr-x/review-fix--held-p "sid-1")
                  (should (equal (car seen) (expand-file-name "~/.local/state/review-authors/sid-1.held"))))
              (setq diff-haven-author-agent-state-directory value))))
      (delete-directory dir t))))

(defmacro review-fix-test--with-held (&rest body)
  "BODY with a message held for sid-1, and `offers' collecting offer calls."
  (declare (indent 0))
  `(let ((diff-haven-author-agent-state-directory (file-name-as-directory (make-temp-file "review-fix-state" t)))
         (offers nil))
     (unwind-protect
         (progn
           (with-temp-file (diff-haven-fix--held-file "sid-1")
             (prin1 '(:version 1 :batches ((:review "k" :drafts (1) :message "Held fix."))) (current-buffer)))
           (cl-letf (((symbol-function 'diff-haven-fix-offer-held)
                      (lambda (sid &optional buffer) (push (list sid buffer) offers)))
                     ((symbol-function 'run-at-time) (lambda (_time _repeat fn &rest args) (apply fn args))))
             ,@body))
       (delete-directory diff-haven-author-agent-state-directory t))))

(ert-deftest review-fix-a-desk-recall-resume-offers-the-held-message ()
  (review-fix-test--with-held
    (let ((resumed (generate-new-buffer " *resumed*")))
      (unwind-protect
          (progn
            (with-current-buffer resumed
              (setq-local agent-shell--state (list (cons :session nil) (cons :resume-session-id "sid-1"))))
            (mr-x/review-fix-offer-on-recall-resume (lambda (&rest _) 'shown) "sid-1" "/t.md")
            (should (equal offers (list (list "sid-1" resumed))))
            ;; Nothing held for another session: no offer.
            (setq offers nil)
            (mr-x/review-fix-offer-on-recall-resume #'ignore "sid-2" "/t.md")
            (should-not offers))
        (kill-buffer resumed)))))

(ert-deftest review-fix-phone-and-hidden-resumes-never-offer ()
  (review-fix-test--with-held
    ;; The phone's resume, and SYZYGY's strict path, bind the starting id.
    (let ((syzygy-recall--starting-session-id "sid-1"))
      (mr-x/review-fix-offer-on-recall-resume #'ignore "sid-1" "/t.md")
      (mr-x/review-fix-offer-on-bookmark-resume #'ignore "sid-1" "/p" 'claude-code))
    ;; The hidden resume (the review's fork, a workspace restore) passes no-focus.
    (mr-x/review-fix-offer-on-bookmark-resume #'ignore "sid-1" "/p" 'claude-code t)
    (should-not offers)
    ;; A bookmark jump at the desk offers.
    (mr-x/review-fix-offer-on-bookmark-resume #'ignore "sid-1" "/p" 'claude-code)
    (should (equal (mapcar #'car offers) '("sid-1")))))

(provide 'review-fix-test)
;;; review-fix-test.el ends here
