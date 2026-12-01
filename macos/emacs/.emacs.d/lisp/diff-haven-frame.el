;;; diff-haven-frame.el --- Place review frames with yabai -*- lexical-binding: t; -*-
(require 'cl-lib)
(require 'json)
(require 'subr-x)

(defcustom diff-haven-frame-log-file
  (unless noninteractive
    (expand-file-name "var/review-diagnostics.log" user-emacs-directory))
  "Persistent review window evidence, or nil to disable logging.
One previous file is retained as .1.  No source or conversation text is logged."
  :type '(choice (const nil) file) :group 'diff-haven)
(defvar diff-haven-frame-log-max-bytes (* 1024 1024))
(defvar diff-haven-frame--operation 0)
(defvar diff-haven-frame-log-last-error nil)

(defun diff-haven-frame-log (event &rest data)
  "Append timestamped EVENT and DATA before returning; never disrupt a review."
  (when diff-haven-frame-log-file
    (condition-case err
        (let ((file (expand-file-name diff-haven-frame-log-file))
              (coding-system-for-write 'utf-8-unix)
              (print-length nil) (print-level nil)
              (print-escape-newlines t))
          (make-directory (file-name-directory file) t)
          (when (and (file-exists-p file)
                     (> (file-attribute-size (file-attributes file))
                        diff-haven-frame-log-max-bytes))
            (rename-file file (concat file ".1") t))
          (let ((previous-modes (default-file-modes)))
            (unwind-protect
                (progn
                  (set-default-file-modes #o600)
                  (write-region
                   (concat (prin1-to-string
                            (list :time (format-time-string "%Y-%m-%dT%H:%M:%S.%6NZ" nil t)
                                  :pid (emacs-pid) :run (getenv "MR_X_EMACS_RUN_ID")
                                  :event event :data data)) "\n")
                   nil file t 'silent))
              (set-default-file-modes previous-modes))))
      (error (setq diff-haven-frame-log-last-error (error-message-string err))))))

(defun diff-haven-frame--record (event frame)
  "Record EVENT for a review FRAME, without querying other processes."
  (condition-case nil
      (when (and diff-haven-frame-log-file (frame-live-p frame)
                 (member (frame-parameter frame 'title) '("Review diff" "Review files")))
        (diff-haven-frame-log event
                          :title (frame-parameter frame 'title)
                          :window (frame-parameter frame 'outer-window-id)
                          :position (frame-position frame)
                          :pixels (cons (frame-pixel-width frame) (frame-pixel-height frame))
                          :selected (eq frame (selected-frame))))
    (error nil)))

(defun diff-haven-frame-create (parameters)
  "Create a review frame with PARAMETERS, persisting evidence before creation."
  (diff-haven-frame-log 'create-start :title (alist-get 'title parameters)
                    :width (alist-get 'width parameters) :height (alist-get 'height parameters))
  (let ((frame (make-frame parameters)))
    (diff-haven-frame--record 'create-end frame)
    frame))

(defun diff-haven-frame--resized (frame)
  (diff-haven-frame--record 'resize-observed frame))
(defun diff-haven-frame--deleted (frame)
  (diff-haven-frame--record 'delete-start frame))
(add-hook 'window-size-change-functions #'diff-haven-frame--resized)
(add-hook 'delete-frame-functions #'diff-haven-frame--deleted)

(defun diff-haven-frame--query-evidence (args output)
  "Extract only geometry and identifiers from yabai query OUTPUT for ARGS."
  (when (equal (car args) "query")
    (condition-case nil
        (let ((rows (json-parse-string output :array-type 'list :object-type 'alist)))
          (when (equal (cadr args) "--windows")
            (setq rows (cl-remove-if-not
                        (lambda (row) (eql (alist-get 'pid row) (emacs-pid))) rows)))
          (mapcar (lambda (row)
                    (cl-remove-if-not
                     (lambda (pair) (memq (car pair)
                                         '(id index pid display space frame is-floating
                                              is-visible is-native-fullscreen))) row))
                  rows))
      (error nil))))

(defcustom diff-haven-session-display 3
  "Yabai display index for a new compare frame, or nil to leave it in place."
  :type '(choice (const :tag "Do not move" nil) (integer :tag "Display index"))
  :group 'diff-haven)
(defcustom diff-haven-panel-display 2
  "Yabai display index for a new files frame, or nil to leave it in place."
  :type '(choice (const :tag "Do not move" nil) (integer :tag "Display index"))
  :group 'diff-haven)

(defun diff-haven-frame-graphic-p ()
  "Whether new review frames can be graphical.
A daemon started without frames, as `rv' does, still reaches the macOS
display even though its only frame is a terminal one."
  (or (display-graphic-p) (and (daemonp) (featurep 'ns))))

(defun diff-haven-frame-parameters (parameters)
  "Return frame PARAMETERS that make a graphical frame from any frame."
  (if (display-graphic-p) parameters (cons '(window-system . ns) parameters)))

(defun diff-haven-frame--yabai (args callback)
  "Run yabai with ARGS, then call CALLBACK with its output.
Never wait on yabai synchronously: after a frame is created, yabai asks
this Emacs about the new window through accessibility, which Emacs
cannot answer while blocked, and both stall until macOS times out."
  (let ((buffer (generate-new-buffer " *review-yabai*"))
        (operation (cl-incf diff-haven-frame--operation)))
    (diff-haven-frame-log 'yabai-start :operation operation :args args)
    (make-process
     :name "diff-haven-yabai" :buffer buffer :noquery t :connection-type 'pipe
     :command (cl-list* "yabai" "-m" args)
     :sentinel
     (lambda (process _event)
       (unless (process-live-p process)
         (unwind-protect
             (condition-case err
                 (let ((output (with-current-buffer buffer (buffer-string))))
                   (diff-haven-frame-log 'yabai-end :operation operation :args args
                                     :status (process-exit-status process)
                                     :geometry (and diff-haven-frame-log-file
                                                    (diff-haven-frame--query-evidence args output)))
                   (unless (eq 0 (process-exit-status process))
                     (error "Yabai: %s" (string-trim output)))
                   (funcall callback output))
               (error (message "Review frame placement failed: %s"
                               (error-message-string err))))
           (kill-buffer buffer)))))))

(defun diff-haven-frame--json (output)
  (json-parse-string output :array-type 'list :object-type 'alist))

(defun diff-haven-frame--title-p (title window-title)
  "Whether yabai's WINDOW-TITLE belongs to a frame titled TITLE.
Emacs on macOS appends \"  —  (COLS × ROWS)\" while a window manager
resizes a frame, and the suffix can stay."
  (and (stringp window-title)
       (string-match-p (concat "\\`" (regexp-quote title) "\\(?:  —  (.*)\\)?\\'")
                       window-title)))

(defcustom diff-haven-frame-fallback-space "review"
  "Label of the space on display 1 that takes review frames whose display is gone.
Created on first use, so a missing monitor never drops a review on top
of the space you are working in."
  :type 'string :group 'diff-haven)

(defvar diff-haven-frame--space-pending nil
  "Non-nil while the fallback space is being created.")

(defun diff-haven-frame--with-window (frame then &optional attempt)
  "Call THEN with FRAME's yabai window once yabai has discovered it.
Only a unique title belonging to this Emacs process is eligible."
  (diff-haven-frame--yabai
   '("query" "--windows")
   (lambda (output)
     (let* ((title (frame-parameter frame 'title))
            (matches (cl-remove-if-not
                      (lambda (w) (and (eql (alist-get 'pid w) (emacs-pid))
                                       (diff-haven-frame--title-p title (alist-get 'title w))))
                      (diff-haven-frame--json output))))
       (cond
        ((= (length matches) 1) (funcall then (car matches)))
        ;; Yabai reports a blank title until it finishes adopting it.
        ((< (or attempt 0) 20)
         (run-at-time 0.25 nil #'diff-haven-frame--with-window frame then (1+ (or attempt 0))))
        (t (message "Review: could not identify a unique window for %s" title)))))))

(defun diff-haven-frame--to-space (window label)
  "Move yabai WINDOW to the space labelled LABEL and show that space.
The space is created at the end of display 1 the first time."
  (let ((move (lambda ()
                (diff-haven-frame--yabai
                 (list "window" (number-to-string (alist-get 'id window)) "--space" label)
                 (lambda (_) (diff-haven-frame--yabai (list "space" "--focus" label) #'ignore))))))
    (diff-haven-frame--yabai
     '("query" "--spaces")
     (lambda (output)
       (cond
        ((cl-find label (diff-haven-frame--json output)
                  :key (lambda (s) (alist-get 'label s)) :test #'equal)
         (funcall move))
        ;; The other review frame is creating it: try again shortly.
        (diff-haven-frame--space-pending
         (run-at-time 0.3 nil #'diff-haven-frame--to-space window label))
        (t
         (setq diff-haven-frame--space-pending t)
         (diff-haven-frame--yabai
          '("space" "--create" "1")
          (lambda (_)
            (diff-haven-frame--yabai
             '("query" "--spaces")
             (lambda (output)
               (let ((new (car (last (cl-remove-if-not
                                      (lambda (s) (eql (alist-get 'display s) 1))
                                      (diff-haven-frame--json output))))))
                 (diff-haven-frame--yabai
                  (list "space" (number-to-string (alist-get 'index new)) "--label" label)
                  (lambda (_)
                    (setq diff-haven-frame--space-pending nil)
                    (funcall move))))))))))))))

(defun diff-haven-frame--move (frame display &optional attempt)
  "Move FRAME to DISPLAY, or to the fallback space when DISPLAY is gone."
  (when (and (frame-live-p frame) (frame-visible-p frame))
    (diff-haven-frame--yabai
     '("query" "--displays")
     (lambda (output)
       (let ((present (cl-find display (diff-haven-frame--json output)
                               :key (lambda (d) (alist-get 'index d)))))
         (diff-haven-frame--with-window
          frame
          (lambda (window)
            (cond
             ((not present)
              (diff-haven-frame--to-space window diff-haven-frame-fallback-space))
             ((not (eql (alist-get 'display window) display))
              (diff-haven-frame--yabai
               (list "window" (number-to-string (alist-get 'id window))
                     "--display" (number-to-string display))
               #'ignore))))
          attempt))))))

(defun diff-haven-frame-set-floating (frame floating then)
  "Make FRAME's yabai window FLOATING or tiled, then call THEN.
A tiling space stretches a managed window to fill it, so a frame that
wants its own size must float first.  Without yabai, just call THEN."
  (if (not (and (eq system-type 'darwin) (display-graphic-p frame)
                (frame-visible-p frame) (executable-find "yabai")))
      (funcall then)
    (diff-haven-frame--yabai
     '("query" "--windows")
     (lambda (output)
       (let* ((title (frame-parameter frame 'title))
              (matches (cl-remove-if-not
                        (lambda (w) (and (eql (alist-get 'pid w) (emacs-pid))
                                         (diff-haven-frame--title-p title (alist-get 'title w))))
                        (diff-haven-frame--json output)))
              (window (and (= 1 (length matches)) (car matches))))
         (if (and window (not (eq (eq (alist-get 'is-floating window) t) (and floating t))))
             (diff-haven-frame--yabai
              (list "window" (number-to-string (alist-get 'id window)) "--toggle" "float")
              (lambda (_) (funcall then)))
           (funcall then)))))))

(defun diff-haven-frame-place (frame display)
  "Move a new graphical review FRAME onto yabai DISPLAY, without blocking."
  (diff-haven-frame--record 'placement-request frame)
  (diff-haven-frame-log 'placement-target :display display)
  (when (and display (eq system-type 'darwin) (display-graphic-p frame)
             (executable-find "yabai"))
    (diff-haven-frame--move frame display)))

(provide 'diff-haven-frame)
