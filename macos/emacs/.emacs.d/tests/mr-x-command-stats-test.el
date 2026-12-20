;;; mr-x-command-stats-test.el --- Tests for the keyfreq view -*- lexical-binding: t; -*-

;; No existing suite covers keyfreq; nothing here is an extension of another case.

(require 'ert)
(require 'cl-lib)
(add-to-list 'load-path (expand-file-name "../lisp" (file-name-directory
                                                     (or load-file-name buffer-file-name))))
(require 'mr-x-command-stats)

(defun mr-x-command-stats-test--table ()
  (let ((table (make-hash-table :test 'equal)))
    (pcase-dolist (`(,mode ,command ,count)
                   '((agent-shell-mode major-pane-next-tab 3000)
                     (org-mode major-pane-next-tab 1000)
                     (org-mode org-cycle 500)
                     (agent-shell-mode mr-x/a-command-with-a-really-long-name-that-cannot-fit 250)
                     (agent-shell-mode orgtbl-self-insert-command 90000)
                     (agent-shell-mode agent-shell-quote-region 4000)
                     (org-mode ultra-scroll 70000)
                     (org-mode evil-next-visual-line 2000)))
      (puthash (cons mode command) count table))
    table))

(ert-deftest mr-x-command-stats-test-kind ()
  (pcase-dolist (`(,command . ,kind)
                 '((orgtbl-self-insert-command . typing) (orgtbl-hijacker-command-109 . typing)
                   (vterm--self-insert . typing) (agent-shell-quote-region . typing)
                   (evil-delete-backward-char-and-join . typing)
                   (ultra-scroll . pointer) (evil-mouse-drag-region . pointer)
                   (handle-switch-frame . pointer) (lsp-ui-doc--handle-mouse-movement . pointer)
                   (evil-previous-visual-line . moving) (vterm-mouse-set-point . pointer)
                   (vertico-next . moving) (dired-previous-line . moving)
                   (evil-window-next . nil) (major-pane-next-tab . nil) (org-cycle . nil)
                   (diff-haven-session-next-hunk . nil) (evil-yank . nil) (mr-x/mon . nil)))
    (should (equal (cons command (mr-x/command-stats--kind command)) (cons command kind)))))

(ert-deftest mr-x-command-stats-test-number ()
  (should (equal (mapcar #'mr-x/command-stats--number '(0 999 1000 1633011))
                 '("0" "999" "1,000" "1,633,011"))))

(ert-deftest mr-x-command-stats-test-summary ()
  (let ((all (mr-x/command-stats--summary (mr-x-command-stats-test--table)))
        (org (mr-x/command-stats--summary (mr-x-command-stats-test--table) 'org-mode)))
    (should (= (plist-get all :total) 170750))
    (should (equal (plist-get all :commands)
                   '((major-pane-next-tab . 4000) (org-cycle . 500)
                     (mr-x/a-command-with-a-really-long-name-that-cannot-fit . 250))))
    (should (equal (plist-get all :modes) '((agent-shell-mode . 3250) (org-mode . 1500))))
    (should (equal (plist-get all :background)
                   '((typing . 94000) (pointer . 70000) (moving . 2000))))
    (should (equal (plist-get org :commands) '((major-pane-next-tab . 1000) (org-cycle . 500))))))

(ert-deftest mr-x-command-stats-test-render ()
  "Every line fits the window, and rows carry the command they describe."
  (dolist (width '(38 43 100))
    (with-temp-buffer
      (mr-x/command-stats--insert (mr-x-command-stats-test--table) nil width nil)
      (let ((text (buffer-string)))
        (dolist (line (split-string text "\n"))
          (should (<= (string-width line) width)))
        (should (string-match-p "4,000" text))
        (should-not (string-match-p "ultra-scroll" text)))
      (goto-char (point-min))
      (search-forward "major-pane-next-tab")
      (should (eq (get-text-property (1- (point)) 'mr-x/command-stats-command)
                  'major-pane-next-tab))))
  (with-temp-buffer                     ; personal prefix dropped, real command kept
    (mr-x/command-stats--insert (mr-x-command-stats-test--table) nil 100 nil)
    (goto-char (point-min))
    (search-forward " a-command-with-a-really-long-name-that-cannot-fit")
    (should (eq (get-text-property (1- (point)) 'mr-x/command-stats-command)
                'mr-x/a-command-with-a-really-long-name-that-cannot-fit)))
  (with-temp-buffer
    (mr-x/command-stats--insert (mr-x-command-stats-test--table) nil 100 t)
    (should (string-match-p "ultra-scroll" (buffer-string))))
  (with-temp-buffer                     ; nothing recorded yet
    (mr-x/command-stats--insert (make-hash-table :test 'equal) nil 43 nil)
    (should (string-match-p "Nothing recorded" (buffer-string)))))

;;; mr-x-command-stats-test.el ends here
