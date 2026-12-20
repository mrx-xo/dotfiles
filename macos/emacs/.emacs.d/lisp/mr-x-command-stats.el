;;; mr-x-command-stats.el --- A readable view of keyfreq's counts -*- lexical-binding: t; -*-

;; keyfreq counts every command; `keyfreq-show' prints them as plain text,
;; with typing and scrolling burying everything else.  This shows the same
;; data as sections with bars, and folds typing, mouse and cursor movement
;; into one summary.  emacs.org points `keyfreq-show' here.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(defvar keyfreq-table)
(declare-function keyfreq-table-load "keyfreq" (table))
(declare-function evil-define-key* "evil-core")

(defgroup mr-x/command-stats nil "A readable view of command counts." :group 'convenience)

(defface mr-x/command-stats-title '((t :inherit font-lock-function-name-face :weight bold :height 1.3))
  "Title.")
(defface mr-x/command-stats-heading '((t :inherit warning :weight bold)) "Section headings.")
(defface mr-x/command-stats-count '((t :inherit font-lock-string-face)) "Counts.")
(defface mr-x/command-stats-bar '((t :inherit org-level-1 :weight normal :height 1.0)) "Filled bar.")
(defface mr-x/command-stats-track '((t :inherit shadow)) "Empty part of a bar.")
(defface mr-x/command-stats-mine '((t :inherit font-lock-function-name-face)) "Your own commands.")

(defvar mr-x/command-stats-own-regexp "\\`\\(?:mr-x\\|my\\)/"
  "Commands from the personal config.")

(defvar mr-x/command-stats-kinds
  '((pointer . "mouse\\|wheel\\|ultra-scroll\\|scroll-intercept\\|\\`handle-\\(?:switch\\|select\\|focus\\)")
    ;; agent-shell's `r' is `agent-shell-quote-region', which types an r at the prompt.
    (typing . "self-insert\\|\\`orgtbl-hijacker\\|insert-char\\|\\`agent-shell-quote-region\\'\\|\\`\\(?:org-\\)?\\(?:newline\\|return\\)\\'\\|delete-\\(?:backward-\\)?char\\|send-backspace\\|\\`ignore")
    (moving . "\\`evil-\\(?:next\\|previous\\|forward\\|backward\\|goto\\|scroll\\|normal-state\\|visual\\|exit-visual\\|append\\|insert\\|beginning\\|end\\|first\\|last\\)\\|\\`\\(?:vertico\\|dired\\|corfu\\)-\\(?:next\\|previous\\)\\|\\`\\(?:left\\|right\\|forward\\|backward\\)-\\(?:char\\|word\\)\\'"))
  "Alist of KIND to a regexp for commands that are background noise.")

(defvar mr-x/command-stats-kind-labels
  '((typing . "Typing") (pointer . "Mouse and scrolling") (moving . "Moving the cursor")))

(defvar-local mr-x/command-stats--mode nil "Major mode the view is limited to, or nil.")
(defvar-local mr-x/command-stats--all nil "Non-nil when background commands are listed too.")

;;; Data

(defun mr-x/command-stats--kind (command)
  "The background kind of COMMAND, or nil when it is worth listing."
  (let ((name (symbol-name command)))
    (car (seq-find (lambda (k) (string-match-p (cdr k) name)) mr-x/command-stats-kinds))))

(defun mr-x/command-stats--number (n)
  "N with thousands separators."
  (let ((s (number-to-string n)))
    (while (string-match "\\`\\([0-9]+\\)\\([0-9]\\{3\\}\\)" s)
      (setq s (replace-match "\\1,\\2" t nil s)))
    s))

(defun mr-x/command-stats--sorted (hash)
  "HASH as an alist, largest count first."
  (let (rows)
    (maphash (lambda (k v) (push (cons k v) rows)) hash)
    (sort rows (lambda (a b) (if (= (cdr a) (cdr b))
                                 (string< (car a) (car b))
                               (> (cdr a) (cdr b)))))))

(defun mr-x/command-stats--summary (table &optional mode all)
  "Summarise keyfreq TABLE, limited to MODE when given.
ALL keeps typing, mouse and movement in the lists."
  (let ((commands (make-hash-table)) (modes (make-hash-table))
        (background (make-hash-table)) (total 0))
    (maphash
     (lambda (key count)
       (when (or (null mode) (eq (car key) mode))
         (cl-incf total count)
         (let ((kind (mr-x/command-stats--kind (cdr key))))
           (when kind (cl-incf (gethash kind background 0) count))
           (when (or all (null kind))
             (cl-incf (gethash (cdr key) commands 0) count)
             (cl-incf (gethash (car key) modes 0) count)))))
     table)
    (list :total total
          :commands (mr-x/command-stats--sorted commands)
          :modes (mr-x/command-stats--sorted modes)
          :background (mr-x/command-stats--sorted background))))

(defun mr-x/command-stats--table ()
  "Saved counts plus those not written to disk yet."
  (require 'keyfreq)
  (let ((table (copy-hash-table keyfreq-table)))
    (keyfreq-table-load table)
    table))

;;; Rendering

(defun mr-x/command-stats--bar (count max width)
  "A WIDTH-column bar for COUNT out of MAX."
  (let ((filled (max 1 (min width (round (* width (/ (float count) (max 1 max))))))))
    (concat (propertize (make-string filled ?━) 'face 'mr-x/command-stats-bar)
            (propertize (make-string (- width filled) ?─) 'face 'mr-x/command-stats-track))))

(defun mr-x/command-stats--label (symbol)
  "SYMBOL's name without the personal prefix; its colour says it is yours."
  (replace-regexp-in-string mr-x/command-stats-own-regexp "" (symbol-name symbol)))

(defun mr-x/command-stats--section (title rows width &optional property)
  "Insert TITLE and ROWS, an alist of symbol to count, in WIDTH columns.
PROPERTY is the text property that carries each row's symbol."
  (when rows
    (insert "\n " (propertize title 'face 'mr-x/command-stats-heading) "\n")
    (let* ((max (apply #'max (mapcar #'cdr rows)))
           (digits (length (mr-x/command-stats--number max)))
           (longest (apply #'max (mapcar (lambda (r) (length (mr-x/command-stats--label (car r)))) rows)))
           ;; Names come first: a narrow window shortens the bar before a name.
           (bar (max 5 (min 30 (- width digits 5 longest))))
           (name-width (min longest (- width digits 5 bar))))
      (pcase-dolist (`(,symbol . ,count) rows)
        (let* ((name (symbol-name symbol))
               (label (mr-x/command-stats--label symbol))
               (start (point)))
          (insert " "
                  (propertize (string-pad (truncate-string-to-width label name-width nil nil "…") name-width)
                              'face (if (string-match-p mr-x/command-stats-own-regexp name)
                                        'mr-x/command-stats-mine 'default))
                  "  "
                  (propertize (string-pad (mr-x/command-stats--number count) digits nil t)
                              'face 'mr-x/command-stats-count)
                  "  " (mr-x/command-stats--bar count max bar))
          (add-text-properties start (point) (list (or property 'ignore) symbol 'help-echo name))
          (insert "\n"))))))

(defun mr-x/command-stats--insert (table mode width all)
  "Insert the view of TABLE for MODE (nil: every mode) in WIDTH columns.
ALL lists typing, mouse and movement too."
  (let* ((data (mr-x/command-stats--summary table mode all))
         (commands (plist-get data :commands))
         (total (plist-get data :total))
         (listed (apply #'+ (mapcar #'cdr commands))))
    (insert "\n " (propertize "Command stats" 'face 'mr-x/command-stats-title) "\n")
    (when mode
      (insert " " (propertize (truncate-string-to-width (format "only %s" mode) (- width 2) nil nil "…")
                              'face 'warning) "\n"))
    (if (zerop total)
        (insert "\n " (propertize "Nothing recorded here yet." 'face 'shadow) "\n")
      (insert " " (propertize (mr-x/command-stats--number total) 'face 'mr-x/command-stats-count)
              " in all\n "
              (propertize (mr-x/command-stats--number listed) 'face 'mr-x/command-stats-count)
              (if all " listed\n" " without the noise\n"))
      (unless mode
        (mr-x/command-stats--section "Where" (seq-take (plist-get data :modes) 6) width
                                     'mr-x/command-stats-mode))
      (mr-x/command-stats--section "Most used" (seq-take commands 25) width
                                   'mr-x/command-stats-command)
      (mr-x/command-stats--section
       "Your own"
       (seq-take (seq-filter (lambda (r) (string-match-p mr-x/command-stats-own-regexp
                                                         (symbol-name (car r))))
                             commands)
                 12)
       width 'mr-x/command-stats-command)
      (unless all
        (insert "\n " (propertize "Noise, not listed" 'face 'mr-x/command-stats-heading) "\n")
        (pcase-dolist (`(,kind . ,count) (plist-get data :background))
          (insert " " (propertize (string-pad (alist-get kind mr-x/command-stats-kind-labels) 21)
                                  'face 'shadow)
                  (propertize (string-pad (mr-x/command-stats--number count) 11 nil t) 'face 'shadow)
                  "\n"))))
    (insert "\n")
    (pcase-dolist (`(,key . ,what) `(("RET" . "open row") ("m" . "pick a mode")
                                     ("a" . ,(if all "hide noise" "show noise"))
                                     ("gr" . "refresh") ("q" . "quit")))
      (insert " " (propertize (string-pad key 4) 'face 'mr-x/command-stats-count)
              (propertize what 'face 'shadow) "\n"))))

;;; Commands

(defvar mr-x/command-stats-keys
  '(("RET" . mr-x/command-stats-open) ("m" . mr-x/command-stats-pick-mode)
    ("a" . mr-x/command-stats-toggle-noise) ("gr" . revert-buffer) ("q" . quit-window))
  "Keys of the stats buffer, for Emacs and for Evil's normal state.")

(defvar mr-x/command-stats-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map "g" nil)
    (dolist (k mr-x/command-stats-keys) (define-key map (kbd (car k)) (cdr k)))
    map))

(define-derived-mode mr-x/command-stats-mode special-mode "Stats"
  "View of the command counts keyfreq records."
  (setq truncate-lines t)
  (setq-local revert-buffer-function (lambda (&rest _) (mr-x/command-stats--render))))

(with-eval-after-load 'evil
  (dolist (k mr-x/command-stats-keys)
    (evil-define-key* 'normal mr-x/command-stats-mode-map (kbd (car k)) (cdr k))))

(defun mr-x/command-stats--render ()
  "Redraw the current stats buffer for the window showing it."
  (let ((inhibit-read-only t)
        (window (get-buffer-window)))
    (erase-buffer)
    (mr-x/command-stats--insert (mr-x/command-stats--table) mr-x/command-stats--mode
                                (max 38 (min 100 (1- (if window (window-body-width window) 80))))
                                mr-x/command-stats--all)
    (goto-char (point-min))))

(defun mr-x/command-stats-open ()
  "On a command, describe it and its keys; on a mode, show only that mode."
  (interactive)
  (if-let* ((command (get-text-property (point) 'mr-x/command-stats-command)))
      (if (fboundp command)
          (describe-function command)
        (message "%s no longer exists" command))
    (if-let* ((mode (get-text-property (point) 'mr-x/command-stats-mode)))
        (progn (setq mr-x/command-stats--mode mode) (mr-x/command-stats--render))
      (message "No command on this line"))))

(defun mr-x/command-stats-pick-mode (mode)
  "Limit the view to MODE; an empty answer shows every mode."
  (interactive
   (let (modes)
     (maphash (lambda (k _) (cl-pushnew (car k) modes)) (mr-x/command-stats--table))
     (list (completing-read "Only mode (empty for all): "
                            (cons "" (sort (mapcar #'symbol-name modes) #'string<)) nil t))))
  (setq mr-x/command-stats--mode (unless (string-empty-p mode) (intern mode)))
  (mr-x/command-stats--render))

(defun mr-x/command-stats-toggle-noise ()
  "Show or hide typing, mouse and cursor movement."
  (interactive)
  (setq mr-x/command-stats--all (not mr-x/command-stats--all))
  (mr-x/command-stats--render))

;;;###autoload
(defun mr-x/command-stats (&optional mode)
  "Show how often each command has been used, most used first.
With a prefix argument, limit it to the current major MODE."
  (interactive (list (and current-prefix-arg major-mode)))
  (pop-to-buffer (get-buffer-create "*command stats*"))
  (mr-x/command-stats-mode)
  (setq mr-x/command-stats--mode mode)
  (mr-x/command-stats--render))

(provide 'mr-x-command-stats)
;;; mr-x-command-stats.el ends here
