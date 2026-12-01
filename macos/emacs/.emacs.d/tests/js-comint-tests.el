;;; js-comint-tests.el --- JavaScript REPL integration tests -*- lexical-binding: t; -*-

;; Run after init.el and config-tests.el (which waits for Elpaca).
(require 'ert)
(require 'cl-lib)
(require 'js-comint)

(defun js-comint-test--wait (predicate)
  "Wait up to five seconds for PREDICATE in the test REPL."
  (let ((deadline (+ (float-time) 5)))
    (while (and (< (float-time) deadline) (not (funcall predicate)))
      (accept-process-output (js-comint-get-process) 0.05))
    (should (funcall predicate))))

(defun js-comint-test--output (text)
  "Wait for literal TEXT in the test REPL."
  (js-comint-test--wait
   (lambda () (string-search text (buffer-string)))))

(defun js-comint-test--input (text)
  "Submit TEXT as if typed at the prompt."
  (goto-char (point-max))
  (insert text)
  (comint-send-input))

(defmacro js-comint-test--with-repl (&rest body)
  "Run BODY with an isolated real Node REPL."
  (declare (indent 0))
  `(let ((js-comint-buffer (generate-new-buffer-name "js-comint-test"))
         (js-comint-set-env-when-startup nil)
         (default-directory temporary-file-directory)
         (process-environment (copy-sequence process-environment)))
     (skip-unless (executable-find "node"))
     (dolist (name '("NO_COLOR" "FORCE_COLOR" "NODE_DISABLE_COLORS"))
       (setenv name nil))
     (unwind-protect
         (save-window-excursion
           (js-comint-repl)
           (js-comint-test--output "> ")
           ,@body)
       (when-let* ((proc (js-comint-get-process))) (delete-process proc))
       (when-let* ((buf (js-comint-get-buffer))) (kill-buffer buf)))))

(ert-deftest js-comint-test-clean-output-and-colors ()
  "Typed input appears once and JavaScript coloring works after edits."
  (js-comint-test--with-repl
    (js-comint-test--input "console.log('wassup twin')")
    (js-comint-test--output "\nwassup twin\n> ")
    (should (equal (buffer-substring-no-properties (point-min) (point-max))
                   "> console.log('wassup twin')\nwassup twin\n> "))
    (font-lock-ensure)
    (goto-char (point-min))
    (search-forward "'wassup twin'")
    (should (eq (get-text-property (- (point) 5) 'face) 'font-lock-string-face))
    (goto-char (point-max))
    (insert "class Example { value() { return 'colored'; } }")
    (font-lock-ensure)
    (search-backward "colored")
    (delete-region (point) (+ (point) 7))
    (insert "edited")
    (font-lock-ensure)
    (should (eq (get-text-property (1- (point)) 'face) 'font-lock-string-face))))

(ert-deftest js-comint-test-source-evaluation-and-error-recovery ()
  "Multiline source, persistent state, async results and errors work."
  (js-comint-test--with-repl
    (let ((repl (current-buffer)))
      (with-temp-buffer
        (insert "function double(x) {\n  return x * 2;\n}\nconsole.log(double(21));")
        (js-comint-send-buffer))
      (set-buffer repl))
    (js-comint-test--output "\n42\n> ")
    (js-comint-test--input "double(5)")
    (js-comint-test--output "\n10\n> ")
    (js-comint-test--input "await Promise.resolve('async works')")
    (js-comint-test--output "\n'async works'\n> ")
    (js-comint-test--input "throw new Error('expected test error')")
    (js-comint-test--output "Uncaught Error: expected test error")
    (js-comint-test--input "require('node:path').basename('/tmp/example.js')")
    (js-comint-test--output "\n'example.js'\n> ")
    (font-lock-ensure)))

(ert-deftest js-comint-test-completion ()
  "Completion returns JavaScript members without polluting the transcript."
  (js-comint-test--with-repl
    (goto-char (point-max))
    (insert "Math.")
    (let* ((capf (run-hook-with-args-until-success 'completion-at-point-functions))
           (candidates
            (with-timeout (5 (ert-fail "Completion timed out"))
              (all-completions "Math." (nth 2 capf)))))
      (should (member "Math.sqrt" candidates))
      (js-comint-test--wait (lambda () (null js-comint--completion-callbacks))))
    (should (equal (buffer-substring-no-properties (point-min) (point-max))
                   "> Math."))))

(ert-deftest js-comint-test-multiline-completion-does-not-corrupt-input ()
  "Completion must not feed probes into Node's unfinished expression."
  (js-comint-test--with-repl
    (js-comint-test--input "({ greeting: \"wassup twin\",")
    (js-comint-test--output "| ")
    (goto-char (point-max))
    (insert "count")
    (should-not (run-hook-with-args-until-success 'completion-at-point-functions))
    (insert ": 42, ready: true })")
    (comint-send-input)
    (js-comint-test--output "{ greeting: 'wassup twin', count: 42, ready: true }\n> ")
    (should-not (string-search "SyntaxError" (buffer-string)))))

(ert-deftest js-comint-test-pasted-multiline-object ()
  "A multiline paste stays local until Enter and evaluates intact."
  (js-comint-test--with-repl
    (goto-char (point-max))
    (insert "({ greeting: \"wassup twin\",\ncount")
    (should-not (run-hook-with-args-until-success 'completion-at-point-functions))
    (insert ": 42, ready: true })")
    (comint-send-input)
    (js-comint-test--output "{ greeting: 'wassup twin', count: 42, ready: true }\n> ")
    (should-not (string-search "SyntaxError" (buffer-string)))))

(ert-deftest js-comint-test-long-input ()
  "Input longer than a terminal row must not redraw into the transcript."
  (js-comint-test--with-repl
    (let* ((value (make-string 200 ?x))
           (input (concat "console.log('" value "')")))
      (js-comint-test--input input)
      (js-comint-test--output (concat "\n" value "\n> "))
      (should (equal (buffer-substring-no-properties (point-min) (point-max))
                     (concat "> " input "\n" value "\n> "))))))

(ert-deftest js-comint-test-editor-input-highlighting ()
  "REPL input gets JavaScript editor faces for properties, numbers and calls."
  (skip-unless (treesit-ready-p 'javascript t))
  (js-comint-test--with-repl
    (goto-char (point-max))
    (let ((start (point)))
      (insert "({ greeting: 'hello', count: 42, ready: true }); console.log('hi')")
      (font-lock-ensure)
      (dolist (entry '(("greeting" . font-lock-property-use-face)
                       ("42" . font-lock-number-face)
                       ("true" . font-lock-constant-face)
                       ("log" . font-lock-function-call-face)))
        (goto-char start)
        (search-forward (car entry))
        (let ((face (get-text-property (1- (point)) 'face)))
          (should (memq (cdr entry) (if (listp face) face (list face)))))))))

(ert-deftest js-comint-test-rainbow-input-delimiters ()
  "Nested input delimiters receive matching depth colors."
  (js-comint-test--with-repl
    (goto-char (point-max))
    (let ((start (point)))
      (insert "({ greeting: 'wassup twin' })")
      (font-lock-ensure)
      (goto-char start)
      (dolist (entry '(("(" . rainbow-delimiters-depth-1-face)
                       ("{" . rainbow-delimiters-depth-2-face)
                       ("}" . rainbow-delimiters-depth-2-face)
                       (")" . rainbow-delimiters-depth-1-face)))
        (search-forward (car entry))
        (let ((face (get-text-property (1- (point)) 'face)))
          (should (memq (cdr entry) (if (listp face) face (list face)))))))))

(provide 'js-comint-tests)
;;; js-comint-tests.el ends here
