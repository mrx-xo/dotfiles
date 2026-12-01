;;; arca-sync-helper.el --- Run org-caldav outside the main Emacs -*- lexical-binding: t; -*-

;;; Commentary:

;; org-caldav talks to the server and compares lists inside whichever Emacs
;; runs it, and holds that Emacs while it does.  This file is for a
;; throwaway one: launchd starts `emacs --batch -Q -l arca-sync-helper.el
;; -f arca-sync-helper-run', it syncs once and exits.  The main daemon never
;; runs org-caldav.
;;
;; The helper never writes a real Org file while a daemon is running.  It
;; works on copies in `arca-sync-helper-directory', with its own sync
;; state, and when a copy changed it asks the daemon to apply it
;; (`mr-x/arca-sync-apply'), which the daemon refuses when its buffer has
;; unsaved edits or the file moved on.  A refusal costs nothing: the state
;; is put back and the next run pulls again.  With no daemon there is no
;; buffer to conflict with, and the helper writes the file itself.
;;
;; Deletions are off on both sides, except for the IDs listed in the
;; `remove-ids' file (tasks removed in Casa), which may go from either side.
;;
;; Nothing about the server lives here: the URL is the one line in
;; `arca-sync-helper-url-file', the credentials are auth-source's.

;;; Code:

(require 'cl-lib)

(defvar arca-sync-helper-machine "mrx"
  "The one machine that syncs; `~/.config/machine-id' must say so.")

(defvar arca-sync-helper-directory (expand-file-name "~/.local/state/arca-sync/")
  "Work copies, sync state, the removal list and the log.")

(defvar arca-sync-helper-daemon-state-directory
  (expand-file-name "var/org/caldav/save/" "~/.emacs.d/")
  "Where the main daemon kept org-caldav's state; migrated from once.")

(defvar arca-sync-helper-url-file "~/.config/org-caldav/url"
  "File whose one line is the CalDAV base URL.")

(defvar arca-sync-helper-calendars
  '((:calendar-id "marx" :file "~/roaming/notes/arca-calendar.org")
    (:calendar-id "marx-tasks" :file "~/roaming/notes/arca-tasks.org"
     :caldav-sync-todo t :icalendar-include-todo all))
  "The collections and their Org files, as `org-caldav-calendars' names them.
:file is the real file, written exactly as the daemon's config had it.")

(defvar arca-sync-helper-emacsclient "/opt/homebrew/bin/emacsclient")

(defvar arca-sync-helper-builds-directory "~/.emacs.d/elpaca/builds/"
  "Where the packages in `arca-sync-helper-packages' are built.")

(defvar arca-sync-helper-packages '("org" "org-caldav" "dash" "s"))

(defconst arca-sync-helper-id-regexp "\\`[A-Za-z0-9._@-]\\{1,255\\}\\'")

(defconst arca-sync-helper-lock-stale-seconds 600)

;;; Small pure pieces

(defun arca-sync-helper--path (name)
  (expand-file-name name arca-sync-helper-directory))

(defun arca-sync-helper--work-file (calendar)
  "The copy of CALENDAR's Org file the helper syncs."
  (arca-sync-helper--path
   (concat "work/" (file-name-nondirectory (plist-get calendar :file)))))

(defun arca-sync-helper--state-name (calendar)
  "org-caldav's state file name for CALENDAR (its own naming rule)."
  (concat "org-caldav-" (substring (md5 (plist-get calendar :calendar-id)) 1 8) ".el"))

(defun arca-sync-helper--state-file (calendar)
  (arca-sync-helper--path (concat "state/" (arca-sync-helper--state-name calendar))))

(defun arca-sync-helper--migrate-state (text from to)
  "TEXT of a state file with the file name FROM replaced by TO.
Only the quoted name is touched: the event list is left as it is."
  (replace-regexp-in-string (regexp-quote (prin1-to-string from))
                            (prin1-to-string to) text t t))

(defun arca-sync-helper--read-ids (file)
  "The well-formed IDs listed one per line in FILE, without duplicates."
  (when (file-readable-p file)
    (let (ids)
      (dolist (line (split-string (with-temp-buffer (insert-file-contents file) (buffer-string))
                                  "\n" t "[ \t\r]+"))
        (when (string-match-p arca-sync-helper-id-regexp line)
          (cl-pushnew line ids :test #'string=)))
      (nreverse ids))))

(defun arca-sync-helper--allowed (events ids)
  "The EVENTS (org-caldav records, UID first) whose UID is among IDS."
  (cl-remove-if-not (lambda (event) (member-ignore-case (car event) ids)) events))

(defun arca-sync-helper--md5 (file)
  "MD5 of FILE's bytes, or nil when it does not exist."
  (when (file-readable-p file)
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (insert-file-contents-literally file)
      (secure-hash 'md5 (current-buffer)))))

(defun arca-sync-helper--machine-id ()
  (string-trim (or (ignore-errors
                     (with-temp-buffer
                       (insert-file-contents (expand-file-name "~/.config/machine-id"))
                       (buffer-string)))
                   "")))

;;; The daemon

(defun arca-sync-helper--daemon (form)
  "Evaluate FORM in the main daemon.  Return (EXIT . OUTPUT)."
  (with-temp-buffer
    (let ((exit (condition-case nil
                    (call-process arca-sync-helper-emacsclient nil t nil
                                  "-w" "10" "--eval" (prin1-to-string form))
                  (error 255))))
      (cons exit (string-trim (buffer-string))))))

(defun arca-sync-helper--mode ()
  "How this run may write: `daemon', `direct', `dirty', or `unready'.
`dirty' is a daemon with unsaved edits in a synced file.  `unready' is a
daemon that does not know the apply functions: never write under it."
  (pcase (arca-sync-helper--daemon '(mr-x/arca-sync-clean-p))
    (`(0 . "t") 'daemon)
    (`(0 . "nil") 'dirty)
    (_ (if (eq 0 (car (arca-sync-helper--daemon '(+ 1 1)))) 'unready 'direct))))

;;; State and files

(defun arca-sync-helper--ensure-state ()
  "Give each calendar a state file, migrating the daemon's the first time."
  (make-directory (arca-sync-helper--path "state/") t)
  (make-directory (arca-sync-helper--path "work/") t)
  (dolist (calendar arca-sync-helper-calendars)
    (let ((mine (arca-sync-helper--state-file calendar))
          (old (expand-file-name (arca-sync-helper--state-name calendar)
                                 arca-sync-helper-daemon-state-directory)))
      (when (and (not (file-exists-p mine)) (file-readable-p old))
        (with-temp-file mine
          (insert (arca-sync-helper--migrate-state
                   (with-temp-buffer (insert-file-contents old) (buffer-string))
                   (plist-get calendar :file)
                   (arca-sync-helper--work-file calendar))))))))

(defun arca-sync-helper--backup-state (calendar)
  (let ((state (arca-sync-helper--state-file calendar)))
    (if (file-exists-p state)
        (copy-file state (concat state ".bak") t)
      (when (file-exists-p (concat state ".bak")) (delete-file (concat state ".bak"))))))

(defun arca-sync-helper--restore-state (calendar)
  "Put CALENDAR's state back as it was before this run."
  (let ((state (arca-sync-helper--state-file calendar)))
    (if (file-exists-p (concat state ".bak"))
        (copy-file (concat state ".bak") state t)
      (when (file-exists-p state) (delete-file state)))))

(defun arca-sync-helper--write-direct (work real before)
  "With no daemon: put WORK in place of REAL if REAL is still BEFORE."
  (when (equal before (arca-sync-helper--md5 real))
    (let ((temp (concat real ".arca-sync")))
      (copy-file work temp t)
      (rename-file temp real t)
      t)))

(defun arca-sync-helper--apply (mode work real before)
  "Hand a changed WORK copy to REAL.  Return non-nil when it is in place."
  (if (eq mode 'direct)
      (arca-sync-helper--write-direct work real before)
    (equal (arca-sync-helper--daemon `(mr-x/arca-sync-apply ,work ,real ,before))
           '(0 . "t"))))

(defun arca-sync-helper--forget-ids (ids)
  "Drop IDS, now acted on, from the removal list; keep any added meanwhile."
  (let* ((file (arca-sync-helper--path "remove-ids"))
         (left (cl-remove-if (lambda (id) (member-ignore-case id ids))
                             (arca-sync-helper--read-ids file))))
    (if left
        (with-temp-file file (insert (mapconcat #'identity left "\n") "\n"))
      (when (file-exists-p file) (delete-file file)))))

;;; The sync

(defvar org-caldav-url)
(defvar org-caldav-calendars)
(defvar org-caldav-save-directory)
(defvar org-caldav-delete-org-entries)
(defvar org-caldav-delete-calendar-entries)
(defvar org-caldav-resume-aborted)
(defvar org-caldav-show-sync-results)
(defvar org-caldav-debug-level)
(defvar org-caldav-sync-result)
(defvar org-id-locations-file)
(defvar org-id-locations)
(defvar org-id-files)
(defvar org-id-extra-files)
(defvar org-id-track-globally)
(defvar org-agenda-files)
(declare-function org-caldav-sync "org-caldav")
(declare-function org-caldav-filter-events "org-caldav")
(declare-function org-id-update-id-locations "org-id")

(defun arca-sync-helper--load-packages ()
  (dolist (name arca-sync-helper-packages)
    (let ((dir (expand-file-name name arca-sync-helper-builds-directory)))
      (when (file-directory-p dir) (add-to-list 'load-path dir))))
  (require 'org)
  (require 'org-id)
  (require 'org-caldav)
  ;; Home Assistant completes a task with STATUS:COMPLETED and leaves the
  ;; percentage; org-caldav trusts the percentage.  Let STATUS win.
  (advice-add 'org-caldav-convert-event-or-todo--todo :filter-return
              #'arca-sync-helper--completed-wins))

(defun arca-sync-helper--completed-wins (eventdata)
  "EVENTDATA with percent-complete forced to 100 when status is COMPLETED."
  (if (and (equal (alist-get 'status eventdata) "COMPLETED")
           (not (equal (alist-get 'percent-complete eventdata) "100")))
      (cons (cons 'percent-complete "100")
            (assq-delete-all 'percent-complete (copy-alist eventdata)))
    eventdata))

(defun arca-sync-helper--refuse-prompt (&rest args)
  (error "arca-sync: refused to prompt: %S" (car args)))

(defun arca-sync-helper--sync (calendars ids)
  "Run org-caldav once over the work copies of CALENDARS.
IDS may be deleted from either side; nothing else is deleted.  Return
org-caldav's result list."
  (arca-sync-helper--load-packages)
  (let* ((works (mapcar #'arca-sync-helper--work-file calendars))
         (org-caldav-url
          (string-trim (with-temp-buffer
                         (insert-file-contents (expand-file-name arca-sync-helper-url-file))
                         (buffer-string))))
         (org-caldav-calendars
          (cl-mapcar (lambda (calendar work)
                       (append (list :calendar-id (plist-get calendar :calendar-id)
                                     :files (list work) :inbox work)
                               (cl-loop for (key value) on calendar by #'cddr
                                        unless (memq key '(:calendar-id :file))
                                        append (list key value))))
                     calendars works))
         (org-caldav-save-directory (arca-sync-helper--path "state/"))
         (org-caldav-delete-org-entries (if ids 'always 'never))
         (org-caldav-delete-calendar-entries (if ids 'always 'never))
         (org-caldav-resume-aborted 'always)
         (org-caldav-show-sync-results nil)
         (org-caldav-debug-level 0)
         ;; Only the copies exist as far as this Emacs's ID tracking goes.
         (org-id-locations-file (arca-sync-helper--path "id-locations.el"))
         (org-id-locations nil) (org-id-files nil) (org-id-extra-files nil)
         (org-id-track-globally t)
         (org-agenda-files nil)
         (make-backup-files nil) (auto-save-default nil) (create-lockfiles nil)
         (filter (symbol-function 'org-caldav-filter-events)))
    (cl-letf (((symbol-function 'y-or-n-p) #'arca-sync-helper--refuse-prompt)
              ((symbol-function 'yes-or-no-p) #'arca-sync-helper--refuse-prompt)
              ;; "always" above means: always, for the IDs named.
              ((symbol-function 'org-caldav-filter-events)
               (lambda (status)
                 (let ((events (funcall filter status)))
                   (if (memq status '(deleted-in-org deleted-in-cal))
                       (arca-sync-helper--allowed events ids)
                     events)))))
      (org-id-update-id-locations works t)
      (org-caldav-sync)
      org-caldav-sync-result)))

(defun arca-sync-helper--summary (result)
  "RESULT (org-caldav's list) as a few words."
  (let ((in 0) (out 0) (errors 0))
    (dolist (entry result)
      (let ((what (format "%s" (nth 3 entry))))
        (cond ((string-prefix-p "error" what) (cl-incf errors))
              ((member what '("cal->org" "removed-from-org")) (cl-incf in))
              (t (cl-incf out)))))
    (format "%d in, %d out%s" in out (if (> errors 0) (format ", %d error(s)" errors) ""))))

;;; One run

(defun arca-sync-helper-sync-once ()
  "Sync once.  Return a line saying what happened; signal on failure."
  (let ((mode (arca-sync-helper--mode)))
    (cond
     ((eq mode 'dirty) "skipped: unsaved edits in a synced file")
     ((eq mode 'unready) (error "The daemon does not know mr-x/arca-sync-clean-p"))
     (t
      (arca-sync-helper--ensure-state)
      (let* ((calendars (cl-remove-if-not
                         (lambda (c) (file-readable-p (expand-file-name (plist-get c :file))))
                         arca-sync-helper-calendars))
             (ids (arca-sync-helper--read-ids (arca-sync-helper--path "remove-ids")))
             (before (mapcar (lambda (c)
                               (let ((real (expand-file-name (plist-get c :file))))
                                 (copy-file real (arca-sync-helper--work-file c) t)
                                 (arca-sync-helper--backup-state c)
                                 (arca-sync-helper--md5 real)))
                             calendars))
             (result (condition-case err
                         (arca-sync-helper--sync calendars ids)
                       (error (mapc #'arca-sync-helper--restore-state calendars)
                              (signal (car err) (cdr err)))))
             (refused 0))
        (cl-mapc (lambda (calendar md5)
                   (let ((work (arca-sync-helper--work-file calendar))
                         (real (expand-file-name (plist-get calendar :file))))
                     (unless (or (equal md5 (arca-sync-helper--md5 work))
                                 (arca-sync-helper--apply mode work real md5))
                       (arca-sync-helper--restore-state calendar)
                       (cl-incf refused))))
                 calendars before)
        (when (and ids (zerop refused))
          (arca-sync-helper--forget-ids ids))
        (format "%s: %s%s" (if (eq mode 'direct) "ok (no daemon)" "ok")
                (arca-sync-helper--summary result)
                (if (> refused 0) (format "; %d file(s) not applied, will retry" refused) "")))))))

(defun arca-sync-helper--lock ()
  "Take the run lock.  Return non-nil when it is ours."
  (let ((lock (arca-sync-helper--path "lock")))
    (make-directory arca-sync-helper-directory t)
    (when (and (file-directory-p lock)
               (> (float-time (time-since (file-attribute-modification-time (file-attributes lock))))
                  arca-sync-helper-lock-stale-seconds))
      (delete-directory lock))
    (condition-case nil
        (progn (make-directory lock) t)
      (file-already-exists nil))))

(defun arca-sync-helper--log (line)
  (let ((coding-system-for-write 'utf-8))
    (write-region (format "%s %s\n" (format-time-string "%F %T") line) nil
                  (arca-sync-helper--path "sync.log") 'append 'silent)))

(defun arca-sync-helper--last-failed-p ()
  "True when the log's last line records a failure."
  (let ((log (arca-sync-helper--path "sync.log")))
    (and (file-readable-p log)
         (with-temp-buffer
           (insert-file-contents log)
           (goto-char (point-max))
           (forward-line -1)
           (looking-at-p ".* FAILED: ")))))

(defun arca-sync-helper-run ()
  "Entry point for `emacs --batch': sync once, log one line, exit."
  (let ((code 0) (start (float-time)))
    (cond
     ((not (string= (arca-sync-helper--machine-id) arca-sync-helper-machine)) nil)
     ((not (arca-sync-helper--lock)) (arca-sync-helper--log "skipped: another run holds the lock"))
     (t
      (unwind-protect
          (condition-case err
              (arca-sync-helper--log
               (format "%s (%.1f s)" (arca-sync-helper-sync-once) (- (float-time) start)))
            (error
             (setq code 1)
             ;; Tell the daemon about the first failure of a run of them, not each.
             (let ((again (arca-sync-helper--last-failed-p)))
               (arca-sync-helper--log (format "FAILED: %s" (error-message-string err)))
               (unless again
                 (arca-sync-helper--daemon
                  `(message "arca sync failed: %s" ,(error-message-string err)))))))
        (ignore-errors (delete-directory (arca-sync-helper--path "lock"))))))
    (kill-emacs code)))

(provide 'arca-sync-helper)
;;; arca-sync-helper.el ends here
