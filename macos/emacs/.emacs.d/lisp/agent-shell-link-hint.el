;;; agent-shell-link-hint.el --- Hint rendered agent links -*- lexical-binding: t; -*-

(require 'link-hint)
(require 'stage-links)

(declare-function agent-shell-markdown--open-link "agent-shell-markdown" (url))
(declare-function mr-x/markdown-mermaid-pop-out nil (source))
(declare-function mr-x/pr-review-url-p "pr-workflow" (url))
(declare-function mr-x/link-hint--page-file "init" (target))

(defface mr-x/agent-shell-special-link
  '((t :inherit link :foreground "#83a598"))
  "Links with a special destination through `SPC f'."
  :group 'link-hint)

(defun mr-x/agent-shell-special-link-p (target)
  "Whether TARGET uses a special `SPC f' destination.
Use the routing predicates for Stage, Diff Haven and local HTML previews.
An unavailable classifier must not interrupt rendering a response."
  (save-match-data
    (ignore-errors
      (and (stringp target)
           (or (mr-x/stage-link-p target)
               (and (string-match-p "\\`https?://.*/pulls?/" target)
                    (require 'pr-workflow nil t)
                    (mr-x/pr-review-url-p target))
               (and (fboundp 'mr-x/link-hint--page-file)
                    (mr-x/link-hint--page-file target)))))))

(cl-defun mr-x/agent-shell-link-color (&key start end url &allow-other-keys)
  "Color the rendered link from START to END according to URL's destination."
  (mr-x/agent-shell--set-link-color
   start end (mr-x/agent-shell-special-link-p url)))

(defun mr-x/agent-shell--set-link-color (start end special)
  "Set the link face from START to END according to SPECIAL.
Keep emphasis and link behavior intact, including when streaming reapplies
properties to an existing link."
  (let ((pos start))
    (with-silent-modifications
      (while (< pos end)
        (let* ((next (next-single-property-change pos 'face nil end))
               (face (get-text-property pos 'face))
               (faces (remq 'mr-x/agent-shell-special-link
                            (if (and (listp face) (not (keywordp (car face))))
                                (copy-sequence face)
                              (and face (list face))))))
          (put-text-property pos next 'face
                             (if special
                                 (cons 'mr-x/agent-shell-special-link faces)
                               faces))
          (setq pos next))))))

(defun mr-x/agent-shell-refresh-link-colors ()
  "Refresh existing rendered links without rerendering chat contents."
  (interactive)
  (dolist (buffer (buffer-list))
    (with-current-buffer buffer
      (save-restriction
        (widen)
        (let ((pos (point-min))
              ;; Classify repeated destinations only once per buffer.
              (targets (make-hash-table :test #'equal)))
          (while (< pos (point-max))
            (let ((end (next-single-property-change
                        pos 'agent-shell-markdown-url nil (point-max)))
                  (url (get-text-property pos 'agent-shell-markdown-url)))
              (when url
                (let ((special (gethash url targets 'unknown)))
                  (when (eq special 'unknown)
                    (setq special (mr-x/agent-shell-special-link-p url))
                    (puthash url special targets))
                  (mr-x/agent-shell--set-link-color pos end special)))
              (setq pos end))))))))

(with-eval-after-load 'agent-shell-markdown
  (advice-add 'agent-shell-markdown--apply-link-properties :after
              #'mr-x/agent-shell-link-color))

(defun mr-x/agent-shell-mermaid--legacy-source-at-label (pos)
  "Recover Mermaid source at an older rendered code label at POS."
  (when (and (keymapp (get-text-property pos 'keymap))
             (equal (get-text-property pos 'agent-shell-markdown-source) ""))
    (let ((limit (save-excursion
                   (goto-char pos)
                   (forward-line 4)
                   (point))))
      (when-let* ((body-start
                   (text-property-any
                    pos limit 'agent-shell-markdown-source-block-body t))
                  (fenced-source
                   (get-text-property body-start 'agent-shell-markdown-source))
                  ((stringp fenced-source))
                  ((let ((case-fold-search t))
                     (string-match-p
                      "\\`[[:blank:]]*```+[[:blank:]]*mermaid[[:blank:]]*\n"
                      fenced-source)))
                  (body-end
                   (next-single-property-change
                    body-start 'agent-shell-markdown-source-block-body
                    nil (point-max))))
        (buffer-substring-no-properties body-start body-end)))))

(defun mr-x/agent-shell-mermaid-hint-at-point (&optional pos)
  "Return Mermaid source attached to the rendered label at POS or point."
  (setq pos (or pos (point)))
  (or (get-text-property pos 'mr-x/agent-shell-mermaid-source)
      (mr-x/agent-shell-mermaid--legacy-source-at-label pos)))

(defun mr-x/agent-shell-mermaid-hint-next (bound)
  "Find the next rendered Mermaid label after point and before BOUND."
  (let ((pos (point)))
    (catch 'found
      (while (< (setq pos
                      (min
                       (next-single-property-change
                        pos 'mr-x/agent-shell-mermaid-source nil bound)
                       (next-single-property-change pos 'keymap nil bound)))
                bound)
        (when (mr-x/agent-shell-mermaid-hint-at-point pos)
          (throw 'found pos))))))

(link-hint-define-type 'agent-shell-mermaid
  :next #'mr-x/agent-shell-mermaid-hint-next
  :at-point-p #'mr-x/agent-shell-mermaid-hint-at-point
  :vars '(agent-shell-mode)
  :open #'mr-x/markdown-mermaid-pop-out
  :copy #'kill-new)

(defun mr-x/agent-shell-link-hint-at-point ()
  "Return the rendered agent link destination at point."
  (get-text-property (point) 'agent-shell-markdown-url))

(defun mr-x/agent-shell-link-hint-next (bound)
  "Find the next rendered agent link after point and before BOUND."
  (let ((pos (point)))
    (catch 'found
      (while (< (setq pos (next-single-property-change
                          pos 'agent-shell-markdown-url nil bound)) bound)
        (when (get-text-property pos 'agent-shell-markdown-url)
          (throw 'found pos))))))

(link-hint-define-type 'agent-shell
  :next #'mr-x/agent-shell-link-hint-next
  :at-point-p #'mr-x/agent-shell-link-hint-at-point
  :vars '(agent-shell-mode)
  :open #'agent-shell-markdown--open-link
  :copy #'kill-new)

(add-to-list 'link-hint-types 'link-hint-agent-shell)
(add-to-list 'link-hint-types 'link-hint-agent-shell-mermaid)

(provide 'agent-shell-link-hint)
;;; agent-shell-link-hint.el ends here
