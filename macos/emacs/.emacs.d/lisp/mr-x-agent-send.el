;;; mr-x-agent-send.el --- Send content to agent-shell conversations -*- lexical-binding: t; -*-

;;; Commentary:
;; Commands for routing content (region, files, screenshots) into
;; agent-shell conversations.  Extracted from major-pane.el: sending
;; is content routing, not pane management.  The pane is involved in
;; exactly two places: `major-pane-pick-buffer' provides the labeled
;; picker UI, and `major-pane-goto-conversation' focuses a
;; conversation wherever it lives (pane tab or ejected main window).
;;
;; Everything here is prefixed `mr-x/agent-send-' — custom code, not
;; upstream agent-shell (which has its own `agent-shell-send-region'
;; with different, project-scoped targeting).
;;
;; When the target conversation is busy (mid-response), sends follow
;; upstream `agent-shell-send-region' semantics: the queue prompt
;; opens prefilled with the context so the request is queued for when
;; the current response finishes, instead of dumping text into the
;; input area of a running conversation.
;;
;; NOTE: loaded from agent-shell-config.el, so this file must NOT
;; hard-require agent-shell (Elpaca hasn't activated packages yet in
;; batch mode).  major-pane has no such restriction.

;;; Code:

(require 'major-pane)
(require 'seq)

(declare-function agent-shell-insert "agent-shell")
(declare-function agent-shell-cwd "agent-shell")
(declare-function agent-shell-prompt-queue "agent-shell")
(declare-function agent-shell--prompt-queue-read "agent-shell")
(declare-function agent-shell--get-region-context "agent-shell")
(declare-function agent-shell--get-files-context "agent-shell")
(declare-function agent-shell--buffer-files "agent-shell")
(declare-function agent-shell--project-files "agent-shell")
(declare-function agent-shell--capture-screenshot "agent-shell")
(declare-function agent-shell--dot-subdir "agent-shell")
(declare-function agent-shell--save-clipboard-image "agent-shell")
(declare-function shell-maker-busy "shell-maker")

(defun mr-x/agent-send--insert (buf text)
  "Send TEXT to conversation BUF.
When BUF is idle, insert TEXT into its input area without
submitting, so commentary can be added before sending.  When BUF is
busy, open the queue prompt prefilled with TEXT so the request is
queued behind the in-flight response."
  (if (with-current-buffer buf (shell-maker-busy))
      (with-current-buffer buf
        (agent-shell-prompt-queue
         (agent-shell--prompt-queue-read :initial (concat text "\n\n"))))
    (save-window-excursion
      (agent-shell-insert :text text :shell-buffer buf :no-focus t))))

(defun mr-x/agent-send--region-context (buf)
  "Return the active region's context, with paths relative to BUF's cwd."
  (agent-shell--get-region-context
   :deactivate t
   :agent-cwd (with-current-buffer buf (agent-shell-cwd))))

;;;###autoload
(defun mr-x/agent-send-region ()
  "Send region to a picked agent-shell conversation and go to it."
  (interactive)
  (major-pane-pick-buffer
   (lambda (buf)
     (mr-x/agent-send--insert buf (mr-x/agent-send--region-context buf))
     (major-pane-goto-conversation buf))
   'send-region))

;;;###autoload
(defun mr-x/agent-send-region-no-switch ()
  "Send region to a picked agent-shell conversation without switching."
  (interactive)
  (major-pane-pick-buffer
   (lambda (buf)
     (mr-x/agent-send--insert buf (mr-x/agent-send--region-context buf)))
   'send-region))

;;;###autoload
(defun mr-x/agent-send-file ()
  "Send current file to a picked agent-shell conversation."
  (interactive)
  (let ((files (or (agent-shell--buffer-files)
                   (when (buffer-file-name)
                     (list (buffer-file-name)))
                   (list (completing-read "Send file: "
                                          (agent-shell--project-files)))
                   (user-error "No file to send"))))
    (major-pane-pick-buffer
     (lambda (buf)
       (mr-x/agent-send--insert
        buf (agent-shell--get-files-context :files files)))
     'send-file)))

;;;###autoload
(defun mr-x/agent-send-other-file ()
  "Prompt for a file and send it to a picked agent-shell conversation."
  (interactive)
  (let ((files (list (completing-read "Send file: "
                                      (agent-shell--project-files)))))
    (major-pane-pick-buffer
     (lambda (buf)
       (mr-x/agent-send--insert
        buf (agent-shell--get-files-context :files files)))
     'send-file)))

;;;###autoload
(defun mr-x/agent-send-screenshot ()
  "Capture a screenshot and send it to the active pane conversation.
Sends directly to the active conversation without a picker."
  (interactive)
  (let* ((buf (or (major-pane--find-buffer)
                  (user-error "No agent-shell buffer")))
         (screenshots-dir (agent-shell--dot-subdir "screenshots"))
         (screenshot-path (agent-shell--capture-screenshot
                           :destination-dir screenshots-dir)))
    (mr-x/agent-send--insert
     buf (agent-shell--get-files-context :files (list screenshot-path)))))

;;; Screenshot of one named screen (SPC c s 1-5)

(defcustom mr-x/agent-send-screens
  '((?1 "TIBER"   "37D8832A-2D66-02CA-B9F7-8F30A301B230")
    (?2 "LUPA"    "05184272-2EE1-4B51-9DF5-9F7E1B60D44B")
    (?3 "ROMULUS" "8C207E30-FF6D-4624-A998-F6D7962597F6")
    (?4 "REMUS"   "0CDDE5CC-F566-4B56-85FD-48B8EA229946")
    (?5 "NYX"     nil))
  "Screens bound under SPC c s, as (KEY NAME UUID).
Keys follow yabai's display numbers when every screen is attached
(TIBER 1, LUPA 2, ROMULUS 3, REMUS 4), and stay fixed when one is
missing, unlike yabai's indices.  UUIDs match
macos/scripts/monitor-mode.sh.  LUPA's UUID changes when it is
replugged into another dock port, and NYX (the Sidecar iPad) has
none recorded, so a display matching no UUID is LUPA when it is
portrait and NYX otherwise."
  :type '(repeat (list character string (choice string (const nil))))
  :group 'agent-shell)

(defun mr-x/agent-send--resolve-screens (displays)
  "Map screen names to frames from DISPLAYS, yabai's parsed display list.
Return an alist of (NAME . FRAME) for the attached screens, where
FRAME is yabai's frame plist with :x :y :w :h."
  (let ((known (delq nil (mapcar #'caddr mr-x/agent-send-screens)))
        result leftovers)
    (dolist (d displays)
      (let* ((uuid (plist-get d :uuid))
             (entry (seq-find (lambda (s) (equal (caddr s) uuid))
                              mr-x/agent-send-screens)))
        (if entry
            (push (cons (cadr entry) (plist-get d :frame)) result)
          (unless (member uuid known) (push d leftovers)))))
    (dolist (d (nreverse leftovers))
      (let* ((frame (plist-get d :frame))
             (name (if (> (plist-get frame :h) (plist-get frame :w))
                       "LUPA" "NYX")))
        (unless (assoc name result)
          (push (cons name frame) result))))
    (nreverse result)))

(defun mr-x/agent-send--attached-screens ()
  "Return (NAME . FRAME) for each screen attached right now, via yabai."
  (with-temp-buffer
    (unless (zerop (call-process "yabai" nil t nil "-m" "query" "--displays"))
      (user-error "yabai query failed: %s" (string-trim (buffer-string))))
    (goto-char (point-min))
    (mr-x/agent-send--resolve-screens
     (json-parse-buffer :object-type 'plist :array-type 'list))))

(defun mr-x/agent-send--capture-screen (name frame dir)
  "Screenshot screen NAME, whose global FRAME is a yabai plist, into DIR.
Return the PNG's path."
  (make-directory dir t)
  (let ((path (expand-file-name
               (format "screenshot-%s-%s.png" (downcase name)
                       (format-time-string "%Y%m%d-%H%M%S"))
               dir))
        (rect (mapconcat (lambda (k) (format "%d" (round (plist-get frame k))))
                         '(:x :y :w :h) ",")))
    (message nil)
    (redisplay t)                       ; keep the prompt out of the shot
    (unless (and (zerop (call-process "screencapture" nil nil nil
                                      "-x" "-R" rect path))
                 (file-exists-p path)
                 (> (file-attribute-size (file-attributes path)) 0))
      (user-error "screencapture failed for %s" name))
    path))

;;; Shared plumbing for the SPC c s map

(defun mr-x/agent-send--target ()
  "Return the active pane conversation, or signal."
  (or (major-pane--find-buffer) (user-error "No agent-shell buffer")))

(defun mr-x/agent-send--screenshots-dir (buf)
  "Return BUF's screenshots directory."
  (with-current-buffer buf (agent-shell--dot-subdir "screenshots")))

(defun mr-x/agent-send--image (buf path)
  "Attach image PATH to conversation BUF."
  (mr-x/agent-send--insert
   buf (agent-shell--get-files-context :files (list path))))

(defun mr-x/agent-send-screen (key)
  "Screenshot the screen bound to KEY in `mr-x/agent-send-screens'.
