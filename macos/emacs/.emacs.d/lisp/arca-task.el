;;; arca-task.el --- Apply one task edit from outside to an Org file -*- lexical-binding: t; -*-

;;; Commentary:

;; Casa (the family web front door) lets its owner add, change, tick and
;; remove a task.  Org is the authority on those tasks, so the edit is made
;; here, to the one heading, by the Emacs that has the file open: a few
;; milliseconds, no sync.  The CalDAV server learns of it afterwards from
;; the sync helper (arca-sync-helper.el), which the save starts.
;;
;; The caller (a local agent, never the network directly) writes the edit as
;; JSON to a file and evaluates `(arca-task-apply-file "FILE")':
;;
;;   {"op": "add" | "change" | "done" | "undone" | "remove",
;;    "uid": "the heading's ID" (all but add),
;;    "title": "..." (add, change),
;;    "due": null | "YYYY-MM-DD" | ISO-8601 timestamp (add, change)}
;;
;; The answer is the heading's ID, or nil when the edit was not made (not
;; enabled here, a malformed edit, no heading with that ID).  Applying an
;; edit never prompts: a question would land on a frame nobody is looking at.
;;
;; `arca-task-add' and `arca-task-add-undated' are the same add made by hand,
;; from the keyboard, on any machine.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'org)
(require 'org-id)

(defgroup arca-task nil
  "Apply task edits from outside to an Org file."
  :group 'org)

(defcustom arca-task-file "~/roaming/notes/arca-tasks.org"
  "The Org file whose headings are edited."
  :type 'file)

(defcustom arca-task-enabled-function #'ignore
  "Function of no arguments; edits are applied only when it returns non-nil."
  :type 'function)

(defcustom arca-task-removed-function #'ignore
  "Called with a list holding the ID of a heading just removed.
Set to tell the sync that this ID may be deleted on the server."
  :type 'function)

(defcustom arca-task-silenced-functions nil
  "Functions made to do nothing while an edit is applied.
For hooks of one's own that ask something when a task changes state."
  :type '(repeat symbol))

(defconst arca-task-title-max 200)
(defconst arca-task-id-regexp "\\`[A-Za-z0-9._@-]\\{1,255\\}\\'")
;; `add' and `change' carry one date, `due', which is the deadline; no `due'
;; on a `change' removes it.  `add_planned' and `change_planned' carry org's
;; two planning dates apart: `scheduled' and `deadline' set one,
;; `clear_scheduled' and `clear_deadline' remove one, and a date that is not
;; named is left as it is (the shape of org-mcp's `org-set-planning').  They
;; are operations of their own so that a program too old to know them refuses
;; the edit, rather than making it with the dates dropped.
(defconst arca-task-operations '("add" "change" "done" "undone" "remove" "add_planned" "change_planned"))
(defconst arca-task--planned-keys '(scheduled deadline clear_scheduled clear_deadline))

(defun arca-task--given (value)
  "VALUE as it was sent, or nil when JSON sent null or nothing."
  (and value (not (eq value :null)) value))

(defun arca-task--clean (edit)
  "EDIT (an alist from JSON) as a plist of checked values, or nil."
  (let* ((op (alist-get 'op edit))
         (uid (alist-get 'uid edit))
         (title (alist-get 'title edit))
         (planned (member op '("add_planned" "change_planned")))
         (due (arca-task--given (alist-get 'due edit)))
         (scheduled (arca-task--given (alist-get 'scheduled edit)))
         (deadline (arca-task--given (alist-get 'deadline edit)))
         (clear-scheduled (alist-get 'clear_scheduled edit))
         (clear-deadline (alist-get 'clear_deadline edit))
         (title (and (stringp title) (string-join (split-string title) " "))))
    (when (and (member op arca-task-operations)
               (or (member op '("add" "add_planned"))
                   (and (stringp uid) (string-match-p arca-task-id-regexp uid)))
               (or (not (member op '("add" "change" "add_planned" "change_planned")))
                   (and title (not (string-empty-p title))
                        (<= (length title) arca-task-title-max)
                        ;; A heading is one line and starts no markup of its own.
                        (not (string-match-p "[[:cntrl:]]" title))))
               ;; The two shapes do not mix: a date its operation would not
               ;; read is a mistake, and is not dropped in silence.
               (if planned
                   (not (assq 'due edit))
                 (not (cl-some (lambda (key) (assq key edit)) arca-task--planned-keys)))
               (memq clear-scheduled '(nil t :false :null))
               (memq clear-deadline '(nil t :false :null))
               (not (and scheduled (eq clear-scheduled t)))
               (not (and deadline (eq clear-deadline t)))
               (cl-every (lambda (day) (or (null day) (and (stringp day) (arca-task--timestamp day))))
                         (list due scheduled deadline)))
      (if planned
          (list :op op :uid uid :title title :scheduled scheduled :deadline deadline
                :clear-scheduled (eq clear-scheduled t) :clear-deadline (eq clear-deadline t))
        ;; One date: it is the deadline, and none means no deadline.
        (list :op op :uid uid :title title :deadline due :clear-deadline (null due))))))

(defun arca-task--real-day-p (year month day)
  "True when YEAR-MONTH-DAY is a day of the calendar."
  (and (<= 1 month 12) (<= 1 day 31)
       (equal (format "%04d-%02d-%02d" year month day)
              (format-time-string "%Y-%m-%d" (encode-time (list 0 0 12 day month year nil -1 nil))))))

(defun arca-task--timestamp (due)
  "DUE (YYYY-MM-DD or ISO-8601 with a time) as Org writes it, or nil.
A time is given in this machine's zone, as Org timestamps are."
  (when (string-match
         (concat "\\`\\([0-9]\\{4\\}\\)-\\([0-9]\\{2\\}\\)-\\([0-9]\\{2\\}\\)"
                 "\\(T\\([0-9]\\{2\\}\\):\\([0-9]\\{2\\}\\)\\(:[0-9]\\{2\\}\\(\\.[0-9]+\\)?\\)?"
                 "\\(Z\\|[+-][0-9]\\{2\\}:?[0-9]\\{2\\}\\)?\\)?\\'")
         due)
    (let ((year (string-to-number (match-string 1 due)))
          (month (string-to-number (match-string 2 due)))
          (day (string-to-number (match-string 3 due)))
          (timed (match-string 4 due))
          (hour (and (match-string 5 due) (string-to-number (match-string 5 due))))
          (minute (and (match-string 6 due) (string-to-number (match-string 6 due)))))
      (when (arca-task--real-day-p year month day)
        (cond
         ((not timed)
          (format-time-string "%Y-%m-%d %a" (encode-time (list 0 0 12 day month year nil -1 nil))))
         ((and (<= 0 hour 23) (<= 0 minute 59))
          (condition-case nil
              (format-time-string "%Y-%m-%d %a %H:%M" (date-to-time due))
            (error nil))))))))

(defun arca-task--set-planning (edit)
  "Set or clear the scheduled day and the deadline of the heading at point.
EDIT is the checked plist; a date it neither gives nor clears stays."
  (let ((org-log-redeadline nil) (org-log-reschedule nil))
    (cond ((plist-get edit :scheduled)
           (org-schedule nil (arca-task--timestamp (plist-get edit :scheduled))))
          ((and (plist-get edit :clear-scheduled) (org-entry-get nil "SCHEDULED"))
           (org-schedule '(4))))
    (cond ((plist-get edit :deadline)
           (org-deadline nil (arca-task--timestamp (plist-get edit :deadline))))
          ((and (plist-get edit :clear-deadline) (org-entry-get nil "DEADLINE"))
           (org-deadline '(4))))))

(defun arca-task--goto (uid)
  "Move to the heading with ID UID in this buffer.  Return non-nil if found."
  (let ((case-fold-search t) (found nil))
    (goto-char (point-min))
    (while (and (not found)
                (re-search-forward (concat "^[ \t]*:ID:[ \t]+" (regexp-quote uid) "[ \t]*$") nil t))
      (setq found (ignore-errors (org-back-to-heading t) t)))
    found))

(defun arca-task--refuse-prompt (&rest args)
  (error "arca-task: refused to prompt: %S" (car args)))

(defun arca-task--apply (edit)
  "Make the checked EDIT in the current buffer.  Return the ID, or nil."
  (let ((op (plist-get edit :op)) (uid (plist-get edit :uid)))
    (pcase op
      ((or "add" "add_planned")
       (goto-char (point-max))
       (unless (bolp) (insert "\n"))
       (insert "* TODO " (plist-get edit :title) "\n")
       (forward-line -1)
       (setq uid (org-id-get-create))
       (arca-task--set-planning edit)
       uid)
      ((guard (not (arca-task--goto uid))) nil)
      ((or "change" "change_planned")
       (org-edit-headline (plist-get edit :title))
       (arca-task--set-planning edit)
       uid)
      ((or "done" "undone")
       ;; A note would be asked for; a time stamp is not.
       (let ((org-log-done (if (eq org-log-done 'note) 'time org-log-done))
             (org-log-repeat (if (eq org-log-repeat 'note) 'time org-log-repeat)))
         (org-todo (if (equal op "done") 'done "TODO")))
       uid)
      ("remove"
       (delete-region (org-entry-beginning-position) (org-entry-end-position))
       (funcall arca-task-removed-function (list uid))
       uid))))

(defun arca-task--silently (thunk)
  "Call THUNK with `arca-task-silenced-functions' doing nothing."
  (let ((saved (cl-loop for f in arca-task-silenced-functions
                        when (fboundp f) collect (cons f (symbol-function f)))))
    (unwind-protect
        (progn (dolist (pair saved) (fset (car pair) #'ignore))
               (funcall thunk))
      (dolist (pair saved) (fset (car pair) (cdr pair))))))

(defun arca-task-apply (edit)
  "Apply EDIT, an alist as read from JSON, to `arca-task-file' and save.
Return the heading's ID, or nil when nothing was done."
  (let ((edit (arca-task--clean edit)))
    (when (and edit (funcall arca-task-enabled-function))
      (with-current-buffer (find-file-noselect (expand-file-name arca-task-file))
        (let ((before (buffer-modified-p)) (result nil))
          (condition-case err
              (cl-letf (((symbol-function 'y-or-n-p) #'arca-task--refuse-prompt)
                        ((symbol-function 'yes-or-no-p) #'arca-task--refuse-prompt)
                        ((symbol-function 'read-string) #'arca-task--refuse-prompt)
                        ((symbol-function 'completing-read) #'arca-task--refuse-prompt))
                (arca-task--silently
                 (lambda ()
                   (atomic-change-group
                     (org-with-wide-buffer
                      (setq result (arca-task--apply edit))))))
                (when result (save-buffer))
                result)
            (error
             (message "arca-task: %s not applied: %s" (plist-get edit :op) (error-message-string err))
             ;; The change group undid the edit; leave the modified flag as it was.
             (unless before (set-buffer-modified-p nil))
             nil)))))))

(defun arca-task-apply-file (file)
  "Apply the edit written as JSON in FILE.  Return the ID or nil."
  (let ((edit (condition-case nil
                  (with-temp-buffer
                    (insert-file-contents file)
                    (json-parse-buffer :object-type 'alist :null-object :null))
                (error nil))))
    (and (listp edit) edit (arca-task-apply edit))))

;; Adding by hand.  The one place this file asks anything: the person is at
;; the keyboard and called the command.

(defvar org-time-was-given)
(defvar org-end-time-was-given)

(defun arca-task--read-due ()
  "Ask for a day with Org's date prompt.  Return it as `arca-task-apply' reads it."
  (let* ((org-time-was-given nil) (org-end-time-was-given nil)
         (answer (org-read-date nil nil nil "Due: ")))
    ;; "YYYY-MM-DD", or "YYYY-MM-DD HH:MM" when a time was typed.
    (string-replace " " "T" answer)))

(defun arca-task--add (title due)
  "Add a task named TITLE, due DUE or never, on whichever machine this is."
  (let* ((arca-task-enabled-function #'always)
         (id (arca-task-apply `((op . "add") (title . ,title) (due . ,(or due :null))))))
    (unless id (user-error "Task not added: %S" title))
    (message "Task added: %s%s" (string-join (split-string title) " ")
             (if due (concat "  <" (arca-task--timestamp due) ">") ""))
    id))

(defun arca-task--read-title ()
  (let ((title (read-string "Task: ")))
    (when (string-blank-p title) (user-error "No task name"))
    title))

;;;###autoload
(defun arca-task-add (title due)
  "Add a task named TITLE to `arca-task-file', due DUE.
Asks for the name, then for the day with Org's date prompt."
  (interactive (let ((title (arca-task--read-title))) (list title (arca-task--read-due))))
  (arca-task--add title due))

;;;###autoload
(defun arca-task-add-undated (title)
  "Add a task named TITLE to `arca-task-file', with no day."
  (interactive (list (arca-task--read-title)))
  (arca-task--add title nil))

(provide 'arca-task)
;;; arca-task.el ends here
