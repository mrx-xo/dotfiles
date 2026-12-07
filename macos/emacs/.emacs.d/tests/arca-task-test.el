;;; arca-task-test.el --- Tests for arca-task -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(load (expand-file-name "../lisp/arca-task.el"
                        (file-name-directory (or load-file-name buffer-file-name)))
      nil t)

(defconst arca-task-test--file
  (concat "* TODO Call the bank\nDEADLINE: <2026-12-01 Tue>\n:PROPERTIES:\n:ID:       AB-12\n:END:\nBody text.\n"
          "** TODO Find the number\n:PROPERTIES:\n:ID:       child-1\n:END:\n"
          "* DONE Old one\n:PROPERTIES:\n:ID:       old-1\n:END:\n"))

(defmacro arca-task-test--with-file (&rest body)
  "Run BODY with `arca-task-file' a temp copy of the sample, edits enabled.
Binds `removed' to the IDs handed to `arca-task-removed-function'."
  (declare (indent 0))
  `(let* ((arca-task-file (make-temp-file "arca-task" nil ".org" arca-task-test--file))
          (removed nil)
          (arca-task-enabled-function (lambda () t))
          (arca-task-removed-function (lambda (ids) (setq removed (append removed ids))))
          (org-todo-keywords '((sequence "TODO" "NEXT" "|" "DONE")))
          (org-id-track-globally nil)
          (org-log-done nil)
          (process-environment (cons "TZ=America/Chicago" process-environment)))
     (unwind-protect (progn ,@body)
       (let ((buffer (find-buffer-visiting arca-task-file)))
         (when buffer (with-current-buffer buffer (set-buffer-modified-p nil)) (kill-buffer buffer)))
       (delete-file arca-task-file))))

(defun arca-task-test--text ()
  (with-temp-buffer (insert-file-contents arca-task-file) (buffer-string)))

(ert-deftest arca-task-test-add-appends-a-heading-with-an-id-and-saves ()
  (arca-task-test--with-file
    (let ((id (arca-task-apply '((op . "add") (title . "  Buy   stamps ") (due . "2026-12-03")))))
      (should (stringp id))
      (should (string-suffix-p (format "* TODO Buy stamps\nDEADLINE: <2026-12-03 Thu>\n:PROPERTIES:\n:ID:       %s\n:END:\n" id)
                               (arca-task-test--text)))
      (should-not (buffer-modified-p (find-buffer-visiting arca-task-file))))
    ;; No due, and a due with a time, given with an offset and shown in local time.
    (arca-task-apply '((op . "add") (title . "Plain") (due . :null)))
    (should (string-match-p "\\* TODO Plain\n:PROPERTIES:" (arca-task-test--text)))
    (arca-task-apply '((op . "add") (title . "Timed") (due . "2026-12-01T21:00:00+00:00")))
    (should (string-match-p "\\* TODO Timed\nDEADLINE: <2026-12-01 Tue 15:00>" (arca-task-test--text)))))

(ert-deftest arca-task-test-change-sets-title-and-deadline-by-id ()
  (arca-task-test--with-file
    (should (equal (arca-task-apply '((op . "change") (uid . "ab-12") (title . "Call the credit union")
                                      (due . "2026-12-05T09:30:00-06:00")))
                   "ab-12"))
    (let ((text (arca-task-test--text)))
      (should (string-prefix-p "* TODO Call the credit union\nDEADLINE: <2026-12-05 Sat 09:30>\n:PROPERTIES:\n:ID:       AB-12\n:END:\nBody text.\n** TODO Find the number" text)))
    ;; A title is one line, whatever was sent.
    (arca-task-apply '((op . "change") (uid . "AB-12") (title . "Call the\ncredit union") (due . "2026-12-05T09:30:00-06:00")))
    (should (string-prefix-p "* TODO Call the credit union\nDEADLINE: <2026-12-05 Sat 09:30>" (arca-task-test--text)))
    ;; No due clears the deadline; the rest of the entry stays.
    (arca-task-apply '((op . "change") (uid . "AB-12") (title . "Call the credit union") (due . :null)))
    (should (string-prefix-p "* TODO Call the credit union\n:PROPERTIES:\n:ID:       AB-12\n:END:\nBody text.\n" (arca-task-test--text)))))

(ert-deftest arca-task-test-done-and-undone ()
  (arca-task-test--with-file
    (should (arca-task-apply '((op . "done") (uid . "AB-12"))))
    (should (string-prefix-p "* DONE Call the bank\n" (arca-task-test--text)))
    (should (arca-task-apply '((op . "undone") (uid . "old-1"))))
    (should (string-match-p "^\\* TODO Old one$" (arca-task-test--text)))))

(ert-deftest arca-task-test-done-asks-nothing ()
  (arca-task-test--with-file
    (let ((org-log-done 'note) (asked nil) (arca-task-silenced-functions '(arca-task-test--nosy)))
      (defun arca-task-test--nosy () (setq asked t))
      (let ((org-after-todo-state-change-hook '(arca-task-test--nosy)))
        (should (arca-task-apply '((op . "done") (uid . "AB-12")))))
      (should-not asked)
      (should (string-match-p "^\\* DONE Call the bank\n.*CLOSED: " (arca-task-test--text)))
      ;; The silenced function is itself again afterwards.
      (arca-task-test--nosy)
      (should asked))))

(ert-deftest arca-task-test-remove-deletes-the-entry-keeps-what-is-under-it-and-names-the-id ()
  (arca-task-test--with-file
    (should (equal (arca-task-apply '((op . "remove") (uid . "AB-12"))) "AB-12"))
    (should (string-prefix-p "** TODO Find the number\n:PROPERTIES:\n:ID:       child-1\n:END:\n* DONE Old one\n"
                             (arca-task-test--text)))
    (should (equal removed '("AB-12")))))

(ert-deftest arca-task-test-nothing-is-done-for-a-bad-edit-or-an-unknown-id ()
  (arca-task-test--with-file
    (dolist (edit '(((op . "explode") (uid . "AB-12"))
                    ((op . "change") (uid . "AB-12") (title . "  "))
                    ((op . "change") (uid . "AB-12") (title . "bell\a"))
                    ((op . "change") (uid . "AB-12") (title . "x") (due . "2026-02-30"))
                    ((op . "change") (uid . "AB-12") (title . "x") (due . "2026-12-01T24:61:00Z"))
                    ((op . "change") (uid . "AB-12") (title . "x") (due . "tomorrow"))
                    ((op . "change") (uid . "AB-12") (title . "x") (due . "2026-13-45T99:00:00Z"))
                    ((op . "change") (title . "x"))
                    ((op . "remove") (uid . "a b"))
                    ((op . "remove") (uid . "missing"))
                    ((op . "add") (title . 7))
                    ((op . "add"))))
      (should-not (arca-task-apply edit)))
    (should-not (arca-task-apply (list '(op . "add") (cons 'title (make-string 201 ?x)))))
    (should (equal (arca-task-test--text) arca-task-test--file))
    (should-not removed)))

(ert-deftest arca-task-test-off-unless-enabled ()
  (arca-task-test--with-file
    (let ((arca-task-enabled-function #'ignore))
      (should-not (arca-task-apply '((op . "remove") (uid . "AB-12")))))
    (should (equal (arca-task-test--text) arca-task-test--file))))

(ert-deftest arca-task-test-a-failed-edit-leaves-the-buffer-as-it-was ()
  (arca-task-test--with-file
    (cl-letf (((symbol-function 'org-edit-headline) (lambda (&rest _) (error "boom"))))
      (should-not (arca-task-apply '((op . "change") (uid . "AB-12") (title . "x")))))
    (should (equal (arca-task-test--text) arca-task-test--file))
    (with-current-buffer (find-buffer-visiting arca-task-file)
      (should (equal (buffer-string) arca-task-test--file))
      (should-not (buffer-modified-p)))))

(ert-deftest arca-task-test-unsaved-edits-in-the-buffer-are-kept-and-saved-with-it ()
  (arca-task-test--with-file
    (with-current-buffer (find-file-noselect arca-task-file)
      (goto-char (point-max)) (insert "* TODO Typed by hand\n"))
    (should (arca-task-apply '((op . "done") (uid . "AB-12"))))
    (should (string-match-p "^\\* TODO Typed by hand$" (arca-task-test--text)))))

(ert-deftest arca-task-test-add-by-hand-asks-name-then-day-and-needs-no-enabling ()
  (arca-task-test--with-file
    (let ((arca-task-enabled-function #'ignore) (asked nil))
      (cl-letf (((symbol-function 'read-string)
                 (lambda (&rest _) (push 'name asked) "  Water   the plants "))
                ((symbol-function 'org-read-date)
                 (lambda (&rest _) (push 'day asked) "2026-12-03")))
        (call-interactively #'arca-task-add))
      (should (equal asked '(day name)))
      (should (string-match-p "\\* TODO Water the plants\nDEADLINE: <2026-12-03 Thu>\n:PROPERTIES:"
                              (arca-task-test--text)))
      ;; A time typed at the date prompt comes back after a space.
      (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "Timed by hand"))
                ((symbol-function 'org-read-date) (lambda (&rest _) "2026-12-03 15:00")))
        (call-interactively #'arca-task-add))
      (should (string-match-p "\\* TODO Timed by hand\nDEADLINE: <2026-12-03 Thu 15:00>" (arca-task-test--text)))
      ;; No day at all, and no question about one.
      (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "Someday thing"))
                ((symbol-function 'org-read-date) (lambda (&rest _) (error "asked for a day"))))
        (call-interactively #'arca-task-add-undated))
      (should (string-match-p "\\* TODO Someday thing\n:PROPERTIES:" (arca-task-test--text)))
      ;; An empty name adds nothing and never reaches the date prompt.
      (let ((before (arca-task-test--text)))
        (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "   "))
                  ((symbol-function 'org-read-date) (lambda (&rest _) (error "asked for a day"))))
          (should-error (call-interactively #'arca-task-add) :type 'user-error))
        (should (equal before (arca-task-test--text)))))))

(ert-deftest arca-task-test-apply-file-reads-json ()
  (arca-task-test--with-file
    (let ((json (make-temp-file "arca-task-edit" nil ".json" "{\"op\": \"change\", \"uid\": \"AB-12\", \"title\": \"From JSON\", \"due\": null}")))
      (unwind-protect
          (progn (should (equal (arca-task-apply-file json) "AB-12"))
                 (should (string-prefix-p "* TODO From JSON\n:PROPERTIES:" (arca-task-test--text)))
                 (with-temp-file json (insert "not json"))
                 (should-not (arca-task-apply-file json))
                 (with-temp-file json (insert "[1, 2]"))
                 (should-not (arca-task-apply-file json))
                 (should-not (arca-task-apply-file "/nonexistent/edit.json")))
        (delete-file json)))))

;;; arca-task-test.el ends here

(defconst arca-task-test--both
  "* TODO Renew passport\nSCHEDULED: <2026-12-09 Wed 14:00> DEADLINE: <2026-12-10 Thu>\n:PROPERTIES:\n:ID:       both-1\n:END:\n")

(defun arca-task-test--planning ()
  "The planning line of the both-1 entry, or the empty string."
  (let ((text (arca-task-test--text)))
    (if (string-match "\\* TODO Renew passport\n\\(\\(?:SCHEDULED\\|DEADLINE\\):.*\\)\n" text)
        (match-string 1 text)
      "")))

(ert-deftest arca-task-test-scheduled-and-deadline-are-set-and-cleared-apart ()
  (let ((arca-task-test--file arca-task-test--both))
    (arca-task-test--with-file
      ;; Each date moves alone; the other, time and all, is as it was.
      (should (equal "both-1" (arca-task-apply '((op . "change_planned") (uid . "both-1") (title . "Renew passport") (deadline . "2026-12-12")))))
      (should (string-match-p "SCHEDULED: <2026-12-09 Wed 14:00>" (arca-task-test--planning)))
      (should (string-match-p "DEADLINE: <2026-12-12 Sat>" (arca-task-test--planning)))
      (arca-task-apply '((op . "change_planned") (uid . "both-1") (title . "Renew passport") (scheduled . "2026-12-11")))
      (should (string-match-p "SCHEDULED: <2026-12-11 Fri>" (arca-task-test--planning)))
      (should (string-match-p "DEADLINE: <2026-12-12 Sat>" (arca-task-test--planning)))
      ;; Naming neither date changes neither.
      (arca-task-apply '((op . "change_planned") (uid . "both-1") (title . "Renew the passport") (clear_scheduled . :false)))
      (should (string-match-p "\\* TODO Renew the passport\nSCHEDULED: <2026-12-11 Fri> DEADLINE: <2026-12-12 Sat>\n\\|\\* TODO Renew the passport\nDEADLINE: <2026-12-12 Sat> SCHEDULED: <2026-12-11 Fri>\n" (arca-task-test--text)))
      (arca-task-apply '((op . "change_planned") (uid . "both-1") (title . "Renew passport")))
      ;; Clearing one leaves the other.
      (arca-task-apply '((op . "change_planned") (uid . "both-1") (title . "Renew passport") (clear_scheduled . t)))
      (should (equal "DEADLINE: <2026-12-12 Sat>" (arca-task-test--planning)))
      (arca-task-apply '((op . "change_planned") (uid . "both-1") (title . "Renew passport") (scheduled . "2026-12-11") (clear_deadline . t)))
      (should (equal "SCHEDULED: <2026-12-11 Fri>" (arca-task-test--planning)))
      ;; Clearing a date the task does not have is still an edit that was made.
      (should (equal "both-1" (arca-task-apply '((op . "change_planned") (uid . "both-1") (title . "Renew passport") (clear_deadline . t)))))
      (should (equal "SCHEDULED: <2026-12-11 Fri>" (arca-task-test--planning)))
      ;; The older `change' still means what it did: its one date is the deadline, and none clears it.
      (arca-task-apply '((op . "change") (uid . "both-1") (title . "Renew passport") (due . "2026-12-20")))
      (should (string-match-p "SCHEDULED: <2026-12-11 Fri>" (arca-task-test--planning)))
      (should (string-match-p "DEADLINE: <2026-12-20 Sun>" (arca-task-test--planning)))
      (arca-task-apply '((op . "change") (uid . "both-1") (title . "Renew passport")))
      (should (equal "SCHEDULED: <2026-12-11 Fri>" (arca-task-test--planning)))
      ;; A new task with a scheduled day and no deadline.
      (let ((id (arca-task-apply '((op . "add_planned") (title . "Water plants") (scheduled . "2026-12-14")))))
        (should (string-suffix-p (format "* TODO Water plants\nSCHEDULED: <2026-12-14 Mon>\n:PROPERTIES:\n:ID:       %s\n:END:\n" id)
                                 (arca-task-test--text)))))))

(ert-deftest arca-task-test-a-planned-edit-that-contradicts-itself-is-refused ()
  (let ((arca-task-test--file arca-task-test--both))
    (arca-task-test--with-file
      (dolist (edit '(((op . "change_planned") (uid . "both-1") (title . "Renew passport") (scheduled . "2026-12-11") (clear_scheduled . t))
                      ((op . "change_planned") (uid . "both-1") (title . "Renew passport") (deadline . "2026-12-11") (clear_deadline . t))
                      ((op . "change_planned") (uid . "both-1") (title . "Renew passport") (clear_scheduled . "yes"))
                      ((op . "change_planned") (uid . "both-1") (title . "Renew passport") (scheduled . "next week"))
                      ((op . "add_planned") (title . "Bad") (scheduled . 5))
                      ;; The two shapes do not mix: a date the edit's own operation would ignore is never dropped in silence.
                      ((op . "change_planned") (uid . "both-1") (title . "Renew passport") (due . "2026-12-11"))
                      ((op . "change") (uid . "both-1") (title . "Renew passport") (scheduled . "2026-12-11"))
                      ((op . "change") (uid . "both-1") (title . "Renew passport") (due . "2026-12-11") (clear_scheduled . t))
                      ((op . "add") (title . "Bad") (deadline . "2026-12-11"))))
        (should-not (arca-task-apply edit)))
      (should (equal (arca-task-test--text) arca-task-test--both)))))
