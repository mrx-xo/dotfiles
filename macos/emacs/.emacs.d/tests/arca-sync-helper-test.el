;;; arca-sync-helper-test.el --- Tests for arca-sync-helper -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(load (expand-file-name "../lisp/arca-sync-helper.el"
                        (file-name-directory (or load-file-name buffer-file-name)))
      nil t)

(defmacro arca-sync-helper-test--in-sandbox (&rest body)
  "Run BODY with a temp state directory and one temp \"real\" Org file.
Binds `real' (the file), `calendar' and `state' (its state file)."
  (declare (indent 0))
  `(let* ((root (file-name-as-directory (make-temp-file "arca-sync-test" t)))
          (arca-sync-helper-directory (expand-file-name "state-dir/" root))
          (arca-sync-helper-daemon-state-directory (expand-file-name "daemon-state/" root))
          (real (expand-file-name "tasks.org" root))
          (arca-sync-helper-calendars `((:calendar-id "marx-tasks" :file ,real :caldav-sync-todo t)))
          (calendar (car arca-sync-helper-calendars))
          (state (arca-sync-helper--state-file calendar)))
     (unwind-protect
         (progn
           (make-directory arca-sync-helper-daemon-state-directory t)
           (with-temp-file real (insert "* TODO One\n"))
           ,@body)
       (delete-directory root t))))

(defun arca-sync-helper-test--slurp (file)
  (with-temp-buffer (insert-file-contents file) (buffer-string)))

(ert-deftest arca-sync-helper-test-migrate-rewrites-only-the-file-name ()
  (let ((text (concat "(setq org-caldav-event-list\n'((\"A-1\" \"m\" \"e\" 3 synced)))\n\n"
                      "(setq org-caldav-previous-files '(\"~/notes/tasks.org\"))\n")))
    (should (equal (arca-sync-helper--migrate-state text "~/notes/tasks.org" "/w/tasks.org")
                   (concat "(setq org-caldav-event-list\n'((\"A-1\" \"m\" \"e\" 3 synced)))\n\n"
                           "(setq org-caldav-previous-files '(\"/w/tasks.org\"))\n")))
    (should (equal (arca-sync-helper--migrate-state text "~/notes/other.org" "/w/x.org") text))))

