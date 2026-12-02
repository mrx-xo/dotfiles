;;; agent-shell-hidden-test.el --- Hidden sessions stay out of the manager and attention lists -*- lexical-binding: t; -*-

;; The agent-shell manager and agent-shell-attention are external packages
;; that list every agent-shell buffer.  emacs.org filters their lists with
;; advice; these tests run the filter functions on fake buffers.  No existing
;; manager or attention test exists (major-pane-attention-test.el covers the
;; pane's own queue), hence this file.

(require 'ert)
(require 'cl-lib)
(require 'major-pane)

(defun agent-shell-hidden-test--load-emacs-org-defuns (&rest names)
  "Evaluate the top-level `defun' of each of NAMES from emacs.org."
  (with-temp-buffer
    (setq-local lexical-binding t)
    (insert-file-contents
     (expand-file-name "../emacs.org" (file-name-directory (or load-file-name buffer-file-name))))
    (dolist (name names)
      (goto-char (point-min))
      (search-forward (format "(defun %s " name))
      (goto-char (match-beginning 0))
      (eval (read (current-buffer)) t))))

(agent-shell-hidden-test--load-emacs-org-defuns
 'mr-x/agent-shell-hidden-p
 'mr-x/agent-shell-manager-hide-excluded
 'mr-x/agent-shell-skip-hidden
 'mr-x/agent-shell-attention-hide-pending
 'mr-x/agent-shell-attention-hide-buffers)

(defmacro agent-shell-hidden-test--with-chats (&rest body)
  "Bind `hidden', `ejected' and `plain' to buffers marked t, `ejected' and nil."
  (declare (indent 0))
  `(let ((hidden (generate-new-buffer " *hid-hidden*"))
         (ejected (generate-new-buffer " *hid-ejected*"))
         (plain (generate-new-buffer " *hid-plain*")))
     (unwind-protect
         (progn
           (with-current-buffer hidden (setq-local major-pane--excluded t))
           (with-current-buffer ejected (setq-local major-pane--excluded 'ejected))
           ,@body)
       (mapc #'kill-buffer (list hidden ejected plain)))))

(ert-deftest agent-shell-hidden-p-is-true-only-for_deliberately_hidden_buffers ()
  (agent-shell-hidden-test--with-chats
    (should (mr-x/agent-shell-hidden-p hidden))
    (should-not (mr-x/agent-shell-hidden-p ejected))
    (should-not (mr-x/agent-shell-hidden-p plain))))

(ert-deftest agent-shell-manager-list-drops-hidden-sessions ()
  "Entries of hidden buffers go, and a group left empty goes with them."
  (agent-shell-hidden-test--with-chats
    (let* ((groups (list (cons "proj-a" (list (list hidden [1]) (list ejected [2])))
                         (cons "proj-b" (list (list hidden [3])))
                         (cons "proj-c" (list (list plain [4])))))
           (result (mr-x/agent-shell-manager-hide-excluded groups)))
      (should (equal '("proj-a" "proj-c") (mapcar #'car result)))
      (should (equal (list ejected) (mapcar #'car (cdr (assoc "proj-a" result)))))
      (should (equal (list plain) (mapcar #'car (cdr (assoc "proj-c" result))))))))

;; The attention advice is installed on these functions of agent-shell-attention:
;; `--mark-buffer', `--message', `--mark-busy', `--should-notify-buffer' (all
;; through `mr-x/agent-shell-skip-hidden'), `--pending-live-entries' (hide-pending),
;; `--busy-live-buffers' and `--live-agent-shell-buffers' (hide-buffers), and
;; `mr-x/agent-shell-notify' (skip-hidden).  The tests cover the three advice
;; functions; they take the same shapes the advised functions receive.

(ert-deftest agent-shell-skip-hidden-never-reaches-the-original-for-a-hidden-buffer ()
  "A (BUFFER . ARGS) function is skipped for a hidden buffer and passed through otherwise."
  (agent-shell-hidden-test--with-chats
    (let (seen)
      (let ((orig (lambda (buffer &rest args) (push (cons buffer args) seen) 'ran)))
        (should-not (mr-x/agent-shell-skip-hidden orig hidden "text"))
        (should-not seen)
        (should (eq 'ran (mr-x/agent-shell-skip-hidden orig ejected "a" "b")))
        (should (eq 'ran (mr-x/agent-shell-skip-hidden orig plain)))
        (should (equal (list (list ejected "a" "b") (list plain)) (reverse seen)))))))

(ert-deftest agent-shell-attention-pending-entries-drop-hidden-sessions ()
  "`--pending-live-entries' is an alist of (BUFFER . ENTRY)."
  (agent-shell-hidden-test--with-chats
    (should (equal (list ejected plain)
                   (mapcar #'car (mr-x/agent-shell-attention-hide-pending
                                  (list (cons hidden 'e1) (cons ejected 'e2) (cons plain 'e3))))))))

(ert-deftest agent-shell-attention-buffer-lists-drop-hidden-sessions ()
  "`--busy-live-buffers' and `--live-agent-shell-buffers' return plain buffer lists."
  (agent-shell-hidden-test--with-chats
    (should (equal (list ejected plain)
                   (mr-x/agent-shell-attention-hide-buffers (list hidden ejected plain))))))

(ert-deftest agent-shell-hidden-p-is-nil-without-major-pane-or-a-live-buffer ()
  (agent-shell-hidden-test--with-chats
    (let ((dead (generate-new-buffer " *hid-dead*")))
      (kill-buffer dead)
      (should-not (mr-x/agent-shell-hidden-p dead))
      (should-not (mr-x/agent-shell-hidden-p nil)))
    ;; Unbound in this buffer only (it is automatically buffer-local), as when
    ;; major-pane is not loaded.
    (with-temp-buffer
      (makunbound 'major-pane--excluded)
      (should-not (boundp 'major-pane--excluded))
      (should-not (mr-x/agent-shell-hidden-p hidden)))
    (should (mr-x/agent-shell-hidden-p hidden))))

(provide 'agent-shell-hidden-test)
;;; agent-shell-hidden-test.el ends here
