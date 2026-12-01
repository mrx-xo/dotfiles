;;; diff-haven-panel-test.el --- Files panel rendering -*- lexical-binding: t; -*-
;; The panel follows Figma file FCZk2pGQidWPYfSWzu4qUk, frames
;; "Files panel / expanded (default)" and "Files strip / collapsed".
(require 'ert)
(require 'diff-haven-panel)
(require 'diff-haven-session-test)

(ert-deftest diff-haven-panel-preload-continues-after-async-failure ()
  (diff-haven-panel-test--with s
    (let ((text (diff-haven-source-text (diff-haven-session-source s))))
      (setf (diff-haven-source-text (diff-haven-session-source s))
            (lambda (file side callback)
              (if (equal (plist-get file :path) "b.el")
                  (run-at-time 0 nil callback nil "access denied")
                (funcall text file side callback))))
      (diff-haven-panel-open s)
      (let ((deadline (+ (float-time) 2)))
        (while (and (< (float-time) deadline)
                    (not (plist-get (diff-haven-session-file s 1) :error)))
          (accept-process-output nil 0.01)))
      (should (equal (plist-get (diff-haven-session-file s 1) :error) "access denied"))
      (should-not (plist-get (diff-haven-session-file s 1) :loaded))
      (with-current-buffer (diff-haven-session-panel s)
        (should (string-match-p "failed" (buffer-string)))))))

(defmacro diff-haven-panel-test--with (var &rest body)
  (declare (indent 1))
  `(save-window-excursion
     (let ((,var (diff-haven-session-start (diff-haven-session-test--source diff-haven-session-test--spec))))
       (unwind-protect (progn ,@body) (diff-haven-session-quit)))))

(defun diff-haven-panel-test--line (text regexp)
  "The line of TEXT matching REGEXP."
  (seq-find (lambda (l) (string-match-p regexp l)) (split-string text "\n")))

(ert-deftest diff-haven-panel-header-shows-number-title-and-subtitle ()
  (diff-haven-panel-test--with s
    (let ((text (diff-haven-panel-render s nil nil)))
      (should (string-match-p "Fake" text))
      (should (string-match-p "x -> y" text))
      (should-not (string-match-p "#" text)))
    (setf (diff-haven-source-number (diff-haven-session-source s)) 41
          (diff-haven-source-subtitle (diff-haven-session-source s)) "team / project   feat -> main")
    (let ((text (diff-haven-panel-render s nil nil)))
      (should (string-match-p "#41.*Fake" text))
      (should (string-match-p "team / project   feat -> main" text)))))

(ert-deftest diff-haven-panel-progress-shows-viewed-totals-and-hunk-position ()
  (diff-haven-panel-test--with s
    (let ((text (diff-haven-panel-render s nil nil)))
      (should (string-match-p "0 of 3 viewed.*\\+1  -1" text))
      (should (string-match-p "hunk 1 of 1 in this file.*1 of 1 hunks total" text)))))

(ert-deftest diff-haven-panel-divider-survives-without-sections ()
  "With no section functions registered, the seam divider between the
progress block and the file list is still drawn."
  (diff-haven-panel-test--with s
    (let* ((diff-haven-panel-section-functions nil)
           (text (diff-haven-panel-render s nil nil))
           (divider-face (list :background (diff-haven-panel--hex 'bg-1) :height 0.1 :extend t))
           (progress-end (string-match "viewed" text))
           (file-pos (text-property-any 0 (length text) 'diff-haven-file 0 text)))
      (should progress-end)
      (should file-pos)
      (should (seq-some (lambda (i) (equal (get-text-property i 'face text) divider-face))
                        (number-sequence progress-end (1- file-pos)))))))

(ert-deftest diff-haven-panel-marks-viewed-current-and-pending-with-icons ()
  (diff-haven-panel-test--with s
    (diff-haven-session-next-file)
    (let ((text (diff-haven-panel-render s nil nil)))
      (should (string-match-p "●" (diff-haven-panel-test--line text "a\\.el")))
      (should (string-match-p "❯" (diff-haven-panel-test--line text "b\\.el")))
      (should (string-match-p "○" (diff-haven-panel-test--line text "bin\\.dat")))
      (should-not (string-match-p "done\\|pending\\|current" text)))))

(ert-deftest diff-haven-panel-viewed-rows-are-faded ()
  (diff-haven-panel-test--with s
    (diff-haven-session-next-file)
    (let* ((text (diff-haven-panel-render s nil nil))
           (line (diff-haven-panel-test--line text "a\\.el"))
           (face (get-text-property (string-match "M" line) 'face line)))
      (should (equal (plist-get face :foreground) (diff-haven-panel--hex 'yellow t)))
      (should-not (equal (diff-haven-panel--hex 'yellow t) (diff-haven-panel--hex 'yellow))))))

(ert-deftest diff-haven-panel-expands-only-the-current-file-by-default ()
  (diff-haven-panel-test--with s
    (diff-haven-session-next-file)
    (let ((text (diff-haven-panel-render s nil nil)))
      (should (string-match-p "@@ -2,2 \\+2,3 @@" text))
      (should-not (string-match-p "@@ -2,1 \\+2,1 @@" text))
      (should (string-match-p "1 hunk" (diff-haven-panel-test--line text "a\\.el")))
      (should (string-match-p "hunk 1/1" (diff-haven-panel-test--line text "b\\.el"))))))

(ert-deftest diff-haven-panel-toggles-expand-others-and-fold-current ()
  (diff-haven-panel-test--with s
    (diff-haven-session-next-file)
    (let ((text (diff-haven-panel-render s '(0) nil)))
      (should (string-match-p "@@ -2,1 \\+2,1 @@" text))
      (should (string-match-p "@@ -2,2 \\+2,3 @@" text)))
    (let ((text (diff-haven-panel-render s '(1) nil)))
      (should-not (string-match-p "@@" text)))))

(ert-deftest diff-haven-panel-hunk-rows-mark-done-current-and-pending ()
  (let* ((old (mapconcat (lambda (i) (format "l%d" i)) (number-sequence 1 20) "\n"))
         (new (replace-regexp-in-string
               "^l18$" "L18" (replace-regexp-in-string "^l2$" "L2" old))))
    (save-window-excursion
      (let ((s (diff-haven-session-start
                (diff-haven-session-test--source `(("two.txt" modified ,old ,new))))))
        (unwind-protect
            (let ((text (diff-haven-panel-render s nil nil)))
              (should (string-match-p "❯.*@@ -2,1" text))
              (should (string-match-p "○.*@@ -18,1" text))
              (diff-haven-session-next-hunk)
              (setq text (diff-haven-panel-render s nil nil))
              (should (string-match-p "●.*@@ -2,1" text))
              (should (string-match-p "❯.*@@ -18,1" text)))
          (diff-haven-session-quit))))))

