;;; mr-x-review-chat.el --- Personal editing controls for review chat -*- lexical-binding: t; -*-

;; Keep personal Evil/macOS behavior here; Diff Haven owns the draft and
;; sends it through the review thread.  Never insert into another shell.
(require 'cl-lib)
(require 'diff-haven-thread-view)

(defun mr-x/review-chat-smart-insert ()
  "Enter insert state, returning to the draft when reading an answer."
  (interactive)
  (diff-haven-thread-view-input-position)
  (evil-insert-state))

(defun mr-x/review-chat-smart-append ()
  "Append at point in the draft, or at its end when reading an answer."
  (interactive)
  (diff-haven-thread-view-input-position)
  (evil-append 1))

(defun mr-x/review-chat--attachment-directory ()
  "Return a private persistent directory for pasted review attachments."
  (let ((directory (expand-file-name "var/review-chat-attachments/" user-emacs-directory)))
    (make-directory directory t)
    (set-file-modes directory #o700)
    directory))

(defun mr-x/review-chat--file-path (file)
  "Keep FILE accessible under the same copy policy used by agent-shell."
  (let* ((file (expand-file-name file))
         (policy (if (boundp 'agent-shell-macext-file-copy-policy)
                     agent-shell-macext-file-copy-policy 'auto))
         (temporary (if (fboundp 'agent-shell-macext--temp-path-p)
                        (agent-shell-macext--temp-path-p file)
                      (file-in-directory-p file temporary-file-directory)))
         (copy (or temporary (eq policy 'always-copy)
                   (and (eq policy 'auto) (not (file-in-directory-p file default-directory))))))
    (if (and copy (file-regular-p file))
        (let ((target (expand-file-name
                       (file-name-nondirectory file)
                       (make-temp-file (expand-file-name "file-" (mr-x/review-chat--attachment-directory)) t))))
          (copy-file file target)
          target)
      file)))

(defun mr-x/review-chat-insert-files (files)
  "Insert FILES as context in this review draft, without sending anything."
  (diff-haven-thread-view-input-position)
  (require 'agent-shell)
  (insert (agent-shell--get-files-context
           :files (mapcar #'mr-x/review-chat--file-path files))))

(defun mr-x/review-chat-paste (&optional arg)
  "Paste text, Finder files or a clipboard image into this review's draft.
ARG has the same meaning as for `yank'."
  (interactive "P")
  (diff-haven-thread-view-input-position)
  (require 'agent-shell)
  (let* ((macext (and (eq system-type 'darwin) (require 'agent-shell-macext nil t)))
         (files (and macext (agent-shell-macext--clipboard-file-paths)))
         (text (and (not files) (ignore-errors (current-kill 0 t))))
         (path (and text (not (string-empty-p (string-trim text)))
                    (ignore-errors (file-exists-p (string-trim text)))
                    (string-trim text))))
    (cond
     ((or files path) (mr-x/review-chat-insert-files (or files (list path))))
     ((and (display-graphic-p)
           (let ((image (agent-shell--save-clipboard-image
                         :destination-dir (mr-x/review-chat--attachment-directory) :no-error t)))
             (when image (mr-x/review-chat-insert-files (list image)) t))))
     (t (diff-haven-thread-view-yank arg)))))

(defun mr-x/review-chat-drop (urls _action)
  "Attach local file URLS dropped into this review draft."
  (require 'dnd)
  (let ((files (delq nil (mapcar (lambda (url) (dnd-get-local-file-name url t))
                                (if (listp urls) urls (list urls))))))
    (when files (mr-x/review-chat-insert-files files) 'private)))
(put 'mr-x/review-chat-drop 'dnd-multiple-handler t)

(defun mr-x/review-chat-setup ()
  "Install local file-drop handling without changing the current draft."
  (require 'dnd)
  (setq-local dnd-protocol-alist
              (cons '("^file:" . mr-x/review-chat-drop)
                    (remove '("^file:" . mr-x/review-chat-drop) dnd-protocol-alist))))

(defun mr-x/review-chat-bind-keys ()
  "Match agent-shell's editing shortcuts, keeping review actions intact."
  (define-key diff-haven-chat-mode-map [remap yank] #'mr-x/review-chat-paste)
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
                     ("C-c C-u" . diff-haven-thread-view-clear-input)))
    (define-key diff-haven-chat-mode-map (kbd (car binding)) (cdr binding))
    (evil-define-key* '(normal insert) diff-haven-chat-mode-map
      (kbd (car binding)) (cdr binding)))
  (evil-define-key* 'normal diff-haven-chat-mode-map
    (kbd "i") #'mr-x/review-chat-smart-insert
    (kbd "a") #'mr-x/review-chat-smart-append
    (kbd "A") #'mr-x/review-chat-smart-append
    (kbd "o") #'mr-x/review-chat-smart-append
    (kbd "O") #'mr-x/review-chat-smart-append
    (kbd "p") #'mr-x/review-chat-paste))

(with-eval-after-load 'evil (mr-x/review-chat-bind-keys))
(add-hook 'diff-haven-chat-mode-hook #'mr-x/review-chat-setup)

(provide 'mr-x-review-chat)
;;; mr-x-review-chat.el ends here
