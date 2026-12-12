;;; mr-x-web-mode.el --- Regex character classes in web-mode -*- lexical-binding: t; -*-

;; Scanner derived from web-mode 17.3.25.
;; Copyright 2011-2026 François-Xavier Bois
;; License: GNU General Public License >= 3
;; Upstream: https://github.com/fxbois/web-mode

;;; Commentary:
;; web-mode 17.3.25 closes JavaScript regex literals at slashes inside
;; character classes, e.g. /[^/]+/.  Its broken syntax properties then
;; give rainbow-delimiters a negative nesting depth throughout the file.
;;
;; Keep the upstream part scanner here with ONLY the regex-ending loop
;; replaced.  There is no extension point at that loop; a local override
;; avoids modifying Elpaca's managed sources or advising search primitives.
;; Non-JavaScript parts still use the installed scanner.  Recheck this copy
;; against upstream on web-mode upgrades and remove when upstream handles
;; character classes.  Tests: ../tests/mr-x-web-mode-test.el.
;;
;; Disable with (advice-remove 'web-mode-part-scan
;;                            #'mr-x-web-mode--scan).
;; Then run web-mode-buffer-scan and font-lock-flush in affected buffers.

;;; Code:
(require 'web-mode)

(defun mr-x-web-mode--regexp-end (limit)
  "Return end of a regex before LIMIT, starting just after its opening slash.
Respect escaped characters and character classes.  Do not move point."
  (save-excursion
    (let (in-class end)
      (while (and (< (point) limit) (not end))
        (let ((ch (char-after)))
          (forward-char)
          (cond
           ((eq ch ?\\)
            (when (< (point) limit) (forward-char)))
           ((eq ch ?\[) (setq in-class t))
           ((eq ch ?\]) (setq in-class nil))
           ((and (eq ch ?/) (not in-class)
                 (not (get-text-property (1- (point)) 'block-side)))
            (skip-chars-forward "dgimsuvy" limit)
            (setq end (point))))))
      end)))

(defun mr-x-web-mode--part-scan (reg-beg reg-end &optional content-type depth)
  (save-excursion
    (let (token-re ch-before ch-at ch-next token-type beg continue)
      ;;(message "%S %S" reg-beg reg-end)
      (cond
        (content-type
         )
        ((member web-mode-content-type web-mode-part-content-types)
         (setq content-type web-mode-content-type))
        (t
         (setq content-type (symbol-name (get-text-property reg-beg 'part-side))))
        ) ;cond

      (goto-char reg-beg)

      (cond
        ((member content-type '("javascript" "json"))
         (setq token-re "/\\|\"\\|'\\|`"))
        ((member content-type '("typescript"))
         (setq token-re "/\\|\"\\|'\\|`\\|//\\|/\\*"))
        ((member content-type '("jsx"))
         (setq token-re "/\\|\"\\|'\\|`\\|</?[[:alpha:]>]"))
        ((string= web-mode-content-type "css")
         (setq token-re "\"\\|'\\|/\\*\\|//"))
        ((string= content-type "css")
         (setq token-re "\"\\|'\\|/\\*"))
        (t
         (setq token-re "/\\*\\|\"\\|'"))
        )

      (while (and token-re (< (point) reg-end) (web-mode-dom-rsf token-re reg-end t))

        (setq beg (match-beginning 0)
              token-type nil
              continue t
              ch-at (char-after beg)
              ch-next (or (char-after (1+ beg)) ?\d)
              ch-before (or (char-before beg) ?\d))

        ;;(message "[%S>%S|%S] %S %c %c %c" reg-beg reg-end depth beg ch-before ch-at ch-next)

        (cond

          ((eq ?\' ch-at)
           (while (and continue (search-forward "'" reg-end t))
             (cond
               ((get-text-property (1- (point)) 'block-side)
                (setq continue t))
               (t
                (setq continue (web-mode-string-continue-p reg-beg)))
               )
             ) ;while
           (setq token-type 'string))

          ((eq ?\` ch-at)
           (while (and continue (search-forward "`" reg-end t))
             (cond
               ((get-text-property (1- (point)) 'block-side)
                (setq continue t))
               (t
                (setq continue (web-mode-string-continue-p reg-beg)))
               )
             ) ;while
           (setq token-type 'string))

          ((eq ?\" ch-at)
           (while (and continue (search-forward "\"" reg-end t))
             (cond
               ((get-text-property (1- (point)) 'block-side)
                (setq continue t))
               (t
                (setq continue (web-mode-string-continue-p reg-beg)))
               ) ;cond
             ) ;while
           (cond
             ((string= content-type "json")
              (if (looking-at-p "[ ]*:")
                  (cond
                    ((eq ?\@ (char-after (1+ beg)))
                     (setq token-type 'context))
                    (t
                     (setq token-type 'key))
                    )
                  (setq token-type 'string))
              ) ;json
             (t
              (setq token-type 'string))
             ) ;cond
           )

          ((and (eq ?\< ch-at)
                (not (or (and (>= ch-before 97) (<= ch-before 122)) ;; a-z
                         (and (>= ch-before 65) (<= ch-before 90))))) ;; A-Z
           ;;(message "before [%S>%S|%S] pt=%S" reg-beg reg-end depth (point))
           (search-backward "<")
           (if (web-mode-jsx-skip reg-end)
               (web-mode-jsx-scan-element beg (point) depth)
               (forward-char))
           ;;(message "after [%S>%S|%S] pt=%S" reg-beg reg-end depth (point))
           )

          ((and (eq ?\/ ch-at) (member content-type '("javascript" "jsx" "typescript")))
           (cond
             ((eq ?\\ ch-before)
              )
             ((eq ?\* ch-next)
              ;;(message "--> %S %S" (point) reg-end)
              (when (search-forward "*/" reg-end t)
                (setq token-type 'comment))
              )
             ((eq ?\/ ch-next)
              (setq token-type 'comment)
              (goto-char (if (< reg-end (line-end-position)) reg-end (line-end-position)))
              )
             ((and (looking-at-p ".*/")
                   (looking-back "\\(^\\|case\\|[[(,=:!&|?{};]\\)[ ]*/" (point-min)))
              (when-let* ((end (mr-x-web-mode--regexp-end
                              (min reg-end (line-end-position)))))
                (goto-char end)
                (setq token-type 'string))
              )
             ) ;cond
           )

          ((eq ?\/ ch-next)
           ;;(message "%S" (point))
           (cond
             ((and (string= content-type "css")
                   (eq ?/ ch-at)
                   (eq ?: ch-before))
              )
             (t
              (unless (eq ?\\ ch-before)
                (setq token-type 'comment)
                (goto-char (if (< reg-end (line-end-position)) reg-end (line-end-position)))
                )
              )
             )

           )

          ((eq ?\* ch-next)
           (cond
             ((search-forward "*/" reg-end t)
              (setq token-type 'comment))
             ((not (eobp))
              (forward-char))
             ) ;cond
           )

          ) ;cond

        (when (and beg (>= reg-end (point)) token-type)
          (put-text-property beg (point) 'part-token token-type)
          (cond
            ((eq token-type 'comment)
             (put-text-property beg (1+ beg) 'syntax-table (string-to-syntax "<"))
             (when (< (point) (point-max))
               (if (< (point) (line-end-position))
                   (put-text-property (1- (point)) (point) 'syntax-table (string-to-syntax ">")) ;#445
                   (put-text-property (point) (1+ (point)) 'syntax-table (string-to-syntax ">")) ;#377
                   )
               ) ;when
             ) ;comment
            ((eq token-type 'string)
             (put-text-property beg (1+ beg) 'syntax-table (string-to-syntax "|"))
             (when (< (point) (point-max))
               (if (< (point) (line-end-position))
                   (put-text-property (1- (point)) (point) 'syntax-table (string-to-syntax "|"))
                   (put-text-property (point) (1+ (point)) 'syntax-table (string-to-syntax "|"))
                   )
               ) ;when
             ) ;string
            ) ;cond
          ) ;when

        (when (> (point) reg-end)
          (message "reg-beg(%S) reg-end(%S) token-type(%S) point(%S)" reg-beg reg-end token-type (point)))

        ;;(message "#[%S>%S|%S] %S %c %c %c | (%S)" reg-beg reg-end depth beg ch-before ch-at ch-next (point))

        ) ;while

      )))

(defun mr-x-web-mode--scan (original beg end &optional content-type depth)
  "Scan JavaScript parts from BEG to END with correct regex boundaries.
Delegate other content types to ORIGINAL; preserve DEPTH for JSX."
  (let ((type (or content-type
                  (if (member web-mode-content-type web-mode-part-content-types)
                      web-mode-content-type
                    (symbol-name (get-text-property beg 'part-side))))))
    (if (member type '("javascript" "jsx" "typescript"))
        (mr-x-web-mode--part-scan beg end type depth)
      (funcall original beg end content-type depth))))

(advice-add 'web-mode-part-scan :around #'mr-x-web-mode--scan)

(provide 'mr-x-web-mode)
;;; mr-x-web-mode.el ends here