Send it to the active pane conversation."
  (let* ((buf (mr-x/agent-send--target))
         (name (or (cadr (assq key mr-x/agent-send-screens))
                   (user-error "No screen on key %c" key)))
         (frame (or (cdr (assoc name (mr-x/agent-send--attached-screens)))
                    (user-error "%s is not attached to this Mac" name))))
    (mr-x/agent-send--image
     buf (mr-x/agent-send--capture-screen
          name frame (mr-x/agent-send--screenshots-dir buf)))
    (message "Sent %s screenshot" name)))

;; SPC c s 1..5: one named command per key, so which-key and the
;; leader tests see real symbols.
(dolist (s mr-x/agent-send-screens)
  (let ((key (car s)) (name (cadr s)))
    (defalias (intern (format "mr-x/agent-send-screen-%c" key))
      (lambda () (interactive) (mr-x/agent-send-screen key))
      (format "Screenshot %s (screen %c) into the active chat." name key))))

;;;###autoload
(defun mr-x/agent-send-window-screenshot ()
  "Click a window to screenshot it into the active chat."
  (interactive)
  (let* ((buf (mr-x/agent-send--target))
         (dir (mr-x/agent-send--screenshots-dir buf))
         (path (expand-file-name
                (format "screenshot-window-%s.png"
                        (format-time-string "%Y%m%d-%H%M%S"))
                dir)))
    (make-directory dir t)
    (call-process "screencapture" nil nil nil "-x" "-i" "-W" path)
    ;; Escape cancels: screencapture exits 0 and writes nothing.
    (unless (file-exists-p path) (user-error "Window screenshot cancelled"))
    (mr-x/agent-send--image buf path)))

;;;###autoload
(defun mr-x/agent-send-clipboard-image ()
  "Send the image on the clipboard to the active chat."
  (interactive)
  (let* ((buf (mr-x/agent-send--target))
         (path (agent-shell--save-clipboard-image
                :destination-dir (mr-x/agent-send--screenshots-dir buf))))
    (unless (and path (file-exists-p path))
      (user-error "No image on the clipboard"))
    (mr-x/agent-send--image buf path)))

;; Old names from when these lived in major-pane.el.
(define-obsolete-function-alias 'major-pane-send-region
  #'mr-x/agent-send-region "2026-07-22")
(define-obsolete-function-alias 'major-pane-send-region-no-switch
  #'mr-x/agent-send-region-no-switch "2026-07-22")
(define-obsolete-function-alias 'major-pane-send-file
  #'mr-x/agent-send-file "2026-07-22")
(define-obsolete-function-alias 'major-pane-send-other-file
  #'mr-x/agent-send-other-file "2026-07-22")
(define-obsolete-function-alias 'major-pane-send-screenshot
  #'mr-x/agent-send-screenshot "2026-07-22")

(provide 'mr-x-agent-send)
;;; mr-x-agent-send.el ends here
