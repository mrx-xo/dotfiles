;;; mr-x-code-colors.el --- One set of code colors for every view -*- lexical-binding: t; -*-
;;; Commentary:
;; The one place for what code colors mean.  Three rules:
;;
;;   blue    a name being created        const TOTAL = ...
;;   cream   a name being used           USER.items
;;   orange  something after a dot       user.ITEMS
;;
;; `mr-x-code-colors-palette' holds the colors, `mr-x-code-colors-languages'
;; the languages whose mode needs help following the rules.
;;
;; The language rules are applied inside `treesit-major-mode-setup', which
;; every tree-sitter mode calls itself.  Mode hooks are not used: the review
;; viewer and chat code blocks skip them.
;;; Code:
(require 'seq)
(require 'treesit)

(defface mr-x-config-key-face '((t nil))
  "Keys in JSON, YAML and TOML, and names in CSS queries."
  :group 'font-lock-faces)

(defface jsx-tag-delimiter-face '((t nil))
  "JSX tag delimiters like < > /> </"
  :group 'font-lock-faces)

(defconst mr-x-code-colors-palette
  '(;; The three rules
    (font-lock-variable-name-face . "#83a598") ; created: blue
    (font-lock-variable-use-face  . "#ebdbb2") ; used: cream
    (font-lock-property-use-face  . "#e78a4e") ; after a dot: orange
    ;; Keys create a name, so they are blue too
    (font-lock-property-name-face . "#83a598")
    (mr-x-config-key-face         . "#83a598")
    ;; Functions and methods: green
    (font-lock-function-name-face . "#8ec07c")
    (font-lock-function-call-face . "#8ec07c")
    ;; Symbols and punctuation
    (font-lock-operator-face      . "#8ec07c")
    (font-lock-bracket-face       . "#d5c4a1")
    (font-lock-punctuation-face   . "#a89984")
    (font-lock-delimiter-face     . "#a89984")
    ;; JSX
    (typescript-ts-jsx-tag-face       . "#8ec07c")
    (typescript-ts-jsx-attribute-face . "#fabd2f")
    (jsx-tag-delimiter-face           . "#83a598"))
  "Alist of (FACE . COLOR).  Colors not listed come from the theme.")

(defconst mr-x-code-colors--typescript
  '((property nil ((member_expression
                    property: (property_identifier) @font-lock-property-use-face)))
    (variable-reference nil ((identifier) @font-lock-variable-use-face))))

(defconst mr-x-code-colors-languages
  `((typescript-ts-mode
     :language typescript :enable (function bracket delimiter operator)
     :rules ,mr-x-code-colors--typescript)
    (tsx-ts-mode
     :language tsx :enable (function bracket delimiter operator)
     :rules (,@mr-x-code-colors--typescript
             (jsx-delimiter t ((jsx_opening_element "<" @jsx-tag-delimiter-face)
                               (jsx_opening_element ">" @jsx-tag-delimiter-face)
                               (jsx_closing_element "</" @jsx-tag-delimiter-face)
                               (jsx_closing_element ">" @jsx-tag-delimiter-face)
                               (jsx_self_closing_element "<" @jsx-tag-delimiter-face)
                               (jsx_self_closing_element "/>" @jsx-tag-delimiter-face)))))
    ;; kotlin-ts-mode colors every plain name as created, so its two rules go.
    (kotlin-ts-mode
     :language kotlin :drop (variable property)
     :rules ((property nil ((navigation_suffix (simple_identifier) @font-lock-property-use-face)))
             (variable nil ((import_header (identifier (simple_identifier) @font-lock-constant-face
                                                       (:match "^[A-Z_][A-Z_0-9]*$" @font-lock-constant-face)))
                            (import_header (identifier (simple_identifier) @font-lock-type-face
                                                       (:match "^[A-Z]" @font-lock-type-face)))
                            (simple_identifier) @font-lock-variable-use-face
                            (interpolated_identifier) @font-lock-variable-use-face))))
    (json-ts-mode
     :language json :rules ((pair t ((pair key: (_) @mr-x-config-key-face)))))
    (toml-ts-mode
     :language toml :rules ((pair t ((bare_key) @mr-x-config-key-face
                                     (quoted_key) @mr-x-config-key-face))))
    (yaml-ts-mode
     :language yaml
     :rules ((property t ((block_mapping_pair key: (_) @mr-x-config-key-face)
                          (flow_mapping (_ key: (_) @mr-x-config-key-face))
                          (flow_sequence (_ key: (_) @mr-x-config-key-face))))))
    (css-ts-mode
     :language css :rules ((query t ((keyword_query) @mr-x-config-key-face
                                     (feature_name) @mr-x-config-key-face
                                     (keyframes_name) @mr-x-config-key-face)))))
  "Languages whose mode does not follow the rules by itself.