(ert-deftest diff-haven-panel-right-column-reports-binary-and-failures ()
  (diff-haven-panel-test--with s
    (diff-haven-session-next-file)
    (diff-haven-session-next-file)
    (let ((text (diff-haven-panel-render s nil nil)))
      (should (string-match-p "binary" (diff-haven-panel-test--line text "bin\\.dat"))))
    (setf (plist-get (aref (diff-haven-session-files s) 0) :error) "boom")
    (should (string-match-p "failed" (diff-haven-panel-test--line (diff-haven-panel-render s nil nil) "a\\.el")))))

(ert-deftest diff-haven-panel-and-panes-name-a-mode-only-change ()
  (save-window-excursion
    (let* ((source (diff-haven-session-test--source '(("a.txt" modified "a\n" "b\n") ("run.sh" modified "x\n" "x\n"))))
           (files (diff-haven-source-files source)))
      (setf (diff-haven-source-files source)
            (lambda () (let ((fs (funcall files)))
                         (plist-put (nth 1 fs) :unchanged t)
                         (plist-put (nth 1 fs) :mode '("100644" . "100755"))
                         fs)))
      (let ((s (diff-haven-session-start source)) (fetched nil))
        (unwind-protect
            (let ((text (diff-haven-source-text source)))
              (setf (diff-haven-source-text source)
                    (lambda (file side cb) (when (equal (plist-get file :path) "run.sh") (setq fetched t))
                      (funcall text file side cb)))
              (should (string-match-p "mode \\+x" (diff-haven-panel-test--line (diff-haven-panel-render s nil nil) "run\\.sh")))
              (diff-haven-session-next-file)
              (should-not fetched)
              (with-current-buffer (diff-haven-session-new-buffer s)
                (should (string-match-p "mode 100644 -> 100755, content unchanged" (buffer-string)))))
          (diff-haven-session-quit))))))

(ert-deftest diff-haven-panel-long-paths-are-truncated-to-the-width ()
  (diff-haven-panel-test--with s
    (setf (plist-get (aref (diff-haven-session-files s) 2) :path)
          "services/really/deeply/nested/configuration/with-a-long-file-name.yaml")
    (let ((line (diff-haven-panel-test--line (diff-haven-panel-render s nil nil 40) "with-a-long")))
      (should (string-match-p "…" line))
      (should (<= (string-width line) 40)))))

(ert-deftest diff-haven-panel-long-paths-keep-the-file-name-and-cut-folders-first ()
  (diff-haven-panel-test--with s
    (setf (plist-get (aref (diff-haven-session-files s) 2) :path)
          "services/really/deeply/nested/configuration/directory/with-a-long-file-name.yaml")
    (let ((wide (diff-haven-panel-test--line (diff-haven-panel-render s nil nil 75) "with-a-long"))
          (narrow (diff-haven-panel-test--line (diff-haven-panel-render s nil nil 30) "with-")))
      ;; Folders go from the left, whole, behind an ellipsis.
      (should (string-match-p "…/\\(?:[^/ ]+/\\)*directory/with-a-long-file-name\\.yaml" wide))
      (should-not (string-match-p "services" wide))
      ;; With no room for any folder, only the name remains, cut at its end.
      (should-not (string-match-p "/" narrow))
      (should (string-match-p "with-[^ ]*…" narrow)))))

(ert-deftest diff-haven-panel-right-text-never-overlaps-left ()
  (should (string-match-p "right" (diff-haven-panel--flush "left" "right" 40)))
  (should (equal (diff-haven-panel--flush "a long left side" "right side" 20) "a long left side")))

(ert-deftest diff-haven-panel-collapsed-strip-is-narrow-and-iconic ()
  (diff-haven-panel-test--with s
    (diff-haven-session-next-file)
    (let* ((text (diff-haven-panel-render s nil t))
           (lines (split-string text "\n")))
      (should (seq-every-p (lambda (l) (<= (string-width l) diff-haven-panel-strip-width)) lines))
      (should (seq-find (lambda (l) (string-match-p "\\`[[:space:]]*1\\'" l)) lines))
      (should (seq-find (lambda (l) (string-match-p "of" l)) lines))
      (should (= 1 (cl-count-if (lambda (l) (string-match-p "●" l)) lines)))
      (should (= 1 (cl-count-if (lambda (l) (string-match-p "❯" l)) lines)))
      (should (= 1 (cl-count-if (lambda (l) (string-match-p "○" l)) lines)))
      (should-not (string-match-p "a\\.el" text)))))

(ert-deftest diff-haven-panel-strip-fits-real-pr-and-git-labels ()
  (diff-haven-panel-test--with s
    (dolist (number '(12345 nil))
      (setf (diff-haven-source-number (diff-haven-session-source s)) number)
      (dolist (line (split-string (diff-haven-panel-render s nil t) "\n"))
        (should (<= (string-width line) diff-haven-panel-strip-width))))))

(ert-deftest diff-haven-panel-rows-carry-file-and-hunk-properties ()
  (diff-haven-panel-test--with s
    (let* ((text (diff-haven-panel-render s nil nil))
           (pos (string-match "a\\.el" text)))
      (should (eq (get-text-property pos 'diff-haven-file text) 0))
      (should (null (get-text-property pos 'diff-haven-hunk text)))
      (let ((h (string-match "@@" text)))
        (should (eq (get-text-property h 'diff-haven-file text) 0))
        (should (eq (get-text-property h 'diff-haven-hunk text) 0)))
      (should (get-text-property (string-match "Fake" text) 'diff-haven-header text)))))

(ert-deftest diff-haven-panel-key-hints-live-in-the-footer ()
  (diff-haven-panel-test--with s
    (diff-haven-panel-open s)
    (with-current-buffer (diff-haven-session-panel s)
      (let ((footer (substring-no-properties (apply (function concat) mode-line-format))))
        (dolist (hint '("C-j/k" "hunk" "J/K" "file" "TAB" "fold" "RET" "open" "x" "viewed" "park"))
          (should (string-match-p (regexp-quote hint) footer))))
      (setq diff-haven-panel--collapsed t)
      (diff-haven-panel--refresh s)
      (should (equal (string-trim (substring-no-properties (apply (function concat) mode-line-format))) "TAB")))))

(ert-deftest diff-haven-panel-open-tracks-session ()
  (diff-haven-panel-test--with s
    (diff-haven-panel-open s)
    (let ((panel (diff-haven-session-panel s)))
      (should (buffer-live-p panel))
      (with-current-buffer panel
        (should (eq major-mode 'diff-haven-panel-mode))
        (should (string-match-p "0 of 3" (buffer-string))))
      (diff-haven-session-next-file)
      (with-current-buffer panel
        (should (string-match-p "1 of 3" (buffer-string)))))))

(ert-deftest diff-haven-panel-refreshes-when-the-source-title-arrives ()
  (diff-haven-panel-test--with s
    (diff-haven-panel-open s)
    (setf (diff-haven-source-title (diff-haven-session-source s)) "Late title")
    (run-hook-with-args 'diff-haven-source-updated-functions (diff-haven-session-source s))
    (with-current-buffer (diff-haven-session-panel s)
      (should (string-match-p "Late title" (buffer-string))))))

(ert-deftest diff-haven-panel-survives-next-file-from-its-own-window ()
  (diff-haven-panel-test--with s
    (diff-haven-panel-open s)
    (select-window (get-buffer-window (diff-haven-session-panel s)))
    (diff-haven-session-next-file)
    (should (window-live-p (get-buffer-window (diff-haven-session-panel s))))
    (should (eq (window-parameter (get-buffer-window (diff-haven-session-panel s)) 'window-side) 'left))
    (dolist (w (list (diff-haven-session-old-window s) (diff-haven-session-new-window s)))
      (should (window-live-p w))
      (should-not (window-parameter w 'window-side)))))

(ert-deftest diff-haven-panel-follows-the-current-file-in-a-long-list ()
  ;; Every re-render erased the buffer, which sent the window back to its
  ;; top: past the first screen of files the panel showed the wrong ones.
  (save-window-excursion
    (let* ((spec (mapcar (lambda (i) (list (format "f%02d.el" i) 'modified "a\n" "b\n"))
                         (number-sequence 0 79)))
           (s (diff-haven-session-start (diff-haven-session-test--source spec))))
      (unwind-protect
          (progn
            (diff-haven-panel-open s)
            (let ((window (get-buffer-window (diff-haven-session-panel s))))
              (select-window (diff-haven-session-new-window s))
              (diff-haven-session-show 60)
              (with-current-buffer (diff-haven-session-panel s)
                (should (eq (get-text-property (window-point window) 'diff-haven-file) 60))
                (should (> (window-start window) (point-min))))
              ;; The next file is a row away: the list stays where it is.
              (let ((start (window-start window)))
                (diff-haven-session-show 61)
                (with-current-buffer (diff-haven-session-panel s)
                  (should (eq (get-text-property (window-point window) 'diff-haven-file) 61))
                  (should (> (window-start window) (point-min)))
                  (should (< (abs (- (count-lines (point-min) (window-start window))
                                     (count-lines (point-min) start)))
                             8))))))
        (diff-haven-session-quit)))))

(ert-deftest diff-haven-panel-fold-toggles-file-at-point ()
  (diff-haven-panel-test--with s
    (diff-haven-panel-open s)
    (with-current-buffer (diff-haven-session-panel s)
      (goto-char (point-min))
      (re-search-forward "a\\.el")
      (should (string-match-p "@@ -2,1 \\+2,1" (buffer-string)))
      (diff-haven-panel-fold)
      (should (equal diff-haven-panel--toggled '(0)))
      (should-not (string-match-p "@@ -2,1 \\+2,1" (buffer-string)))
      (diff-haven-panel-fold)
      (should (null diff-haven-panel--toggled)))))

(ert-deftest diff-haven-panel-visit-shows-file-at-point ()
  (diff-haven-panel-test--with s
    (diff-haven-panel-open s)
    (with-current-buffer (diff-haven-session-panel s)
      (goto-char (point-min))
      (re-search-forward "b\\.el")
      (diff-haven-panel-visit)
      (should (equal (diff-haven-session-current s) 1)))))

(ert-deftest diff-haven-panel-loads-the-entire-hunk-map ()
  (diff-haven-panel-test--with s
    (diff-haven-panel-open s)
    (let ((deadline (+ (float-time) 2)))
      (while (and (< (float-time) deadline)
                  (not (plist-get (diff-haven-session-file s 1) :loaded)))
        (accept-process-output nil 0.01)))
    (should (plist-get (diff-haven-session-file s 1) :hunks))
    (with-current-buffer (diff-haven-session-panel s)
      (should (string-match-p "1 hunk" (diff-haven-panel-test--line (buffer-string) "b\\.el"))))
    (should (equal (plist-get (car (plist-get (diff-haven-session-file s 1) :hunks))
                             :new-count) 3))))

(ert-deftest diff-haven-panel-strip-resizes-and-restores-expanded-width ()
  (diff-haven-panel-test--with s
    (diff-haven-panel-open s)
    (with-current-buffer (diff-haven-session-panel s)
      (goto-char (point-min))
      (diff-haven-panel-fold)
      (should (<= (window-total-width (get-buffer-window (current-buffer)))
                  (+ 2 diff-haven-panel-strip-width)))
      (diff-haven-panel-fold)
      (should (> (window-total-width (get-buffer-window (current-buffer)))
                 diff-haven-panel-strip-width)))))

(defun diff-haven-panel-test--header (buffer)
  "BUFFER's header text, without the parts computed at redisplay."
  (with-current-buffer buffer
    (let ((h header-line-format))
      (if (stringp h) h (apply #'concat (seq-filter #'stringp (flatten-list h)))))))

(ert-deftest diff-haven-panel-compare-panes-have-design-headers-and-no-mode-lines ()
  (diff-haven-panel-test--with s
    (diff-haven-panel-open s)
    (setf (diff-haven-source-old-label (diff-haven-session-source s)) "main @ 9c1e2f4"
          (diff-haven-source-new-label (diff-haven-session-source s)) "feat @ 41d0aa7")
    (diff-haven-session-next-file)
    (let ((old (diff-haven-panel-test--header (diff-haven-session-old-buffer s)))
          (new (diff-haven-panel-test--header (diff-haven-session-new-buffer s))))
      (should (string-match-p "OLD +main @ 9c1e2f4" old))
      (should (string-match-p "NEW +feat @ 41d0aa7" new))
      (should (equal (plist-get (get-text-property (string-match "OLD" old) 'face old) :foreground)
                     (diff-haven-panel--hex 'red))))
    (dolist (b (list (diff-haven-session-old-buffer s) (diff-haven-session-new-buffer s)))
      (should-not (buffer-local-value 'mode-line-format b)))))

(ert-deftest diff-haven-panel-compare-panes-mark-each-hunk-with-a-band ()
  (diff-haven-panel-test--with s
    (diff-haven-panel-open s)
    (diff-haven-session-next-file)
    (dolist (b (list (diff-haven-session-old-buffer s) (diff-haven-session-new-buffer s)))
      (with-current-buffer b
        (let ((bands (seq-filter (lambda (o) (overlay-get o 'diff-haven-band))
                                 (overlays-in (point-min) (point-max)))))
          (should (= (length bands) 1))
          (should (string-match-p "@@ -2,2 \\+2,3 @@  hunk 1 of 1"
                                  (overlay-get (car bands) 'before-string))))))))

(ert-deftest diff-haven-panel-band-sits-above-extra-lines ()
  ;; Band, then the extra lines (the walkthrough card), then the hunk.
  (diff-haven-session-test--with-extras s '((1 new "NOTE\n"))
    (diff-haven-panel-open s)
    (let ((new (diff-haven-session-new-buffer s)))
      (with-current-buffer new
        (let ((band (seq-find (lambda (o) (overlay-get o 'diff-haven-band))
                              (overlays-in (point-min) (point-max)))))
          (should (= (overlay-start band) (diff-haven-session--row-position new 1)))
          (should (save-excursion (goto-char (overlay-start band)) (looking-at-p "NOTE")))
          (should (< (overlay-start band) (diff-haven-session--source-position new 1))))))))

(ert-deftest diff-haven-panel-compare-top-bar-tracks-file-and-hunk ()
  (diff-haven-panel-test--with s
    (diff-haven-panel-open s)
    (let ((bar (get-buffer "*review bar*")))
      (should (buffer-live-p bar))
      (should (eq (window-parameter (get-buffer-window bar t) 'window-side) 'top))
      (with-current-buffer bar
        (should (string-match-p "a\\.el" (buffer-string)))
        (should (string-match-p "file 1 of 3.*hunk 1 of 1.*\\+1.*-1" (buffer-string))))
      (diff-haven-session-next-file)
      (with-current-buffer bar
        (should (string-match-p "b\\.el" (buffer-string)))
        (should (string-match-p "file 2 of 3" (buffer-string))))
      (diff-haven-session-quit)
      (should-not (buffer-live-p bar)))))

(defvar mr-x/quick-ask-notification nil)
(defvar mr-x/quick-ask-notify-functions nil)

(ert-deftest diff-haven-panel-compare-bottom-strip-shows-hints-or-quick-ask-news ()
  (diff-haven-panel-test--with s
    (let ((mr-x/quick-ask-notification nil)
          (mr-x/quick-ask-notify-functions nil))
      (diff-haven-panel-open s)
      (let ((strip (get-buffer "*review hints*")))
        (should (buffer-live-p strip))
        (should (eq (window-parameter (get-buffer-window strip t) 'window-side) 'bottom))
        (with-current-buffer strip
          (dolist (hint '("C-j/k" "hunk" "J/K" "file" "viewed" "park" "SPC q" "ask" "SPC ," "more"))
            (should (string-match-p (regexp-quote hint) (buffer-string)))))
        ;; A hidden Quick Ask answer replaces the hints until it is shown.
        (setq mr-x/quick-ask-notification 'ready)
        (run-hook-with-args 'mr-x/quick-ask-notify-functions 'ready)
        (with-current-buffer strip
          (should (string-match-p "answer ready" (buffer-string)))
          (should (string-match-p "SPC Q" (buffer-string)))
          (should-not (string-match-p "hunk" (buffer-string))))
        (setq mr-x/quick-ask-notification nil)
        (run-hook-with-args 'mr-x/quick-ask-notify-functions nil)
        (with-current-buffer strip
          (should (string-match-p "hunk" (buffer-string))))
        (diff-haven-session-quit)
        (should-not (buffer-live-p strip))))))

(defmacro diff-haven-panel-test--long (var mode &rest body)
  "BODY with VAR a panel-dressed session whose one file has a long line."
  (declare (indent 2))
  `(save-window-excursion
     (let* ((diff-haven-session-long-lines ,mode)
            (mr-x/quick-ask-notification nil) (mr-x/quick-ask-notify-functions nil)
            (long (string-join (make-list 60 "word") " "))
            (,var (diff-haven-session-start
                   (diff-haven-session-test--source
                    (list (list "long.txt" 'modified (concat "x\n" long " old\n") (concat "y\n" long " new\n")))))))
       (unwind-protect (progn (diff-haven-panel-open ,var) ,@body)
         (diff-haven-session-quit)))))

(defun diff-haven-panel-test--strip ()
  (with-current-buffer (get-buffer "*review hints*") (buffer-string)))

(ert-deftest diff-haven-panel-long-line-mode-changes-hints-and-keeps-bands ()
  (diff-haven-panel-test--long s 'wrap
    (should (string-match-p "zw +scroll" (diff-haven-panel-test--strip)))
    (should (string-match-p "SPC q +ask" (diff-haven-panel-test--strip)))
    (diff-haven-session-toggle-long-lines)
    (let ((strip (diff-haven-panel-test--strip)))
      (dolist (hint '("zh/zl +scroll both" "zH/zL +half width" "zw +wrap" "J/K +file"))
        (should (string-match-p hint strip))))
    ;; Redrawing the panes for the new mode keeps each hunk's band.
    (dolist (b (list (diff-haven-session-old-buffer s) (diff-haven-session-new-buffer s)))
      (with-current-buffer b
        (should (= 1 (length (seq-filter (lambda (o) (overlay-get o 'diff-haven-band))
                                         (overlays-in (point-min) (point-max))))))))))

(ert-deftest diff-haven-panel-pane-header-says-where-a-scrolled-pane-is ()
  (diff-haven-panel-test--long s 'scroll
    (with-current-buffer (diff-haven-session-new-buffer s)
      (let ((extent (diff-haven-panel--pane-extent)))
        (should (string-match-p "col 1–[0-9]+ of 303" extent)))
      (diff-haven-session-scroll-right 2)
      (should (string-match-p "col 17–" (diff-haven-panel--pane-extent)))
      ;; The track: the pane's part is lit, and the change at the end of
      ;; the line is off screen, so it is drawn past the lit part.
      (let* ((extent (diff-haven-panel--pane-extent))
             (runs (get-text-property (text-property-not-all 0 (length extent) 'diff-haven-track nil extent)
                                      'diff-haven-track extent)))
        (should (equal (mapcar #'car runs) '(rail thumb rail change)))))
    (diff-haven-session-toggle-long-lines)
    (with-current-buffer (diff-haven-session-new-buffer s)
      (should (string-match-p "wrap" (diff-haven-panel--pane-extent))))))

(ert-deftest diff-haven-panel-ask-card-follows-the-design ()
  (with-temp-buffer
    (let (styled)
      (diff-haven-panel-ask-card "a.el 3-4  /  PR #41" "# why let*?" "Because **cur**.\n\nSecond."
                             (lambda () (setq styled (buffer-string))))
      (let ((text (buffer-string)))
        (should (string-match-p "ASK.*a\\.el 3-4  /  PR #41" text))
        (let ((faces (get-text-property (string-match "ASK" text) 'face text)))
          (should (seq-find (lambda (f) (and (consp f) (equal (plist-get f :foreground)
                                                              (diff-haven-panel--hex 'yellow))))
                            (if (keywordp (car-safe faces)) (list faces) faces))))
        ;; Markdown styling sees only the answer, never the question.
        (should (equal styled "Because **cur**.\n\nSecond.\n"))
        (should (string-match-p "# why let\\*\\?" text))
        (let ((faces (get-text-property (string-match "Second" text) 'face text)))
          (should (seq-find (lambda (f) (and (consp f) (equal (plist-get f :foreground)
                                                              (diff-haven-panel--hex 'fg))))
                            (if (keywordp (car-safe faces)) (list faces) faces))))
        (dolist (exit '("q.*dismiss" "c.*continue in chat" "u.*park it" "y.*copy" "r.*again"))
          (should (string-match-p exit text)))))))

(ert-deftest diff-haven-panel-shows-draft-counts ()
  (diff-haven-panel-test--with s
    (diff-haven-panel-open s)
    (let ((path (plist-get (diff-haven-session-file s 0) :path)))
      (should-not (string-match-p "draft" (substring-no-properties (diff-haven-panel--bar-text s 200))))
      (setf (diff-haven-session-comments s)
            (list (list :id 1 :path path :side 'new :line 1 :body "a")
                  (list :id 2 :path path :side 'new :line 2 :body "b")))
      (should (string-match-p "2 drafts" (substring-no-properties (diff-haven-panel--bar-text s 200))))
      (should (string-match-p "2 drafts" (substring-no-properties (diff-haven-panel--file-row s 0 400))))
      (setf (diff-haven-session-comments s) (list (car (diff-haven-session-comments s))))
      (should (string-match-p "1 draft\\b" (substring-no-properties (diff-haven-panel--bar-text s 200)))))))

(provide 'diff-haven-panel-test)
