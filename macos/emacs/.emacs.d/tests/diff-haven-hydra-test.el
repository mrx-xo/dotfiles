;;; diff-haven-hydra-test.el --- Preserve normal movement in the review hydra -*- lexical-binding: t; -*-
(require 'ert)
(require 'evil)
(require 'diff-haven-hydra)

(ert-deftest diff-haven-hydra-preserves-normal-navigation ()
  (dolist (mode '(diff-haven-pane-mode diff-haven-panel-mode))
    (with-temp-buffer
      (funcall mode)
      (evil-local-mode 1)
      (evil-normal-state)
      (let* ((buffer (current-buffer))
             (keys '("j" "k" "n" "p"))
             (bindings (lambda ()
                         ;; The hint display can change the current buffer in
                         ;; batch; the command loop reads the pane's own maps.
                         (with-current-buffer buffer
                           (mapcar (lambda (key) (key-binding (kbd key) t)) keys))))
             (before (funcall bindings)))
        (unwind-protect
            (progn
              (hydra-diff-haven/body)
              (dolist (key keys)
                (should-not (lookup-key hydra-diff-haven/keymap (kbd key))))
              (should (equal before (funcall bindings)))
              ;; A normal command runs through the hydra and keeps it open,
              ;; like every other mode hydra (:foreign-keys run).
              (let ((this-command (car before))) (hydra--clearfun))
              (should hydra-curr-map))
          (hydra-keyboard-quit))))))

(ert-deftest diff-haven-hydra-uses-the-session-keys ()
  "Every hydra head for a session key is the key the panes and panel use."
  (dolist (k diff-haven-session-keys)
    (unless (eq (cdr k) 'diff-haven-session-quit) ; `q' leaves the hydra, `Q' quits
      (let ((head (lookup-key hydra-diff-haven/keymap (kbd (car k)))))
        (should (symbolp head))
        (should (string-prefix-p (format "hydra-diff-haven/%s" (cdr k))
                                 (symbol-name head)))))))

(ert-deftest diff-haven-hydra-and-panes-switch-long-lines ()
  (should (string-prefix-p "hydra-diff-haven/diff-haven-session-toggle-long-lines"
                           (symbol-name (lookup-key hydra-diff-haven/keymap (kbd "w")))))
  (dolist (k diff-haven-session-long-line-keys)
    (should (eq (lookup-key (evil-get-auxiliary-keymap diff-haven-pane-mode-map 'normal) (kbd (car k)))
                (cdr k)))))

(ert-deftest diff-haven-session-keys-bind-panes-and-panel ()
  (dolist (map (list diff-haven-pane-mode-map diff-haven-panel-mode-map))
    (dolist (k diff-haven-session-keys)
      (should (eq (lookup-key map (kbd (car k))) (cdr k)))
      (should (eq (lookup-key (evil-get-auxiliary-keymap map 'normal) (kbd (car k)))
                  (cdr k)))))
  ;; `v' is left to Evil so panes can select text for Quick Ask.
  (should-not (lookup-key diff-haven-pane-mode-map (kbd "v"))))

(ert-deftest diff-haven-hydra-starts-the-walkthrough ()
  (should (string-prefix-p "hydra-diff-haven/diff-haven-walkthrough-agent-dwim"
                           (symbol-name (lookup-key hydra-diff-haven/keymap (kbd "W"))))))

(ert-deftest diff-haven-hydra-has-the-pr-actions ()
  (dolist (pair '(("c" . mr-x/review-pr-comment) ("A" . mr-x/review-pr-approve)
                  ("X" . mr-x/review-pr-request-changes) ("m" . mr-x/review-pr-merge)))
    (should (eq (lookup-key hydra-diff-haven/keymap (kbd (car pair)))
                (intern (format "hydra-diff-haven/%s-and-exit" (cdr pair)))))))

(provide 'diff-haven-hydra-test)
