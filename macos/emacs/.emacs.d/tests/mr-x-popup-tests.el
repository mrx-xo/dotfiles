;;; mr-x-popup-tests.el --- Tests for mr-x-popup -*- lexical-binding: t -*-

;;; Commentary:
;; Each test opens a real popup (buffer, window, keymaps) and replaces
;; only the blocking `recursive-edit' with a script that plays the user.
;; Keys go through `key-binding', so the overlay keymaps are what is
;; under test, not the commands called directly.
;;
;;   emacs --batch -L lisp -l tests/mr-x-popup-tests.el \
;;     -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'mr-x-popup)

(defmacro mr-x-popup-test--play (script &rest body)
  "Run BODY with every popup's blocking wait replaced by SCRIPT.
SCRIPT is a function run in the popup; it must end the popup."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'recursive-edit)
              (lambda ()
                (catch 'exit
                  (funcall ,script)
                  (error "The script never ended the popup")))))
     (save-window-excursion ,@body)))

(defun mr-x-popup-test--key (&rest keys)
  "Press each of KEYS as the user would, through the active keymaps."
  (dolist (key keys)
    (let ((command (key-binding (kbd key))))
      (unless (commandp command)
        (error "Key %s is bound to %S" key command))
      (call-interactively command))))

(defun mr-x-popup-test--popup-buffers ()
  "Return the live popup buffers."
  (cl-remove-if-not (lambda (b) (string-prefix-p "*mr-x-popup*" (buffer-name b)))
                    (buffer-list)))

;;;; Selection

