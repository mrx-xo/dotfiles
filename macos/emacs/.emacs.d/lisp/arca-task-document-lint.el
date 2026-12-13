;;; arca-task-document-lint.el --- Validate editable task source -*- lexical-binding: t; -*-
;;; Commentary:
;; Local, non-evaluating checks for the document writer's temporary Org buffer.
;; Org's parser deliberately accepts impossible dates and incomplete planning.
;; Validate those explicitly; use only local structural org-lint checks, never
;; the full lint suite (which can resolve links or inspect external files).
;;; Code:
(require 'org-element)
(require 'org-lint)
(require 'calendar)

(defun arca-task-document-lint--error (position message)
  (signal 'arca-task-document-error
          (list 422 "invalid_source"
                (format "Line %d: %s" (line-number-at-pos position) message))))

(defun arca-task-document-lint--literal-p (position)
  (save-excursion
    (goto-char position)
    (let ((context (org-element-context)))
      (or (org-element-lineage
           context
           '(src-block example-block export-block comment-block comment fixed-width
             verse-block code verbatim inline-src-block link keyword node-property
             latex-environment latex-fragment diary-sexp) t)
          (and (eq (org-element-type context) 'timestamp)
               (eq (org-element-property :type context) 'diary))))))

(defun arca-task-document-lint--time (token position)
  (unless (string-match "\\`\\([0-9]\\{1,2\\}\\):\\([0-9]\\{2\\}\\)\\'" token)
    (arca-task-document-lint--error position "Use a time such as 09:30."))
  (let ((hour (string-to-number (match-string 1 token)))
        (minute (string-to-number (match-string 2 token))))
    (unless (and (< hour 24) (< minute 60))
      (arca-task-document-lint--error position "Time must be between 00:00 and 23:59."))
    (+ (* hour 60) minute)))

(defun arca-task-document-lint--stamp (limit)
  "Validate one bracketed timestamp at point, move past it, return time bounds."
  (let* ((position (point)) (open (char-after))
         (close (if (eq open ?<) ">" "]")))
    (unless (memq open '(?< ?\[))
      (arca-task-document-lint--error position "Use an Org timestamp such as <2026-12-12 Sat>."))
    (unless (search-forward close limit t)
      (arca-task-document-lint--error position "Close the timestamp with its matching bracket."))
    (let* ((text (buffer-substring-no-properties (1+ position) (1- (point))))
           (tokens (split-string text "[ \t]+" t)) (date (pop tokens))
           start end repeater warning)
      (unless (and date (string-match "\\`\\([0-9]\\{4\\}\\)-\\([0-9]\\{2\\}\\)-\\([0-9]\\{2\\}\\)\\'" date))
        (arca-task-document-lint--error position "Use a date in YYYY-MM-DD format."))
      (let ((year (string-to-number (match-string 1 date)))
            (month (string-to-number (match-string 2 date)))
            (day (string-to-number (match-string 3 date))))
        (unless (and (> year 0) (<= 1 month 12)
                     (<= 1 day (calendar-last-day-of-month month year)))
          (arca-task-document-lint--error position "This date does not exist in the calendar."))
        (setq start (* 1440 (calendar-absolute-from-gregorian (list month day year))) end start))
      ;; Org accepts localized weekday labels; preserve them without rewriting.
      (when (and tokens (string-match-p "\\`[[:alpha:]][[:alpha:].]*\\'" (car tokens))) (pop tokens))
      (when (and tokens (string-match-p ":" (car tokens)))
        (let* ((parts (split-string (pop tokens) "-"))
               (from (arca-task-document-lint--time (car parts) position))
               (to (if (cdr parts) (arca-task-document-lint--time (cadr parts) position) from)))
          (unless (and (<= (length parts) 2) (<= from to))
            (arca-task-document-lint--error position "The end time must follow the start time; use two dates for an overnight range."))
          (setq start (+ start from) end (+ end to))))
      (dolist (token tokens)
        (cond
         ((string-match "\\`\\(?:\\+\\+?\\|\\.\\+\\)\\([0-9]+\\)[hdwmy]\\(?:/\\([0-9]+\\)[hdwmy]\\)?\\'" token)
          (when (or repeater (= (string-to-number (match-string 1 token)) 0)
                    (and (match-string 2 token) (= (string-to-number (match-string 2 token)) 0)))
            (arca-task-document-lint--error position "Use one repeater with a positive interval, such as +1w."))
          (setq repeater t))
         ((string-match-p "\\`--?[0-9]+[hdwmy]\\'" token)
          (when warning (arca-task-document-lint--error position "Use only one warning interval, such as -2d."))
          (setq warning t))
         (t (arca-task-document-lint--error position "Unrecognized timestamp text; check the time, repeater or warning interval."))))
      (cons start end))))

(defun arca-task-document-lint--timestamp (limit &optional planning)
  "Validate a timestamp or range at point, up to LIMIT, for PLANNING key."
  (let* ((position (point)) (open (char-after)) bounds)
    (when (and planning (not (eq open (if (equal planning "CLOSED") ?\[ ?<))))
      (arca-task-document-lint--error position
                                      (if (equal planning "CLOSED")
                                          "CLOSED needs an inactive timestamp in square brackets."
                                        "SCHEDULED and DEADLINE need active timestamps in angle brackets.")))
    ;; Diary expressions are preserved and never evaluated by this validator.
    (if (looking-at-p "<%%(")
        (let ((stamp (org-element-timestamp-parser)))
          (unless (and stamp (eq (org-element-property :type stamp) 'diary))
            (arca-task-document-lint--error position "Malformed diary timestamp."))
          (goto-char (+ position (length (org-element-property :raw-value stamp)))))
      (setq bounds (arca-task-document-lint--stamp limit))
      (when (looking-at "--")
        (forward-char 2)
        (unless (eq (char-after) open)
          (arca-task-document-lint--error position "Use matching active or inactive timestamps for both ends of a range."))
        (let ((end (arca-task-document-lint--stamp limit)))
          (when (< (car end) (cdr bounds))
            (arca-task-document-lint--error position "The range end must follow its start.")))))))

(defun arca-task-document-lint--planning ()
  (goto-char (point-min))
  (let ((case-fold-search nil))
    ;; A colon, a timestamp opener or an unfinished keyword signals metadata.
    ;; Ordinary prose such as "DEADLINE for the proposal is Friday" does not.
    (while (re-search-forward "^[ \t]*\\(?:SCHEDULED\\|DEADLINE\\|CLOSED\\)\\(?::\\|[ \t]+[[<]\\|[ \t]*$\\)" nil t)
      (let ((position (line-beginning-position)) (limit (line-end-position)))
        (unless (arca-task-document-lint--literal-p position)
          (unless (save-excursion (forward-line -1) (looking-at org-outline-regexp-bol))
            (arca-task-document-lint--error position "Put planning on the line directly below its task heading."))
          (goto-char position)
          (let (seen)
            (while (< (point) limit)
              (skip-chars-forward " \t" limit)
              (unless (= (point) limit)
                (unless (looking-at "\\(SCHEDULED\\|DEADLINE\\|CLOSED\\):[ \t]*")
                  (arca-task-document-lint--error position "Use SCHEDULED:, DEADLINE: or CLOSED: followed by an Org timestamp."))
                (let ((key (match-string-no-properties 1)))
                  (goto-char (match-end 0))
                  (when (member key seen)
                    (arca-task-document-lint--error position "Each planning keyword may appear only once on the line."))
                  (push key seen)
                  (arca-task-document-lint--timestamp limit key))))))
        (goto-char limit)))))

(defun arca-task-document-validate-source (tree)
  "Reject malformed task metadata in the current temporary Org buffer.
TREE is its parsed syntax tree.  Report the first issue using the existing
invalid_source envelope with a line relative to the editable subtree."
  (save-excursion
    (arca-task-document-lint--planning)
    (goto-char (point-min))
    ;; Catch date-like text the permissive parser treated as plain prose too.
    (while (re-search-forward "[[<][0-9]\\{4\\}[-/]" nil t)
      (let ((position (match-beginning 0)))
        (unless (arca-task-document-lint--literal-p position)
          (goto-char position)
          (arca-task-document-lint--timestamp (line-end-position)))))
    (dolist (checker '(org-lint-invalid-block org-lint-incomplete-drawer))
      (goto-char (point-min))
      (dolist (report (funcall checker tree))
        (unless (arca-task-document-lint--literal-p (car report))
          (arca-task-document-lint--error
           (car report) (if (eq checker 'org-lint-invalid-block)
                           "Close each Org block with its matching #+end_ line."
                         "Close each drawer with :END: and keep drawers separate.")))))))

(provide 'arca-task-document-lint)
;;; arca-task-document-lint.el ends here
