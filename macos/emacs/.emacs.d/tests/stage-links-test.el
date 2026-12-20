;;; stage-links-test.el --- Stage visit regression checks -*- lexical-binding: t; -*-
(require 'ert)
(require 'cl-lib)
(require 'stage-links)

;; Closest: config-test-link-hint-routes-pr-links-to-review checks selection
;; dispatch. These cases cover external classification and async visit state.
(ert-deftest stage-links-classifies-local-and-tailnet-without-browsing ()
  (let (calls)
    (cl-letf (((symbol-function 'call-process)
               (lambda (&rest args) (push args calls) 0)))
      (dolist (url '("http://127.0.0.1:8795/#show=one&view=phone"
                     "http://localhost:8795/s/one/index.html"
                     "https://stage.example.ts.net:8795/#show=one"))
        (should (mr-x/stage-link-p url))
        (should (equal (car (last (car calls))) url)))
      (should (= (length calls) 3))
      (dolist (url '("https://example.org/" "file:///tmp/index.html" "/tmp/source.el" nil))
        (should-not (mr-x/stage-link-p url)))
      (should (= (length calls) 3)))
    (cl-letf (((symbol-function 'call-process) (lambda (&rest _) 3)))
      (should-not (mr-x/stage-link-p "http://localhost:5173/")))
    (cl-letf (((symbol-function 'call-process)
               (lambda (&rest _) (insert "Cannot inspect Stage addresses") 1)))
      (should-error (mr-x/stage-link-p "https://stage.example.ts.net:8795/") :type 'user-error))))

(ert-deftest stage-links-visits-asynchronously-and-suppresses-repeat ()
  (let ((mr-x/stage-visit-process nil)
        command sentinel output messages)
    (cl-letf (((symbol-function 'process-live-p) (lambda (process) (eq process 'visit)))
              ((symbol-function 'make-process)
               (lambda (&rest args)
                 (setq command (plist-get args :command)
                       sentinel (plist-get args :sentinel)
                       output (plist-get args :buffer))
                 'visit))
              ((symbol-function 'message)
               (lambda (format-string &rest args) (push (apply #'format format-string args) messages)))
              ((symbol-function 'process-status) (lambda (_) 'exit))
              ((symbol-function 'process-buffer) (lambda (_) output))
              ((symbol-function 'process-exit-status) (lambda (_) 0)))
      (unwind-protect
          (progn
            (mr-x/stage-visit "http://localhost:8795/#show=one&view=phone")
            (should (equal command (list "/usr/bin/python3" mr-x/stage-visit-script
                                        "http://localhost:8795/#show=one&view=phone")))
            (mr-x/stage-visit "http://localhost:8795/#show=one&view=phone")
            (should (string-match-p "already opening" (car messages)))
            (with-current-buffer output (insert "Stage opened in the existing tab.\n"))
            (funcall sentinel 'visit "finished")
            (should-not mr-x/stage-visit-process)
            (should-not (buffer-live-p output))
            (should (equal (car messages) "Stage opened in the existing tab.")))
        (when (buffer-live-p output) (kill-buffer output))))))

(ert-deftest stage-links-failed-visit-releases-pending-state ()
  "The success case above cannot prove failure leaves the shortcut retryable."
  (let ((mr-x/stage-visit-process nil) sentinel output message-text)
    (cl-letf (((symbol-function 'process-live-p) (lambda (_) nil))
              ((symbol-function 'make-process)
               (lambda (&rest args)
                 (setq sentinel (plist-get args :sentinel) output (plist-get args :buffer))
                 'visit))
              ((symbol-function 'message)
               (lambda (format-string &rest args) (setq message-text (apply #'format format-string args))))
              ((symbol-function 'process-status) (lambda (_) 'exit))
              ((symbol-function 'process-buffer) (lambda (_) output))
              ((symbol-function 'process-exit-status) (lambda (_) 1)))
      (unwind-protect
          (progn
            (mr-x/stage-visit "http://localhost:8795/")
            (with-current-buffer output (insert "Inspection failed; no fallback opened"))
            (funcall sentinel 'visit "failed")
            (should-not mr-x/stage-visit-process)
            (should (string-match-p "Stage visit failed: Inspection failed" message-text))
            (should-not (buffer-live-p output)))
        (when (buffer-live-p output) (kill-buffer output))))))

(provide 'stage-links-test)
