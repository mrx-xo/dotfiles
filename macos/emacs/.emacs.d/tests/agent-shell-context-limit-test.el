;;; agent-shell-context-limit-test.el --- Tests for the session-size limit -*- lexical-binding: t; -*-

;; No existing test covers the context indicator; the other agent-shell-*
;; tests exercise refs, notify, push and link hints.

(require 'ert)
(require 'cl-lib)
(require 'agent-shell-context-limit)

(defun agent-shell-context-limit-test--indicator ()
  "An indicator as agent-shell builds it below its own warning percentage."
  (propertize "150k/1m (15%%)" 'face 'agent-shell-success 'help-echo "Tokens: 150k"))

(ert-deftest agent-shell-context-limit-marks-at-the-limit ()
  "At or past the limit the indicator turns to the error face with the mark."
  (let* ((agent-shell-context-limit-tokens 120000)
         (marked (agent-shell-context-limit--mark
                  (agent-shell-context-limit-test--indicator) 120000)))
    (should (equal (substring-no-properties marked) "150k/1m (15%%) ↻"))
    ;; The header reads the face at position 0; the mark must carry it too.
    (should (eq (get-text-property 0 'face marked) 'agent-shell-error))
    (should (eq (get-text-property (1- (length marked)) 'face marked)
                'agent-shell-error))
    (should (string-match-p "fresh conversation" (get-text-property 0 'help-echo marked)))
    ;; The usage breakdown stays reachable from the tooltip.
    (should (string-match-p "Tokens: 150k" (get-text-property 0 'help-echo marked)))))

(ert-deftest agent-shell-context-limit-leaves-smaller-sessions-alone ()
  "Below the limit the indicator comes back unchanged."
  (let ((agent-shell-context-limit-tokens 120000)
        (indicator (agent-shell-context-limit-test--indicator)))
    (should (eq (agent-shell-context-limit--mark indicator 119999) indicator))))

(ert-deftest agent-shell-context-limit-can-be-disabled ()
  "A nil limit, a missing indicator or missing usage never marks."
  (let ((indicator (agent-shell-context-limit-test--indicator)))
    (let ((agent-shell-context-limit-tokens nil))
      (should (eq (agent-shell-context-limit--mark indicator 900000) indicator)))
    (let ((agent-shell-context-limit-tokens 120000))
      (should-not (agent-shell-context-limit--mark nil 900000))
      (should (eq (agent-shell-context-limit--mark indicator nil) indicator)))))

(ert-deftest agent-shell-context-limit-advice-reads-the-session-usage ()
  "The advice takes the context size from the buffer's agent-shell state."
  (let ((agent-shell-context-limit-tokens 120000)
        (indicator (agent-shell-context-limit-test--indicator)))
    (cl-letf (((symbol-function 'agent-shell--state)
               (lambda () '((:usage . ((:context-used . 150000)
                                       (:context-size . 1000000)))))))
      (should (string-suffix-p "↻" (agent-shell-context-limit--advice indicator))))
    (cl-letf (((symbol-function 'agent-shell--state)
               (lambda () (error "No agent-shell state here"))))
      (should (eq (agent-shell-context-limit--advice indicator) indicator)))))

;;; agent-shell-context-limit-test.el ends here
