;;; mr-x-web-mode-test.el --- Embedded JavaScript syntax -*- lexical-binding: t; -*-

;; No existing test covers web-mode's JavaScript regex syntax properties.
;; These exercise the actual scanner and rainbow faces, including incremental
;; rescanning; the config smoke suite only covers general configuration.
(require 'ert)
(require 'web-mode)
(require 'rainbow-delimiters)
(require 'mr-x-web-mode nil t)

(defmacro mr-x-web-mode-test--buffer (source &rest body)
  (declare (indent 1))
  `(with-temp-buffer
     (insert ,source)
     (let ((web-mode-hook nil) (prog-mode-hook nil)) (web-mode))
     (rainbow-delimiters-mode 1)
     (font-lock-ensure)
     ,@body))

(ert-deftest mr-x-web-mode-regexp-keeps-following-brackets-balanced ()
  (dolist (expression '("p.replace(/^\\/Users\\/[^/]+/, '~')"
                        "p.match(/[a/b(){}]+/gi)"
                        "p.match(/[\\]/]+/g)"
                        "p.match(/[/\\\\]+/g)"
                        "p.match(/a\\/b/g)"
                        "p.match(/[/'\"`]+/g)"
                        "/* } ] / */ p"
                        "p // } ] /"
                        "p / 2 / 3"
                        "'[/]'"
                        "`[/]`"))
    (ert-info ((format "Expression: %s" expression))
      (mr-x-web-mode-test--buffer
          (format "<script>\nfunction first(p) {\n  const x = %s;\n}\nfunction next(p) { return p; }\n</script>" expression)
        (goto-char (point-min))
        (search-forward "function next")
        (should (= 0 (car (syntax-ppss))))
        (search-forward "(")
        (should (memq 'rainbow-delimiters-depth-1-face
                      (get-text-property (1- (point)) 'face)))
        (search-forward "{")
        (should (memq 'rainbow-delimiters-depth-1-face
                      (get-text-property (1- (point)) 'face)))))))

(ert-deftest mr-x-web-mode-regexp-survives-rescan ()
  (mr-x-web-mode-test--buffer
      "<script>\nfunction first(p) { const x = /[^x]+/; }\nfunction next() {}\n</script>"
    (dotimes (_ 2)
      (goto-char (point-min))
      (search-forward "[^")
      (delete-char 1)
      (insert "/")
      (font-lock-ensure)
      (goto-char (point-min))
      (search-forward "function next")
      (should (= 0 (car (syntax-ppss))))
      (search-forward "(")
      (should (memq 'rainbow-delimiters-depth-1-face
                    (get-text-property (1- (point)) 'face))))))

(ert-deftest mr-x-web-mode-real-unmatched-bracket-still-warns ()
  (mr-x-web-mode-test--buffer
      "<script>\nconst r = /[^/]+/;\n}\n</script>"
    (goto-char (point-min))
    (search-forward "}")
    (should (memq 'rainbow-delimiters-unmatched-face
                  (get-text-property (1- (point)) 'face)))))

(provide 'mr-x-web-mode-test)
