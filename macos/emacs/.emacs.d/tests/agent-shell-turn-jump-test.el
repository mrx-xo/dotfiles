;;; agent-shell-turn-jump-test.el --- User turn navigation tests -*- lexical-binding: t; -*-

(require 'ert)
(require 'agent-shell-prompt)
(add-to-list 'load-path
             (expand-file-name "../../../../shared/emacs/lisp/syzygy"
                               (file-name-directory
                                (or load-file-name buffer-file-name))))
(require 'syzygy-live)
(require 'agent-shell-turn-jump)

(defun agent-shell-turn-jump-test--insert-prompt (input)
  "Insert a shell prompt followed by INPUT, shaped as comint leaves one.
Return the position where INPUT starts."
  (insert (propertize "> " 'field 'output
                      'font-lock-face 'comint-highlight-prompt))
  (prog1 (point)
    (insert input)))

(defun agent-shell-turn-jump-test--insert-output (text &optional block-id)
  "Insert agent output TEXT, tagged as block BLOCK-ID when given.
Return the position where TEXT starts."
  (prog1 (point)
    (insert (apply #'propertize text 'field 'output
                   (when block-id
                     (list 'agent-shell-ui-state
                           `((:qualified-id . ,block-id))))))))

(defmacro agent-shell-turn-jump-test--with-chat (&rest body)
  "Run BODY in a chat holding a typed turn, a phone turn and a draft.
Binds `typed', `phone' and `draft' to where each one starts."
  (declare (indent 0))
  `(with-temp-buffer
     (let* ((typed (agent-shell-turn-jump-test--insert-prompt "typed here\n"))
            (_ (agent-shell-turn-jump-test--insert-output
                "first reply\n" "1-agent_message_chunk"))
            (phone (agent-shell-turn-jump-test--insert-output
                    "DAEMON\n" "out-of-turn-phone-turn-1"))
            (_ (agent-shell-turn-jump-test--insert-output
                "sent from the phone\n" "out-of-turn-phone-turn-1"))
            (_ (agent-shell-turn-jump-test--insert-output
                "second reply\n" "out-of-turn-2-agent_message_chunk"))
            (draft (agent-shell-turn-jump-test--insert-prompt "draft")))
       (ignore typed phone draft)
       ,@body)))

(ert-deftest agent-shell-turn-jump-previous-stops-on-phone-and-typed-turns ()
  "Walking up from the draft visits the phone turn, then the typed one."
  (agent-shell-turn-jump-test--with-chat
    (goto-char (point-max))
    (agent-shell-turn-jump-previous)
    (should (= (point) draft))
    (agent-shell-turn-jump-previous)
    (should (= (point) phone))
    (agent-shell-turn-jump-previous)
    (should (= (point) typed))))

(ert-deftest agent-shell-turn-jump-next-takes-a-count ()
  "A count of two from the typed turn skips the phone turn."
  (agent-shell-turn-jump-test--with-chat
    (goto-char typed)
    (agent-shell-turn-jump-next 2)
    (should (= (point) draft))))

(ert-deftest agent-shell-turn-jump-count-past-the-end-stops-on-the-last-turn ()
  "Asking for more turns than remain lands on the furthest one."
  (agent-shell-turn-jump-test--with-chat
    (goto-char (point-max))
    (agent-shell-turn-jump-previous 9)
    (should (= (point) typed))))

(ert-deftest agent-shell-turn-jump-reports-when-no-turn-remains ()
  "With nothing further in that direction, point stays and the user is told."
  (agent-shell-turn-jump-test--with-chat
    (goto-char typed)
    (should-error (agent-shell-turn-jump-previous) :type 'user-error)
    (should (= (point) typed))
    (goto-char draft)
    (should-error (agent-shell-turn-jump-next) :type 'user-error)
    (should (= (point) draft))))

(provide 'agent-shell-turn-jump-test)
;;; agent-shell-turn-jump-test.el ends here
