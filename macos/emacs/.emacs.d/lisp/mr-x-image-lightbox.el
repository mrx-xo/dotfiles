;;; mr-x-image-lightbox.el --- Enlarge an image over the frame, then put the layout back -*- lexical-binding: t; -*-

;;; Commentary:

;; Opening an inline image from an agent-shell buffer used to visit the
;; file in another window: the same picture twice, a little bigger, and
;; a buffer left behind.  The lightbox shows the image alone, filling
;; the frame and fitted to it.  `q' or escape restores the exact window
;; layout and kills the image buffer.
;;
;; The buffer is a normal `image-mode' buffer, so the usual image keys
;; (zoom, scroll) keep working.  `mr-x-image-lightbox-mode' adds:
;;
;;   q, <escape>   close and restore the layout
;;   o             open the image in the agent's Brave (`agent-open')
;;
;; `mr-x/image-lightbox-open-file' is a drop-in value for
;; `agent-shell-markdown-open-file-function': images go to the lightbox,
;; every other file goes to `mr-x-image-lightbox-fallback-function'.

;;; Code:

(require 'image-mode)

(defvar mr-x-image-lightbox-preview-height 320
  "Maximum height in pixels of default inline chat previews.
Explicit Markdown sizes are left alone; open a preview for full detail.")

(defun mr-x/image-lightbox-compact-previews (&rest _)
  "Cap default Markdown image previews in the accessible buffer.
Runs after rendering and window resizing, including for existing chats.
Keep the source and interaction properties, point, undo and modified state."
  (let ((inhibit-read-only t)
        (buffer-undo-list t)
        (modified (buffer-modified-p)))
    (unwind-protect
        (save-excursion
          (goto-char (point-min))
          (while (< (point) (point-max))
            (let* ((start (point))
                   ;; Emacs draws each distinct display object once.  Ignore
                   ;; formatting boundaries inside a single image path.
                   (end (next-single-property-change start 'display nil (point-max)))
                   (image (get-text-property start 'display)))
              (when (eq (car-safe image) 'image)
                ;; Adjacent previews can share an image but differ in sizing.
                (setq end (next-single-property-change
                           start 'agent-shell-markdown-image-width-ratio nil end))
                (when (and (eq (get-text-property
                                start 'agent-shell-markdown-image-width-ratio)
                               'default)
                           ;; A height already present is explicit markup or
                           ;; a preview we capped on an earlier render.
                           (null (image-property image :max-height)))
                  (let ((preview (copy-tree image)))
                    (setf (image-property preview :max-height)
                          mr-x-image-lightbox-preview-height)
                    (put-text-property start end 'display preview))))
              (goto-char end))))
      (restore-buffer-modified-p modified))))

(with-eval-after-load 'agent-shell-markdown
  (advice-add 'agent-shell-markdown-replace-markup :after
              #'mr-x/image-lightbox-compact-previews)
  (advice-add 'agent-shell-markdown-rerender-images :after
              #'mr-x/image-lightbox-compact-previews))

(defvar mr-x-image-lightbox-fallback-function nil
  "Function opening a non-image file for `mr-x/image-lightbox-open-file'.
Called with the path, and must return the window showing the file.
When nil, the file is visited in the selected window.")

(defvar-local mr-x-image-lightbox--configuration nil
  "Window configuration to restore when this lightbox closes.")

(defvar-local mr-x-image-lightbox--frame nil
  "Frame whose layout `mr-x-image-lightbox--configuration' describes.")

(defvar-local mr-x-image-lightbox--owned nil
  "Non-nil when the lightbox created this buffer and may kill it.")

(defvar mr-x-image-lightbox-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "q") #'mr-x/image-lightbox-close)
    (define-key map (kbd "o") #'mr-x/image-lightbox-open-in-browser)
    map)
  "Keymap for `mr-x-image-lightbox-mode'.")

