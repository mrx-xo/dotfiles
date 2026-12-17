;;; mr-x-image-lightbox-test.el --- Lightbox window behaviour -*- lexical-binding: t; -*-

;;; Commentary:

;; No existing test covers opening an image from an agent-shell buffer.
;; The nearest, in quick-ask-review-test.el, covers Quick Ask's own
;; `agent-shell-markdown-open-file-function', which decides where a text
;; file opens; the lightbox's layout save and restore is a separate
;; behaviour with its own failure modes (a leftover buffer, a lost
;; layout), so it gets its own file.
;;
;; The tests stand a text file in for the image so they also run in
;; batch, where no image can be displayed.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'mr-x-image-lightbox)

(defmacro mr-x-image-lightbox-test--with-layout (file-var &rest body)
  "Run BODY with FILE-VAR bound to a temp file and two windows showing."
  (declare (indent 1))
  `(let ((,file-var (make-temp-file "lightbox-test" nil ".txt" "picture"))
         (left (generate-new-buffer " *lightbox-left*"))
         (right (generate-new-buffer " *lightbox-right*")))
     (unwind-protect
         (save-window-excursion
           (delete-other-windows)
           (switch-to-buffer left)
           (set-window-buffer (split-window-right) right)
           ,@body)
       (when-let* ((visiting (find-buffer-visiting ,file-var)))
         (kill-buffer visiting))
       (kill-buffer left)
       (kill-buffer right)
       (delete-file ,file-var))))

(ert-deftest mr-x-image-lightbox-open-fills-the-frame ()
  (mr-x-image-lightbox-test--with-layout file
    (let ((window (mr-x/image-lightbox-open file)))
      (should (windowp window))
      (should (eq window (selected-window)))
      (should (one-window-p))
      (should (equal (file-truename (buffer-file-name (window-buffer window)))
                     (file-truename file)))
      (should (buffer-local-value 'mr-x-image-lightbox-mode
                                  (window-buffer window))))))

(ert-deftest mr-x-image-lightbox-close-restores-layout-and-kills-buffer ()
  (mr-x-image-lightbox-test--with-layout file
    (let* ((before (mapcar #'window-buffer (window-list)))
           (window (mr-x/image-lightbox-open file))
           (image-buffer (window-buffer window)))
      (with-current-buffer image-buffer
        (mr-x/image-lightbox-close))
      (should-not (buffer-live-p image-buffer))
      (should (equal (mapcar #'window-buffer (window-list)) before)))))

(ert-deftest mr-x-image-lightbox-close-keeps-a-buffer-that-was-already-open ()
  (mr-x-image-lightbox-test--with-layout file
    (let ((already (find-file-noselect file)))
      (mr-x/image-lightbox-open file)
      (with-current-buffer already
        (mr-x/image-lightbox-close))
      (should (buffer-live-p already))
      (should-not (buffer-local-value 'mr-x-image-lightbox-mode already))
      (should (= (length (window-list)) 2)))))

(ert-deftest mr-x-image-lightbox-reopen-keeps-the-first-layout ()
  (mr-x-image-lightbox-test--with-layout file
    (let ((before (mapcar #'window-buffer (window-list))))
      (mr-x/image-lightbox-open file)
      (let ((window (mr-x/image-lightbox-open file)))
        (with-current-buffer (window-buffer window)
          (mr-x/image-lightbox-close)))
      (should (equal (mapcar #'window-buffer (window-list)) before)))))

(ert-deftest mr-x-image-lightbox-escape-closes-only-a-lightbox ()
  (mr-x-image-lightbox-test--with-layout file
    (should-not (mr-x/image-lightbox-escape))
    (let ((window (mr-x/image-lightbox-open file)))
      (with-current-buffer (window-buffer window)
        (should (mr-x/image-lightbox-escape))))
    (should (= (length (window-list)) 2))))

(ert-deftest mr-x-image-lightbox-open-file-routes-by-type ()
  (mr-x-image-lightbox-test--with-layout file
    (let* ((fallback-called nil)
           (mr-x-image-lightbox-fallback-function
            (lambda (path)
              (setq fallback-called path)
              (selected-window))))
      (cl-letf (((symbol-function 'mr-x/image-lightbox-p) #'ignore))
        (should (windowp (mr-x/image-lightbox-open-file file)))
        (should (equal fallback-called file))
        (should (= (length (window-list)) 2)))
      (setq fallback-called nil)
      (cl-letf (((symbol-function 'mr-x/image-lightbox-p) (lambda (_path) t)))
        (let ((window (mr-x/image-lightbox-open-file file)))
          (should (windowp window))
          (should-not fallback-called)
          (should (one-window-p))
          (with-current-buffer (window-buffer window)
            (mr-x/image-lightbox-close)))))))

;; Closest existing: open-fills-the-frame tests the expanded view.  Inline
;; sizing has a separate failure mode: a tall preview consumes the chat.
(ert-deftest mr-x-image-lightbox-compact-previews ()
  "Cap default previews without changing source, explicit sizes or undo."
  (with-temp-buffer
    (let ((mr-x-image-lightbox-preview-height 160)
          (original '(image :type png :file "/tmp/portrait.png" :max-width 500)))
      (insert (propertize "portrait" 'display original
                          'agent-shell-markdown-image-width-ratio 'default
                          'agent-shell-markdown-source "![portrait](portrait.png)"))
      ;; Formatting can split the path into three runs.  Emacs draws
      ;; one preview only if they share the same display object.
      (put-text-property 3 6 'face 'bold)
      (insert (propertize "explicit" 'display original
                          'agent-shell-markdown-image-width-ratio 0.8))
      (insert (propertize "small" 'display
                          '(image :type png :max-height 40)
                          'agent-shell-markdown-image-width-ratio 'default))
      (insert (propertize "tall" 'display
                          '(image :type png :max-height 500)
                          'agent-shell-markdown-image-width-ratio 'default))
      (setq buffer-read-only t buffer-undo-list nil)
      (set-buffer-modified-p nil)
      (goto-char 3)
      (mr-x/image-lightbox-compact-previews)
      (should (= (image-property (get-text-property 1 'display) :max-height) 160))
      (should (= (next-single-property-change 1 'display) 9))
      (should (eq (get-text-property 3 'face) 'bold))
      (should (equal (get-text-property 1 'agent-shell-markdown-source)
                     "![portrait](portrait.png)"))
      (should (eq (get-text-property 9 'display) original))
      (should (= (image-property (get-text-property 17 'display) :max-height) 40))
      (should (= (image-property (get-text-property 22 'display) :max-height) 500))
      (should-not (image-property original :max-height))
      (should-not (buffer-modified-p))
      (should-not buffer-undo-list)
      (should (= (point) 3))
      (let ((capped (get-text-property 1 'display)))
        (mr-x/image-lightbox-compact-previews)
        (should (eq capped (get-text-property 1 'display)))))))

(provide 'mr-x-image-lightbox-test)

;;; mr-x-image-lightbox-test.el ends here
