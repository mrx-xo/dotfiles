;;; major-pane-label-test.el --- New-chat name prompt and label ownership -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'face-remap)
(require 'major-pane)

(defmacro major-pane-label-test--with-state (&rest body)
  "Run BODY with fresh, isolated major-pane label and conversation state."
  (declare (indent 0))
  `(let ((major-pane--state (major-pane--make-state))
         (major-pane--labels (make-hash-table :test #'eq))
         (major-pane--anchored nil)
         (major-pane-modes '(fundamental-mode)))
     ,@body))

(defun major-pane-label-test--chat (dir)
  "Return a new registered conversation buffer whose project is DIR."
  (let ((buf (generate-new-buffer " *label-chat*")))
    (with-current-buffer buf (setq default-directory dir))
    (major-pane--register-conversation buf)
    buf))

(ert-deftest major-pane-label-default-is-project-plus-counter ()
  "The default name is the project directory name plus the first free number."
  (major-pane-label-test--with-state
    (let* ((root (make-temp-file "mp-label" t))
           (dir (file-name-as-directory (expand-file-name ".dotfiles" root)))
           a b)
      (make-directory dir)
      (unwind-protect
          (progn
            (setq a (major-pane-label-test--chat dir))
            (should (equal (major-pane--default-label a) "dotfiles 1"))
            (major-pane-set-buffer-label a "dotfiles 1" 'provisional)
            (setq b (major-pane-label-test--chat dir))
            (should (equal (major-pane--default-label b) "dotfiles 2")))
        (mapc (lambda (x) (when (buffer-live-p x) (kill-buffer x))) (list a b))
        (delete-directory root t)))))

(ert-deftest major-pane-label-provisional-flag-follows-last-set ()
  "A provisional label is marked; setting a real name clears the mark."
  (major-pane-label-test--with-state
    (let ((buf (generate-new-buffer " *label-flag*")))
      (unwind-protect
          (progn
            (major-pane-set-buffer-label buf "dotfiles 1" 'provisional)
            (should (equal (gethash buf major-pane--labels) "dotfiles 1"))
            (should (major-pane-label-provisional-p buf))
            (major-pane-set-buffer-label buf "release notes")
            (should (equal (gethash buf major-pane--labels) "release notes"))
            (should-not (major-pane-label-provisional-p buf))
            (major-pane-set-buffer-label buf nil)
            (should-not (gethash buf major-pane--labels))
            (should-not (major-pane-label-provisional-p buf)))
        (kill-buffer buf)))))

(ert-deftest major-pane-label-prompt-gate ()
  "`launch' prompts only inside a keyboard launch; t always; nil never."
  (let ((major-pane-prompt-label-on-start nil)
        (major-pane-launch-prompt-label t))
    (should-not (major-pane--prompt-label-p)))
  (let ((major-pane-prompt-label-on-start t)
        (major-pane-launch-prompt-label nil))
    (should (major-pane--prompt-label-p)))
  (let ((major-pane-prompt-label-on-start 'launch)
        (major-pane-launch-prompt-label nil))
    (should-not (major-pane--prompt-label-p)))
  (let ((major-pane-prompt-label-on-start 'launch)
        (major-pane-launch-prompt-label t))
    (should (major-pane--prompt-label-p))))

(ert-deftest major-pane-label-prompt-typed-name-is-final ()
  "A typed name is stored as a final label."
  (major-pane-label-test--with-state
    (let ((buf (generate-new-buffer " *label-typed*")))
      (unwind-protect
          (cl-letf (((symbol-function 'read-string)
                     (lambda (&rest _) "release notes")))
            (major-pane--prompt-start-label buf "dotfiles 1")
            (should (equal (gethash buf major-pane--labels) "release notes"))
            (should-not (major-pane-label-provisional-p buf)))
        (kill-buffer buf)))))

(ert-deftest major-pane-label-prompt-enter-or-quit-gives-provisional-default ()
  "Enter on the default, a blank answer, or C-g all leave a provisional default."
  (major-pane-label-test--with-state
    (dolist (answer (list "dotfiles 1" "" "   " 'quit))
      (let ((buf (generate-new-buffer " *label-default*")))
        (unwind-protect
            (cl-letf (((symbol-function 'read-string)
                       (lambda (&rest _)
                         (if (eq answer 'quit) (signal 'quit nil) answer))))
              (major-pane--prompt-start-label buf "dotfiles 1")
              (should (equal (gethash buf major-pane--labels) "dotfiles 1"))
              (should (major-pane-label-provisional-p buf)))
          (kill-buffer buf))))))

;;; Agent session titles

(defun major-pane-label-test--title (buffer title)
  "Deliver a `session-title-changed' event with TITLE to BUFFER."
  (with-current-buffer buffer
    (major-pane--title-note-event :event 'session-title-changed
                                  :data (list (cons :title title)))))

(ert-deftest major-pane-label-title-replaces-provisional-name ()
  "The agent's title replaces a provisional name and stays provisional."
  (major-pane-label-test--with-state
    (let ((buf (major-pane-label-test--chat default-directory)))
      (unwind-protect
          (progn
            (major-pane-set-buffer-label buf "dotfiles 1" 'provisional)
            (major-pane-label-test--title buf "Castor updates")
            (should (equal (gethash buf major-pane--labels) "Castor updates"))
            (should (major-pane-label-provisional-p buf))
            (major-pane-label-test--title buf "Castor updates and Emacs rebuild")
            (should (equal (gethash buf major-pane--labels)
                           "Castor updates and Emacs")))
        (kill-buffer buf)))))

(ert-deftest major-pane-label-title-is-shortened ()
  "Adopted titles keep at most `major-pane-title-max-words' words."
  (let ((major-pane-title-max-words 4))
    (should (equal (major-pane--shorten-title "Fix the login bug") "Fix the login bug"))
    (should (equal (major-pane--shorten-title "Strip Claude trailers from dotfiles history")
                   "Strip Claude trailers"))
    (should (equal (major-pane--shorten-title "Mac clone: move onto rewritten history")
                   "Mac clone: move onto"))
    (should (equal (major-pane--shorten-title "Sketchybar - battery widget broken again")
                   "Sketchybar - battery widget"))
    (should (equal (major-pane--shorten-title "Review, then ship the release")
                   "Review, then ship"))
    (should (equal (major-pane--shorten-title "Single") "Single")))
  (let ((major-pane-title-max-words nil))
    (should (equal (major-pane--shorten-title "one two three four five six")
                   "one two three four five six"))))

(ert-deftest major-pane-label-title-never-replaces-typed-name ()
  (major-pane-label-test--with-state
    (let ((buf (major-pane-label-test--chat default-directory)))
      (unwind-protect
          (progn
            (major-pane-set-buffer-label buf "release notes")
            (major-pane-label-test--title buf "Castor updates")
            (should (equal (gethash buf major-pane--labels) "release notes"))
            (should-not (major-pane-label-provisional-p buf)))
        (kill-buffer buf)))))

(ert-deftest major-pane-label-title-names-an-unnamed-chat ()
  "A chat with no name (phone, old restore) takes the title provisionally."
  (major-pane-label-test--with-state
    (let ((buf (major-pane-label-test--chat default-directory)))
      (unwind-protect
          (progn
            (major-pane-label-test--title buf "Castor updates")
            (should (equal (gethash buf major-pane--labels) "Castor updates"))
            (should (major-pane-label-provisional-p buf)))
        (kill-buffer buf)))))

(ert-deftest major-pane-label-title-ignores-other-buffers-and-blanks ()
  (major-pane-label-test--with-state
    (let ((outside (generate-new-buffer " *not-a-chat*"))
          (buf (major-pane-label-test--chat default-directory)))
      (unwind-protect
          (progn
            (major-pane-label-test--title outside "Castor updates")
            (should-not (gethash outside major-pane--labels))
            (major-pane-set-buffer-label buf "dotfiles 1" 'provisional)
            (major-pane-label-test--title buf "   ")
            (should (equal (gethash buf major-pane--labels) "dotfiles 1")))
        (kill-buffer outside)
        (kill-buffer buf)))))

;;; Typed names become the agent's session title
;;
;; The opposite direction of the tests above: a name you type is sent to
;; the agent, so its own session list shows it.  Kept apart from the
;; title tests because the failure here is an outgoing request (sent when
;; it must not be, or sent forever), not a wrong label.

(defvar agent-shell--state)

(defmacro major-pane-label-test--with-agent (buf state &rest body)
  "Run BODY with BUF holding agent STATE, collecting pushed titles in `sent'."
  (declare (indent 2))
  `(let ((sent nil))
     (with-current-buffer ,buf (setq-local agent-shell--state ,state))
     (cl-letf (((symbol-function 'major-pane--send-agent-title)
                (lambda (title) (push (cons (current-buffer) title) sent))))
       ,@body)))

(defun major-pane-label-test--agent-state (&optional title supports session-id)
  "Return an agent state alist with TITLE, SUPPORTS and SESSION-ID."
  (list (cons :session (list (cons :id (or session-id "s1"))
                             (cons :title title)))
        (cons :supports-session-set-title supports)))

(ert-deftest major-pane-label-typed-name-is-sent-to-agent ()
  "A typed name goes to an agent that can rename its session."
  (let ((major-pane-sync-labels-to-agent t))
    (major-pane-label-test--with-state
      (let ((buf (major-pane-label-test--chat default-directory)))
        (unwind-protect
            (major-pane-label-test--with-agent buf
                (major-pane-label-test--agent-state "Castor updates" t)
              (major-pane-set-buffer-label buf "release notes")
              (should (equal sent (list (cons buf "release notes")))))
          (kill-buffer buf))))))

(ert-deftest major-pane-label-name-not-sent-when-it-must-not-be ()
  "Placeholders, clears, matching titles and unable agents send nothing."
  (dolist (case `(("provisional" "dotfiles 1" provisional ,(major-pane-label-test--agent-state nil t))
                  ("cleared" nil nil ,(major-pane-label-test--agent-state nil t))
                  ("same title" "release notes" nil ,(major-pane-label-test--agent-state "release notes" t))
                  ("unsupported" "release notes" nil ,(major-pane-label-test--agent-state nil nil))
                  ("no session" "release notes" nil ((:session) (:supports-session-set-title . t)))
                  ("sync off" "release notes" nil ,(major-pane-label-test--agent-state nil t) off)))
    (let ((major-pane-sync-labels-to-agent (not (nth 4 case))))
      (major-pane-label-test--with-state
        (let ((buf (major-pane-label-test--chat default-directory)))
          (unwind-protect
              (major-pane-label-test--with-agent buf (nth 3 case)
                (major-pane-set-buffer-label buf (nth 1 case) (nth 2 case))
                (should (equal (list (car case) sent) (list (car case) nil))))
            (kill-buffer buf)))))))

(ert-deftest major-pane-label-name-sent-once-then-again-when-ready ()
  "A name typed before the session exists goes once the session is ready,
and the agent echoing a different title back does not resend it."
  (let ((major-pane-sync-labels-to-agent t))
    (major-pane-label-test--with-state
      (let ((buf (major-pane-label-test--chat default-directory)))
        (unwind-protect
            (major-pane-label-test--with-agent buf '((:session) (:supports-session-set-title . t))
              (major-pane-set-buffer-label buf "release notes")
              (should-not sent)
              (with-current-buffer buf
                (setq-local agent-shell--state
                            (major-pane-label-test--agent-state nil t))
                (major-pane--label-push-event :event 'init-finished))
              (should (equal sent (list (cons buf "release notes"))))
              ;; The agent answers with its own spelling of the title.
              (with-current-buffer buf
                (setq-local agent-shell--state
                            (major-pane-label-test--agent-state "Release notes" t))
                (major-pane--label-push-event
                 :event 'session-title-changed
                 :data (list (cons :title "Release notes"))))
              (should (= (length sent) 1))
              ;; A new name is sent.
              (major-pane-set-buffer-label buf "release 2")
              (should (equal (car sent) (cons buf "release 2"))))
          (kill-buffer buf))))))

;;; major-pane-label-test.el ends here

;; Closest existing case: none.  No test covers picking a conversation;
;; the label tests above cover how a title is assigned, not how it is found.
(ert-deftest major-pane-search-titles-matches-titles-only ()
  "Title search offers tab titles alone, in tab order, and jumps to the pick."
  (major-pane-label-test--with-state
    (let* ((a (major-pane-label-test--chat "/tmp/"))
           (b (major-pane-label-test--chat "/tmp/"))
           (c (major-pane-label-test--chat "/tmp/"))
           (convos (major-pane--ordered-convos))
           jumped)
      (unwind-protect
          (progn
            (major-pane-set-buffer-label a "Fix login")
            (major-pane-set-buffer-label b "Tab search")
            (major-pane-set-buffer-label c "Fix login")
            (let ((candidates (major-pane--title-candidates convos)))
              (should (equal (mapcar #'cdr candidates) convos))
              (should (equal (sort (mapcar #'car candidates) #'string<)
                             '("Fix login" "Fix login <2>" "Tab search")))
              (should-not (seq-some (lambda (candidate)
                                      (string-match-p "label-chat" (car candidate)))
                                    candidates)))
            (cl-letf (((symbol-function 'completing-read)
                       (lambda (_prompt table &rest _)
                         (should (equal (all-completions "login" table) nil))
                         (should (equal (all-completions "Tab" table)
                                        '("Tab search")))
                         "Tab search"))
                      ((symbol-function 'major-pane-goto-conversation)
                       (lambda (buf) (setq jumped buf))))
              (major-pane-search-titles))
            (should (eq jumped b)))
        (mapc #'kill-buffer (list a b c))))))
