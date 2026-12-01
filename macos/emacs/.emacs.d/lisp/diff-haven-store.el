;;; diff-haven-store.el --- Pause, resume and remember review sessions -*- lexical-binding: t; -*-
;;; Commentary:
;; A paused review is a record: the source's recipe, every loaded file's
;; text, viewed marks by path, and where you were.  Records live in memory
;; and on disk, one per PR or range, so a review survives a restart and
;; resumes on exactly the snapshot you left.
;;; Code:
(require 'cl-lib)
(require 'subr-x)
(require 'seq)
(require 'diff-haven-session)
(require 'diff-haven-panel)

(defcustom diff-haven-store-directory (locate-user-emacs-file "var/review-sessions/")
  "Where paused reviews are saved, one file per review."
  :type 'directory :group 'diff-haven)

(defcustom diff-haven-store-autosave-interval 60
  "Seconds between saves of the live review, so a crash loses little."
  :type 'natnum :group 'diff-haven)

(defcustom diff-haven-session-keep-on-quit nil
  "Keep a review's saved record when it quits, not only when it pauses."
  :type 'boolean :group 'diff-haven)

(defvar diff-haven-store--memory (make-hash-table :test #'equal) "Records by review key.")
(defvar diff-haven-store--timer nil)
(defvar diff-haven-store-restored-functions nil
  "Called with SESSION and RECORD after a review is restored.")

(defconst diff-haven-store--file-keys
  '(:path :old-path :kind :binary :unchanged :mode :blobs :index-blob :old-text :new-text)
  "File plist keys a record keeps.  Rows, renders and caches are rebuilt.")

(defun diff-haven-store--file (file)
  (let (out)
    (dolist (k diff-haven-store--file-keys)
      (when-let ((v (plist-get file k)))
        (setq out (plist-put out k (if (stringp v) (substring-no-properties v) v)))))
    out))

(defun diff-haven-store--bare (file)
  "FILE without its saved texts: what the session's file list holds."
  (cl-loop for (k v) on file by #'cddr
           unless (memq k '(:old-text :new-text)) append (list k v)))

(defun diff-haven-store--panel (session)
  (let ((b (diff-haven-session-panel session)))
    (when (buffer-live-p b)
      (list :toggled (buffer-local-value 'diff-haven-panel--toggled b)
            :collapsed (buffer-local-value 'diff-haven-panel--collapsed b)))))

(defun diff-haven-store-record (session)
  "SESSION as a record that `diff-haven-store-restore' can bring back."
  (let* ((source (diff-haven-session-source session))
         (recipe (or (diff-haven-source-recipe source)
                     (user-error "This review cannot be saved: its source has no recipe")))
         (files (diff-haven-session-files session)))
    (list :version 1
          :key (diff-haven-source-key recipe)
          :recipe recipe
          :title (diff-haven-source-title source)
          :subtitle (diff-haven-source-subtitle source)
          :range-label (diff-haven-source-range-label source)
          :old-label (diff-haven-source-old-label source)
          :new-label (diff-haven-source-new-label source)
          :directory (diff-haven-session-directory session)
          :paused-at (float-time)
          :files (mapcar #'diff-haven-store--file files)
          :viewed (mapcar (lambda (i) (plist-get (aref files i) :path)) (diff-haven-session-viewed session))
          :current-path (plist-get (aref files (diff-haven-session-current session)) :path)
          :hunk (diff-haven-session-hunk session)
          :panes (diff-haven-session-pane-state session)
          :panel (diff-haven-store--panel session)
          ;; A request still waiting on its reply is kept too: its reply
          ;; finds the resumed review by the :request token.
          :walkthrough (let ((w (diff-haven-session-walkthrough session)))
                         (and (or (plist-get w :steps) (plist-get w :request)) w))
          :comments (diff-haven-session-comments session)
          :extensions (copy-tree (diff-haven-session-extensions session)))))

(defun diff-haven-store--path (key)
  (expand-file-name (concat (md5 key) ".eld") diff-haven-store-directory))

(defun diff-haven-store--write (record)
  "Write RECORD to disk.  A pending walkthrough request stays in memory only:
nothing waits on its reply after a restart."
  (make-directory diff-haven-store-directory t)
  (unless (plist-get (plist-get record :walkthrough) :steps)
    (setq record (plist-put (copy-sequence record) :walkthrough nil)))
  (let ((print-length nil) (print-level nil) (print-circle nil))
    (with-temp-file (diff-haven-store--path (plist-get record :key))
      (setq buffer-file-coding-system 'utf-8-unix)
      (insert ";; -*- coding: utf-8-unix -*-\n")
      (prin1 record (current-buffer))
      (insert "\n"))))

(defun diff-haven-store--read (file)
  "The record in FILE, or nil with a message when it cannot be read."
  (condition-case err
      (with-temp-buffer
        (let ((coding-system-for-read 'utf-8-unix)) (insert-file-contents file))
        (let ((record (read (current-buffer))))
          (unless (and (listp record) (eql (plist-get record :version) 1)
                       (stringp (plist-get record :key)))
            (error "Not a saved review"))
          record))
    (error (message "Review: skipping unreadable saved review %s (%s)"
                    (abbreviate-file-name file) (error-message-string err))
           nil)))

(defun diff-haven-store-save (session)
  "Save SESSION to memory and disk; return the record."
  (let ((record (diff-haven-store-record session)))
    (puthash (plist-get record :key) record diff-haven-store--memory)
    (diff-haven-store--write record)
    record))

(defun diff-haven-store-load (key)
  "The record for KEY: memory first, then disk."
  (or (gethash key diff-haven-store--memory)
      (let ((file (diff-haven-store--path key)))
        (and (file-readable-p file) (diff-haven-store--read file)))))

(defun diff-haven-store-list ()
  "Every saved record, newest first.  Memory wins over disk for a key."
  (let ((seen (make-hash-table :test #'equal)) out)
    (maphash (lambda (key record) (puthash key t seen) (push record out)) diff-haven-store--memory)
    (when (file-directory-p diff-haven-store-directory)
      (dolist (file (directory-files diff-haven-store-directory t "\\.eld\\'"))
        (when-let ((record (diff-haven-store--read file)))
          (unless (gethash (plist-get record :key) seen)
            (puthash (plist-get record :key) t seen)
            (push record out)))))
    (sort out (lambda (a b) (> (plist-get a :paused-at) (plist-get b :paused-at))))))

(defun diff-haven-store-drop (key)
  "Forget the saved record for KEY."
  (remhash key diff-haven-store--memory)
  (let ((file (diff-haven-store--path key)))
    (when (file-exists-p file) (delete-file file))))

;;;; Rebuilding

(defun diff-haven-store--live-source (recipe files)
  "A live source for RECIPE, pinned to its saved revisions where it can be, or nil."
  (ignore-errors
    (pcase (plist-get recipe :kind)
      ('git-range
       (let ((revs (plist-get recipe :revs)))
         (diff-haven-source-git-range (plist-get recipe :directory)
                                  (if (and (stringp (car revs)) (stringp (cdr revs)))
                                      (format "%s..%s" (car revs) (cdr revs))
                                    (plist-get recipe :range)))))
      ('forgejo (diff-haven-source-forgejo-pr (plist-get recipe :host) (plist-get recipe :owner)
                                          (plist-get recipe :repo) (plist-get recipe :number)
                                          files (plist-get recipe :title)))
      ('github (diff-haven-source-github-pr (plist-get recipe :directory) (plist-get recipe :owner)
                                        (plist-get recipe :name) (plist-get recipe :number)
                                        :title (plist-get recipe :title)
                                        :base-ref (plist-get recipe :base-ref)
                                        :head-ref (plist-get recipe :head-ref)
                                        :base-rev (plist-get recipe :base-rev)
                                        :head-rev (plist-get recipe :head-rev))))))

(defun diff-haven-store-source (record)
  "A source that serves RECORD's saved texts, and the live source for the rest."
  (let* ((recipe (plist-get record :recipe))
         (files (plist-get record :files))
         (bare (mapcar #'diff-haven-store--bare files))
         (live nil))
    (cl-flet ((live () (or live (setq live (or (diff-haven-store--live-source recipe bare) :none)))))
      (make-diff-haven-source
       :name (if (eq (plist-get recipe :kind) 'git-range) "git" (format "%s" (plist-get recipe :kind)))
       :title (plist-get record :title) :subtitle (plist-get record :subtitle)
       :range-label (plist-get record :range-label)
       :old-label (plist-get record :old-label) :new-label (plist-get record :new-label)
       :number (plist-get recipe :number)
       :directory (or (plist-get record :directory) (plist-get recipe :directory) default-directory)
       :recipe recipe
       :files (lambda () (copy-tree bare))
       :text (lambda (file side callback)
               (let* ((saved (seq-find (lambda (f) (equal (plist-get f :path) (plist-get file :path))) files))
                      (text (plist-get saved (if (eq side 'old) :old-text :new-text))))
                 (cond (text (funcall callback text))
                       ((eq (live) :none)
                        (funcall callback nil (format "%s was not loaded before the pause, and its source is gone"
                                                      (plist-get file :path))))
                       (t (funcall (diff-haven-source-text (live)) file side callback)))))
       :origin (lambda (file start end)
                 (if (eq (live) :none)
                     (list :label (format "%s:%d" (plist-get file :path) start) :link nil :url nil)
                   (funcall (diff-haven-source-origin (live)) file start end)))))))

(defun diff-haven-store--index (session path)
  (cl-position path (diff-haven-session-files session) :key (lambda (f) (plist-get f :path)) :test #'equal))

(defun diff-haven-store-restore (record)
  "Start a review on RECORD's snapshot, where it was left.  Return the session.
If restoring signals, RECORD is put back in memory and on disk first: a
start that fails quits, and that quit drops the record."
  ;; Older PR keys omitted the forge host.  Upgrade only this exact saved
  ;; recipe, retaining the old file as a non-listed recovery copy.
  (let* ((old-key (plist-get record :key))
         (key (diff-haven-source-key (plist-get record :recipe))))
    (unless (equal old-key key)
      (setq record (plist-put (copy-tree record) :key key))
      (diff-haven-store--write record)
      (puthash key record diff-haven-store--memory)
      (remhash old-key diff-haven-store--memory)
      (let ((old-file (diff-haven-store--path old-key)))
        (when (file-exists-p old-file)
          (rename-file old-file (make-temp-name (concat old-file ".legacy-")))))))
  (condition-case err
      (let* ((session (diff-haven-session-start (diff-haven-store-source record))))
        (setf (diff-haven-session-viewed session)
              (delq nil (mapcar (lambda (p) (diff-haven-store--index session p)) (plist-get record :viewed)))
              (diff-haven-session-walkthrough session) (plist-get record :walkthrough)
              (diff-haven-session-comments session) (plist-get record :comments)
              (diff-haven-session-extensions session) (copy-tree (plist-get record :extensions)))
        (diff-haven-panel-open session)
        (when-let ((panel (plist-get record :panel))
                   (buffer (diff-haven-session-panel session)))
          (with-current-buffer buffer
            (setq diff-haven-panel--toggled (plist-get panel :toggled)
                  diff-haven-panel--collapsed (plist-get panel :collapsed))))
        (diff-haven-session-show (or (diff-haven-store--index session (plist-get record :current-path)) 0)
                             (plist-get record :hunk))
        (diff-haven-session-restore-pane-state session (plist-get record :panes))
        (run-hook-with-args 'diff-haven-store-restored-functions session record)
        (diff-haven-store--check-moved session record)
        session)
    (error
     (puthash (plist-get record :key) record diff-haven-store--memory)
     (diff-haven-store--write record)
     (signal (car err) (cdr err)))))

;;;; Moved on since the pause

(defun diff-haven-store--worktree-changed-p (record)
  "Non-nil when a saved working-tree text differs from the file on disk."
  (let ((dir (plist-get (plist-get record :recipe) :directory)))
    (seq-some (lambda (file)
                (let ((text (plist-get file :new-text))
                      (name (expand-file-name (concat "./" (plist-get file :path)) dir)))
                  (and text
                       (not (equal text (if (file-regular-p name)
                                            (with-temp-buffer
                                              (let ((coding-system-for-read 'utf-8-unix))
                                                (insert-file-contents name))
                                              (buffer-string))
                                          ""))))))
              (plist-get record :files))))

(defun diff-haven-store-moved-p (record callback)
  "Call CALLBACK with a notice when RECORD's live source has moved on, else nil."
  (let ((recipe (plist-get record :recipe)))
    (pcase (plist-get recipe :kind)
      ('git-range
       (funcall callback
                (condition-case err
                    (let* ((saved (plist-get recipe :revs))
                           (now (diff-haven-source--git-revs (plist-get recipe :directory)
                                                         (plist-get recipe :range))))
                      (cond ((and saved (not (equal now saved)))
                             (format "%s moved since the pause" (or (plist-get recipe :range) "HEAD")))
                            ((and saved (null (cdr saved)) (diff-haven-store--worktree-changed-p record))
                             "working tree changed since the pause")))
                  (error (format "source unavailable (%s); showing the saved snapshot"
                                 (error-message-string err))))))
      ('forgejo
       (require 'forgejo-api)
       (let ((saved (cadr (plist-get recipe :revs))))
         (if (not saved) (funcall callback nil)
           (forgejo-api-get
            (plist-get recipe :host)
            (format "repos/%s/%s/pulls/%d" (plist-get recipe :owner) (plist-get recipe :repo)
                    (plist-get recipe :number))
            nil
            (lambda (data _headers)
              (let ((head (alist-get 'sha (alist-get 'head data))))
                (funcall callback (and head (not (equal head saved))
                                       (format "PR #%d has new commits since the pause"
                                               (plist-get recipe :number))))))
            :error-callback (lambda (_error) (funcall callback nil))))))
      (_ (funcall callback nil)))))

(defun diff-haven-store--check-moved (session record)
  (diff-haven-store-moved-p
   record
   (lambda (notice)
     (when (and notice (eq session diff-haven-session--current))
       (setf (diff-haven-session-notice session) notice)
       (diff-haven-session--notify session)))))

;;;; Refresh

(defvar diff-haven-store-refresh-functions nil
  "Alist of (KIND . FUNCTION) that open a fresh review for a recipe.
FUNCTION is called with RECIPE and the old RECORD.")

(defvar diff-haven-store-refreshed-functions nil
  "Called with the new SESSION and old RECORD after a successful refresh.")

(defun diff-haven-store-refresh-complete (session record)
  "Carry extensions from RECORD into fresh SESSION, including async sources."
  (when (and (diff-haven-session-p session) (eq session diff-haven-session--current))
    (setf (diff-haven-session-extensions session) (copy-tree (plist-get record :extensions)))
    (setf (diff-haven-session-viewed session)
          (delq nil (mapcar (lambda (path) (diff-haven-store--index session path))
                           (plist-get record :viewed))))
    (diff-haven-session-show (or (diff-haven-store--index session (plist-get record :current-path)) 0)
                         (plist-get record :hunk))
    (run-hook-with-args 'diff-haven-store-refreshed-functions session record))
  session)

(defun diff-haven-store--refresh-git (recipe record)
  (let ((session (diff-haven-session-start (diff-haven-source-git-range (plist-get recipe :directory)
                                                                (plist-get recipe :range)))))
    (setf (diff-haven-session-viewed session)
          (delq nil (mapcar (lambda (p) (diff-haven-store--index session p)) (plist-get record :viewed))))
    (diff-haven-panel-open session)
    (diff-haven-session-show (or (diff-haven-store--index session (plist-get record :current-path)) 0)
                         (plist-get record :hunk))
    session))

(add-to-list 'diff-haven-store-refresh-functions (cons 'git-range #'diff-haven-store--refresh-git))

(defun diff-haven-session-refresh ()
  "Reload this review from its live source, keeping viewed marks and place by path."
  (interactive)
  (let* ((s (diff-haven-session--require))
         (recipe (diff-haven-source-recipe (diff-haven-session-source s)))
         (refresh (alist-get (plist-get recipe :kind) diff-haven-store-refresh-functions)))
    (unless refresh (user-error "This review cannot be refreshed"))
    (let ((record (diff-haven-store-save s)))
      ;; Quit as a pause: the saved record must outlive a refresher that fails.
      (let ((diff-haven-session--pausing t)) (diff-haven-session-quit))
      (let ((fresh (funcall refresh recipe record)))
        (when (diff-haven-session-p fresh) (diff-haven-store-refresh-complete fresh record))
        fresh))))

;;;; Commands

(defun diff-haven-store-open (source)
  "Review SOURCE: resume its saved record if one exists, else start it afresh.
Either way the review comes up with its panel.  Return the session."
  (let* ((recipe (diff-haven-source-recipe source))
         (saved (and recipe
                     (or (diff-haven-store-load (diff-haven-source-key recipe))
                         ;; Legacy forge keys omitted the host.  Recover only
                         ;; when the saved recipe proves this is the same target.
                         (seq-find (lambda (record)
                                     (equal (diff-haven-source-key recipe)
                                            (diff-haven-source-key (plist-get record :recipe))))
                                   (diff-haven-store-list))))))
    (if saved
        (diff-haven-store-restore saved)
      (when-let ((session (diff-haven-session-start source)))
        (diff-haven-panel-open session)
        session))))

(defun diff-haven-session-pause ()
  "Save this review and close it.  \\[diff-haven-session-resume] brings it back."
  (interactive)
  (let* ((s (diff-haven-session--require))
         (record (diff-haven-store-save s)))
    (let ((diff-haven-session--pausing t)) (diff-haven-session-quit))
    (message "Review paused: %s" (plist-get record :range-label))))

(defun diff-haven-store--describe (record)
  (format "%s  %s  %s  hunk %d  %d/%d viewed  %s"
          (plist-get record :range-label) (or (plist-get record :title) "")
          (plist-get record :current-path) (1+ (or (plist-get record :hunk) 0))
          (length (plist-get record :viewed)) (length (plist-get record :files))
          (format-time-string "%b %d %H:%M" (plist-get record :paused-at))))

(defun diff-haven-session-resume (&optional pick)
  "Return to the live review, or resume the newest paused one.
With PICK (\\[universal-argument]), choose among every paused review."
  (interactive "P")
  (if (and diff-haven-session--current (not pick))
      (progn (diff-haven-session-return) diff-haven-session--current)
    (let* ((records (or (diff-haven-store-list) (user-error "No paused review")))
           (record (if pick
                       (let* ((cands (mapcar (lambda (r) (cons (diff-haven-store--describe r) r)) records))
                              (choice (completing-read "Resume review: " cands nil t)))
                         (cdr (assoc choice cands)))
                     (car records))))
      (when diff-haven-session--current
        (diff-haven-session-pause)
        ;; The pause may have just saved the chosen review; the picker
        ;; listed an older copy of it.
        (setq record (or (diff-haven-store-load (plist-get record :key)) record)))
      (diff-haven-store-restore record))))

;;;; Quit and autosave

(defun diff-haven-store--on-quit (session)
  "Drop SESSION's saved record as it quits, unless it is paused or kept.
When another review replaces it, or it holds a walkthrough, save it
instead, so it can be resumed: a walkthrough is the agent's work."
  (when-let ((recipe (diff-haven-source-recipe (diff-haven-session-source session))))
    (cond
     (diff-haven-session--pausing nil)
     ((or diff-haven-session--replacing
          (diff-haven-session-extensions session)
          (plist-get (diff-haven-session-walkthrough session) :steps))
      (condition-case err (diff-haven-store-save session)
        (error (message "Review: could not save the review as it quits: %s"
                        (error-message-string err)))))
     ;; Unsent draft comments: an interactive quit asked and emptied
     ;; them, so these are from a quit nobody chose (a closed frame).
     ;; Keep the record, or a restart would lose what was written.
     ((diff-haven-session-comments session)
      (condition-case err (diff-haven-store-save session)
        (error (message "Review: could not save the unsent comments: %s"
                        (error-message-string err)))))
     (diff-haven-session-keep-on-quit nil)
     (t (diff-haven-store-drop (diff-haven-source-key recipe))))))

(defun diff-haven-store--autosave ()
  (when-let ((s diff-haven-session--current))
    (when (diff-haven-source-recipe (diff-haven-session-source s))
      (condition-case err (diff-haven-store-save s)
        (error (message "Review: autosave failed: %s" (error-message-string err)))))))

(defun diff-haven-store--on-update (session)
  (when (and session (not (timerp diff-haven-store--timer)) (> diff-haven-store-autosave-interval 0))
    (setq diff-haven-store--timer (run-with-timer diff-haven-store-autosave-interval
                                              diff-haven-store-autosave-interval
                                              #'diff-haven-store--autosave))))

(add-hook 'diff-haven-session-quit-functions #'diff-haven-store--on-quit)
(add-hook 'diff-haven-session-update-hook #'diff-haven-store--on-update)
(add-hook 'kill-emacs-hook #'diff-haven-store--autosave)

(provide 'diff-haven-store)
;;; diff-haven-store.el ends here