(ert-deftest arca-sync-helper-test-state-name-is-org-caldavs ()
  ;; The names the daemon's org-caldav wrote for these two calendar ids.
  (should (equal (arca-sync-helper--state-name '(:calendar-id "marx")) "org-caldav-0d48505.el"))
  (should (equal (arca-sync-helper--state-name '(:calendar-id "marx-tasks")) "org-caldav-e3ec251.el")))

(ert-deftest arca-sync-helper-test-ids-are-read-strictly ()
  (arca-sync-helper-test--in-sandbox
    (let ((file (expand-file-name "ids" root)))
      (with-temp-file file
        (insert "AB-12\n\n  x@y.z \nbad id\n\")(kill-emacs)\nAB-12\n" (make-string 256 ?x) "\n"))
      (should (equal (arca-sync-helper--read-ids file) '("AB-12" "x@y.z")))
      (should-not (arca-sync-helper--read-ids (expand-file-name "missing" root))))))

(ert-deftest arca-sync-helper-test-only-named-ids-may-be-deleted ()
  (let ((events '(("AB-12" "m" "e" 1 deleted-in-cal) ("zz" "m" "e" 1 deleted-in-cal))))
    (should (equal (arca-sync-helper--allowed events '("ab-12")) (list (car events))))
    (should-not (arca-sync-helper--allowed events nil))))

(ert-deftest arca-sync-helper-test-first-run-migrates-the-daemons-state ()
  (arca-sync-helper-test--in-sandbox
    (with-temp-file (expand-file-name (arca-sync-helper--state-name calendar)
                                      arca-sync-helper-daemon-state-directory)
      (insert (format "(setq org-caldav-previous-files '(%S))\n" real)))
    (arca-sync-helper--ensure-state)
    (should (equal (arca-sync-helper-test--slurp state)
                   (format "(setq org-caldav-previous-files '(%S))\n"
                           (arca-sync-helper--work-file calendar))))
    ;; A second run leaves the helper's own state alone.
    (with-temp-file state (insert "mine"))
    (arca-sync-helper--ensure-state)
    (should (equal (arca-sync-helper-test--slurp state) "mine"))))

(ert-deftest arca-sync-helper-test-dirty-buffer-skips-without-touching-anything ()
  (arca-sync-helper-test--in-sandbox
    (cl-letf (((symbol-function 'arca-sync-helper--mode) (lambda () 'dirty))
              ((symbol-function 'arca-sync-helper--sync) (lambda (&rest _) (error "must not sync"))))
      (should (string-prefix-p "skipped" (arca-sync-helper-sync-once)))
      (should-not (file-exists-p (arca-sync-helper--work-file calendar))))))

(ert-deftest arca-sync-helper-test-a-daemon-without-the-functions-is-never-written-under ()
  (arca-sync-helper-test--in-sandbox
    (cl-letf (((symbol-function 'arca-sync-helper--daemon)
               (lambda (form) (if (equal form '(+ 1 1)) '(0 . "2") '(1 . "*ERROR*: void-function")))))
      (should (eq (arca-sync-helper--mode) 'unready))
      (should-error (arca-sync-helper-sync-once)))
    (cl-letf (((symbol-function 'arca-sync-helper--daemon) (lambda (_form) '(1 . "can't find socket"))))
      (should (eq (arca-sync-helper--mode) 'direct)))
    (cl-letf (((symbol-function 'arca-sync-helper--daemon) (lambda (_form) '(0 . "nil"))))
      (should (eq (arca-sync-helper--mode) 'dirty)))))

(defun arca-sync-helper-test--fake-sync (new-state &optional new-text)
  "A sync that writes NEW-STATE and, when NEW-TEXT, changes the work copy."
  (lambda (calendars _ids)
    (dolist (c calendars)
      (with-temp-file (arca-sync-helper--state-file c) (insert new-state))
      (when new-text (with-temp-file (arca-sync-helper--work-file c) (insert new-text))))
    '(("marx-tasks" "X" new-in-cal cal->org))))

(ert-deftest arca-sync-helper-test-a-pull-is-applied-through-the-daemon ()
  (arca-sync-helper-test--in-sandbox
    (make-directory (file-name-directory state) t)
    (with-temp-file state (insert "old"))
    (let (asked)
      (cl-letf (((symbol-function 'arca-sync-helper--mode) (lambda () 'daemon))
                ((symbol-function 'arca-sync-helper--sync)
                 (arca-sync-helper-test--fake-sync "new" "* TODO One\n* TODO Two\n"))
                ((symbol-function 'arca-sync-helper--daemon)
                 (lambda (form) (setq asked form) '(0 . "t"))))
        (should (equal (arca-sync-helper-sync-once) "ok: 1 in, 0 out"))
        (should (equal asked `(mr-x/arca-sync-apply ,(arca-sync-helper--work-file calendar) ,real
                                                     ,(arca-sync-helper--md5 real))))
        ;; The helper itself never wrote the real file.
        (should (equal (arca-sync-helper-test--slurp real) "* TODO One\n"))
        (should (equal (arca-sync-helper-test--slurp state) "new"))))))

(ert-deftest arca-sync-helper-test-a-refused-apply-puts-the-state-back ()
  (arca-sync-helper-test--in-sandbox
    (make-directory (file-name-directory state) t)
    (with-temp-file state (insert "old"))
    (with-temp-file (arca-sync-helper--path "remove-ids") (insert "X\n"))
    (cl-letf (((symbol-function 'arca-sync-helper--mode) (lambda () 'daemon))
              ((symbol-function 'arca-sync-helper--sync)
               (arca-sync-helper-test--fake-sync "new" "* TODO Two\n"))
              ((symbol-function 'arca-sync-helper--daemon) (lambda (_form) '(0 . "nil"))))
      (should (string-match-p "1 file(s) not applied" (arca-sync-helper-sync-once)))
      (should (equal (arca-sync-helper-test--slurp state) "old"))
      (should (equal (arca-sync-helper-test--slurp real) "* TODO One\n"))
      ;; The removal was not carried out for certain: keep it for the retry.
      (should (equal (arca-sync-helper--read-ids (arca-sync-helper--path "remove-ids")) '("X"))))))

(ert-deftest arca-sync-helper-test-a-failed-sync-puts-the-state-back ()
  (arca-sync-helper-test--in-sandbox
    (make-directory (file-name-directory state) t)
    (with-temp-file state (insert "old"))
    (cl-letf (((symbol-function 'arca-sync-helper--mode) (lambda () 'daemon))
              ((symbol-function 'arca-sync-helper--sync)
               (lambda (calendars _ids)
                 (with-temp-file (arca-sync-helper--state-file (car calendars)) (insert "half"))
                 (error "server away"))))
      (should-error (arca-sync-helper-sync-once))
      (should (equal (arca-sync-helper-test--slurp state) "old")))))

(ert-deftest arca-sync-helper-test-a-push-only-run-applies-nothing-and-clears-the-ids ()
  (arca-sync-helper-test--in-sandbox
    (with-temp-file (expand-file-name "x" root) (insert ""))
    (make-directory arca-sync-helper-directory t)
    (with-temp-file (arca-sync-helper--path "remove-ids") (insert "X\nY\n"))
    (cl-letf (((symbol-function 'arca-sync-helper--mode) (lambda () 'daemon))
              ((symbol-function 'arca-sync-helper--sync)
               (lambda (calendars ids)
                 (should (equal ids '("X" "Y")))
                 ;; A removal named while this run was syncing.
                 (with-temp-file (arca-sync-helper--path "remove-ids") (insert "X\nY\nZ\n"))
                 (funcall (arca-sync-helper-test--fake-sync "new") calendars ids)))
              ((symbol-function 'arca-sync-helper--daemon) (lambda (_form) (error "must not apply"))))
      (should (equal (arca-sync-helper-sync-once) "ok: 1 in, 0 out"))
      (should (equal (arca-sync-helper--read-ids (arca-sync-helper--path "remove-ids")) '("Z"))))))

(ert-deftest arca-sync-helper-test-with-no-daemon-the-file-is-written-unless-it-moved ()
  (arca-sync-helper-test--in-sandbox
    (cl-letf (((symbol-function 'arca-sync-helper--mode) (lambda () 'direct))
              ((symbol-function 'arca-sync-helper--sync)
               (arca-sync-helper-test--fake-sync "new" "* TODO Pulled\n")))
      (should (equal (arca-sync-helper-sync-once) "ok (no daemon): 1 in, 0 out"))
      (should (equal (arca-sync-helper-test--slurp real) "* TODO Pulled\n")))
    (cl-letf (((symbol-function 'arca-sync-helper--mode) (lambda () 'direct))
              ((symbol-function 'arca-sync-helper--sync)
               (lambda (calendars ids)
                 (with-temp-file real (insert "* TODO Typed meanwhile\n"))
                 (funcall (arca-sync-helper-test--fake-sync "new" "* TODO Other\n") calendars ids))))
      (should (string-match-p "not applied" (arca-sync-helper-sync-once)))
      (should (equal (arca-sync-helper-test--slurp real) "* TODO Typed meanwhile\n")))))

(ert-deftest arca-sync-helper-test-the-lock-is-exclusive-and-a-stale-one-is-retaken ()
  (arca-sync-helper-test--in-sandbox
    (should (arca-sync-helper--lock))
    (should-not (arca-sync-helper--lock))
    (let ((arca-sync-helper-lock-stale-seconds -1))
      (should (arca-sync-helper--lock)))))

(ert-deftest arca-sync-helper-test-summary-counts-directions-and-errors ()
  (should (equal (arca-sync-helper--summary
                  '(("c" "1" new-in-cal cal->org) ("c" "2" changed-in-org org->cal)
                    ("c" "3" deleted-in-cal removed-from-org) ("c" "4" new-in-org error:double-entry)))
                 "2 in, 1 out, 1 error(s)"))
  (should (equal (arca-sync-helper--summary nil) "0 in, 0 out")))

;;; arca-sync-helper-test.el ends here
