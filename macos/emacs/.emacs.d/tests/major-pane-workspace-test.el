;;; major-pane-workspace-test.el --- Tests for the open-convo snapshot -*- lexical-binding: t; -*-

;; Run:
;;   emacs --batch -L lisp -l tests/major-pane-workspace-test.el \
;;     -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'major-pane)
(require 'major-pane-workspace)
;; Loaded here so the resume path's own `require' does not reload the
;; real module over a `cl-letf' stub mid-test.
(require 'agent-shell-bookmark)
;; Same for `major-pane-workspace--start-all', which requires this before
;; calling `mr-x/crash-workspace-start'; loading it there would replace
;; the test's stub.
(require 'mr-x-crash-workspace)

(defvar agent-shell--state)
;; Declared special so the `let' in the path tests binds it dynamically.
(defvar no-littering-var-directory)
(defvar agent-recall--index)

(defmacro mpw-test--with-convos (specs &rest body)
  "Run BODY with fake convo buffers registered in major-pane.
SPECS is a list of (NAME SESSION-ID CWD AGENT LABEL ANCHORED).  A nil
SESSION-ID mimics a shell that has not finished session/new yet.
Every test starts from an empty pane and a fresh temp workspace file."
  (declare (indent 1))
  `(let ((major-pane--state (major-pane--make-state))
         (major-pane--labels (make-hash-table :test #'eq))
         (major-pane--anchored nil)
         (major-pane-workspace-file (make-temp-file "mpw-test-" nil ".el"))
         (major-pane-workspace--boot nil)
         (bufs nil))
     (unwind-protect
         (progn
           (dolist (spec ',specs)
             (cl-destructuring-bind (name sid cwd agent label anchored) spec
               (let ((buf (generate-new-buffer name)))
                 (push buf bufs)
                 (with-current-buffer buf
                   (setq default-directory cwd)
                   (setq-local agent-shell--state
                               (list (cons :session (list (cons :id sid)))
                                     (cons :agent-config
                                           (list (cons :identifier agent))))))
                 (setf (major-pane-state-conversations major-pane--state)
                       (append (major-pane-state-conversations major-pane--state)
                               (list buf)))
                 (when label (puthash buf label major-pane--labels))
                 (when anchored (push buf major-pane--anchored)))))
           ,@body)
       (mapc #'kill-buffer bufs)
       (delete-file major-pane-workspace-file))))

;;; collect

(ert-deftest major-pane-workspace-collect-follows-pane-order ()
  "Entries come out in `major-pane--ordered-convos' order with all fields."
  (mpw-test--with-convos (("Agent @ a" "sid-a" "/tmp/a/" "claude-code" "alpha" nil)
                          ("Agent @ b" "sid-b" "/tmp/b/" "codex" nil t))
    (let ((entries (major-pane-workspace--collect)))
      (should (equal (mapcar (lambda (e) (plist-get e :session-id)) entries)
                     '("sid-b" "sid-a")))
      (let ((a (cadr entries)))
        (should (equal (plist-get a :cwd) "/tmp/a/"))
        (should (equal (plist-get a :agent) "claude-code"))
        (should (equal (plist-get a :label) "alpha"))
        (should (equal (plist-get a :buffer-name) "Agent @ a"))
        (should-not (plist-get a :anchored)))
      (should (plist-get (car entries) :anchored)))))

(ert-deftest major-pane-workspace-collect-skips-sessionless-buffers ()
  "A shell with no session id yet cannot be resumed, so it is left out."
  (mpw-test--with-convos (("Agent @ new" nil "/tmp/n/" "claude-code" nil nil)
                          ("Agent @ old" "sid-o" "/tmp/o/" "claude-code" nil nil))
    (should (equal (mapcar (lambda (e) (plist-get e :session-id))
                           (major-pane-workspace--collect))
                   '("sid-o")))))

;;; save / load history

(ert-deftest major-pane-workspace-first-save-pushes-new-snapshot ()
  "The first save of an Emacs process adds a snapshot; later saves replace it."
  (mpw-test--with-convos (("Agent @ a" "sid-a" "/tmp/a/" "claude-code" nil nil))
    ;; Pretend a previous Emacs left one snapshot behind.
    (major-pane-workspace--write
     (list (list :started "2026-01-01 00:00:00" :saved "2026-01-01 00:00:00"
                 :convos (list (list :session-id "sid-prev")))))
    (major-pane-workspace-save)
    (let ((snaps (major-pane-workspace--read)))
      (should (= (length snaps) 2))
      (should (equal (plist-get (car (plist-get (car snaps) :convos)) :session-id)
                     "sid-a"))
      (should (equal (plist-get (car (plist-get (cadr snaps) :convos)) :session-id)
                     "sid-prev")))
    ;; Second save in the same process updates the head, no new entry.
    (major-pane-workspace-save)
    (should (= (length (major-pane-workspace--read)) 2))))

(ert-deftest major-pane-workspace-history-is-capped ()
  "Only `major-pane-workspace-history-size' snapshots survive a save."
  (mpw-test--with-convos (("Agent @ a" "sid-a" "/tmp/a/" "claude-code" nil nil))
    (let ((major-pane-workspace-history-size 3))
      (major-pane-workspace--write
       (cl-loop for i from 1 to 5
                collect (list :started (format "2026-01-0%d 00:00:00" i)
                              :saved (format "2026-01-0%d 00:00:00" i)
                              :convos (list (list :session-id (format "s%d" i))))))
      (major-pane-workspace-save)
      (let ((snaps (major-pane-workspace--read)))
        (should (= (length snaps) 3))
        (should (equal (plist-get (car (plist-get (car snaps) :convos)) :session-id)
                       "sid-a"))
        ;; Oldest ones fall off, newest previous ones stay.
        (should (equal (mapcar (lambda (s)
                                 (plist-get (car (plist-get s :convos)) :session-id))
                               (cdr snaps))
                       '("s1" "s2")))))))

(ert-deftest major-pane-workspace-empty-pane-does-not-create-snapshot ()
  "No convos and no snapshot for this process yet: leave the file alone."
  (mpw-test--with-convos ()
    (major-pane-workspace--write
     (list (list :started "x" :saved "x" :convos (list (list :session-id "sid-prev")))))
    (major-pane-workspace-save)
    (let ((snaps (major-pane-workspace--read)))
      (should (= (length snaps) 1))
      (should (equal (plist-get (car (plist-get (car snaps) :convos)) :session-id)
                     "sid-prev")))))

;;; file path

(ert-deftest major-pane-workspace-file-resolves-no-littering-late ()
  "With no explicit file, the path follows no-littering even when that
variable only became bound after the module loaded."
  (let ((major-pane-workspace-file nil)
        (no-littering-var-directory "/tmp/mpw-var/"))
    (should (equal (major-pane-workspace--file)
                   "/tmp/mpw-var/major-pane/workspace.el"))))

(ert-deftest major-pane-workspace-explicit-file-wins ()
  "An explicit `major-pane-workspace-file' is used as-is."
  (let ((major-pane-workspace-file "/tmp/explicit.el")
        (no-littering-var-directory "/tmp/mpw-var/"))
    (should (equal (major-pane-workspace--file) "/tmp/explicit.el"))))

;;; default snapshot

(ert-deftest major-pane-workspace-default-snapshot-skips-own-process ()
  "After a restart the picker defaults to the previous process's snapshot,
not the one this process is writing."
  (let ((major-pane-workspace--boot "now")
        (snaps (list (list :started "now" :convos nil)
                     (list :started "before" :convos nil)
                     (list :started "older" :convos nil))))
    (should (equal (plist-get (major-pane-workspace--default-snapshot snaps) :started)
                   "before"))))

(ert-deftest major-pane-workspace-default-snapshot-skips-empty-older ()
  "A previous process that ended with no convos does not hide the set
before it: the newest older snapshot that holds convos is the default."
  (let ((major-pane-workspace--boot "now")
        (snaps (list (list :started "now" :convos '((:session-id "open")))
                     (list :started "blip" :convos nil)
                     (list :started "before" :convos '((:session-id "a")))
                     (list :started "older" :convos '((:session-id "b"))))))
    (should (equal (plist-get (major-pane-workspace--default-snapshot snaps) :started)
                   "before"))))

(ert-deftest major-pane-workspace-default-snapshot-falls-back-to-own ()
  "With no older snapshot on file, the current process's one is used."
  (let ((major-pane-workspace--boot "now")
        (snaps (list (list :started "now" :convos nil))))
    (should (equal (plist-get (major-pane-workspace--default-snapshot snaps) :started)
                   "now"))))

;;; live lookup

(ert-deftest major-pane-workspace-live-buffer-finds-open-session ()
  "An entry whose session is already open maps back to that buffer."
  (mpw-test--with-convos (("Agent @ a" "sid-a" "/tmp/a/" "claude-code" nil nil))
    (should (equal (buffer-name (major-pane-workspace--live-buffer "sid-a"))
                   "Agent @ a"))
    (should-not (major-pane-workspace--live-buffer "sid-nope"))))

;;; resume dispatch

(ert-deftest major-pane-workspace-resume-entry-switches-when-open ()
  "Resuming an already-open session displays it instead of starting another."
  (mpw-test--with-convos (("Agent @ a" "sid-a" "/tmp/a/" "claude-code" nil nil))
    (let (resumed displayed)
      (cl-letf (((symbol-function 'syzygy-recall--entry-initialized-p) (lambda (_) t))
                ((symbol-function 'agent-shell-bookmark--resume)
                 (lambda (&rest args) (setq resumed args) nil))
                ((symbol-function 'pop-to-buffer)
                 (lambda (buf &rest _) (setq displayed buf))))
        (major-pane-workspace--resume-entry
         (list :session-id "sid-a" :cwd "/tmp/a/" :agent "claude-code"))
        (should-not resumed)
        (should (equal (buffer-name displayed) "Agent @ a"))))))

(ert-deftest major-pane-workspace-resume-entry-resumes-when-closed ()
  "A closed session goes through the bookmark resume path with its fields."
  (mpw-test--with-convos ()
    (let (resumed)
      (cl-letf (((symbol-function 'syzygy-recall-resume-entry)
                 (lambda (entry _done)
                   (setq resumed (list (plist-get entry :session-id)
                                       (plist-get entry :cwd) (plist-get entry :agent))) nil)))
        (major-pane-workspace--resume-entry
         (list :session-id "sid-z" :cwd "/tmp/z/" :agent "codex"))
        (should (equal resumed '("sid-z" "/tmp/z/" "codex")))))))

;; Closest: ...-resume-entry-resumes-when-closed, which covers the resume
;; call.  Choosing a row is a desk resume: a message held for the session
;; is offered once it is back, as agent-recall's and a bookmark's resume do.
(ert-deftest major-pane-workspace-desk-resume-offers-the-held-message ()
  (mpw-test--with-convos ()
    (let ((buffer (generate-new-buffer " *resumed*")) offered)
      (unwind-protect
          (cl-letf (((symbol-function 'syzygy-recall-resume-entry)
                     (lambda (_entry done)
                       (funcall done `((ok . t) (bufferName . ,(buffer-name buffer)))) nil))
                    ((symbol-function 'pop-to-buffer) #'ignore)
                    ((symbol-function 'major-pane-workspace-request-save) #'ignore)
                    ((symbol-function 'mr-x/review-fix--offer-after-resume)
                     (lambda (sid) (push sid offered))))
            (major-pane-workspace--resume-entry
             (list :session-id "sid-z" :cwd "/tmp/z/" :agent "codex"))
            (should (equal offered '("sid-z")))
            ;; A resume that failed offers nothing.
            (cl-letf (((symbol-function 'syzygy-recall-resume-entry)
                       (lambda (_entry done) (funcall done '((ok . :false) (error . "gone"))) nil)))
              (major-pane-workspace--resume-entry
               (list :session-id "sid-y" :cwd "/tmp/y/" :agent "codex")))
            (should (equal offered '("sid-z"))))
        (kill-buffer buffer)))))

(ert-deftest major-pane-workspace-candidates-mark-open-sessions ()
  "Picker rows show label, project and agent, and flag open sessions."
  (mpw-test--with-convos (("Agent @ a" "sid-a" "/tmp/proj-a/" "claude-code" "alpha" nil))
    (let* ((snap (list :started "x" :saved "x"
                       :convos (list (list :session-id "sid-a" :cwd "/tmp/proj-a/"
                                           :agent "claude-code" :label "alpha")
                                     (list :session-id "sid-b" :cwd "/tmp/proj-b/"
                                           :agent "codex" :label nil
                                           :buffer-name "Agent @ b"))))
           (rows (mapcar #'car (major-pane-workspace--candidates snap))))
      (should (= (length rows) 2))
      (should (string-match-p "alpha" (car rows)))
      (should (string-match-p "proj-a" (car rows)))
      (should (string-match-p "open" (car rows)))
      (should (string-match-p "proj-b" (cadr rows)))
      (should-not (string-match-p "open" (cadr rows))))))

;;; transcripts (agent-recall integration)

(ert-deftest major-pane-workspace-collect-captures-transcript-from-index ()
  "When agent-recall's index knows the session, its transcript path is stored."
  (mpw-test--with-convos (("Agent @ a" "sid-a" "/tmp/a/" "claude-code" nil nil))
    (let ((agent-recall--index (make-hash-table :test 'equal)))
      (puthash "/tmp/a/.agent-shell/transcripts/t.md"
               (list :session-id "sid-a") agent-recall--index)
      (should (equal (plist-get (car (major-pane-workspace--collect)) :transcript)
                     "/tmp/a/.agent-shell/transcripts/t.md")))))

(ert-deftest major-pane-workspace-candidates-carry-transcript-payload ()
  "Rows carry the transcript path as the `agent-recall-file' text property
so agent-recall's embark actions (o/r/R) work on them.
Whether the real agent-recall is loaded depends on which tests ran
before this one, so the index is pinned to an empty table and the
path is compared by truename: the real `agent-recall--make-candidate'
canonicalises it (/private/var on macOS), the plain recipe does not."
  (mpw-test--with-convos ()
    (let* ((file (make-temp-file "mpw-transcript-" nil ".md"))
           (snap (list :started "x" :saved "x"
                       :convos (list (list :session-id "sid-a" :cwd "/tmp/a/"
                                           :agent "claude-code" :label "alpha"
                                           :transcript file))))
           (agent-recall--index (make-hash-table :test #'equal))
           (row (cl-letf (((symbol-function 'agent-recall--index-ensure)
                           #'ignore))
                  (car (car (major-pane-workspace--candidates snap))))))
      (unwind-protect
          (should (equal (file-truename
                          (get-text-property 0 'agent-recall-file row))
                         (file-truename file)))
        (delete-file file)))))

(ert-deftest major-pane-workspace-select-opens-transcript-when-known ()
  "Choosing a row with a transcript opens it like agent-recall browse does."
  (mpw-test--with-convos ()
    (let ((file (make-temp-file "mpw-transcript-" nil ".md"))
          opened resumed)
      (unwind-protect
          (cl-letf (((symbol-function 'agent-recall--open-transcript)
                     (lambda (f &rest _) (setq opened f)))
                    ((symbol-function 'agent-shell-bookmark--resume)
                     (lambda (&rest args) (setq resumed args) nil)))
            (major-pane-workspace--select-entry
             (list :session-id "sid-a" :cwd "/tmp/a/" :agent "claude-code"
                   :transcript file))
            (should (equal opened file))
            (should-not resumed))
        (delete-file file)))))

(ert-deftest major-pane-workspace-select-resumes-without-transcript ()
  "With no transcript on record, choosing a row falls back to resuming."
  (mpw-test--with-convos ()
    (let (resumed)
      (cl-letf (((symbol-function 'syzygy-recall-resume-entry)
                 (lambda (entry _done)
                   (setq resumed (list (plist-get entry :session-id)
                                       (plist-get entry :cwd) (plist-get entry :agent))) nil)))
        (major-pane-workspace--select-entry
         (list :session-id "sid-a" :cwd "/tmp/a/" :agent "claude-code"))
        (should (equal resumed '("sid-a" "/tmp/a/" "claude-code")))))))

;;; agent-recall styling

(defmacro mpw-test--with-fake-agent-recall (&rest body)
  "Run BODY with the agent-recall formatting helpers stubbed in.
The stubs mimic browse's row recipe without loading the real package."
  (declare (indent 0))
  `(let ((agent-recall--index (make-hash-table :test #'equal)))
     (cl-letf (((symbol-function 'agent-recall--index-ensure) #'ignore)
              ((symbol-function 'agent-recall--index-entry-for-file)
              (lambda (_file) (list :project "proj-a"
                                    :timestamp "2026-09-06-15-10-46")))
             ((symbol-function 'agent-recall--provider-icon)
              (lambda (_file _entry) "A "))
             ((symbol-function 'agent-recall--display-timestamp)
              (lambda (_ts) "Sep 06 15:10:46"))
             ((symbol-function 'agent-recall--make-candidate)
              (lambda (display file &optional line kind)
                (propertize (copy-sequence display)
                            'agent-recall-file file
                            'agent-recall-line line
                            'agent-recall-origin-kind kind)))
             ((symbol-function 'agent-recall--disambiguate-candidates)
              #'identity))
       ,@body)))

(ert-deftest major-pane-workspace-candidates-survive-loaded-recall-without-index ()
  "agent-recall loaded but its index never built must not break the picker.
Buffer hooks pull agent-recall in lazily with `agent-recall--index' nil;
`agent-recall--index-entry-for-file' errors on that, so such rows fall
back to the plain recipe and still carry the transcript payload."
  (mpw-test--with-convos ()
    (let ((file (make-temp-file "mpw-transcript-" nil ".md")))
      (unwind-protect
          (mpw-test--with-fake-agent-recall
            (let ((agent-recall--index nil))
              (cl-letf (((symbol-function 'agent-recall--index-entry-for-file)
                         (lambda (_file) (error "index is nil"))))
                (let* ((snap (list :started "x" :saved "x"
                                   :convos (list (list :session-id "sid-a"
                                                       :cwd "/tmp/a/"
                                                       :agent "claude-code"
                                                       :label "alpha"
                                                       :transcript file))))
                       (row (car (car (major-pane-workspace--candidates snap)))))
                  (should (string-match-p "alpha" row))
                  (should (equal (get-text-property 0 'agent-recall-file row)
                                 file))))))
        (delete-file file)))))

(ert-deftest major-pane-workspace-candidates-use-browse-recipe ()
  "With agent-recall present, rows look like browse rows: icon, project,
timestamp, label, plus the open marker, and carry the browse payload."
  (mpw-test--with-convos (("Agent @ a" "sid-a" "/tmp/proj-a/" "claude-code" "alpha" nil))
    (let ((file (make-temp-file "mpw-transcript-" nil ".md")))
      (unwind-protect
          (mpw-test--with-fake-agent-recall
            (let* ((snap (list :started "x" :saved "x"
                               :convos (list (list :session-id "sid-a"
                                                   :cwd "/tmp/proj-a/"
                                                   :agent "claude-code"
                                                   :label "alpha"
                                                   :transcript file))))
                   (row (car (car (major-pane-workspace--candidates snap)))))
              (should (equal (substring-no-properties row)
                             "A [proj-a] Sep 06 15:10:46  alpha  (open)"))
              (should (equal (get-text-property 0 'agent-recall-file row) file))
              (should (eq (get-text-property 0 'agent-recall-origin-kind row)
                          'browse))))
        (delete-file file)))))

(ert-deftest major-pane-workspace-resume-reads-through-agent-recall-picker ()
  "When agent-recall's browse reader exists, the picker goes through it and
the chosen row maps back to its entry."
  (mpw-test--with-convos ()
    (let ((file (make-temp-file "mpw-transcript-" nil ".md"))
          opened seen)
      (unwind-protect
          (mpw-test--with-fake-agent-recall
            (cl-letf (((symbol-function 'agent-recall--read-browse-candidate)
                       (lambda (candidates)
                         (setq seen candidates)
                         ;; Pick the last row (the only convo).
                         (car (last candidates))))
                      ((symbol-function 'agent-recall--open-transcript)
                       (lambda (f &rest _) (setq opened f))))
              (major-pane-workspace--write
               (list (list :started "x" :saved "x"
                           :convos (list (list :session-id "sid-a"
                                               :cwd "/tmp/proj-a/"
                                               :agent "claude-code"
                                               :label "alpha"
                                               :transcript file)))))
              (major-pane-workspace-resume)
              (should (= (length seen) 2))
              (should (string-prefix-p "[resume all 1]"
                                       (substring-no-properties (car seen))))
              (should (equal opened file))))
        (delete-file file)))))

(ert-deftest major-pane-workspace-resume-all-row-starts-every-entry ()
  "Choosing the \"[resume all N]\" row hands the whole snapshot over."
  (mpw-test--with-convos ()
    (let* ((entries (list (list :session-id "sid-a" :cwd "/tmp/" :agent "claude-code")
                          (list :session-id "sid-b" :cwd "/tmp/" :agent "codex")))
           started)
      (cl-letf (((symbol-function 'major-pane-workspace--read-choice)
                 (lambda (candidates _snapshot) (car candidates)))
                ((symbol-function 'mr-x/crash-workspace-start)
                 (lambda (_owner workspace &rest _) (setq started workspace))))
        (major-pane-workspace--write
         (list (list :started "x" :saved "x" :convos entries)))
        (major-pane-workspace-resume)
        (should (equal started entries))))))

;; agent-recall's suspendable picker appends an invisible Consult tofu
;; character (>= #x100000) to every row, so both RET and the returned
;; choice carry it.
(ert-deftest major-pane-workspace-all-row-matches-through-consult-tofu ()
  (let ((encoded (concat "[resume all 3]" (string #x100003))))
    (should (major-pane-workspace--all-row-p encoded "[resume all 3]"))
    (should-not (major-pane-workspace--all-row-p
                 (concat "A [proj] alpha" (string #x100001)) "[resume all 3]"))))

(ert-deftest major-pane-workspace-resume-accepts-encoded-choices ()
  "The all row and a plain row are both recognised with a tofu suffix."
  (mpw-test--with-convos ()
    (let* ((entries (list (list :session-id "sid-a" :cwd "/tmp/" :agent "claude-code")
                          (list :session-id "sid-b" :cwd "/tmp/" :agent "codex")))
           (pick 0) started selected)
      (cl-letf (((symbol-function 'major-pane-workspace--read-choice)
                 (lambda (candidates _snapshot)
                   (concat (nth pick candidates) (string (+ #x100000 pick)))))
                ((symbol-function 'mr-x/crash-workspace-start)
                 (lambda (_owner workspace &rest _) (setq started workspace)))
                ((symbol-function 'major-pane-workspace--select-entry)
                 (lambda (entry) (setq selected entry))))
        (major-pane-workspace--write
         (list (list :started "x" :saved "x" :convos entries)))
        (major-pane-workspace-resume)
        (should (equal started entries))
        (setq pick 2)
        (major-pane-workspace-resume)
        (should (equal selected (nth 1 entries)))))))

(ert-deftest major-pane-workspace-ret-on-all-row-accepts ()
  "agent-recall's picker RET accepts the all row instead of refusing it,
and still visits on any other row."
  (let ((major-pane-workspace--all-row (propertize "[resume all 3]" 'x 1))
        exited current)
    (cl-letf (((symbol-function 'agent-recall-consult--current-candidate)
               (lambda () current))
              ((symbol-function 'agent-recall-consult--lookup-candidate)
               (lambda (c _lookup) c))
              ((symbol-function 'vertico-exit) (lambda () (setq exited t))))
      (setq current "[resume all 3]")
      (should (major-pane-workspace--visit-or-accept-all))
      (should exited)
      (setq exited nil current "A [proj] Sep 06  alpha")
      (should-not (major-pane-workspace--visit-or-accept-all))
      (should-not exited))))

(ert-deftest major-pane-workspace-resume-all-starts-every-entry-without-picker ()
  "resume-all hands the whole snapshot to crash-workspace, in order, and
never opens a picker."
  (mpw-test--with-convos ()
    (let* ((entries (list (list :session-id "sid-a" :cwd "/tmp/" :agent "claude-code")
                          (list :session-id "sid-b" :cwd "/tmp/" :agent "codex")))
           started)
      (cl-letf (((symbol-function 'mr-x/crash-workspace-start)
                 (lambda (_owner workspace &rest _) (setq started workspace)))
                ((symbol-function 'major-pane-workspace--read-choice)
                 (lambda (&rest _) (error "Picker must not open"))))
        (major-pane-workspace--write
         (list (list :started "x" :saved "x" :convos entries)))
        (major-pane-workspace-resume-all)
        (should (equal started entries))))))

(provide 'major-pane-workspace-test)
;;; major-pane-workspace-test.el ends here

(ert-deftest major-pane-workspace-includes-ejected-excludes-workers ()
  (mpw-test--with-convos (("pane" "a" "/tmp/" codex nil nil)
                          ("ejected" "b" "/tmp/" codex nil nil)
                          ("worker" "c" "/tmp/" codex nil nil))
    (let ((ejected (get-buffer "ejected")) (worker (get-buffer "worker")))
      (setf (major-pane-state-conversations major-pane--state) (list (get-buffer "pane")))
      (with-current-buffer ejected (setq-local major-pane--excluded 'ejected))
      (with-current-buffer worker (setq-local major-pane--excluded t))
      (should (equal (mapcar (lambda (e) (plist-get e :session-id))
                            (major-pane-workspace--collect)) '("a" "b")))
      (should (eq (plist-get (cadr (major-pane-workspace--collect)) :membership) 'ejected)))))

(ert-deftest major-pane-workspace-events-save-and-close-without-idle ()
  (mpw-test--with-convos (("event-chat" "a" "/tmp/" codex nil nil))
    (let ((noninteractive nil)
          (major-pane-workspace-mode nil)
          (major-pane-workspace-capture-function nil)
          (major-pane-workspace--timer nil)
          (major-pane-workspace--last-written nil))
      (unwind-protect
          (progn
            (major-pane-workspace-mode 1)
            (major-pane-workspace-request-save)
            (sleep-for 0.05)
            (should (equal (plist-get (car (plist-get (car (major-pane-workspace--read)) :convos)) :session-id) "a"))
            (with-current-buffer (get-buffer "event-chat")
              (major-pane-workspace--watch-buffer)
              (kill-buffer))
            (sleep-for 0.05)
            (should-not (plist-get (car (major-pane-workspace--read)) :convos)))
        (major-pane-workspace-mode -1)))))

(ert-deftest major-pane-workspace-session-ready-and-label-events-persist ()
  (mpw-test--with-convos (("ready-chat" nil "/tmp/" codex nil nil))
    (let ((noninteractive nil) (major-pane-workspace-mode nil)
          (major-pane-workspace-capture-function nil)
          (major-pane-workspace--timer nil) (major-pane-workspace--last-written nil)
          subscriber)
      (cl-letf (((symbol-function 'agent-shell-subscribe-to)
                 (lambda (&rest args) (setq subscriber (plist-get args :on-event)) 42))
                ((symbol-function 'agent-shell-unsubscribe) (lambda (&rest _) nil)))
        (unwind-protect
            (progn
              (with-current-buffer (get-buffer "ready-chat")
                (setq-local major-mode 'agent-shell-mode))
              (major-pane-workspace-mode 1)
              (sleep-for 0.02)
              (should-not major-pane-workspace--boot)
              (with-current-buffer (get-buffer "ready-chat")
                (setf (alist-get :session agent-shell--state) '((:id . "forked-id"))))
              (funcall subscriber '((:event . init-session)))
              (sleep-for 0.02)
              (should (equal (plist-get (car (plist-get (car (major-pane-workspace--read)) :convos)) :session-id) "forked-id"))
              (major-pane-set-buffer-label (get-buffer "ready-chat") "Phone label")
              (sleep-for 0.02)
              (should (equal (plist-get (car (plist-get (car (major-pane-workspace--read)) :convos)) :label) "Phone label")))
          (major-pane-workspace-mode -1))))))

(ert-deftest major-pane-workspace-capture-failure-keeps-history ()
  (mpw-test--with-convos (("fail-chat" "sid" "/tmp/" codex nil nil))
    (major-pane-workspace-save)
    (let ((before (major-pane-workspace--read))
          (major-pane-workspace-capture-function (lambda (_) (error "disk failure"))))
      (major-pane-set-buffer-label (get-buffer "fail-chat") "not committed")
      (major-pane-workspace--flush)
      (should (equal before (major-pane-workspace--read)))
      (should (string-match-p "disk failure" major-pane-workspace-last-error)))))
