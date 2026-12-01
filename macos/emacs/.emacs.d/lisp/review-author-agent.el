;;; review-author-agent.el --- Old name of diff-haven-author-agent -*- lexical-binding: t; -*-
;;; Commentary:
;; The review viewer was renamed diff-haven and moved to its own repository
;; in 2026-12.  A copy of agent-pr from before that (another worktree, an
;; agent in the middle of a task) still evaluates
;;
;;   (progn (require 'review-author-agent) (review-author-agent-record ...))
;;
;; This file keeps that working.  Remove it when the package is published.
;;; Code:
(require 'diff-haven-author-agent)

(define-obsolete-function-alias 'review-author-agent-record
  #'diff-haven-author-agent-record "2026-12")
(define-obsolete-function-alias 'review-author-agent-mark-start
  #'diff-haven-author-agent-mark-start "2026-12")

(provide 'review-author-agent)
;;; review-author-agent.el ends here
