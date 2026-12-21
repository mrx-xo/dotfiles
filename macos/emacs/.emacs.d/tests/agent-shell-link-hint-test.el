;;; agent-shell-link-hint-test.el --- Link discovery regression tests -*- lexical-binding: t; -*-

(require 'ert)
(require 'link-hint)
(require 'agent-shell-link-hint nil t)
(require 'agent-shell-markdown)

(ert-deftest agent-shell-link-hint-discovers-rendered-labels ()
  ;; Visible labels have no Markdown syntax or literal destination path.
  (with-temp-buffer
    (setq major-mode 'agent-shell-mode)
    (insert "See ")
    (insert (propertize "source.el" 'agent-shell-markdown-url "/tmp/source.el"))
    (insert " and ")
    (insert (propertize "website" 'agent-shell-markdown-url "https://example.org"))
    (insert ".")
    (let (links)
      (dolist (type link-hint-types)
        (when (and (eq type 'link-hint-agent-shell)
                   (link-hint--type-valid-p type))
          (setq links (reverse (link-hint--collect (point-min) (point-max) type)))))
      (should (equal (mapcar (lambda (link) (plist-get link :pos)) links)
                     '(5 19)))
      (should (equal (mapcar (lambda (link) (plist-get link :args)) links)
                     '("/tmp/source.el" "https://example.org"))))))

(ert-deftest agent-shell-link-hint-respects-region-boundaries ()
  (with-temp-buffer
    (setq major-mode 'agent-shell-mode)
    (insert (propertize "first" 'agent-shell-markdown-url "/tmp/first"))
    (insert " ")
    (insert (propertize "second" 'agent-shell-markdown-url "/tmp/second"))
    (should (memq 'link-hint-agent-shell link-hint-types))
    (should (equal (mapcar (lambda (link) (plist-get link :args))
                          (link-hint--collect 3 7 'link-hint-agent-shell))
                   '("/tmp/first")))))

(ert-deftest agent-shell-mermaid-link-hint-discovers-diagram-labels ()
  "Mermaid labels, but not ordinary code labels, must be SPC f targets."
  (with-temp-buffer
    (setq major-mode 'agent-shell-mode)
    (insert "Diagram: ")
    (insert (propertize "mermaid"
                        'mr-x/agent-shell-mermaid-source
                        "flowchart LR\n  A --> B"))
    (insert "\nCode: python")
    (should (memq 'link-hint-agent-shell-mermaid link-hint-types))
    (let ((links (reverse
                  (link-hint--collect
                   (point-min) (point-max) 'link-hint-agent-shell-mermaid))))
      (should (equal (mapcar (lambda (link) (plist-get link :pos)) links)
                     '(10)))
      (should (equal (mapcar (lambda (link) (plist-get link :args)) links)
                     '("flowchart LR\n  A --> B"))))))

(ert-deftest agent-shell-mermaid-link-hint-discovers-existing-rendered-blocks ()
  "Mermaid blocks rendered before label tagging must remain SPC f targets."
  (with-temp-buffer
    (setq major-mode 'agent-shell-mode)
    (insert "Before\n")
    (insert (propertize "mermaid"
                        'keymap (make-sparse-keymap)
                        'agent-shell-markdown-source ""))
    (insert "\n")
    (insert (propertize "flowchart TD\n  Old --> Open"
                        'agent-shell-markdown-source-block-body t
                        'agent-shell-markdown-source
                        "```mermaid\nflowchart TD\n  Old --> Open\n```"))
    (let ((links (reverse
                  (link-hint--collect
                   (point-min) (point-max) 'link-hint-agent-shell-mermaid))))
      (should (equal (mapcar (lambda (link) (plist-get link :pos)) links)
                     '(8)))
      (should (equal (mapcar (lambda (link) (plist-get link :args)) links)
                     '("flowchart TD\n  Old --> Open"))))))

;; Closest: agent-shell-link-hint-discovers-rendered-labels verifies hint
;; collection; this covers the real renderer and destination-dependent faces.
(ert-deftest agent-shell-link-hint-colors-special-destinations ()
  (require 'pr-workflow)
  (let ((forgejo-hosts '(("https://forge.example/")))
        (page (make-temp-file "special-link-" nil ".html")))
    (unwind-protect
        (cl-letf (((symbol-function 'call-process)
                   (lambda (_program _in _out _display &rest args)
                     (if (equal (car (last args))
                                "http://localhost:8795/#show=one") 0 3))))
          (dolist (case `(("https://github.com/team/project/pull/11" t)
                          ("https://forge.example/team/project/pulls/7/files" t)
                          ("http://localhost:8795/#show=one" t)
                          (,page t)
                          (,(concat page ":12") nil)
                          ("https://github.com/team/project/issues/11" nil)
                          ("https://unconfigured.example/team/project/pulls/7" nil)
                          ("http://localhost:5173/" nil)
                          ("https://example.org" nil)))
            (dolist (template (if (string-prefix-p "http" (car case))
                                 '("[destination](%s)" "%s")
                               '("[destination](%s)")))
              (with-temp-buffer
                (insert (agent-shell-markdown-convert (format template (car case))))
                (goto-char (point-min))
                (should (equal (buffer-string)
                               (if (equal template "%s") (car case) "destination")))
                (should (eq (not (null (memq 'mr-x/agent-shell-special-link
                                            (ensure-list (get-text-property 1 'face)))))
                            (cadr case)))
                (should (equal (mr-x/agent-shell-link-hint-at-point) (car case)))
                (should (keymapp (get-text-property 1 'keymap)))))))
      (delete-file page))))

;; Closest: colors-special-destinations renders complete labels; repeated
;; streaming passes and refreshing existing read-only chats are separate risks.
(ert-deftest agent-shell-link-hint-colors-preserve-streaming-and-existing-text ()
  (with-temp-buffer
    (insert (agent-shell-markdown-convert
             "**[review](https://github.com/team/project/pull/11)**"))
    (let ((text (buffer-string))
          (keymap (get-text-property 1 'keymap)))
      (dotimes (_ 3)
        (mr-x/agent-shell-link-color
         :start 1 :end (point-max) :url "https://github.com/team/project/pull/11"))
      (should (= 1 (cl-count 'mr-x/agent-shell-special-link
                            (get-text-property 1 'face))))
      (should (memq 'agent-shell-markdown-bold (get-text-property 1 'face)))
      (mr-x/agent-shell-link-color :start 1 :end (point-max) :url "https://example.org")
      (should-not (memq 'mr-x/agent-shell-special-link (get-text-property 1 'face)))
      (set-buffer-modified-p nil)
      (setq buffer-read-only t)
      (cl-letf (((symbol-function 'buffer-list) (lambda () (list (current-buffer)))))
        (mr-x/agent-shell-refresh-link-colors))
      (should (memq 'mr-x/agent-shell-special-link (get-text-property 1 'face)))
      (should (equal (buffer-string) text))
      (should (eq (get-text-property 1 'keymap) keymap))
      (should-not (buffer-modified-p)))))

;; Closest: stage-links-classifies-local-and-tailnet-without-browsing expects
;; inspection errors to stop navigation; cosmetic rendering must survive them.
(ert-deftest agent-shell-link-hint-color-inspection-errors-keep-readable-links ()
  (cl-letf (((symbol-function 'mr-x/stage-link-p)
             (lambda (_) (user-error "Inspection unavailable"))))
    (string-match "keep" "keep match data")
    (let ((matches (match-data)))
      (should-not (mr-x/agent-shell-special-link-p "http://localhost:8795/"))
      (should (equal matches (match-data))))
    (with-temp-buffer
      (insert (agent-shell-markdown-convert "[Stage](http://localhost:8795/)"))
      (should (equal (buffer-string) "Stage"))
      (should (memq 'agent-shell-markdown-link (ensure-list (get-text-property 1 'face))))
      (should-not (memq 'mr-x/agent-shell-special-link (ensure-list (get-text-property 1 'face)))))))

;;; agent-shell-link-hint-test.el ends here
