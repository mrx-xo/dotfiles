;;; review-keys-test.el --- Review keys the owner chose: chat toggle, hop, c, chat Evil keys, permissions -*- lexical-binding: t; -*-
;; Closest existing cases: quick-ask-review-test.el covers the Quick Ask box
;; and review-fix-test.el the fix-request glue.  Neither touches these
;; commands or the chat buffer's Evil keys, and each needs the glue loaded
;; from emacs.org by section, so they get their own file.
(require 'ert)
(require 'cl-lib)
(require 'map)
(require 'seq)
(require 'evil)
(require 'diff-haven-session)
(require 'diff-haven-panel)
(require 'diff-haven-thread-view)
(require 'diff-haven-thread-agent)
(require 'diff-haven-author-agent)
(require 'diff-haven-comment)
(require 'diff-haven-thread-test)

(defvar mr-x/pending-permissions-queue nil)
(defvar review-keys-test--legacy-syncs 0)
(unless (fboundp 'mr-x/pending-permissions-update-legacy)
  (defun mr-x/pending-permissions-update-legacy () (cl-incf review-keys-test--legacy-syncs)))
(unless (fboundp 'major-pane-toggle)
  (defun major-pane-toggle (&optional _arg) (interactive "P") nil))

;; The real SPC c 1 / 2 / 3 handler, from emacs.org, so the queue entries are
;; answered the way the keys answer them.
(unless (fboundp 'mr-x/respond-to-permission)
  (with-temp-buffer
    (setq-local lexical-binding t)
    (insert-file-contents
     (expand-file-name "../emacs.org" (file-name-directory (or load-file-name buffer-file-name))))
    (goto-char (point-min))
    (search-forward "(defun mr-x/respond-to-permission ")
    (goto-char (match-beginning 0))
    (eval (read (current-buffer)) t)))

;; The glue lives in emacs.org between two marker comments; a focused run
;; evaluates just that section, as init.el does.
(unless (fboundp 'mr-x/chat-toggle)
  (with-temp-buffer
    (setq-local lexical-binding t)
    (insert-file-contents
     (expand-file-name "../emacs.org" (file-name-directory (or load-file-name buffer-file-name))))
    (goto-char (point-min))
    (search-forward ";;; Review chat keys")
    (beginning-of-line)
    (let ((start (point)))
      (search-forward ";;; End review chat keys")
      (eval-region start (point)))))

(defmacro review-keys-test--in-review (var &rest body)
  "BODY with VAR a fake open review whose compare frame is the selected frame."
  (declare (indent 1))
  `(let* ((,var (make-diff-haven-session :frame (selected-frame)))
          (diff-haven-session--current ,var))
     ,@body))

(defmacro review-keys-test--recording (&rest body)
  "BODY with the chat and pane commands recording their calls in `calls'."
  (declare (indent 0))
  `(let ((calls nil))
     (cl-letf (((symbol-function 'major-pane-toggle) (lambda (&optional arg) (interactive "P") (push (list 'major-pane arg) calls)))
               ((symbol-function 'diff-haven-thread-view-toggle) (lambda () (push 'toggle calls)))
               ((symbol-function 'diff-haven-thread-view-focus) (lambda () (push 'focus calls)))
               ((symbol-function 'diff-haven-thread-view-shown-p)
                (lambda (&optional _s) (and review-keys-test--chat-window t))))
       ,@body)))

(defvar review-keys-test--chat-window nil "What the fake `diff-haven-thread-view-shown-p' goes by.")

;;;; 1. Cmd+i and Cmd+Shift+i

(ert-deftest review-keys-chat-toggle-in-a-review-frame-never-touches-the-pane ()
  (review-keys-test--in-review s
    (review-keys-test--recording
      ;; Hidden: show it with the cursor in the input line.
      (let ((review-keys-test--chat-window nil))
        (mr-x/chat-toggle))
      (should (equal calls '(focus)))
      ;; Shown, cursor elsewhere: hide it.
      (setq calls nil)
      (let ((review-keys-test--chat-window (selected-window)))
        (mr-x/chat-toggle))
      (should (equal calls '(toggle)))
      (should-not (assq 'major-pane calls)))))

(ert-deftest review-keys-chat-toggle-from-the-chat-goes-back-then-hides ()
  (review-keys-test--in-review s
    (review-keys-test--recording
      (with-temp-buffer
        (diff-haven-chat-mode)
        (setq diff-haven-thread-view--session s)
        (let ((review-keys-test--chat-window (selected-window)))
          (mr-x/chat-toggle)))
      ;; Focus from inside the chat returns the cursor; then it is hidden.
      (should (equal (reverse calls) '(focus toggle))))))

(ert-deftest review-keys-chat-toggle-recognises-the-review-surfaces ()
  (let* ((other (make-diff-haven-session :frame nil))
         (diff-haven-session--current (make-diff-haven-session :frame nil)))
    (review-keys-test--recording
      (let ((review-keys-test--chat-window nil))
        ;; A pane, the files panel and the chat of the open review count.
        (dolist (setup (list (lambda () (diff-haven-pane-mode) (setq diff-haven-pane--session diff-haven-session--current))
                             (lambda () (diff-haven-panel-mode) (setq diff-haven-panel--session diff-haven-session--current))
                             (lambda () (diff-haven-chat-mode) (setq diff-haven-thread-view--session diff-haven-session--current))))
          (setq calls nil)
          (with-temp-buffer (funcall setup) (mr-x/chat-toggle))
          (should (equal calls '(focus))))
        ;; The panel frame counts too.
        (setf (diff-haven-session-panel-frame diff-haven-session--current) (selected-frame))
        (setq calls nil)
        (with-temp-buffer (mr-x/chat-toggle))
        (should (equal calls '(focus)))
        ;; A buffer of another review does not.
        (setf (diff-haven-session-panel-frame diff-haven-session--current) nil)
        (setq calls nil)
        (with-temp-buffer (diff-haven-pane-mode) (setq diff-haven-pane--session other) (mr-x/chat-toggle))
        (should (equal calls '((major-pane nil))))))))

(ert-deftest review-keys-chat-toggle-outside-a-review-is-major-pane-with-the-prefix ()
  (let ((diff-haven-session--current nil))
    (review-keys-test--recording
      (let ((current-prefix-arg '(4)))
        (call-interactively #'mr-x/chat-toggle))
      (should (equal calls '((major-pane (4)))))
      (setq calls nil)
      (mr-x/chat-toggle)
      (should (equal calls '((major-pane nil)))))))

(ert-deftest review-keys-chat-toggle-without-the-package-loads-nothing ()
  ;; With no review library loaded the variables are void: the key must fall
  ;; through to major-pane without a require, load or autoload.
  (let ((saved (and (boundp 'diff-haven-session--current) diff-haven-session--current))
        (loads nil))
    (unwind-protect
        (progn
          (makunbound 'diff-haven-session--current)
          (review-keys-test--recording
            (cl-letf (((symbol-function 'require) (lambda (&rest args) (push args loads) nil))
                      ((symbol-function 'load) (lambda (&rest args) (push args loads) nil)))
              (mr-x/chat-toggle)
              (mr-x/chat-hop))
            (should (equal calls '((major-pane nil))))
            (should-not loads)))
      (setq diff-haven-session--current saved))))

(ert-deftest review-keys-chat-hop-moves-between-code-and-chat-in-a-review-only ()
  (review-keys-test--in-review s
    (review-keys-test--recording
      (mr-x/chat-hop)
      (should (equal calls '(focus)))))
  (let ((diff-haven-session--current nil) messages)
    (review-keys-test--recording
      (cl-letf (((symbol-function 'message) (lambda (fmt &rest args) (push (apply #'format fmt args) messages))))
        (mr-x/chat-hop))
      (should (equal messages '("Not in a review")))
      (should-not calls))))

;;;; 3. What c does

(ert-deftest review-keys-default-destination-is-the-author-when-there-is-one ()
  (should (eq diff-haven-comment-default-destination #'mr-x/review-default-destination))
  (let ((session (make-diff-haven-session)))
    (cl-letf (((symbol-function 'diff-haven-author-agent-available-p) (lambda (_s) t)))
      (should (eq (mr-x/review-default-destination session) 'author)))
    (cl-letf (((symbol-function 'diff-haven-author-agent-available-p) (lambda (_s) nil)))
      (should (eq (mr-x/review-default-destination session) 'forge)))
    ;; Through the package's own rule: a git-range review is the author's even
    ;; when the function says forge.
    (cl-letf (((symbol-function 'diff-haven-author-agent-available-p) (lambda (_s) nil))
              ((symbol-function 'diff-haven-comment--git-range-p) (lambda (_s) t)))
      (should (eq (diff-haven-comment--destination session) 'author)))))

;;;; 4. Chat keys under Evil

(defun review-keys-test--bound (key state)
  (with-temp-buffer
    (diff-haven-chat-mode)
    (evil-local-mode 1)
    (evil-change-state state)
    (key-binding (kbd key) t)))

(ert-deftest review-keys-chat-return-sends-in-insert-and-normal-state ()
  (should (eq (review-keys-test--bound "RET" 'insert) #'diff-haven-thread-view-send))
  (should (eq (review-keys-test--bound "RET" 'normal) #'diff-haven-thread-view-send)))

(ert-deftest review-keys-chat-f-fixes-from-an-answer-in-normal-state-only ()
  (should (eq (review-keys-test--bound "f" 'normal) #'diff-haven-thread-view-fix-from-answer))
  (should-not (eq (review-keys-test--bound "f" 'insert) #'diff-haven-thread-view-fix-from-answer)))

(ert-deftest review-keys-chat-binds-nothing-else-and-leaves-q ()
  (let ((normal (evil-get-auxiliary-keymap diff-haven-chat-mode-map 'normal))
        keys)
    (map-keymap (lambda (event _b) (push event keys)) normal)
    (should (equal (sort (mapcar #'key-description (mapcar #'vector keys)) #'string<) '("RET" "f")))
    (should-not (lookup-key diff-haven-chat-mode-map (kbd "q")))
    (let ((insert (evil-get-auxiliary-keymap diff-haven-chat-mode-map 'insert)) ikeys)
      (map-keymap (lambda (event _b) (push event ikeys)) insert)
      (should (equal (mapcar #'key-description (mapcar #'vector ikeys)) '("RET"))))))

(ert-deftest review-keys-permission-row-keys-win-over-evil-normal-state ()
  ;; The row carries `1' and `2' as a text-property keymap; Evil's normal state
  ;; binds digits as prefix arguments.  The property keymap is searched before
  ;; Evil's emulation maps, anywhere inside the row and at its first character.
  (with-temp-buffer
    (diff-haven-chat-mode)
    (evil-local-mode 1)
    (evil-normal-state)
    (insert "an answer\n")
    (let ((start (point)))
      (insert (diff-haven-thread-view--permission
               (list :id 7 :kind 'permission :state 'pending :text "git push") t))
      (insert "\ninput\n")
      (dolist (pos (list start (+ start 3) (/ (+ start (point)) 2)))
        (goto-char pos)
        (should (eq (key-binding (kbd "1") t) #'diff-haven-thread-permission-allow))
        (should (eq (key-binding (kbd "2") t) #'diff-haven-thread-permission-deny)))
      ;; Off the row, digits are Evil's again.
      (goto-char (point-min))
      (should-not (eq (key-binding (kbd "1") t) #'diff-haven-thread-permission-allow)))))

;;;; 5. SPC c 1 / 2 answer a review agent's request

(defun review-keys-test--request (kind command answers)
  (list :tool-call (list :kind kind :title "tool" :permission-request-id "req-1"
                         :raw-input (and command (list 'command command)))
        :options (list (list :kind "allow_once" :option-id "yes")
                       (list :kind "reject_once" :option-id "no")
                       (list :kind "allow_always" :option-id "always"))
        :respond (lambda (id) (push id (car answers)))))

(defmacro review-keys-test--permissions (var &rest body)
  (declare (indent 1))
  `(diff-haven-thread-test--with ,var "rk1"
     (let ((diff-haven-thread-agent--session-of-buffer-function (lambda (_b) ,var))
           (diff-haven-thread-agent--pending nil)
           (mr-x/pending-permissions-queue nil)
           (answers (list nil)))
       ,@body)))

(ert-deftest review-keys-review-permission-joins-the-queue-and-answers-once-or-deny ()
  (review-keys-test--permissions s
    (diff-haven-thread-agent--respond (review-keys-test--request "execute" "git push" answers))
    (should (= (length mr-x/pending-permissions-queue) 1))
    (let ((entry (car mr-x/pending-permissions-queue)))
      ;; Allow once and deny only: never allow always.
      (should (equal (sort (mapcar (lambda (o) (map-elt o :kind)) (plist-get entry :options)) #'string<)
                     '("allow_once" "reject_once")))
      (should-not (plist-get entry :buffer)))
    ;; SPC c 3 cannot apply, and changes nothing.
    (should-error (mr-x/respond-to-permission "allow_always") :type 'user-error)
    (should (= (length mr-x/pending-permissions-queue) 1))
    (should-not (car answers))
    (mr-x/respond-to-permission "allow_once")
    (should (equal (car answers) '("yes")))
    (should-not mr-x/pending-permissions-queue)
    (should (eq (plist-get (car (diff-haven-thread-entries s)) :state) 'allowed))
    (should-not (diff-haven-thread-permission-waiting-id s))
    ;; Deny.
    (diff-haven-thread-agent--respond (review-keys-test--request "execute" "make" answers))
    (mr-x/respond-to-permission "reject_once")
    (should (equal (car answers) '("no" "yes")))
    (should-not mr-x/pending-permissions-queue)
    (should (eq (plist-get (cadr (diff-haven-thread-entries s)) :state) 'denied))))

(ert-deftest review-keys-answering-from-the-chat-row-or-closing-clears-the-queue ()
  (review-keys-test--permissions s
    (let ((diff-haven-session--current s))
      (diff-haven-thread-agent--respond (review-keys-test--request "execute" "one" answers))
      (diff-haven-thread-agent--respond (review-keys-test--request "execute" "two" answers))
      (should (= (length mr-x/pending-permissions-queue) 2))
      ;; The chat row's allow answers the oldest request, and only it leaves the queue.
      (diff-haven-thread-permission-allow)
      (should (= (length mr-x/pending-permissions-queue) 1))
      (should (equal (car answers) '("yes")))
      ;; Closing the review denies the other and clears the queue.
      (diff-haven-thread-agent--closed s)
      (should-not mr-x/pending-permissions-queue)
      (should (equal (car answers) '("no" "yes"))))))

(ert-deftest review-keys-policy-answers-never-reach-the-queue ()
  (review-keys-test--permissions s
    (diff-haven-thread-agent--respond (review-keys-test--request "read" nil answers))
    (should-not mr-x/pending-permissions-queue)))

(provide 'review-keys-test)