Each entry is (MODE :language LANG :rules RULES), RULES being a list of
\(FEATURE OVERRIDE QUERY).  :drop names the mode's own features to remove
and :enable ones to turn on.")

(defun mr-x-code-colors--apply-language (&rest _)
  "Add this mode's entry in `mr-x-code-colors-languages' to the buffer."
  (when-let* ((entry (cdr (assq major-mode mr-x-code-colors-languages)))
              (settings treesit-font-lock-settings))
    (let* ((rules (plist-get entry :rules))
           (features (append (plist-get entry :enable) (mapcar #'car rules)))
           (drop (plist-get entry :drop)))
      (setq-local treesit-font-lock-settings
                  (append (seq-remove (lambda (setting) (memq (nth 2 setting) drop)) settings)
                          (mapcan (lambda (rule)
                                    (treesit-font-lock-rules
                                     :language (plist-get entry :language)
                                     :feature (nth 0 rule) :override (nth 1 rule) (nth 2 rule)))
                                  rules)))
      (setq-local treesit-font-lock-feature-list
                  (append treesit-font-lock-feature-list nil))
      (dolist (feature features)
        (unless (seq-some (lambda (level) (memq feature level)) treesit-font-lock-feature-list)
          (setq treesit-font-lock-feature-list
                (append (butlast treesit-font-lock-feature-list)
                        (list (append (car (last treesit-font-lock-feature-list))
                                      (list feature))))))))))

(defun mr-x-code-colors--quiet-language-servers ()
  "Leave variables, parameters and properties to tree-sitter.
Servers do not say created from used.  Their modifiers paint a second
layer on top; only the strike-through for deprecated code stays."
  (setq-default lsp-semantic-token-faces
                (mapcar (lambda (entry)
                          (if (member (car entry) '("variable" "parameter" "property"))
                              (list (car entry))
                            entry))
                        (default-value 'lsp-semantic-token-faces))
                lsp-semantic-token-modifier-faces
                (mapcar (lambda (entry)
                          (if (equal (car entry) "deprecated") entry (list (car entry))))
                        (default-value 'lsp-semantic-token-modifier-faces))))

(defun mr-x-code-colors-enable ()
  "Use these code colors everywhere."
  (apply #'custom-set-faces
         (mapcar (lambda (pair) `(,(car pair) ((t (:foreground ,(cdr pair))))))
                 mr-x-code-colors-palette))
  ;; Full detail: property reads and method calls, not just assignments.
  (setq-default treesit-font-lock-level 4)
  ;; Emacs 31: color Elisp function calls and other symbols by meaning.
  (setq-default elisp-fontify-semantically t)
  (advice-add 'treesit-major-mode-setup :before #'mr-x-code-colors--apply-language)
  (with-eval-after-load 'lsp-semantic-tokens
    (mr-x-code-colors--quiet-language-servers)))

(provide 'mr-x-code-colors)
;;; mr-x-code-colors.el ends here