(ert-deftest mr-x-popup-select-returns-the-highlighted-item ()
  (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "j" "j" "RET"))
    (should (equal "Blue" (mr-x/select "Pick" '("Red" "Green" "Blue")))))
  (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "RET"))
    (should (equal "Red" (mr-x/select "Pick" '("Red" "Green" "Blue"))))))

(ert-deftest mr-x-popup-selection-wraps-at-both-ends ()
  (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "k" "RET"))
    (should (equal "Blue" (mr-x/select "Pick" '("Red" "Green" "Blue")))))
  (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "C-n" "<down>" "j" "RET"))
    (should (equal "Red" (mr-x/select "Pick" '("Red" "Green" "Blue"))))))

(ert-deftest mr-x-popup-selection-returns-items-of-any-type ()
  (let ((items '((:title "A" :year 1999) (:title "B" :year 2006))))
    (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "j" "RET"))
      (should (equal '(:title "B" :year 2006)
                     (mr-x/select "Pick" items
                                  :render-fn (lambda (item _i _s)
                                               (plist-get item :title))))))))

(ert-deftest mr-x-popup-render-fn-sees-index-and-selection ()
  "Rows are drawn again on every move, so SELECTED-P follows the highlight."
  (let (text)
    (mr-x-popup-test--play
        (lambda ()
          (mr-x-popup-test--key "j")
          (setq text (buffer-substring-no-properties (point-min) (point-max)))
          (mr-x-popup-test--key "RET"))
      (mr-x/select "Pick" '("a" "b" "c")
                   :render-fn (lambda (item index selected-p)
                                (format "%s%d:%s" (if selected-p "*" " ") index item))))
    ;; Two columns of gutter; the marker sits on the highlighted row.
    (should (string-match-p "^   0:a\n› \\*1:b\n   2:c$" text))))

(ert-deftest mr-x-popup-multi-line-rows-keep-one-item-per-step ()
  (mr-x-popup-test--play
      (lambda ()
        ;; Continuation lines are indented under the gutter.
        (should (string-match-p "^› a\n    detail\n  b\n    detail$"
                                (buffer-substring-no-properties (point-min) (point-max))))
        (mr-x-popup-test--key "j" "j" "RET"))
    (should (equal "c" (mr-x/select "Pick" '("a" "b" "c")
                                    :render-fn (lambda (item _i _s)
                                                 (concat item "\n  detail")))))))

(ert-deftest mr-x-popup-selection-initial-index-and-on-select ()
  (let (seen)
    (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "j" "RET"))
      (should (equal "c"
                     (mr-x/popup ()
                       (mr-x/popup-selection
                        '("a" "b" "c")
                        :initial-index 1
                        :on-select (lambda (item index) (push (cons item index) seen)))))))
    (should (equal '(("c" . 2)) seen))))

(ert-deftest mr-x-popup-selection-keymap-adds-keys-without-losing-defaults ()
  (let (deleted)
    (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "j" "d" "j" "RET"))
      (should (equal "c"
                     (mr-x/popup ()
                       (mr-x/popup-selection
                        '("a" "b" "c")
                        :keymap (let ((map (make-sparse-keymap)))
                                  (define-key map (kbd "d")
                                              (lambda () (interactive)
                                                (setq deleted (mr-x/popup-current-item))))
                                  map))))))
    (should (equal "b" deleted))))

(ert-deftest mr-x-popup-selection-on-confirm-decides-the-result ()
  (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "j" "RET"))
    (should (equal '("b" . 1)
                   (mr-x/popup ()
                     (mr-x/popup-selection
                      '("a" "b")
                      :on-confirm (lambda (item index)
                                    (mr-x/popup-return (cons item index)))))))))

;;;; Cancelling

(ert-deftest mr-x-popup-cancel-returns-nil-or-signals ()
  (dolist (key '("q" "C-g"))
    (mr-x-popup-test--play (lambda () (mr-x-popup-test--key key))
      (should-not (mr-x/select "Pick" '("a" "b")))
      (should-error (mr-x/select "Pick" '("a" "b") :on-cancel 'error))))
  (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "C-g"))
    (should-not (mr-x/ask "Name?"))
    (should-error (mr-x/ask "Name?" :on-cancel 'error))))

(ert-deftest mr-x-popup-abort-of-the-recursive-edit-is-a-cancel ()
  "`abort-recursive-edit' reaches the container as a quit."
  (mr-x-popup-test--play (lambda () (signal 'quit nil))
    (should-not (mr-x/select "Pick" '("a" "b")))
    (should-error (mr-x/select "Pick" '("a" "b") :on-cancel 'error))))

(defun mr-x-popup-test--client ()
  "Return a live process standing in for an emacsclient connection."
  (make-pipe-process :name "mr-x-popup-test-client" :noquery t))

(defun mr-x-popup-test--drop (client)
  "End CLIENT and let its sentinel run, as when emacsclient is killed."
  (delete-process client)
  (accept-process-output nil 0.05))

(ert-deftest mr-x-popup-closes-as-a-cancel-when-its-client-goes-away ()
  "A caller that stopped waiting does not leave its question on screen."
  (dolist (on-cancel '(nil error))
    (let ((client (mr-x-popup-test--client)))
      (mr-x-popup-test--play (lambda ()
                               ;; A live client leaves the popup alone.
                               (mr-x/popup--reap)
                               (mr-x-popup-test--drop client)
                               (mr-x/popup--reap))
        (let ((mr-x/popup--client client))
          (if on-cancel
              (should-error (mr-x/ask "Name?" :on-cancel 'error))
            (should-not (mr-x/ask "Name?")))))))
  (should-not (mr-x-popup-test--popup-buffers)))

(ert-deftest mr-x-popup-closes-when-its-client-left-before-it-opened ()
  "Emacs runs client requests in turn, so a client can be gone already."
  (let ((client (mr-x-popup-test--client)))
    (mr-x-popup-test--drop client)
    (mr-x-popup-test--play #'mr-x/popup--reap
      (let ((mr-x/popup--client client))
        (should-error (mr-x/ask "Name?" :on-cancel 'error)))))
  (should-not (mr-x-popup-test--popup-buffers)))

(ert-deftest mr-x-popup-orphaned-popup-waits-for-the-one-on-top ()
  "Only the innermost popup can end; the orphaned one closes after it.
The popup on top was not opened by the client and must outlive it."
  (let* ((client (mr-x-popup-test--client))
         (scripts
          (list (lambda ()
                  (should (equal "typed" (mr-x/ask "Inner?")))
                  (should (cl-some (lambda (timer)
                                     (eq (timer--function timer)
                                         #'mr-x/popup--reap))
                                   timer-list))
                  (mr-x/popup--reap))
                (lambda ()
                  (mr-x-popup-test--drop client)
                  (mr-x/popup--reap)
                  (insert "typed")
                  (mr-x-popup-test--key "RET")))))
    (mr-x-popup-test--play (lambda () (funcall (pop scripts)))
      (let ((mr-x/popup--client client))
        (should-error (mr-x/ask "Outer?" :on-cancel 'error))))
    (should-not scripts))
  (should-not (mr-x-popup-test--popup-buffers)))

;;;; Text field

(ert-deftest mr-x-popup-ask-returns-the-trimmed-text ()
  (mr-x-popup-test--play (lambda () (insert "  hello there ") (mr-x-popup-test--key "RET"))
    (should (equal "hello there" (mr-x/ask "Say?" :description "context"))))
  (mr-x-popup-test--play (lambda () (insert "one") (mr-x-popup-test--key "C-j")
                           (insert "two") (mr-x-popup-test--key "C-c C-c"))
    (should (equal "one\ntwo" (mr-x/ask "Say?")))))

(ert-deftest mr-x-popup-only-the-field-accepts-typing ()
  (mr-x-popup-test--play
      (lambda ()
        ;; Focus starts in the field: letters insert.
        (should (eq 'self-insert-command (key-binding "a")))
        (insert "ok")
        ;; Anywhere else: keys are dead and edits are refused.
        (goto-char (point-min))
        (should (eq 'undefined (key-binding "a")))
        (should-error (insert "x") :type 'text-read-only)
        (should-error (delete-region (point-min) (1+ (point-min)))
                      :type 'text-read-only)
        (mr-x-popup-test--key "TAB" "RET"))
    (should (equal "ok" (mr-x/ask "Say?")))))

(ert-deftest mr-x-popup-field-placeholder-shows-only-while-empty ()
  (mr-x-popup-test--play
      (lambda ()
        (let ((ov (cl-find-if (lambda (o) (overlay-get o 'local-map))
                              (overlays-in (point-min) (point-max)))))
          (should (equal "Type here" (substring-no-properties
                                      (overlay-get ov 'after-string))))
          (insert "x")
          (should-not (overlay-get ov 'after-string))
          (delete-char -1)
          (should (overlay-get ov 'after-string)))
        (mr-x-popup-test--key "C-g"))
    (mr-x/popup ()
      (mr-x/popup-text-field :label "Answer:" :placeholder "Type here"))))

(ert-deftest mr-x-popup-field-on-submit-and-keymap ()
  (let (submitted)
    (mr-x-popup-test--play
        (lambda ()
          (insert "query")
          (mr-x-popup-test--key "RET")   ; custom submit: popup stays open
          (mr-x-popup-test--key "C-c x"))
      (should (eq 'extra
                  (mr-x/popup ()
                    (mr-x/popup-text-field
                     :on-submit (lambda (text) (setq submitted text))
                     :keymap (let ((map (make-sparse-keymap)))
                               (define-key map (kbd "C-c x")
                                           (lambda () (interactive)
                                             (mr-x/popup-return 'extra)))
                               map))))))
    (should (equal "query" submitted))))

;;;; Selection and field together

(ert-deftest mr-x-popup-select-or-input-takes-a-pick-or-typed-text ()
  ;; Pick from the list.
  (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "j" "RET"))
    (should (equal "b" (mr-x/select-or-input "Which?" '("a" "b")))))
  ;; TAB to the field and type.
  (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "TAB") (insert "other")
                           (mr-x-popup-test--key "RET"))
    (should (equal "other" (mr-x/select-or-input "Which?" '("a" "b")))))
  ;; `i' also reaches the field; an empty field confirms the highlight.
  (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "j" "i" "RET"))
    (should (equal "b" (mr-x/select-or-input "Which?" '("a" "b"))))))

(ert-deftest mr-x-popup-tab-cycles-focus-between-list-and-field ()
  (mr-x-popup-test--play
      (lambda ()
        (should (eq 'mr-x/popup-selection-next (key-binding "j")))
        (mr-x-popup-test--key "TAB")
        (should (eq 'self-insert-command (key-binding "j")))
        (mr-x-popup-test--key "TAB")
        (should (eq 'mr-x/popup-selection-next (key-binding "j")))
        (mr-x-popup-test--key "TAB" "<escape>")
        (should (eq 'mr-x/popup-selection-next (key-binding "j")))
        (mr-x-popup-test--key "q"))
    (mr-x/select-or-input "Which?" '("a" "b"))))

(ert-deftest mr-x-popup-set-items-fills-a-list-without-touching-the-field ()
  "The search-as-you-type shape: a field on top, results that arrive later."
  (let (results)
    (mr-x-popup-test--play
        (lambda ()
          (insert "que")
          (mr-x-popup-test--key "RET")          ; fills the list
          (should (equal "que" (mr-x/popup--field-text (mr-x/popup--current-field))))
          (mr-x-popup-test--key "TAB" "j" "RET"))
      (should (equal "que-2"
                     (mr-x/popup ()
                       (mr-x/popup-text-field
                        :label "Query:"
                        :on-submit (lambda (text)
                                     (mr-x/popup-selection-set-items
                                      results (list (concat text "-1") (concat text "-2")))))
                       (mr-x/popup-separator)
                       (setq results (mr-x/popup-selection nil))))))))

;;;; Confirm

(ert-deftest mr-x-popup-confirm-answers-yes-or-no ()
  (dolist (case '((("y") . t) (("n") . nil) (("RET") . t) (("j" "RET") . nil)
                  (("q") . nil)))
    (mr-x-popup-test--play (lambda () (apply #'mr-x-popup-test--key (car case)))
      (should (eq (cdr case)
                  (mr-x/confirm "Delete 3 files?" :description "No undo."
                                :yes "Delete" :no "Cancel"))))))

;;;; Container

(ert-deftest mr-x-popup-cleans-up-after-return-cancel-and-error ()
  (let ((windows (length (window-list))))
    (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "RET"))
      (mr-x/select "Pick" '("a")))
    (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "q"))
      (mr-x/select "Pick" '("a")))
    (mr-x-popup-test--play (lambda () (error "Boom in a callback"))
      (should-error (mr-x/select "Pick" '("a"))))
    (should-error (mr-x/popup () (error "Boom while building")))
    (should-not (mr-x-popup-test--popup-buffers))
    (should (= windows (length (window-list))))))

(ert-deftest mr-x-popup-header-and-text-rendering ()
  (let (header text)
    (mr-x-popup-test--play
        (lambda ()
          (setq header header-line-format
                text (buffer-substring-no-properties (point-min) (point-max)))
          (mr-x-popup-test--key "q"))
      (mr-x/popup (:header "Weekly Review")
        (mr-x/popup-text "Some **bold**, *slanted* and `code` text")
        (mr-x/popup-separator)))
    (should (equal " Weekly Review" (substring-no-properties header)))
    (should (string-prefix-p "Some bold, slanted and code text\n" text)))
  (mr-x-popup-test--play
      (lambda () (should-not header-line-format) (mr-x-popup-test--key "q"))
    (mr-x/popup () (mr-x/popup-text "No header"))))

(ert-deftest mr-x-popup-raw-keys-stay-in-their-popup ()
  (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "x"))
    (should (eq 'raw
                (mr-x/popup ()
                  (mr-x/popup-raw
                    (insert "custom\n")
                    (local-set-key (kbd "x") (lambda () (interactive)
                                               (mr-x/popup-return 'raw))))))))
  (should-not (lookup-key mr-x/popup-mode-map (kbd "x"))))

(ert-deftest mr-x-popup-chained-popups-are-independent ()
  "The wizard shape: one popup after another, each with its own result."
  (let ((answers (list (lambda () (insert "proj") (mr-x-popup-test--key "RET"))
                       (lambda () (mr-x-popup-test--key "j" "RET"))
                       (lambda () (mr-x-popup-test--key "y")))))
    (mr-x-popup-test--play (lambda () (funcall (pop answers)))
      (should (equal '("proj" "CLI" t)
                     (list (mr-x/ask "Name?")
                           (mr-x/select "Type?" '("Web" "CLI"))
                           (mr-x/confirm "Create?")))))))

(ert-deftest mr-x-popup-pauses-cursor-blinking-only-while-open ()
  (let ((blink-cursor-mode t) calls)
    (cl-letf (((symbol-function 'blink-cursor-mode)
               (lambda (&optional arg) (push arg calls))))
      (mr-x-popup-test--play (lambda ()
                               (should (equal '(-1) calls))
                               (mr-x-popup-test--key "RET"))
        (mr-x/select "Pick" '("a")))
      ;; Restored after a normal exit and after an error in a callback.
      (should (equal '(1 -1) calls))
      (mr-x-popup-test--play (lambda () (error "Boom"))
        (should-error (mr-x/select "Pick" '("a"))))
      (should (equal '(1 -1 1 -1) calls))))
  ;; Blinking that was off stays off.
  (let ((blink-cursor-mode nil) calls)
    (cl-letf (((symbol-function 'blink-cursor-mode)
               (lambda (&optional arg) (push arg calls))))
      (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "RET"))
        (mr-x/select "Pick" '("a")))
      (should-not calls))))

;;;; Old entry point

(ert-deftest mr-x-popup-prompt-keeps-its-old-contract ()
  (with-suppressed-warnings ((obsolete mr-x/popup-prompt))
    ;; Options: pick one, or type instead.
    (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "j" "RET"))
      (should (equal "B" (mr-x/popup-prompt "Next?" "desc" '("A" "B")))))
    (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "TAB") (insert "C")
                             (mr-x-popup-test--key "RET"))
      (should (equal "C" (mr-x/popup-prompt "Next?" nil '("A" "B") :header "H"))))
    ;; No options: text only.  Cancel returns nil without signalling.
    (mr-x-popup-test--play (lambda () (insert "free") (mr-x-popup-test--key "RET"))
      (should (equal "free" (mr-x/popup-prompt "Mind?"))))
    (mr-x-popup-test--play (lambda () (mr-x-popup-test--key "C-g"))
      (should-not (mr-x/popup-prompt "Mind?")))))

(provide 'mr-x-popup-tests)

;;; mr-x-popup-tests.el ends here
