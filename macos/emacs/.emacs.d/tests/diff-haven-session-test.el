;;; diff-haven-session-test.el --- Session state and pane text -*- lexical-binding: t; -*-
(require 'ert)
(require 'diff-haven-session)

(ert-deftest diff-haven-session-pane-render-avoids-quadratic-line-lookups ()
  (let* ((text (mapconcat #'identity (make-list 1000 "line") "\n"))
         (rows (diff-haven-diff-rows (diff-haven-diff-ops text text)))
         (nth-function (symbol-function 'nth)) (traversed 0))
    (cl-letf (((symbol-function 'nth)
               (lambda (n list) (cl-incf traversed n) (funcall nth-function n list))))
      (diff-haven-session-pane-text rows 'new text "file.txt"))
    (should (< traversed (* 10 (length rows))))))

(ert-deftest diff-haven-session-coalesces-concurrent-loads-and-completes-once ()
  (save-window-excursion
    (let* ((source (make-diff-haven-source
                    :name "async" :title "Async" :range-label "range"
                    :files (lambda () (list (list :path "a.el" :old-path "a.el")))))
           pending session completed)
      (setf (diff-haven-source-text source)
            (lambda (_file side callback) (push (cons side callback) pending)))
      (unwind-protect
          (progn
            (setq session (diff-haven-session-start source))
            (diff-haven-session-load session 0 (lambda (&optional error) (push error completed)))
            (should (= (length pending) 1))
            (let ((old (cdr (pop pending))))
              (funcall old "old\n")
              (let ((new (cdr (pop pending))))
                (funcall new "new\n")
                ;; A duplicate/stale error may never poison a successful cache.
                (funcall new nil "late failure"))
              (funcall old nil "older failure"))
            (should (equal completed '(nil)))
            (should (plist-get (diff-haven-session-file session) :loaded))
            (should-not (plist-get (diff-haven-session-file session) :error))
            (should (equal (plist-get (diff-haven-session-file session) :new-text) "new\n")))
        (diff-haven-session-quit)))))

(ert-deftest diff-haven-session-panel-deletion-origin-uses-old-side-and-range ()
  (require 'diff-haven-panel)
  (save-window-excursion
    (let* ((source (diff-haven-session-test--source
                    '(("new.txt" modified "one\ntwo\nremoved\nfour\n" "one\ntwo\nfour\n"))))
           session)
      (setf (diff-haven-source-origin source)
            (lambda (file start end) (list :path (plist-get file :origin-path)
                                           :side (plist-get file :side)
                                           :start start :end end)))
      (unwind-protect
          (progn
            (setq session (diff-haven-session-start source))
            (setf (plist-get (aref (diff-haven-session-files session) 0) :old-path) "old.txt")
            (diff-haven-panel-open session)
            (with-current-buffer (diff-haven-session-panel session)
              (goto-char (text-property-any (point-min) (point-max) 'diff-haven-hunk 0))
              (should (equal (diff-haven-session-origin)
                             '(:path "old.txt" :side old :start 3 :end 3)))))
        (diff-haven-session-quit)))))

(defun diff-haven-session-test--source (spec)
  "SPEC is a list of (PATH KIND OLD NEW [BINARY])."
  (make-diff-haven-source
   :name "fake" :title "Fake" :range-label "x -> y"
   :files (lambda () (mapcar (lambda (s) (list :path (nth 0 s) :old-path (nth 0 s) :kind (nth 1 s) :binary (nth 4 s))) spec))
   :text (lambda (file side cb)
           (let ((s (seq-find (lambda (x) (equal (car x) (plist-get file :path))) spec)))
             (funcall cb (if (eq side 'old) (nth 2 s) (nth 3 s)))))
   :origin (lambda (file start end) (list :label (format "%s:%d-%d" (plist-get file :path) start end) :link nil :url nil))))

(defconst diff-haven-session-test--spec
  '(("a.el" modified "(defun a ()\n  1)\n" "(defun a ()\n  2)\n")
    ("b.el" modified "x\ny\nz\n" "x\nY\nz\nw\n")
    ("bin.dat" modified "" "" t)))

(defmacro diff-haven-session-test--with (var &rest body)
  (declare (indent 1))
  `(save-window-excursion
     (let ((,var (diff-haven-session-start (diff-haven-session-test--source diff-haven-session-test--spec))))
       (unwind-protect (progn ,@body)
         (diff-haven-session-quit)))))

(ert-deftest diff-haven-session-start-loads-first-file-and-panes ()
  (diff-haven-session-test--with s
    (should (equal (diff-haven-session-current s) 0))
    (should (equal (diff-haven-session-hunk s) 0))
    (should (buffer-live-p (diff-haven-session-old-buffer s)))
    (should (buffer-live-p (diff-haven-session-new-buffer s)))
    (should (equal (length (plist-get (aref (diff-haven-session-files s) 0) :hunks)) 1))
    (with-current-buffer (diff-haven-session-new-buffer s)
      (should (eq major-mode 'diff-haven-pane-mode))
      (should buffer-read-only)
      (should (string-match-p "  2)" (buffer-string))))))

(ert-deftest diff-haven-session-next-file-marks-viewed-and-advances ()
  (diff-haven-session-test--with s
    (diff-haven-session-next-file)
    (should (equal (diff-haven-session-current s) 1))
    (should (equal (diff-haven-session-viewed s) '(0)))
    (should (equal (diff-haven-session-progress s) '(1 . 3)))))

(ert-deftest diff-haven-session-next-file-skips-nothing-but-binary-has-no-panes ()
  (diff-haven-session-test--with s
    (diff-haven-session-next-file) (diff-haven-session-next-file)
    (should (equal (diff-haven-session-current s) 2))
    (should (plist-get (aref (diff-haven-session-files s) 2) :binary))
    (should (null (plist-get (aref (diff-haven-session-files s) 2) :hunks)))
    (with-current-buffer (diff-haven-session-new-buffer s)
      (should (string-match-p "binary" (buffer-string))))))

(ert-deftest diff-haven-session-past-the-end-is-an-error-and-keeps-state ()
  (diff-haven-session-test--with s
    (diff-haven-session-next-file) (diff-haven-session-next-file)
    (should-error (diff-haven-session-next-file) :type 'user-error)
    (should (equal (diff-haven-session-current s) 2))
    (should (equal (diff-haven-session-viewed s) '(1 0)))))

(ert-deftest diff-haven-session-prev-file-does-not-mark-viewed ()
  (diff-haven-session-test--with s
    (diff-haven-session-next-file)
    (diff-haven-session-prev-file)
    (should (equal (diff-haven-session-current s) 0))
    (should (equal (diff-haven-session-viewed s) '(0)))))

(ert-deftest diff-haven-session-revisits-reuse-rendered-panes ()
  (let ((renders 0) (render (symbol-function 'diff-haven-session-pane-render)))
    (cl-letf (((symbol-function 'diff-haven-session-pane-render)
               (lambda (&rest args) (cl-incf renders) (apply render args))))
      (diff-haven-session-test--with s
        (should (= renders 2))
        (diff-haven-session-next-file)
        (should (= renders 4))
        (diff-haven-session-prev-file)
        (diff-haven-session-next-file)
        (should (= renders 4))
        (with-current-buffer (diff-haven-session-new-buffer s)
          (should (string-match-p "Y" (buffer-string))))))))

(ert-deftest diff-haven-session-panes-show-carriage-returns ()
  ;; A CRLF-to-LF change is invisible unless the old side marks its CRs.
  (let* ((old "first\r\nsecond\r\n") (new "first\nsecond\n")
         (rows (diff-haven-diff-rows (diff-haven-diff-ops old new)))
         (text (diff-haven-session-pane-text rows 'old old "crlf.txt"))
         (cr (string-match "\r" text)))
    (should (seq-every-p (lambda (r) (memq (plist-get r :kind) '(del add both))) rows))
    (should cr)
    (should (equal (get-text-property cr 'display text) "\u240d"))
    (should (memq 'diff-haven-eol (ensure-list (get-text-property cr 'face text))))
    (should-not (string-match "\r" (diff-haven-session-pane-text rows 'new new "crlf.txt")))))

;; Emacs's pulse keeps one global overlay, so pulsing the second pane
;; cancelled the first: only one side ever flashed.
(ert-deftest diff-haven-session-flashes-the-hunk-in-both-panes ()
  (cl-flet ((flashed (buffer)
              (with-current-buffer buffer
                (seq-find (lambda (o) (overlay-get o 'diff-haven-flash))
                          (overlays-in (point-min) (point-max))))))
    (cl-letf (((symbol-function 'run-at-time) #'ignore))
      (diff-haven-session-test--with s
        (diff-haven-session-next-file)
        (let ((old (flashed (diff-haven-session-old-buffer s)))
              (new (flashed (diff-haven-session-new-buffer s))))
          (should old)
          (should new)
          (should (string-match-p "Y" (with-current-buffer (diff-haven-session-new-buffer s)
                                        (buffer-substring (overlay-start new) (overlay-end new))))))
        (let ((diff-haven-session-pulse nil))
          (diff-haven-session-prev-file)
          (should-not (flashed (diff-haven-session-new-buffer s))))))))

(ert-deftest diff-haven-session-flash-fades-before-it-goes ()
  ;; A 0.35 s grey blink was too faint to notice: hold, then fade out.
  (let (timers)
    (cl-letf (((symbol-function 'run-at-time)
               (lambda (time _repeat fn &rest args) (push (list time fn args) timers))))
      (with-temp-buffer
        (insert "changed line\n")
        (diff-haven-session--flash (point-min) (point-max))
        (should (> (length timers) 4))
        (should (>= (apply #'max (mapcar #'car timers)) 0.5))
        (should (eq (cadr (car (sort (copy-sequence timers) (lambda (a b) (> (car a) (car b))))))
                    #'delete-overlay))))))

(ert-deftest diff-haven-session-selection-carries-both-sides-as-a-diff ()
  ;; Quick Ask on a selection used to see only this pane's side, so
  ;; "what changed?" could not be answered.
  (diff-haven-session-test--with s
    (setf (diff-haven-source-old-label (diff-haven-session-source s)) "main @ abc1234"
          (diff-haven-source-new-label (diff-haven-session-source s)) "feat @ def5678")
    (diff-haven-session-next-file)
    (with-current-buffer (diff-haven-session-new-buffer s)
      (let ((selection (diff-haven-session-pane-selection (point-min) (point-max))))
        (should (equal (plist-get selection :text) "x\nY\nz\nw"))
        (should (equal (plist-get selection :diff)
                       (concat "--- main @ abc1234\n+++ feat @ def5678\n"
                               "  x\n- y\n+ Y\n  z\n+ w")))))
    ;; No change in the selection: no diff to send.
    (with-current-buffer (diff-haven-session-new-buffer s)
      (should-not (plist-get (diff-haven-session-pane-selection (point-min) (1+ (point-min))) :diff)))))

(ert-deftest diff-haven-session-highlights-only-the-changed-words ()
  (let* ((old "keep this OLDWORD and this\n") (new "keep this NEWWORD and this\n")
         (rows (diff-haven-diff-rows (diff-haven-diff-ops old new))))
    (dolist (side '(old new))
      (let* ((text (diff-haven-session-pane-text rows side (if (eq side 'old) old new) "f.txt"))
             (word (string-match (if (eq side 'old) "OLDWORD" "NEWWORD") text))
             (face (if (eq side 'old) 'diff-haven-del-word 'diff-haven-add-word)))
        (should (memq face (ensure-list (get-text-property word 'face text))))
        (should-not (memq face (ensure-list (get-text-property (string-match "keep" text) 'face text))))
        (should-not (memq face (ensure-list (get-text-property (string-match "and" text) 'face text))))))))

(ert-deftest diff-haven-session-headers-name-added-and-deleted-sides ()
  ;; The session's own plain header, without the panel's design hooks.
  (save-window-excursion
    (let* ((diff-haven-session-display-hook nil) (diff-haven-session-update-hook nil)
           (s (diff-haven-session-start
              (diff-haven-session-test--source
               '(("new.py" added "" "x\n") ("gone.txt" deleted "y\n" ""))))))
      (unwind-protect
          (cl-flet ((header (side) (with-current-buffer
                                       (if (eq side 'old) (diff-haven-session-old-buffer s)
                                         (diff-haven-session-new-buffer s))
                                     header-line-format)))
            (setf (plist-get (aref (diff-haven-session-files s) 0) :old-path) nil)
            (diff-haven-session-show 0)
            (should (string-match-p "OLD  (new file)  " (header 'old)))
            (should (string-match-p "NEW  new\\.py  " (header 'new)))
            (diff-haven-session-show 1)
            (should (string-match-p "OLD  gone\\.txt  " (header 'old)))
            (should (string-match-p "NEW  (deleted)  " (header 'new))))
        (diff-haven-session-quit)))))

(ert-deftest diff-haven-session-frameless-daemon-still-pops-out ()
  ;; rv starts the sandbox without frames, so only its terminal frame exists.
  (let ((featurep (symbol-function 'featurep)) params)
    (cl-letf (((symbol-function 'daemonp) (lambda () "sandbox"))
              ((symbol-function 'featurep)
               (lambda (feature &rest args) (or (eq feature 'ns) (apply featurep feature args))))
              ((symbol-function 'make-frame) (lambda (&optional p) (setq params p) (selected-frame)))
              ((symbol-function 'delete-frame) #'ignore)
              ((symbol-function 'select-frame-set-input-focus) #'ignore)
              ((symbol-function 'diff-haven-frame-place) #'ignore))
      (let ((diff-haven-session-pop-out t))
        (diff-haven-session-test--with s
          (should (diff-haven-session-own-frame s))
          (should (eq (alist-get 'window-system params) 'ns)))))))

(ert-deftest diff-haven-session-prerenders-neighbours ()
  (diff-haven-session-test--with s
    (should-not (plist-get (diff-haven-session-file s 1) :new-render))
    (diff-haven-session--prerender s)
    (should (plist-get (diff-haven-session-file s 1) :old-render))
    (should (plist-get (diff-haven-session-file s 1) :new-render))
    ;; Binary files have nothing to render.
    (diff-haven-session-next-file)
    (diff-haven-session--prerender s)
    (should-not (plist-get (diff-haven-session-file s 2) :new-render))))

(ert-deftest diff-haven-session-hunk-keys-stay-inside-the-file ()
  ;; Hunk keys only walk hunks; only file keys change files.
  (let* ((old (mapconcat (lambda (i) (format "l%d" i)) (number-sequence 1 20) "\n"))
         (new (replace-regexp-in-string
               "^l18$" "L18" (replace-regexp-in-string "^l2$" "L2" old))))
    (save-window-excursion
      (let ((s (diff-haven-session-start
                (diff-haven-session-test--source
                 `(("a.txt" modified "a\n" "b\n") ("two.txt" modified ,old ,new)
                   ("c.txt" modified "c\n" "d\n"))))))
        (unwind-protect
            (cl-flet ((at () (list (diff-haven-session-current s) (diff-haven-session-hunk s))))
              (diff-haven-session-next-file)
              (should (= (length (plist-get (diff-haven-session-file s) :hunks)) 2))
              (diff-haven-session-next-hunk)
              (should (equal (at) '(1 1)))
              (should-error (diff-haven-session-next-hunk) :type 'user-error)
              (should (equal (at) '(1 1)))
              (diff-haven-session-prev-hunk)
              (should-error (diff-haven-session-prev-hunk) :type 'user-error)
              (should (equal (at) '(1 0)))
              (should (equal (diff-haven-session-viewed s) '(0))))
          (diff-haven-session-quit))))))

(ert-deftest diff-haven-session-toggle-viewed ()
  (diff-haven-session-test--with s
    (diff-haven-session-toggle-viewed)
    (should (equal (diff-haven-session-viewed s) '(0)))
    (diff-haven-session-toggle-viewed)
    (should (equal (diff-haven-session-viewed s) nil))))

(ert-deftest diff-haven-session-pane-text-gutter-and-blanks ()
  (let* ((rows (diff-haven-diff-rows (diff-haven-diff-ops "a\nb\n" "a\nX\nY\n")))
         (old (diff-haven-session-pane-text rows 'old "a\nb\n"))
         (new (diff-haven-session-pane-text rows 'new "a\nX\nY\n"))
         (old-lines (split-string old "\n")) (new-lines (split-string new "\n")))
    (should (equal (length old-lines) (length new-lines)))
    (should (string-match-p "\\`  *1   a\\'" (nth 0 old-lines)))
    (should (string-match-p "\\`  *2 - b\\'" (nth 1 old-lines)))
    (should (string-match-p "\\`  *3 \\+ Y\\'" (nth 2 new-lines)))
    (should (string-match-p "\\`[[:space:]]*\\'" (nth 2 old-lines)))
    (should (eq (get-text-property 0 'diff-haven-row new) 0))
    (should (eq (get-text-property (1+ (length (nth 0 new-lines))) 'diff-haven-row new) 1))))

(ert-deftest diff-haven-session-quit-restores-and-kills ()
  (let (old new)
    (save-window-excursion
      (let ((s (diff-haven-session-start (diff-haven-session-test--source diff-haven-session-test--spec))))
        (setq old (diff-haven-session-old-buffer s) new (diff-haven-session-new-buffer s))
        (diff-haven-session-quit)))
    (should-not (buffer-live-p old))
    (should-not (buffer-live-p new))
    (should (null diff-haven-session--current))))

(ert-deftest diff-haven-session-update-hook-fires ()
  (let ((n 0))
    (add-hook 'diff-haven-session-update-hook (lambda (_s) (cl-incf n)))
    (unwind-protect
        (diff-haven-session-test--with s
          (let ((before n))
            (diff-haven-session-next-file)
            (should (> n before))))
      (setq diff-haven-session-update-hook nil))))


(ert-deftest diff-haven-session-late-loads-do-not-reopen-or-replace-panes ()
  (save-window-excursion
    (let (callbacks s)
      (unwind-protect
          (progn
            (setq s
                  (diff-haven-session-start
                   (make-diff-haven-source
                    :name "async" :title "Async" :range-label "base..head"
                    :files (lambda () '((:path "a.txt" :old-path "a.txt")
                                        (:path "b.txt" :old-path "b.txt")))
                    :text (lambda (file side cb)
                            (if (eq side 'old) (funcall cb "")
                              (push (cons (plist-get file :path) cb) callbacks))))))
            (diff-haven-session-show 1)
            (funcall (cdr (assoc "b.txt" callbacks)) "B\n")
            (funcall (cdr (assoc "a.txt" callbacks)) "A\n")
            (should (= (diff-haven-session-current s) 1))
            (with-current-buffer (diff-haven-session-new-buffer s)
              (should (string-match-p "B" (buffer-string))))
            (diff-haven-session-quit)
            (funcall (cdr (assoc "a.txt" callbacks)) "A\n")
            (should-not diff-haven-session--current)
            (should-not (buffer-live-p (diff-haven-session-new-buffer s))))
        (diff-haven-session-quit)))))

(ert-deftest diff-haven-session-failed-navigation-does-not-mark-viewed ()
  (diff-haven-session-test--with s
    (setf (diff-haven-source-text (diff-haven-session-source s))
          (lambda (&rest _) (user-error "Source unavailable")))
    (should-error (diff-haven-session-next-file) :type 'user-error)
    (should (= (diff-haven-session-current s) 0))
    (should-not (diff-haven-session-viewed s))))

(ert-deftest diff-haven-session-empty-text-is-cached ()
  (save-window-excursion
    (let ((calls 0) s)
      (unwind-protect
          (progn
            (setq s (diff-haven-session-start
                     (make-diff-haven-source
                      :name "empty" :title "Empty" :range-label "a..b"
                      :files (lambda () '((:path "empty" :old-path "empty")))
                      :text (lambda (_file _side cb) (cl-incf calls) (funcall cb "")))))
            (diff-haven-session-load s 0 #'ignore)
            (should (= calls 2)))
        (diff-haven-session-quit)))))

(ert-deftest diff-haven-session-restores-a-multiwindow-layout ()
  (save-window-excursion
    (split-window-below)
    (let ((before (length (window-list))))
      (let ((s (diff-haven-session-start (diff-haven-session-test--source diff-haven-session-test--spec))))
        (unwind-protect
            (should (and (window-live-p (diff-haven-session-old-window s))
                         (window-live-p (diff-haven-session-new-window s))))
          (diff-haven-session-quit)))
      (should (= before (length (window-list)))))))

;;;; Long lines: wrap and pad, or scroll both panes

(defun diff-haven-session-test--layout (old new mode width &optional hscroll)
  "Lay out texts OLD and NEW in MODE at body WIDTH.
Return (OLD-LINES NEW-LINES STARTS)."
  (let* ((rows (diff-haven-diff-rows (diff-haven-diff-ops old new)))
         (o (diff-haven-session-pane-render rows 'old old))
         (n (diff-haven-session-pane-render rows 'new new)))
    (pcase-let ((`(,a ,b ,starts) (diff-haven-session-pane-layout o n mode width width (or hscroll 0))))
      (list (split-string a "\n") (split-string b "\n") starts))))

(defun diff-haven-session-test--faces (string pos)
  (ensure-list (get-text-property pos 'face string)))

(ert-deftest diff-haven-session-wrap-pads-the-shorter-side ()
  ;; A wrapped line takes more rows on one side; the other side gets blank
  ;; rows, so the next line starts level in both panes.
  (let ((long (string-join (make-list 12 "word") " ")))
    (pcase-let ((`(,old ,new ,starts)
                 (diff-haven-session-test--layout "a\nshort\nz\n" (concat "a\n" long "\nz\n") 'wrap 20)))
      (should (= (length old) (length new)))
      (should (> (length new) 4))
      (should (string-match-p " z\\'" (nth (aref starts 2) old)))
      (should (string-match-p " z\\'" (nth (aref starts 2) new)))
      (dolist (line new) (should (<= (string-width line) (+ 6 20))))
      ;; A continuation row shows ↪ where the line number goes.
      (should (string-match-p "\\`  ↪   word" (nth 2 new)))
      (should (memq 'diff-haven-add (diff-haven-session-test--faces (nth 2 new) 8)))
      ;; The shorter side's extra rows are blank placeholders.
      (should (string-match-p "\\`[[:space:]]*\\'" (nth 3 old)))
      (should (memq 'diff-haven-blank (diff-haven-session-test--faces (nth 3 old) 0)))
      ;; Every line of a row knows the row.
      (should (eq (get-text-property 0 'diff-haven-row (nth 3 old)) 1))
      (should (eq (get-text-property 0 'diff-haven-row (nth 2 new)) 1)))))

(ert-deftest diff-haven-session-wrap-indents-past-a-bullet ()
  (pcase-let ((`(,_ ,new) (diff-haven-session-test--layout
                           "x\n" "- alpha beta gamma delta epsilon\n" 'wrap 14)))
    (should (string-match-p "\\`  1 \\+ - alpha beta\\'" (nth 0 new)))
    (should (string-match-p "\\`  ↪     gamma delta\\'" (nth 1 new)))))

(ert-deftest diff-haven-session-wrap-cuts-a-huge-line-but-shows-its-change ()
  ;; Minified JSON must not fill the screen: past the row cap the line is
  ;; cut.  A change further on than the first rows is what the cut rows
  ;; show, after the line's first row; a count stands for what is skipped.
  (let ((diff-haven-session-wrap-max-rows 3)
        (xs (make-string 200 ?x)))
    (pcase-let ((`(,old ,new) (diff-haven-session-test--layout
                               (concat xs " old\n") (concat xs " new\n") 'wrap 20)))
      (should (= (length new) 3))
      (dolist (line new) (should (<= (string-width line) (+ 6 20))))
      (should (string-match "\\`  1 \\+ \\(x+\\) … \\+\\([0-9]+\\)\\'" (nth 0 new)))
      (let ((shown (length (match-string 1 (nth 0 new))))
            (skipped (string-to-number (match-string 2 (nth 0 new)))))
        ;; No change in the skipped part, so its count is muted.
        (should (memq 'diff-haven-edge (diff-haven-session-test--faces (nth 0 new) (+ 7 shown))))
        (should (string-match "\\`  ↪   \\(x+\\)\\'" (nth 1 new)))
        (should (= 200 (+ shown skipped (length (match-string 1 (nth 1 new)))))))
      (should (string-match-p "\\`  ↪   new\\'" (nth 2 new)))
      (should (string-match-p "\\`  ↪   old\\'" (nth 2 old))))
    ;; A change that starts early and runs past the cut: the count is in
    ;; the side's colour.
    (pcase-let ((`(,old ,new) (diff-haven-session-test--layout
                               (concat "k " (make-string 200 ?a) "\n")
                               (concat "k " (make-string 200 ?b) "\n") 'wrap 20)))
      (should (= (length new) 3))
      (should (string-match " … " (nth 2 new)))
      (should (memq 'diff-haven-mark-add (diff-haven-session-test--faces (nth 2 new) (1+ (match-beginning 0)))))
      (should (string-match " … " (nth 2 old)))
      (should (memq 'diff-haven-mark-del (diff-haven-session-test--faces (nth 2 old) (1+ (match-beginning 0))))))
    ;; A visible change leaves the count muted.
    (pcase-let ((`(,_ ,new) (diff-haven-session-test--layout
                             (concat "a" xs "\n") (concat "b" xs "\n") 'wrap 20)))
      (should (string-match " … " (nth 2 new)))
      (should (memq 'diff-haven-edge (diff-haven-session-test--faces (nth 2 new) (1+ (match-beginning 0))))))))

(ert-deftest diff-haven-session-scroll-cuts-at-the-edges-and-marks-hidden-changes ()
  (let ((old (concat (make-string 30 ?a) " old " (make-string 30 ?b) "\nshort\n"))
        (new (concat (make-string 30 ?a) " new " (make-string 30 ?b) "\nshort\n")))
    ;; From column 0 the change is past the right edge.
    (pcase-let ((`(,_ ,new-lines ,starts) (diff-haven-session-test--layout old new 'scroll 20 0)))
      (should (equal starts [0 1]))
      (let ((line (nth 0 new-lines)))
        (should (string-match-p "\\`  1 \\+ a\\{20\\}›\\'" line))
        (should (memq 'diff-haven-mark-add (diff-haven-session-test--faces line (1- (length line))))))
      (should (string-match-p "\\`  2   short\\'" (nth 1 new-lines))))
    ;; Scrolled 40 columns the change is behind the left edge instead.
    (pcase-let ((`(,old-lines ,new-lines) (diff-haven-session-test--layout old new 'scroll 20 40)))
      (let ((line (nth 0 new-lines)))
        (should (string-match-p "\\`  1 \\+‹b\\{20\\}›\\'" line))
        (should (memq 'diff-haven-mark-add (diff-haven-session-test--faces line 5)))
        (should (memq 'diff-haven-edge (diff-haven-session-test--faces line (1- (length line))))))
      (should (memq 'diff-haven-mark-del (diff-haven-session-test--faces (nth 0 old-lines) 5)))
      ;; A short line scrolled past its end leaves only the muted mark.
      (should (string-match-p "\\`  2  ‹\\'" (nth 1 new-lines)))
      (should (memq 'diff-haven-edge (diff-haven-session-test--faces (nth 1 new-lines) 5))))))

(defmacro diff-haven-session-test--long (var mode old new &rest body)
  "Run BODY with VAR a session over one file OLD -> NEW, long lines in MODE."
  (declare (indent 4))
  `(save-window-excursion
     (let* ((diff-haven-session-long-lines ,mode)
            (,var (diff-haven-session-start
                   (diff-haven-session-test--source
                    (list (list "long.txt" 'modified ,old ,new) '("next.txt" modified "a\n" "b\n"))))))
       (unwind-protect (progn ,@body)
         (diff-haven-session-quit)))))

(ert-deftest diff-haven-session-scrolls-sideways-to-a-change-far-right ()
  ;; Scroll mode opens both panes cut at the change.  The panes redraw
  ;; from that column instead of scrolling the window, so the line numbers
  ;; stay put.
  (let* ((far (concat (make-string 300 ?x) " old tail\n"))
         (far-new (concat (make-string 300 ?x) " new tail\n")))
    (diff-haven-session-test--long s 'scroll far far-new
      (should (> (diff-haven-session-hscroll s) 0))
      (dolist (w (list (diff-haven-session-old-window s) (diff-haven-session-new-window s)))
        (should (= (window-hscroll w) 0))
        (with-current-buffer (window-buffer w)
          (save-excursion
            (goto-char (window-point w))
            (should (looking-at-p "\\(old\\|new\\) tail"))
            (should (< (current-column) (window-body-width w)))
            (should (looking-back "\\`  1 [-+]‹x* " (line-beginning-position))))))
      (diff-haven-session-next-file)
      (should (= (diff-haven-session-hscroll s) 0)))))

(ert-deftest diff-haven-session-zl-scrolls-both-panes-together ()
  (let ((as (make-string 300 ?a)))
    (diff-haven-session-test--long s 'scroll (concat "x\n" as "\n") (concat "y\n" as "\n")
      (should (= (diff-haven-session-hscroll s) 0))
      (diff-haven-session-scroll-right)
      (should (= (diff-haven-session-hscroll s) diff-haven-session-scroll-step))
      (dolist (b (list (diff-haven-session-old-buffer s) (diff-haven-session-new-buffer s)))
        (with-current-buffer b
          (goto-char (point-min))
          (forward-line 1)
          (should (looking-at-p "  2  ‹a"))))
      (dolist (w (list (diff-haven-session-old-window s) (diff-haven-session-new-window s)))
        (should (= (window-hscroll w) 0)))
      (diff-haven-session-scroll-left 5)
      (should (= (diff-haven-session-hscroll s) 0))
      (diff-haven-session-scroll-right-half)
      (should (> (diff-haven-session-hscroll s) diff-haven-session-scroll-step))
      ;; Never past the point where the longest line ends at the edge.
      (diff-haven-session-scroll-right 1000)
      (with-current-buffer (diff-haven-session-new-buffer s)
        (goto-char (point-min))
        (forward-line 1)
        (should (looking-at-p ".*a\\'"))
        (should-not (string-search "›" (buffer-substring (point) (line-end-position))))))))

(ert-deftest diff-haven-session-wrap-mode-refuses-sideways-scrolling ()
  (diff-haven-session-test--long s 'wrap "x\n" "y\n"
    (should-error (diff-haven-session-scroll-right) :type 'user-error)
    (should (= (diff-haven-session-hscroll s) 0))))

(ert-deftest diff-haven-session-zw-switches-between-wrap-and-scroll ()
  (let ((long (string-join (make-list 60 "word") " ")))
    (diff-haven-session-test--long s 'wrap (concat "x\n" long "\n") (concat "y\n" long "\n")
      (let ((lines (lambda () (with-current-buffer (diff-haven-session-new-buffer s)
                                (count-lines (point-min) (point-max))))))
        (should (> (funcall lines) 2))
        (diff-haven-session-toggle-long-lines)
        (should (eq diff-haven-session-long-lines 'scroll))
        (should (= (funcall lines) 2))
        (diff-haven-session-toggle-long-lines)
        (should (eq diff-haven-session-long-lines 'wrap))
        (should (> (funcall lines) 2))))))

(ert-deftest diff-haven-session-wrapped-rows-select-and-scroll-as-rows ()
  (let* ((long (string-join (make-list 60 "word") " "))
         (old (concat "x\n" long "\nz\n")) (new (concat "y\n" long "\nz\n")))
    (diff-haven-session-test--long s 'wrap old new
      (with-current-buffer (diff-haven-session-new-buffer s)
        ;; Continuation rows are one source line to Quick Ask.
        (should (equal (plist-get (diff-haven-session-pane-selection (point-min) (point-max)) :text)
                       (concat "y\n" long "\nz")))
        (should (= (diff-haven-session--row-position (current-buffer) 2)
                   (save-excursion (goto-char (point-min))
                                   (re-search-forward "^  3 ")
                                   (line-beginning-position)))))
      ;; Both panes pad to the same lines, so scrolling syncs line for line.
      (let* ((ow (diff-haven-session-old-window s)) (nw (diff-haven-session-new-window s))
             (start (with-current-buffer (window-buffer ow)
                      (save-excursion (goto-char (point-min)) (forward-line 3) (point)))))
        (set-window-start ow start)
        (diff-haven-session--sync-scroll ow start)
        (should (= (with-current-buffer (window-buffer nw)
                     (1- (line-number-at-pos (window-start nw))))
                   3))))))

;;;; Keeping the panes level under pixel scrolling

(defconst diff-haven-session-test--ten-lines
  (mapconcat (lambda (i) (format "line %d" i)) (number-sequence 1 10) "\n"))

(defun diff-haven-session-test--line-start (window n)
  "Position of line N (from 0) in WINDOW's buffer."
  (with-current-buffer (window-buffer window)
    (save-excursion (goto-char (point-min)) (forward-line n) (point))))

(defun diff-haven-session-test--start-line (window)
  "The line (from 0) at the top of WINDOW."
  (with-current-buffer (window-buffer window)
    (1- (line-number-at-pos (window-start window)))))

(ert-deftest diff-haven-session-follow-levels-the-other-pane-to-a-moved-window ()
  ;; A pane whose viewport moved since it was last seen drives; the other
  ;; pane goes to the same line.  An unmoved pane changes nothing.
  (diff-haven-session-test--long s 'wrap (concat diff-haven-session-test--ten-lines "\n")
                             (concat diff-haven-session-test--ten-lines " x\n")
    (let* ((ow (diff-haven-session-old-window s)) (nw (diff-haven-session-new-window s))
           (opened (diff-haven-session-test--start-line nw)))
      (diff-haven-session--follow ow)
      (should (= (diff-haven-session-test--start-line nw) opened))
      (set-window-start ow (diff-haven-session-test--line-start ow 2) t)
      (diff-haven-session--follow ow)
      (should (= (diff-haven-session-test--start-line nw) 2)))))

(ert-deftest diff-haven-session-follow-does-not-reflect-back-on-the-driver ()
  ;; Once leveled, the follower has nothing new to report: its own
  ;; redisplay must not push its viewport back onto the driver.
  (diff-haven-session-test--long s 'wrap (concat diff-haven-session-test--ten-lines "\n")
                             (concat diff-haven-session-test--ten-lines " x\n")
    (let ((ow (diff-haven-session-old-window s)) (nw (diff-haven-session-new-window s)))
      (set-window-start ow (diff-haven-session-test--line-start ow 2) t)
      (diff-haven-session--follow ow)
      ;; The driver glides on before anyone looks at it again.
      (set-window-start ow (diff-haven-session-test--line-start ow 1) t)
      (diff-haven-session--follow nw)
      (should (= (diff-haven-session-test--start-line ow) 1))
      (should (= (diff-haven-session-test--start-line nw) 2)))))

(ert-deftest diff-haven-session-follow-brings-the-follower-point-into-view ()
  ;; A follower whose point is left outside its new viewport would be
  ;; scrolled back to that point by redisplay, dragging the driver with
  ;; it.  Its point moves to the driver's line instead; a point still in
  ;; view stays where it is.
  (diff-haven-session-test--long s 'wrap (concat diff-haven-session-test--ten-lines "\n")
                             (concat diff-haven-session-test--ten-lines " x\n")
    (let ((ow (diff-haven-session-old-window s)) (nw (diff-haven-session-new-window s)))
      (dolist (w (list ow nw))
        (set-window-start w (diff-haven-session-test--line-start w 0) t)
        (set-window-point w (diff-haven-session-test--line-start w 1)))
      (set-window-start ow (diff-haven-session-test--line-start ow 3) t)
      (set-window-point ow (diff-haven-session-test--line-start ow 5))
      (diff-haven-session--follow ow)
      (should (= (with-current-buffer (window-buffer nw) (1- (line-number-at-pos (window-point nw)))) 5))
      ;; Visible already: untouched.
      (set-window-start ow (diff-haven-session-test--line-start ow 4) t)
      (set-window-point ow (diff-haven-session-test--line-start ow 7))
      (diff-haven-session--follow ow)
      (should (= (with-current-buffer (window-buffer nw) (1- (line-number-at-pos (window-point nw)))) 5)))))

(ert-deftest diff-haven-session-follow-copies-the-pixel-offset ()
  ;; Trackpad scrolling moves a window by pixels inside its top line;
  ;; the other pane gets the same offset.  Only a graphic frame has one.
  (skip-unless (display-graphic-p))
  (diff-haven-session-test--long s 'wrap (concat diff-haven-session-test--ten-lines "\n")
                             (concat diff-haven-session-test--ten-lines " x\n")
    (let ((ow (diff-haven-session-old-window s)) (nw (diff-haven-session-new-window s)))
      (set-window-start ow (diff-haven-session-test--line-start ow 1) t)
      (set-window-vscroll ow 7 t t)
      (diff-haven-session--follow ow)
      (should (= (diff-haven-session-test--start-line nw) 1))
      (should (= (window-vscroll nw t) 7))
      ;; A step that only changes the offset is a move too.
      (set-window-vscroll ow 13 t t)
      (diff-haven-session--follow ow)
      (should (= (window-vscroll nw t) 13)))))

(ert-deftest diff-haven-session-panes-follow-before-redisplay-and-after-a-scroll ()
  (diff-haven-session-test--with s
    (dolist (b (list (diff-haven-session-old-buffer s) (diff-haven-session-new-buffer s)))
      (with-current-buffer b
        (should (memq #'diff-haven-session--follow pre-redisplay-functions))
        (should (memq #'diff-haven-session--sync-scroll window-scroll-functions))))))

;;;; Extra lines: read-only text before a row, filler facing it

(defun diff-haven-session-test--layout-extras (old new extras)
  "Lay out texts OLD and NEW in wrap mode with EXTRAS.
Return (OLD-TEXT NEW-TEXT STARTS SOURCE-STARTS)."
  (let* ((rows (diff-haven-diff-rows (diff-haven-diff-ops old new)))
         (o (diff-haven-session-pane-render rows 'old old))
         (n (diff-haven-session-pane-render rows 'new new)))
    (diff-haven-session-pane-layout o n 'wrap 40 40 0 extras)))

(ert-deftest diff-haven-session-layout-extras-insert-aligned-lines ()
  ;; Extra lines go before a row on one side and blank filler on the
  ;; other, so every row still starts on the same line in both panes.
  (pcase-let* ((`(,old ,new ,starts ,sources)
                (diff-haven-session-test--layout-extras
                 "a\nb\nc\n" "a\nB\nc\n"
                 (list (list 1 'new (propertize "NOTE one\nNOTE two\n" 'face 'bold)))))
               (old-lines (split-string old "\n")) (new-lines (split-string new "\n")))
    (should (= (length old-lines) (length new-lines)))
    ;; STARTS is where each row's block begins, extra lines included;
    ;; SOURCE-STARTS where its source lines begin.
    (should (equal starts [0 1 4]))
    (should (equal sources [0 3 4]))
    (should (equal (nth 1 new-lines) "NOTE one"))
    (should (equal (nth 2 new-lines) "NOTE two"))
    (should (string-match-p "\\`  *2 \\+ B\\'" (nth 3 new-lines)))
    (should (string-match-p "\\`  *2 - b\\'" (nth 3 old-lines)))
    (should (string-match-p "\\`[[:space:]]*\\'" (nth 1 old-lines)))
    (should (string-match-p "\\`[[:space:]]*\\'" (nth 2 old-lines)))
    (let ((note (string-search "NOTE one" new))
          (filler (1+ (length (nth 0 old-lines)))))
      ;; Extra and filler lines belong to their row, marked as extra.
      (should (eq (get-text-property note 'diff-haven-row new) 1))
      (should (get-text-property note 'diff-haven-extra new))
      (should (memq 'bold (ensure-list (get-text-property note 'face new))))
      (should (eq (get-text-property filler 'diff-haven-row old) 1))
      (should (get-text-property filler 'diff-haven-extra old))
      (should (memq 'diff-haven-extra-filler (ensure-list (get-text-property filler 'face old)))))
    (should-not (get-text-property (string-search "B" new) 'diff-haven-extra new)))
  ;; Extra lines on both sides of one row: the shorter side is padded.
  (pcase-let* ((`(,old ,new ,starts ,sources)
                (diff-haven-session-test--layout-extras
                 "a\nb\n" "a\nB\n" (list (list 1 'new "N1\nN2") (list 1 'old "O1\n")
                                         (list 7 'new "out of range\n"))))
               (old-lines (split-string old "\n")) (new-lines (split-string new "\n")))
    (should (equal starts [0 1]))
    (should (equal sources [0 3]))
    (should (equal (seq-take new-lines 3) (list (car new-lines) "N1" "N2")))
    (should (equal (nth 1 old-lines) "O1"))
    (should (string-match-p "\\`[[:space:]]*\\'" (nth 2 old-lines)))
    (should (= (length old-lines) (length new-lines) 4))
    (should-not (string-search "out of range" new))))

(defconst diff-haven-session-test--note
  (let ((chrome (propertize "| " 'diff-haven-extra-chrome t)))
    (list (list 1 'new (concat chrome "NOTE about y\n" chrome "second line\n"))))
  "Two extra lines before b.el's row 1 (y -> Y); the bar and its space are chrome.")

(defmacro diff-haven-session-test--with-extras (var extras &rest body)
  "BODY with VAR a session showing b.el, which gets EXTRAS before its rows."
  (declare (indent 2))
  `(let ((diff-haven-session-layout-extras-functions
          (list (lambda (session index)
                  (and (equal (plist-get (diff-haven-session-file session index) :path) "b.el")
                       ,extras)))))
     (diff-haven-session-test--with ,var
       (diff-haven-session-next-file)
       ,@body)))

(ert-deftest diff-haven-session-extra-lines-are-not-source-lines ()
  (diff-haven-session-test--with-extras s diff-haven-session-test--note
    (let ((new (diff-haven-session-new-buffer s)) (old (diff-haven-session-old-buffer s)))
      (with-current-buffer new
        (let* ((note (save-excursion (goto-char (point-min)) (search-forward "NOTE")
                                     (line-beginning-position)))
               (second (save-excursion (goto-char note) (forward-line 1) (point)))
               (source (diff-haven-session--source-position new 1)))
          ;; The row's block begins at its first extra line; its source
          ;; line comes after them, level with the old pane's.
          (should (= (diff-haven-session--row-position new 1) note))
          (should (= source (save-excursion (goto-char note) (forward-line 2) (point))))
          (should (save-excursion (goto-char source) (looking-at-p "  *2 \\+ Y")))
          (should (eq (diff-haven-session--row-at note) 1))
          (should (= (line-number-at-pos source)
                     (with-current-buffer old (line-number-at-pos (diff-haven-session--source-position old 1)))))
          (should (= (count-lines (point-min) (point-max))
                     (with-current-buffer old (count-lines (point-min) (point-max)))))
          ;; A selection inside the extra lines is their text, chrome
          ;; left out, with no diff; its lines are its row's.
          (let ((selection (diff-haven-session-pane-selection
                            note (save-excursion (goto-char second) (line-end-position)))))
            (should (equal (plist-get selection :text) "NOTE about y\nsecond line"))
            (should-not (plist-get selection :diff))
            (should (equal (list (plist-get selection :start) (plist-get selection :end)) '(2 2))))
          (let* ((from (save-excursion (goto-char note) (search-forward "about") (match-beginning 0)))
                 (selection (diff-haven-session-pane-selection from (+ from 7))))
            (should (equal (plist-get selection :text) "about y")))
          ;; Point alone on an extra line: that line.
          (should (equal (plist-get (diff-haven-session-pane-selection second second) :text) "second line"))
          ;; Mixed: only the source rows count.
          (let ((selection (diff-haven-session-pane-selection note (diff-haven-session--row-position new 3))))
            (should (equal (plist-get selection :text) "Y\nz"))
            (should (string-match-p "- y\n\\+ Y" (plist-get selection :diff))))
          ;; Ending inside the extra lines stops at the row before them.
          (should (equal (plist-get (diff-haven-session-pane-selection (point-min) (+ note 3)) :text) "x"))))
      ;; The filler facing them has nothing to ask about.
      (with-current-buffer old
        (let ((filler (diff-haven-session--row-position old 1)))
          (should (get-text-property filler 'diff-haven-extra))
          (should-error (diff-haven-session-pane-selection filler (1- (diff-haven-session--source-position old 1)))
                        :type 'user-error))))))

(ert-deftest diff-haven-session-extra-lines-keep-point-and-pane-state ()
  (diff-haven-session-test--with-extras s diff-haven-session-test--note
    (let* ((new (diff-haven-session-new-buffer s)) (w (get-buffer-window new t)))
      (cl-flet ((relayout ()
                  (dolist (b (list new (diff-haven-session-old-buffer s)))
                    (with-current-buffer b (setq diff-haven-pane--layout '(stale 0 0))))
                  (should (diff-haven-session--ensure-layout s)))
                (line-at (pos) (with-current-buffer new
                                 (save-excursion (goto-char pos)
                                                 (buffer-substring (line-beginning-position)
                                                                   (line-end-position))))))
        ;; On the second extra line, a relayout keeps point there.
        (set-window-point w (with-current-buffer new
                              (save-excursion (goto-char (diff-haven-session--row-position new 1))
                                              (forward-line 1) (point))))
        (relayout)
        (should (equal (line-at (window-point w)) "| second line"))
        ;; On a source line below extra lines, point stays on the source.
        (set-window-point w (diff-haven-session--source-position new 1))
        (relayout)
        (should (= (window-point w) (diff-haven-session--source-position new 1)))
        ;; Pane state round-trips through an extra line.
        (set-window-point w (diff-haven-session--row-position new 1))
        (let ((state (diff-haven-session-pane-state s)))
          (set-window-point w (with-current-buffer new (point-max)))
          (diff-haven-session-restore-pane-state s state)
          (should (= (window-point w) (diff-haven-session--row-position new 1))))
        (set-window-point w (diff-haven-session--source-position new 1))
        (let ((state (diff-haven-session-pane-state s)))
          (set-window-point w (with-current-buffer new (point-max)))
          (diff-haven-session-restore-pane-state s state)
          (should (= (window-point w) (diff-haven-session--source-position new 1))))))))

(ert-deftest diff-haven-session-hunk-jumps-land-below-extra-lines ()
  ;; b.el's hunk starts at row 1, under its extra lines: point, the flash
  ;; and the rail start at the source line, not at the extra lines.
  (cl-letf (((symbol-function 'run-at-time) #'ignore))
    (diff-haven-session-test--with-extras s diff-haven-session-test--note
      (let* ((new (diff-haven-session-new-buffer s)) (w (get-buffer-window new t))
             (source (diff-haven-session--source-position new 1)))
        (should (< (diff-haven-session--row-position new 1) source))
        (with-current-buffer new
          (should (= (save-excursion (goto-char (window-point w)) (line-beginning-position)) source))
          (should (= (overlay-start diff-haven-pane--rail) source))
          (should (= (overlay-start (seq-find (lambda (o) (overlay-get o 'diff-haven-flash))
                                              (overlays-in (point-min) (point-max))))
                     source)))))))

(ert-deftest diff-haven-session-changed-extras-lay-the-panes-out-again ()
  (let* ((note "NOTE one\n")
         (diff-haven-session-layout-extras-functions
          (list (lambda (_s _i) (and note (list (list 1 'new note)))))))
    (diff-haven-session-test--with s
      (cl-flet ((text () (with-current-buffer (diff-haven-session-new-buffer s) (buffer-string))))
        (should (string-search "NOTE one" (text)))
        (setq note "NOTE two\n")
        (should (diff-haven-session--ensure-layout s))
        (should (string-search "NOTE two" (text)))
        (should-not (string-search "NOTE one" (text)))
        ;; Nothing changed: no second layout.
        (should-not (diff-haven-session--ensure-layout s))
        (setq note nil)
        (should (diff-haven-session--ensure-layout s))
        (should-not (string-search "NOTE" (text)))
        (should (= (with-current-buffer (diff-haven-session-new-buffer s) (count-lines (point-min) (point-max)))
                   (with-current-buffer (diff-haven-session-old-buffer s) (count-lines (point-min) (point-max)))))))))

(ert-deftest diff-haven-session-pane-keeps-source-directory ()
  (save-window-excursion
    (let ((src (diff-haven-session-test--source diff-haven-session-test--spec)))
      (setf (diff-haven-source-directory src) temporary-file-directory)
      (let ((s (diff-haven-session-start src)))
        (unwind-protect
            (with-current-buffer (diff-haven-session-new-buffer s)
              (should (equal default-directory temporary-file-directory)))
          (diff-haven-session-quit))))))

(ert-deftest diff-haven-session-layout-filler-mirrors-line-height ()
  ;; A short extra line (a card's padding) gets a filler of the same
  ;; height on the other side, or the panes drift by half a line.
  (pcase-let* ((`(,old ,new) (diff-haven-session-test--layout-extras
                              "a\nb\nc\n" "a\nB\nc\n"
                              (list (list 1 'new (concat (diff-haven-session-short-line 0.5)
                                                         "NOTE\n"
                                                         (diff-haven-session-short-line 0.5))))))
               (nl (lambda (text n) (let ((at -1)) (dotimes (_ n) (setq at (string-search "\n" text (1+ at)))) at))))
    ;; Newline 1 ends row 0; 2 and 4 end the padding rows, 3 the note.
    (dolist (i '(2 4))
      (should (equal (get-text-property (funcall nl new i) 'diff-haven-extra-height new) 0.5))
      (should (equal (get-text-property (funcall nl old i) 'diff-haven-extra-height old) 0.5))
      (should (eq (get-text-property (funcall nl old i) 'line-height old) t))
      ;; The filler has its own short glyph; a lone newline would be 0 px tall.
      (should (equal (get-text-property (1- (funcall nl old i)) 'display old) '(space :width 0 :height 0.5))))
    (should-not (get-text-property (funcall nl old 3) 'line-height old))))

(ert-deftest diff-haven-session-line-scroll-steps-past-a-band ()
  ;; A hunk band is overlay text before a line.  A window cannot start
  ;; inside it, so a one-line scroll there does not move; the pane's
  ;; scroll takes one more line until the start moves.
  (require 'evil)
  (let ((starts (list 10 10 12)) calls)
    (cl-letf (((symbol-function 'window-start) (lambda (&rest _) (car starts)))
              ((symbol-function 'evil-scroll-line-down)
               (lambda (n) (push n calls) (setq starts (cdr starts)))))
      (diff-haven-session-scroll-line-down 1)
      (should (equal (nreverse calls) '(1 2)))))
  ;; A scroll that moves is left alone.
  (let ((starts (list 10 11)) calls)
    (cl-letf (((symbol-function 'window-start) (lambda (&rest _) (car starts)))
              ((symbol-function 'evil-scroll-line-down)
               (lambda (n) (push n calls) (setq starts (cdr starts)))))
      (diff-haven-session-scroll-line-down 1)
      (should (equal calls '(1)))))
  (should (eq (lookup-key (evil-get-auxiliary-keymap diff-haven-pane-mode-map 'normal) (kbd "C-e"))
              #'diff-haven-session-scroll-line-down))
  (should (eq (lookup-key (evil-get-auxiliary-keymap diff-haven-pane-mode-map 'normal) (kbd "C-y"))
              #'diff-haven-session-scroll-line-up)))

(ert-deftest diff-haven-session-layout-extras-after-the-last-row ()
  ;; ROW equal to the row count puts the lines after the last row.
  (pcase-let* ((`(,old ,new ,starts ,sources)
                (diff-haven-session-test--layout-extras
                 "a\nb\n" "a\nB\n"
                 (list (list 2 'new "NOTE\n"))))
               (old-lines (split-string old "\n")) (new-lines (split-string new "\n")))
    (should (= (length old-lines) (length new-lines)))
    (should (equal starts [0 1 2]))
    (should (equal sources [0 1 3]))
    (should (equal (nth 2 new-lines) "NOTE"))
    (should (string-match-p "B\\'" (nth 1 new-lines)))
    ;; The trailing lines belong to the virtual row and are extra lines.
    (should (= (get-text-property (string-match "NOTE" new) 'diff-haven-row new) 2))
    (should (get-text-property (string-match "NOTE" new) 'diff-haven-extra new))))

(ert-deftest diff-haven-session-layout-extras-above-the-count-are-dropped ()
  (pcase-let ((`(,_old ,new ,starts ,_sources)
               (diff-haven-session-test--layout-extras "a\n" "A\n" (list (list 5 'new "NOTE\n")))))
    (should-not (string-match-p "NOTE" new))
    (should (equal starts [0]))))

(ert-deftest diff-haven-session-comment-count-by-path ()
  (let ((s (make-diff-haven-session :comments '((:id 1 :path "a.el") (:id 2 :path "b.el") (:id 3 :path "a.el")))))
    (should (= (diff-haven-session-comment-count s) 3))
    (should (= (diff-haven-session-comment-count s "a.el") 2))
    (should (= (diff-haven-session-comment-count s "zzz.el") 0))))

(ert-deftest diff-haven-session-quit-query-can-keep-the-review ()
  (let* ((diff-haven-session--current (make-diff-haven-session))
         (diff-haven-session-quit-query-functions (list (lambda (_s) nil))))
    (should-error (diff-haven-session-quit t) :type 'user-error)
    (should diff-haven-session--current)))

(provide 'diff-haven-session-test)
