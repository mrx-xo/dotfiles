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
               ((symbol-function 'diff-haven-thread-view-available-p) (lambda (&optional _s) review-keys-test--available))
               ((symbol-function 'diff-haven-thread-view-shown-p)
                (lambda (&optional _s) (and review-keys-test--chat-window t))))
       ,@body)))

(defvar review-keys-test--available t "What the fake `diff-haven-thread-view-available-p' answers.")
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

(defconst review-keys-test--org
  (expand-file-name "../emacs.org" (file-name-directory (or load-file-name buffer-file-name))))

(defun review-keys-test--glue-text ()
  "The glue section of emacs.org, as a file's text."
  (with-temp-buffer
    (insert-file-contents
     review-keys-test--org)
    (goto-char (point-min))
    (search-forward ";;; Review chat keys")
    (beginning-of-line)
    (let ((start (point)))
      (search-forward ";;; End review chat keys")
      (concat ";;; -*- lexical-binding: t -*-\n" (buffer-substring start (point))))))

(ert-deftest review-keys-chat-toggle-without-the-package-loads-nothing ()
  ;; A fresh Emacs with the glue and no review package anywhere on its load
  ;; path: Cmd+i must reach major-pane, Cmd+Shift+i must only say so, and no
  ;; diff-haven feature may load, by require, load or autoload.  Only a
  ;; subprocess sees autoload loads.
  (let ((file (make-temp-file "review-keys-glue" nil ".el" (review-keys-test--glue-text)))
        (emacs (expand-file-name invocation-name invocation-directory))
        (script "(progn
  (defvar stub-calls nil)
  (defun major-pane-toggle (&optional arg) (interactive \"P\") (push (list 'major-pane arg) stub-calls))
  (load FILE nil t)
  (mr-x/chat-toggle)
  (let ((current-prefix-arg '(4))) (call-interactively 'mr-x/chat-toggle))
  (princ (list stub-calls
               (seq-filter (lambda (f) (string-match-p \"diff-haven\" (symbol-name f))) features)
               (let (msg) (fset 'message (lambda (f &rest a) (setq msg (apply #'format f a)))) (mr-x/chat-hop) msg))))")
        out)
    (unwind-protect
        (with-temp-buffer
          (let ((code (call-process emacs nil '(t t) nil "-Q" "--batch"
                                    "--eval" (format "(defconst FILE %S)" file)
                                    "--eval" script)))
            (unless (eq code 0) (ert-fail (list "child Emacs exited" code (buffer-string)))))
          (setq out (buffer-string)))
      (delete-file file))
    (should (string-match-p "(((major-pane (4)) (major-pane nil)) nil Not in a review)\\'" out))))

(ert-deftest review-keys-chat-toggle-and-hop-without-a-chat-area ()
  ;; A review with no files panel has nowhere to put the chat: Cmd+i is the
  ;; major pane's, Cmd+Shift+i says so.
  (review-keys-test--in-review s
    (review-keys-test--recording
      (let ((review-keys-test--available nil) messages)
        (cl-letf (((symbol-function 'message) (lambda (f &rest a) (push (apply #'format f a) messages))))
          (mr-x/chat-toggle)
          (mr-x/chat-hop))
        (should (equal calls '((major-pane nil))))
        (should (equal messages '("This review has no chat area")))))))

(ert-deftest review-keys-chat-toggle-treats-an-unreachable-view-as-hidden ()
  ;; The first Cmd+i of a review: the view library is not loaded and its
  ;; predicate may not be callable yet.  The toggle must show the chat, not signal.
  (review-keys-test--in-review s
    (review-keys-test--recording
      (cl-letf (((symbol-function 'diff-haven-thread-view-shown-p) nil))
        (mr-x/chat-toggle))
      (should (equal calls '(focus))))))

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
    ;; Before the author library loads there is no author to send to.
    (cl-letf (((symbol-function 'diff-haven-author-agent-available-p) nil))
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

(ert-deftest review-keys-chat-editing-matches-agent-shell-and-leaves-review-actions ()
  (dolist (binding '(("i" . mr-x/review-chat-smart-insert)
                     ("a" . mr-x/review-chat-smart-append)
                     ("A" . mr-x/review-chat-smart-append)
                     ("o" . mr-x/review-chat-smart-append)
                     ("O" . mr-x/review-chat-smart-append)
                     ("p" . mr-x/review-chat-paste)))
    (should (eq (review-keys-test--bound (car binding) 'normal) (cdr binding)))
    (should-not (eq (review-keys-test--bound (car binding) 'insert) (cdr binding))))
  (dolist (state '(normal insert))
    (dolist (binding '(("s-<return>" . diff-haven-thread-view-send)
                       ("s-RET" . diff-haven-thread-view-send)
                       ("s-<backspace>" . diff-haven-thread-view-clear-input)
                       ("s-DEL" . diff-haven-thread-view-clear-input)
                       ("S-<return>" . diff-haven-thread-view-newline)
                       ("S-RET" . diff-haven-thread-view-newline)
                       ("s-v" . mr-x/review-chat-paste)
                       ("M-p" . diff-haven-thread-view-previous-input)
                       ("M-n" . diff-haven-thread-view-next-input)
                       ("M-r" . diff-haven-thread-view-search-input)
                       ("C-c C-r" . diff-haven-fix-send)
                       ("C-c C-k" . diff-haven-thread-cancel)))
      (should (eq (review-keys-test--bound (car binding) state) (cdr binding)))))
  (should-not (lookup-key diff-haven-chat-mode-map (kbd "q"))))

;; Closest: review-keys-chat-editing-matches-agent-shell-and-leaves-review-actions
;; checks key dispatch.  These check cursor/draft boundaries and clipboard
;; routing, which a correct binding alone cannot protect.
(defmacro review-keys-test--draft (&rest body)
  (declare (indent 0))
  `(with-temp-buffer
     (diff-haven-chat-mode)
     (evil-local-mode 1)
     (insert (propertize "Answer\n> " 'read-only t 'rear-nonsticky t))
     (setq diff-haven-thread-view--input-start (point-marker))
     (insert "draft")
     ,@body))

(ert-deftest review-keys-chat-smart-editing-stays-inside-the-draft ()
  (review-keys-test--draft
    (dolist (command '(mr-x/review-chat-smart-insert mr-x/review-chat-smart-append))
      (evil-normal-state)
      (goto-char (point-min))
      (funcall command)
      (should (evil-insert-state-p))
      (should (= (point) (point-max)))
      (evil-normal-state)
      (goto-char (1+ diff-haven-thread-view--input-start))
      (funcall command)
      (should (= (point) (+ diff-haven-thread-view--input-start
                            (if (eq command 'mr-x/review-chat-smart-insert) 1 2)))))
    (should (equal (diff-haven-thread-view--input) "draft"))))

(ert-deftest review-keys-chat-paste-targets-this-draft-for-text-files-and-images ()
  (require 'agent-shell)
  (require 'agent-shell-macext)
  (dolist (kind '(text files image))
    (review-keys-test--draft
      (goto-char (point-min))
      (let ((kill-ring '("clipboard text"))
            (interprogram-paste-function nil)
            paths)
        (cl-letf (((symbol-function 'agent-shell--shell-buffer)
                   (lambda (&rest _) (ert-fail "Must not find another shell")))
                  ((symbol-function 'agent-shell-insert)
                   (lambda (&rest _) (ert-fail "Must not insert into a shell")))
                  ((symbol-function 'agent-shell-macext--clipboard-file-paths)
                   (lambda () (and (eq kind 'files) '("/fake/file.txt"))))
                  ((symbol-function 'display-graphic-p) (lambda (&rest _) t))
                  ((symbol-function 'mr-x/review-chat--attachment-directory) (lambda () "/fake/"))
                  ((symbol-function 'agent-shell--save-clipboard-image)
                   (lambda (&rest _) (and (eq kind 'image) "/fake/image.png")))
                  ((symbol-function 'mr-x/review-chat--file-path) #'identity)
                  ((symbol-function 'agent-shell--get-files-context)
                   (lambda (&rest args) (setq paths (plist-get args :files)) "[attachment]")))
          (mr-x/review-chat-paste)
          (should (equal (diff-haven-thread-view--input)
                         (if (eq kind 'text) "draftclipboard text" "draft[attachment]")))
          (should (equal paths (pcase kind ('files '("/fake/file.txt"))
                                     ('image '("/fake/image.png")))))
          (should (equal (buffer-substring-no-properties (point-min) diff-haven-thread-view--input-start)
                         "Answer\n> ")))))))

(ert-deftest review-keys-chat-file-copy-preserves-basename-without-collisions ()
  (let* ((root (make-temp-file "review-paste-test" t))
         (user-emacs-directory (file-name-as-directory root))
         (source (expand-file-name "source.txt" root))
         (agent-shell-macext-file-copy-policy 'always-copy))
    (unwind-protect
        (progn
          (write-region "first" nil source nil 'silent)
          (let ((first (mr-x/review-chat--file-path source)))
            (write-region "second" nil source nil 'silent)
            (let ((second (mr-x/review-chat--file-path source)))
              (should-not (equal first second))
              (should (equal (file-name-nondirectory first) "source.txt"))
              (should (equal (with-temp-buffer (insert-file-contents first) (buffer-string)) "first"))
              (should (equal (with-temp-buffer (insert-file-contents second) (buffer-string)) "second")))))
      (delete-directory root t))))

(ert-deftest review-keys-chat-drop-attaches-without-opening-the-file ()
  (review-keys-test--draft
    (let (got)
      (cl-letf (((symbol-function 'dnd-get-local-file-name)
                 (lambda (url &rest _) (and (equal url "file:///file.txt") "/file.txt")))
                ((symbol-function 'mr-x/review-chat-insert-files) (lambda (files) (setq got files))))
        (should (eq (mr-x/review-chat-drop '("file:///file.txt") 'copy) 'private))
        (should (equal got '("/file.txt")))))))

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

;; Closest: ...-answering-from-the-chat-row-or-closing-clears-the-queue.  That
;; ends requests by an answer; here the agent dies and nothing answers.
(ert-deftest review-keys-a-killed-agent-leaves-no-queue-entry-behind ()
  (review-keys-test--permissions s
    (let ((agent (generate-new-buffer " *rk-agent*"))
          (mr-x/review--queued-permissions nil))
      (unwind-protect
          (progn
            (let ((diff-haven-thread-agent--shell-buffer agent))
              (diff-haven-thread-agent--respond (review-keys-test--request "execute" "git push" answers)))
            (should (= (length mr-x/pending-permissions-queue) 1))
            (should (= (length mr-x/review--queued-permissions) 1))
            (kill-buffer agent)
            (should-not mr-x/pending-permissions-queue)
            (should-not mr-x/review--queued-permissions)
            (should (eq (plist-get (car (diff-haven-thread-entries s)) :state) 'interrupted))
            ;; SPC c 1 now has nothing to answer, and nothing was sent to the dead agent.
            (should-error (mr-x/respond-to-permission "allow_once") :type 'user-error)
            (should-not (car answers)))
        (when (buffer-live-p agent) (kill-buffer agent))))))

(ert-deftest review-keys-tracking-forgets-entries-agent-shell-already-cleared ()
  ;; agent-shell's own cleanup removes a queue entry by request id without
  ;; running our ended hook; the next request must not carry the stale record.
  (review-keys-test--permissions s
    (let ((mr-x/review--queued-permissions nil))
      (diff-haven-thread-agent--respond (review-keys-test--request "execute" "one" answers))
      (setq mr-x/pending-permissions-queue nil)
      (diff-haven-thread-agent--respond (review-keys-test--request "execute" "two" answers))
      (should (= (length mr-x/review--queued-permissions) 1))
      (should (eq (cddr (car mr-x/review--queued-permissions)) (car mr-x/pending-permissions-queue))))))

(provide 'review-keys-test)

;; Closest: review-keys-chat-* above test commands and keys; none touches
;; the chat's prompt, which is a setting the glue copies from agent-shell's.
(defvar mr-x/agent-shell-prompt)

(ert-deftest review-keys-chat-prompt-is-the-agent-shell-prompt ()
  (let ((diff-haven-thread-view-prompt "›"))
    (let ((mr-x/agent-shell-prompt "𐆖 "))
      (mr-x/review--sync-chat-prompt))
    (should (equal diff-haven-thread-view-prompt "𐆖")))
  ;; With no agent-shell prompt the package's own stays.
  (let ((diff-haven-thread-view-prompt "›")
        (saved (and (boundp 'mr-x/agent-shell-prompt) (list mr-x/agent-shell-prompt))))
    (unwind-protect
        (progn (makunbound 'mr-x/agent-shell-prompt)
               (mr-x/review--sync-chat-prompt)
               (should (equal diff-haven-thread-view-prompt "›")))
      (when saved (setq mr-x/agent-shell-prompt (car saved))))))
