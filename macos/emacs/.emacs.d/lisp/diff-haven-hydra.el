;;; diff-haven-hydra.el --- Mode hydra for review panes and files -*- lexical-binding: t; -*-
(require 'hydra)
(require 'diff-haven-panel)
(autoload 'diff-haven-conversation-continue "diff-haven-conversation" nil t)
(autoload 'diff-haven-conversation-hide "diff-haven-conversation" nil t)
(autoload 'diff-haven-walkthrough-agent-dwim "diff-haven-walkthrough-agent" nil t)

(defun diff-haven-hydra--focus (window)
  "Select WINDOW and its frame."
  (unless (window-live-p window) (user-error "Review window is not available"))
  (select-frame-set-input-focus (window-frame window))
  (select-window window))

(defun diff-haven-hydra-files ()
  "Focus this review's files panel."
  (interactive)
  (let ((s (diff-haven-session--require)))
    (diff-haven-panel--refresh s)
    (diff-haven-hydra--focus (get-buffer-window (diff-haven-session-panel s) t))))

(defun diff-haven-hydra-old ()
  "Focus the old source pane."
  (interactive)
  (diff-haven-hydra--focus (diff-haven-session-old-window (diff-haven-session--require))))

(defun diff-haven-hydra-new ()
  "Focus the new source pane."
  (interactive)
  (diff-haven-hydra--focus (diff-haven-session-new-window (diff-haven-session--require))))

(defun diff-haven-hydra-fold ()
  "Fold the file at point in the panel, or the current compared file."
  (interactive)
  (let ((s (diff-haven-session--require)))
    (if (derived-mode-p 'diff-haven-panel-mode)
        (diff-haven-panel-fold)
      (with-current-buffer (diff-haven-session-panel s)
        (save-excursion
          (goto-char (or (text-property-any (point-min) (point-max)
                                            'diff-haven-file (diff-haven-session-current s))
                         (point-min)))
          (diff-haven-panel-fold))))))

(defun diff-haven-hydra-strip ()
  "Toggle the files panel's compact strip from either review surface."
  (interactive)
  (let ((s (diff-haven-session--require)))
    (with-current-buffer (diff-haven-session-panel s)
      (setq diff-haven-panel--collapsed (not diff-haven-panel--collapsed)))
    (diff-haven-panel--refresh s)))

(dolist (command '(mr-x/review-pr-comment mr-x/review-pr-approve
                   mr-x/review-pr-request-changes mr-x/review-pr-merge))
  (autoload command "pr-workflow" nil t))

(defhydra hydra-diff-haven (:hint nil :foreign-keys run)
  "
 Review session
 Hunks               Files               View / ask                        PR
 _C-j_: next hunk      _J_: next file        _f_: files panel                    _c_: comment
 _C-k_: prev hunk      _K_: prev file        _h_: old pane   _l_: new pane         _A_: approve
 _W_: walkthrough      _C-n_: next step      _C-p_: prev step                    _X_: request changes
 _TAB_: fold           _x_: viewed           _a_: Quick Ask  _u_: park             _m_: merge
 _z_: strip            _w_: wrap long lines  _C_: Continue conversation  _H_: hide conversation
 _P_: pause review     _Q_: quit review      _q_: quit hydra"
  ;; Same keys as `diff-haven-session-keys'; diff-haven-hydra-test keeps them equal.
  ("C-j" diff-haven-session-next-hunk)
  ("C-k" diff-haven-session-prev-hunk)
  ("W" diff-haven-walkthrough-agent-dwim :exit t)
  ("C-n" diff-haven-walkthrough-next)
  ("C-p" diff-haven-walkthrough-prev)
  ("J" diff-haven-session-next-file)
  ("K" diff-haven-session-prev-file)
  ("x" diff-haven-session-toggle-viewed)
  ("TAB" diff-haven-hydra-fold)
  ("z" diff-haven-hydra-strip)
  ("C" diff-haven-conversation-continue :exit t)
  ("H" diff-haven-conversation-hide :exit t)
  ("w" diff-haven-session-toggle-long-lines)
  ("f" diff-haven-hydra-files :exit t)
  ("h" diff-haven-hydra-old :exit t)
  ("l" diff-haven-hydra-new :exit t)
  ("a" mr-x/quick-ask :exit t)
  ("u" syzygy-park :exit t)
  ("c" mr-x/review-pr-comment :exit t)
  ("A" mr-x/review-pr-approve :exit t)
  ("X" mr-x/review-pr-request-changes :exit t)
  ("m" mr-x/review-pr-merge :exit t)
  ("P" diff-haven-session-pause :exit t)
  ("Q" diff-haven-session-quit :exit t)
  ("q" nil :exit t))

(provide 'diff-haven-hydra)
