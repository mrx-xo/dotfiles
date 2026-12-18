;;; syzygy-bridge.el --- shared encoding for acp-mobile elisp bridges -*- lexical-binding: t; -*-

;;; Commentary:
;;
;; acp-mobile's callElisp helper evals one named function per endpoint over
;; emacsclient and reads the printed result.  Anything non-ASCII in a
;; printed string comes back octal-escaped (\342\200\231 for a curly
;; quote), so every bridge returning structured data hands back base64 of
;; UTF-8 JSON instead, and every bridge taking free text receives base64.
;; These two helpers are that convention; each feature file (presets,
;; models, projects) builds on them so the encoding never drifts.

;;; Code:

(require 'json)
(require 'map)
(require 'seq)
(require 'subr-x)

(defvar agent-shell--state)

(defun syzygy-bridge-session-name (buffer)
  "Return BUFFER's socket identity, falling back to its current name.
Phone session lists use ACP_MULTIPLEX_NAME, captured before labels rename
the buffer. Keep that identity in replies and notification targets too."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (or (when-let* ((entry (seq-find
                             (lambda (value)
                               (string-prefix-p "ACP_MULTIPLEX_NAME=" value))
                             (and (boundp 'agent-shell--state)
                                  (map-nested-elt agent-shell--state
                                                  '(:client :environment-variables))))))
            (let ((name (substring entry (length "ACP_MULTIPLEX_NAME="))))
              (unless (string-empty-p name) name)))
          (buffer-name buffer)))))

(defun syzygy-bridge-encode-json (value)
  "Serialize VALUE as UTF-8 JSON wrapped in base64 without line breaks.
VALUE follows `json-serialize' conventions: alists for objects, vectors
for arrays, t and :false for booleans."
  (base64-encode-string
   (encode-coding-string (json-serialize value) 'utf-8)
   t))

(defun syzygy-bridge-decode-base64 (encoded)
  "Return ENCODED base64 as a UTF-8 string, or nil when ENCODED is nil or empty."
  (and encoded
       (not (string-empty-p encoded))
       (decode-coding-string (base64-decode-string encoded) 'utf-8)))

(defun syzygy-bridge-session-buffer (name)
  "Resolve NAME to one buffer, including a renamed multiplex owner.
The socket advertises ACP_MULTIPLEX_NAME captured at client startup, not
necessarily the current buffer name. Match that exact client identity;
never infer ownership from a title or project. Refuse ambiguous matches,
including a different buffer that has reused the old name."
  (when (and (stringp name) (not (string-empty-p name)))
    (let ((direct (get-buffer name)) matches
          (identity (concat "ACP_MULTIPLEX_NAME=" name)))
      (dolist (buffer (buffer-list))
        (with-current-buffer buffer
          (when (or (eq buffer direct)
                    (and (derived-mode-p 'agent-shell-mode)
                         (boundp 'agent-shell--state)
                         (member identity
                                 (map-nested-elt agent-shell--state
                                                 '(:client :environment-variables)))))
            (push buffer matches))))
      (and (= (length matches) 1) (car matches)))))

(provide 'syzygy-bridge)
;;; syzygy-bridge.el ends here