(define-minor-mode mr-x-image-lightbox-mode
  "Minor mode for an image shown full-frame by `mr-x/image-lightbox-open'."
  :lighter " Lightbox"
  :keymap mr-x-image-lightbox-mode-map
  (when (fboundp 'evil-normalize-keymaps)
    (evil-normalize-keymaps)))

(with-eval-after-load 'evil
  (when (fboundp 'evil-define-key*)
    (evil-define-key* '(normal motion) mr-x-image-lightbox-mode-map
      (kbd "q") #'mr-x/image-lightbox-close
      (kbd "o") #'mr-x/image-lightbox-open-in-browser)))

(defun mr-x/image-lightbox-p (path)
  "Return non-nil when PATH is an image file the lightbox can show."
  (and (stringp path)
       (file-regular-p path)
       (image-supported-file-p path)))

(defun mr-x-image-lightbox--take-frame (buffer)
  "Show BUFFER as the only window of the selected frame and select it.
Side windows go too: `delete-other-windows' refuses to remove them, and
would leave an agent-shell sidebar beside the image.  The saved window
configuration brings them back."
  (let ((ignore-window-parameters t)
        (main (window-main-window)))
    (dolist (window (window-list nil 'no-minibuffer))
      (when (and (window-live-p window)
                 (window-parameter window 'window-side))
        (delete-window window)))
    (let ((window (if (window-live-p main) main (frame-first-window))))
      (select-window window)
      (delete-other-windows window)
      (set-window-dedicated-p window nil)
      (set-window-buffer window buffer)
      window)))

(defun mr-x/image-lightbox-open (path)
  "Show the image at PATH alone in the selected frame, fitted to it.
Return the window showing it.  `mr-x/image-lightbox-close' restores the
window layout that was current when this was called."
  (interactive "fImage: ")
  (let* ((path (expand-file-name path))
         (existing (find-buffer-visiting path))
         (configuration (current-window-configuration))
         (frame (selected-frame))
         (buffer (or existing (find-file-noselect path)))
         (window (mr-x-image-lightbox--take-frame buffer)))
    (with-current-buffer buffer
      ;; A second open of the same image keeps the first layout: that is
      ;; the one the user wants back.
      (unless mr-x-image-lightbox-mode
        (setq mr-x-image-lightbox--configuration configuration
              mr-x-image-lightbox--frame frame
              mr-x-image-lightbox--owned (not existing))
        (mr-x-image-lightbox-mode 1))
      (when (derived-mode-p 'image-mode)
        (setq-local image-auto-resize 'fit-window)
        (when (and (display-graphic-p) (image-get-display-property))
          (image-transform-fit-to-window))))
    window))

(defun mr-x/image-lightbox-close ()
  "Close the lightbox in the current buffer and restore the window layout.
Kill the image buffer unless it was already open before the lightbox."
  (interactive)
  (unless mr-x-image-lightbox-mode
    (user-error "Not in an image lightbox"))
  (let ((buffer (current-buffer))
        (configuration mr-x-image-lightbox--configuration)
        (frame mr-x-image-lightbox--frame)
        (owned mr-x-image-lightbox--owned))
    (mr-x-image-lightbox-mode -1)
    (setq mr-x-image-lightbox--configuration nil
          mr-x-image-lightbox--frame nil
          mr-x-image-lightbox--owned nil)
    (if owned
        (kill-buffer buffer)
      (kill-local-variable 'image-auto-resize))
    (when (and configuration (frame-live-p frame))
      (set-window-configuration configuration))))

(defun mr-x/image-lightbox-escape ()
  "Close the lightbox on escape.  For `mr-x/escape-hook'.
Return non-nil when a lightbox was closed."
  (when mr-x-image-lightbox-mode
    (mr-x/image-lightbox-close)
    t))

(add-hook 'mr-x/escape-hook #'mr-x/image-lightbox-escape)

(defun mr-x/image-lightbox-open-in-browser ()
  "Open the lightbox image in the agent's Brave, without taking focus."
  (interactive)
  (unless buffer-file-name
    (user-error "This image has no file"))
  (let ((url (concat "file://" (expand-file-name buffer-file-name))))
    (start-process "agent-open" nil "agent-open" url)
    (message "Opened in the agent's Brave: %s" url)))

(defun mr-x/image-lightbox-open-file (path)
  "Open PATH: an image in the lightbox, anything else the usual way.
Return the window showing it, as
`agent-shell-markdown-open-file-function' requires."
  (cond ((mr-x/image-lightbox-p path)
         (mr-x/image-lightbox-open path))
        (mr-x-image-lightbox-fallback-function
         (funcall mr-x-image-lightbox-fallback-function path))
        (t
         (switch-to-buffer (find-file-noselect path))
         (selected-window))))

(provide 'mr-x-image-lightbox)

;;; mr-x-image-lightbox.el ends here
