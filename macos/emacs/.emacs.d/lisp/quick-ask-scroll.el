;;; quick-ask-scroll.el --- Fixed rows for long Quick Ask cards -*- lexical-binding: t; -*-

;; Keep one buffer, one set of overlays and one undo history.  A card
;; that overflows gets separate views onto the same text.  The original
;; window stays the scrolling body and owns placement and review tabs.

(defvar mr-x/quick-ask--phase)
(defvar mr-x/quick-ask--input-start)
(defvar mr-x/quick-ask--input-end)
(defvar mr-x/quick-ask--scroll-limit)
(defvar-local mr-x/quick-ask--body nil)
(defvar-local mr-x/quick-ask--fixed nil)
(defvar-local mr-x/quick-ask--prompt-window nil)

(defun mr-x/quick-ask--unpin ()
  "Return the card to one window before fitting, moving or redrawing it."
  (when mr-x/quick-ask--body
    (let ((body mr-x/quick-ask--body)
          (fixed mr-x/quick-ask--fixed)
          (window-resize-pixelwise t))
      (setq mr-x/quick-ask--fixed nil mr-x/quick-ask--body nil
            mr-x/quick-ask--prompt-window nil mr-x/quick-ask--scroll-limit nil)
      (when (window-live-p body)
        (when (memq (selected-window) fixed)
          (let ((pos (point)))
            (select-window body 'norecord)
            (goto-char pos)))
        (set-window-parameter body 'mr-x/quick-ask-range nil))
      (dolist (window fixed)
        (when (and (window-live-p window) (eq (window-buffer window) (current-buffer)))
          (unless (eq (frame-root-window (window-frame window)) window)
            (delete-window window)))))))

(defun mr-x/quick-ask--select-for-command ()
  "Use the answer's page size for keyboard scrolling and the field for typing."
  (when (and (window-live-p mr-x/quick-ask--prompt-window)
             (window-live-p mr-x/quick-ask--body))
    (cond ((and (eq (selected-window) mr-x/quick-ask--prompt-window)
                (memq this-command '(evil-scroll-up evil-scroll-down
                                     evil-scroll-page-up evil-scroll-page-down
                                     scroll-up-command scroll-down-command)))
           (select-window mr-x/quick-ask--body 'norecord))
          ((and (eq (selected-window) mr-x/quick-ask--body)
                (memq this-command '(evil-insert evil-append)))
           (select-window mr-x/quick-ask--prompt-window 'norecord)))))

(defun mr-x/quick-ask--follow-point ()
  "Let keyboard motion cross between the answer and its editable field."
  (when (and (window-live-p mr-x/quick-ask--body)
             (eq (window-buffer (selected-window)) (current-buffer)))
    (let* ((body mr-x/quick-ask--body)
           (range (window-parameter body 'mr-x/quick-ask-range))
           (input (and (window-live-p mr-x/quick-ask--prompt-window)
                       (if (eq (selected-window) mr-x/quick-ask--prompt-window)
                           (>= (point) mr-x/quick-ask--input-start)
                         (>= (point) (cdr range)))))
           (target (if input mr-x/quick-ask--prompt-window body))
           (pos (if input
                    (max mr-x/quick-ask--input-start
                         (min (point) (1- mr-x/quick-ask--input-end)))
                  (max (car range) (min (point) (1- (cdr range)))))))
      (unless (eq (selected-window) target)
        ;; Keep the other view's point inside its own range, too.
        (when (eq (selected-window) mr-x/quick-ask--prompt-window)
          (goto-char mr-x/quick-ask--input-start))
        (select-window target 'norecord))
      (goto-char pos))))

(defun mr-x/quick-ask--split-row (side height start)
  "Give a row at START its own HEIGHT pixels on SIDE of the answer."
  (let ((window (split-window mr-x/quick-ask--body (- height) side t)))
    (push window mr-x/quick-ask--fixed)
    (set-window-dedicated-p window t)
    (set-window-parameter window 'mode-line-format 'none)
    (set-window-parameter window 'header-line-format 'none)
    (set-window-parameter window 'no-other-window t)
    (set-window-parameter window 'diff-haven-panel-keep t)
    (set-window-parameter window 'mr-x/quick-ask-range (cons (copy-marker start) nil))
    (set-window-start window start t)
    (set-window-point window start)
    window))

(defun mr-x/quick-ask--resize-prompt ()
  "Resize just the follow-up window, leaving the answer scroll alone."
  (when (and (window-live-p mr-x/quick-ask--prompt-window)
             (window-live-p mr-x/quick-ask--body))
    (let* ((window mr-x/quick-ask--prompt-window)
           (range (window-parameter window 'mr-x/quick-ask-range))
           (old (window-body-height window t))
           (room (+ old (window-body-height mr-x/quick-ask--body t)))
           (height (cdr (window-text-pixel-size window (car range) (cdr range) nil nil nil t)))
           (delta (- (min height (/ room 2)) old))
           (window-resize-pixelwise t)
           (window-min-height 1))
      (unless (zerop delta)
        (window-resize window delta nil nil t)
        (setq mr-x/quick-ask--scroll-limit
              (mr-x/quick-ask--measure-scroll-limit
               mr-x/quick-ask--body nil
               (cdr (window-parameter mr-x/quick-ask--body 'mr-x/quick-ask-range)))))
      t)))

(defun mr-x/quick-ask--pin (window)
  "Keep the context, follow-up and keycaps visible in WINDOW.
Leave room for at least one answer row.  A multiline draft can scroll
within its own view when it outgrows the available space."
  (when (and (window-live-p window) (eq (window-buffer window) (current-buffer))
             (not mr-x/quick-ask--body))
    (let* ((height (window-body-height window t))
           (line (frame-char-height (window-frame window)))
           (start (text-property-not-all (point-min) (point-max) 'diff-haven-ask-context t))
           (keys (text-property-any (point-min) (point-max) 'diff-haven-ask-footer t))
           (follow (and (eq mr-x/quick-ask--phase 'response) mr-x/quick-ask--input-start)))
      (when (and start (> start (point-min)) keys)
        (add-hook 'window-scroll-functions #'mr-x/quick-ask--clamp-scroll nil t)
        (add-hook 'pre-redisplay-functions #'mr-x/quick-ask--clamp-scroll nil t)
        (add-hook 'pre-command-hook #'mr-x/quick-ask--select-for-command nil t)
        (add-hook 'post-command-hook #'mr-x/quick-ask--follow-point nil t)
        (add-hook 'kill-buffer-hook #'mr-x/quick-ask--unpin nil t)
        (add-hook 'change-major-mode-hook #'mr-x/quick-ask--unpin nil t)
        (setq-local cursor-in-non-selected-windows nil)
        ;; Pixel measurements include any partly scrolled first line.
        (set-window-vscroll window 0 t)
        (if (<= (cdr (window-text-pixel-size window)) height)
            (setq mr-x/quick-ask--scroll-limit (cons (point-min) 0))
          ;; Both strips start with the divider and spacer before their text.
          (let* ((strip (lambda (pos) (save-excursion (goto-char pos) (forward-line -2) (point))))
                 (footer (funcall strip keys))
                 (end (if follow (funcall strip follow) footer))
                 (pixels (lambda (a b) (max line (cdr (window-text-pixel-size window a b nil nil nil t)))))
                 (top (funcall pixels (point-min) start))
                 (bottom (funcall pixels footer (point-max)))
                 ;; In a shallow dock, give the spacer rows up before
                 ;; sacrificing any of the three text rows.
                 (compact (< (- height top bottom) (* line (if follow 3 1))))
                 (key-start (if compact keys footer))
                 (key-height (if compact
                                 (funcall pixels keys (save-excursion (goto-char keys)
                                                                      (line-beginning-position 2)))
                               bottom))
                 (header-height (if compact
                                    (min top (max line (- height key-height (* line (if follow 2 1)))))
                                  top))
                 (room (- height header-height key-height))
                 (body-end (if (and compact follow)
                               (save-excursion (goto-char end) (forward-line -1) (point))
                             end))
                 (field-start (if (and compact follow) follow end))
                 (field-end (if (and compact follow) mr-x/quick-ask--input-end footer))
                 (field (if follow (min (funcall pixels field-start field-end)
                                        (max line (/ room 2))) 0))
                 (pos (window-point window))
                 (window-resize-pixelwise t)
                 (window-combination-limit t)
                 (window-min-height 1))
            (setq mr-x/quick-ask--scroll-limit nil)
            (when (>= (- room field) line)
              (setq mr-x/quick-ask--body window)
              (condition-case err
                  (progn
                    (mr-x/quick-ask--split-row 'above header-height (point-min))
                    (mr-x/quick-ask--split-row 'below key-height key-start)
                    (when follow
                      (setq mr-x/quick-ask--prompt-window
                            (mr-x/quick-ask--split-row 'below field field-start))
                      (set-window-point mr-x/quick-ask--prompt-window
                                        (max follow (min pos (1- mr-x/quick-ask--input-end))))
                      (set-window-parameter mr-x/quick-ask--prompt-window 'mr-x/quick-ask-range
                                            (cons field-start (copy-marker field-end t))))
                    (set-window-parameter window 'mr-x/quick-ask-range (cons start body-end))
                    (setq mr-x/quick-ask--scroll-limit
                          (mr-x/quick-ask--measure-scroll-limit window nil body-end))
                    (if (and follow (>= pos end))
                        ;; The prompt owns point.  Leaving the answer cursor
                        ;; on the trailing spacer makes redisplay scroll to
                        ;; reveal it, fighting the clamp on every redraw.
                        (let ((limit mr-x/quick-ask--scroll-limit)
                              (last (save-excursion
                                      (goto-char body-end)
                                      (skip-chars-backward " \t\n" start)
                                      (1- (point)))))
                          (set-window-point window (max start last))
                          ;; Set both parts of the last page before redisplay.
                          (set-window-start window (max start (car limit)) t)
                          (set-window-vscroll window (cdr limit) t))
                      (set-window-point window (max start (min pos (1- body-end))))
                      (mr-x/quick-ask--clamp-scroll window))
                    (when (and follow (>= pos end))
                      (if (eq window (selected-window))
                          (select-window mr-x/quick-ask--prompt-window 'norecord)
                        (when (eq window (frame-selected-window (window-frame window)))
                          (set-frame-selected-window (window-frame window) mr-x/quick-ask--prompt-window)))))
                (error (mr-x/quick-ask--unpin)
                       (message "Quick Ask could not pin rows: %s" (error-message-string err)))))))))))

(provide 'quick-ask-scroll)
;;; quick-ask-scroll.el ends here
