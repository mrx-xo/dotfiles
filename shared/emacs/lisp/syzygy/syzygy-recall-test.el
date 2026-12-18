;;; syzygy-recall-test.el --- Tests for syzygy-recall -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'json)

(defvar agent-recall--index nil)

;; `syzygy-recall' only needs these agent-recall entry points.  Supplying the
;; feature keeps this unit test independent from the user's installed package.
(provide 'agent-recall)

(let ((dir (file-name-directory (or load-file-name buffer-file-name))))
  (load (expand-file-name "syzygy-bridge.el" dir) nil t)
  (load (expand-file-name "syzygy-recall.el" dir) nil t))

(defun syzygy-recall-test--decode (encoded)
  "Decode ENCODED JSON returned by `syzygy-recall-transcripts-json'."
  (json-parse-string
   (decode-coding-string (base64-decode-string encoded) 'utf-8)
   :object-type 'alist
   :array-type 'list))

(ert-deftest syzygy-recall-transcripts-json-includes-durable-label ()
  "A missing label field would make archived labels unsearchable on phone."
  (let ((agent-recall--index (make-hash-table :test #'equal))
        (file (make-temp-file "syzygy-recall-" nil ".md")))
    (unwind-protect
        (progn
          (puthash file
                   '(:project "syzygy" :timestamp "2026-09-01-12-00-00"
                     :preview "Search the archive" :session-id "session-1")
                   agent-recall--index)
          (cl-letf (((symbol-function 'agent-recall--index-ensure) #'ignore)
                    ((symbol-function 'syzygy-recall--resume-readiness)
                     (lambda (_file _entry) (cons t "")))
                    ((symbol-function 'agent-recall-catalogue-get) #'ignore)
                    ((symbol-function 'agent-recall-session-label)
                     (lambda (session-id)
                       (and (equal session-id "session-1") "Recall UX")))
                    ((symbol-function 'syzygy-recall--agent)
                     (lambda (_file) "Codex")))
            (let* ((rows (syzygy-recall-test--decode
                          (syzygy-recall-transcripts-json 1)))
                   (row (car rows)))
              (should (equal (alist-get 'label row) "Recall UX")))))
      (delete-file file))))

(ert-deftest syzygy-recall-transcripts-json-zero-limit-means-all ()
  "A zero LIMIT must export the complete index used by global search."
  (let ((agent-recall--index (make-hash-table :test #'equal))
        (files (list (make-temp-file "syzygy-recall-a-" nil ".md")
                     (make-temp-file "syzygy-recall-b-" nil ".md"))))
    (unwind-protect
        (progn
          (cl-loop for file in files
                   for n from 1
                   do (puthash file
                               `(:project "syzygy"
                                 :timestamp ,(format "2026-09-01-12-00-0%d" n)
                                 :preview "Conversation"
                                 :session-id ,(format "session-%d" n))
                               agent-recall--index))
          (cl-letf (((symbol-function 'agent-recall--index-ensure) #'ignore)
                    ((symbol-function 'syzygy-recall--resume-readiness)
                     (lambda (_file _entry) (cons t "")))
                    ((symbol-function 'agent-recall-catalogue-get) #'ignore)
                    ((symbol-function 'agent-recall-session-label)
                     (lambda (_session-id) nil))
                    ((symbol-function 'syzygy-recall--agent)
                     (lambda (_file) "Codex")))
            (should (= (length (syzygy-recall-test--decode
                                (syzygy-recall-transcripts-json 0)))
                       2))))
      (mapc #'delete-file files))))

(ert-deftest syzygy-recall-sidecar-label-put-preserves-clear-tombstone ()
  "A live clear must override an older durable agent-recall label immediately."
  (let ((labels (make-hash-table :test #'equal)))
    (syzygy-recall-sidecar-label-put labels "session-1" nil)
    (should (equal (gethash "session-1" labels 'missing) ""))))

;;;; Catalogue bridges

(defmacro syzygy-recall-test--with-catalogue-stubs (store &rest body)
  "Run BODY with agent-recall's catalogue API stubbed over hash STORE.
STORE maps session id to a catalogue alist; the stubs mirror the real
API closely enough for the bridges: put returns the entry, remove drops
it, get returns nil for an unknown session."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'agent-recall--index-ensure) #'ignore)
             ((symbol-function 'syzygy-recall--resume-readiness)
              (lambda (_file _entry) (cons t "")))
             ((symbol-function 'agent-recall-session-label) (lambda (_id) nil))
             ((symbol-function 'syzygy-recall--agent) (lambda (_file) "Claude"))
             ((symbol-function 'agent-recall-catalogue-get)
              (lambda (id) (gethash id ,store)))
             ((symbol-function 'agent-recall-catalogue-put)
              (lambda (id &rest args)
                (puthash id
                         (delq nil
                               (list (cons 'catalogued "2026-09-08T10:00:00+0000")
                                     (and (plist-get args :note)
                                          (cons 'note (plist-get args :note)))
                                     (and (plist-get args :tags)
                                          (cons 'tags (plist-get args :tags)))))
                         ,store)))
             ((symbol-function 'agent-recall-catalogue-remove)
              (lambda (id) (remhash id ,store) nil))
             ((symbol-function 'agent-recall-catalogue-tags) (lambda () nil)))
     ,@body))

(ert-deftest syzygy-recall-transcripts-json-carries-catalogue-fields ()
  "History rows need catalogued, note and tags to draw the chip and note."
  (let ((agent-recall--index (make-hash-table :test #'equal))
        (store (make-hash-table :test #'equal))
        (file (make-temp-file "syzygy-recall-" nil ".md")))
    (puthash "session-1" '((catalogued . "2026-09-08T10:00:00+0000")
                           (note . "why kept")
                           (tags . ("syzygy" "resume")))
             store)
    (unwind-protect
        (progn
          (puthash file
                   '(:project "syzygy" :timestamp "2026-09-01-12-00-00"
                     :preview "Search the archive" :session-id "session-1")
                   agent-recall--index)
          (syzygy-recall-test--with-catalogue-stubs store
            (let ((row (car (syzygy-recall-test--decode
                             (syzygy-recall-transcripts-json 1)))))
              (should (equal (alist-get 'catalogued row) "2026-09-08T10:00:00+0000"))
              (should (equal (alist-get 'note row) "why kept"))
              (should (equal (alist-get 'tags row) '("syzygy" "resume"))))))
      (delete-file file))))

(defun syzygy-recall-test--b64 (string)
  "Encode STRING as UTF-8 base64 without line breaks."
  (base64-encode-string (encode-coding-string string 'utf-8) t))

(ert-deftest syzygy-recall-catalogue-json-round-trip ()
  "Cataloguing must preserve the session, note and tags in its response."
  (let ((agent-recall--index (make-hash-table :test #'equal))
        (store (make-hash-table :test #'equal))
        (file (make-temp-file "syzygy-recall-" nil ".md")))
    (unwind-protect
        (progn
          (puthash file '(:session-id "session-1") agent-recall--index)
          (syzygy-recall-test--with-catalogue-stubs store
            (let ((row (syzygy-recall-test--decode
                        (syzygy-recall-catalogue-json
                         (syzygy-recall-test--b64 "session-1")
                         (syzygy-recall-test--b64 "why kept")
                         (syzygy-recall-test--b64 "[\"Syzygy\",\"resume\"]")))))
              (should (equal (alist-get 'sessionId row) "session-1"))
              (should (equal (alist-get 'note row) "why kept"))
              (should (equal (alist-get 'tags row) '("Syzygy" "resume")))
              (should (stringp (alist-get 'catalogued row)))
              (should-not (equal (alist-get 'catalogued row) "")))))
      (delete-file file))))

(ert-deftest syzygy-recall-catalogue-json-non-ascii-note ()
  "Cataloguing must preserve every UTF-8 byte of a non-ASCII note."
  (let ((agent-recall--index (make-hash-table :test #'equal))
        (store (make-hash-table :test #'equal))
        (file (make-temp-file "syzygy-recall-" nil ".md"))
        (note "por que — guardado"))
    (unwind-protect
        (progn
          (puthash file '(:session-id "session-1") agent-recall--index)
          (syzygy-recall-test--with-catalogue-stubs store
            (let ((row (syzygy-recall-test--decode
                        (syzygy-recall-catalogue-json
                         (syzygy-recall-test--b64 "session-1")
                         (syzygy-recall-test--b64 note)))))
              (should (equal (alist-get 'note row) note))
              (should (equal (encode-coding-string (alist-get 'note row) 'utf-8)
                             (encode-coding-string note 'utf-8))))))
      (delete-file file))))

(ert-deftest syzygy-recall-catalogue-json-unknown-session ()
  "An unknown session must not create a catalogue entry."
  (let ((agent-recall--index (make-hash-table :test #'equal))
        (store (make-hash-table :test #'equal)))
    (syzygy-recall-test--with-catalogue-stubs store
      (should-not (syzygy-recall-catalogue-json
                   (syzygy-recall-test--b64 "session-1")))
      (should (= (hash-table-count store) 0)))))

(ert-deftest syzygy-recall-catalogue-json-optional-fields ()
  "Omitted note and tags must return an empty string and an empty list."
  (let ((agent-recall--index (make-hash-table :test #'equal))
        (store (make-hash-table :test #'equal))
        (file (make-temp-file "syzygy-recall-" nil ".md")))
    (unwind-protect
        (progn
          (puthash file '(:session-id "session-1") agent-recall--index)
          (syzygy-recall-test--with-catalogue-stubs store
            (let ((row (syzygy-recall-test--decode
                        (syzygy-recall-catalogue-json
                         (syzygy-recall-test--b64 "session-1")))))
              (should (equal (alist-get 'note row) ""))
              (should (equal (alist-get 'tags row) '())))))
      (delete-file file))))

(ert-deftest syzygy-recall-catalogue-get-json-reads-without-writing ()
  "Reading must report the stored entry and never create one."
  (let ((agent-recall--index (make-hash-table :test #'equal))
        (store (make-hash-table :test #'equal))
        (file (make-temp-file "syzygy-recall-" nil ".md")))
    (unwind-protect
        (progn
          (puthash file '(:session-id "session-1") agent-recall--index)
          (syzygy-recall-test--with-catalogue-stubs store
            (let ((row (syzygy-recall-test--decode
                        (syzygy-recall-catalogue-get-json
                         (syzygy-recall-test--b64 "session-1")))))
              (should (equal (alist-get 'sessionId row) "session-1"))
              (should (equal (alist-get 'catalogued row) ""))
              (should (= (hash-table-count store) 0)))
            (puthash "session-1"
                     '((catalogued . "2026-09-08T10:00:00+0000")
                       (note . "why kept") (tags . ("syzygy")))
                     store)
            (let ((row (syzygy-recall-test--decode
                        (syzygy-recall-catalogue-get-json
                         (syzygy-recall-test--b64 "session-1")))))
              (should (equal (alist-get 'note row) "why kept"))
              (should (equal (alist-get 'tags row) '("syzygy"))))
            (should-not (syzygy-recall-catalogue-get-json
                         (syzygy-recall-test--b64 "session-2")))))
      (delete-file file))))

(ert-deftest syzygy-recall-uncatalogue-json-round-trip ()
  "Uncataloguing must clear the returned state and remove the stored entry."
  (let ((agent-recall--index (make-hash-table :test #'equal))
        (store (make-hash-table :test #'equal))
        (file (make-temp-file "syzygy-recall-" nil ".md")))
    (unwind-protect
        (progn
          (puthash file '(:session-id "session-1") agent-recall--index)
          (puthash "session-1"
                   '((catalogued . "2026-09-08T10:00:00+0000")
                     (note . "why kept") (tags . ("Syzygy" "resume")))
                   store)
          (syzygy-recall-test--with-catalogue-stubs store
            (let ((row (syzygy-recall-test--decode
                        (syzygy-recall-uncatalogue-json
                         (syzygy-recall-test--b64 "session-1")))))
              (should (equal (alist-get 'catalogued row) ""))
              (should (equal (alist-get 'note row) ""))
              (should (eq (gethash "session-1" store 'missing) 'missing)))))
      (delete-file file))))

(ert-deftest syzygy-recall-uncatalogue-json-unknown-session ()
  "Uncataloguing an unknown session must return nil."
  (let ((agent-recall--index (make-hash-table :test #'equal))
        (store (make-hash-table :test #'equal)))
    (syzygy-recall-test--with-catalogue-stubs store
      (should-not (syzygy-recall-uncatalogue-json
                   (syzygy-recall-test--b64 "session-1"))))))

;;;; Phone pins

(ert-deftest syzygy-recall-orrery-pin-json-toggles ()
  "Toggling a phone pin must add it once and remove it on the next call."
  (let ((syzygy-orrery--pins nil)
        (buffer (generate-new-buffer "syzygy-pin-test")))
    (unwind-protect
        (let* ((name (buffer-name buffer))
               (encoded (syzygy-recall-test--b64 name))
               (row (syzygy-recall-test--decode
                     (syzygy-orrery-pin-json encoded))))
          (should (eq (alist-get 'pinned row) t))
          (should (equal (alist-get 'pins row) (list name)))
          (setq row (syzygy-recall-test--decode
                     (syzygy-orrery-pin-json encoded)))
          (should (eq (alist-get 'pinned row) :false))
          (should (equal (alist-get 'pins row) '())))
      (kill-buffer buffer))))

(ert-deftest syzygy-recall-orrery-pin-json-explicit-actions ()
  "Repeated explicit pins must not duplicate entries, and unpin must remove them."
  (let ((syzygy-orrery--pins nil)
        (buffer (generate-new-buffer "syzygy-pin-test")))
    (unwind-protect
        (let* ((name (buffer-name buffer))
               (encoded (syzygy-recall-test--b64 name)))
          (dotimes (_ 2)
            (let ((row (syzygy-recall-test--decode
                        (syzygy-orrery-pin-json encoded "pin"))))
              (should (eq (alist-get 'pinned row) t))
              (should (equal (alist-get 'pins row) (list name)))
              (should (equal syzygy-orrery--pins (list name)))))
          (let ((row (syzygy-recall-test--decode
                      (syzygy-orrery-pin-json encoded "unpin"))))
            (should (eq (alist-get 'pinned row) :false))
            (should (equal (alist-get 'pins row) '()))
            (should-not syzygy-orrery--pins)))
      (kill-buffer buffer))))

(ert-deftest syzygy-recall-orrery-pin-json-unknown-buffer ()
  "An unknown buffer must not become a phone pin."
  (let ((syzygy-orrery--pins nil)
        (name (generate-new-buffer-name "syzygy-pin-test-missing")))
    (should-not (get-buffer name))
    (should-not (syzygy-orrery-pin-json (syzygy-recall-test--b64 name)))
    (should-not syzygy-orrery--pins)))

(ert-deftest syzygy-recall-orrery-pin-json-report-drops-killed-buffer ()
  "Reporting phone pins must retain live buffers and discard killed buffers."
  (let ((syzygy-orrery--pins nil)
        (buffer (generate-new-buffer "syzygy-pin-test")))
    (unwind-protect
        (let ((name (buffer-name buffer)))
          (syzygy-orrery-pin-json (syzygy-recall-test--b64 name) "pin")
          (let ((row (syzygy-recall-test--decode (syzygy-orrery-pin-json))))
            (should (equal (alist-get 'pins row) (list name))))
          (with-current-buffer buffer
            (setq-local major-mode 'agent-shell-mode)
            (setq-local agent-shell--state
                        `((:client . ((:environment-variables .
                                       (,(concat "ACP_MULTIPLEX_NAME=" name)))))))
            (rename-buffer "syzygy-pin-renamed" t))
          (should (equal (alist-get 'pins (syzygy-recall-test--decode (syzygy-orrery-pin-json)))
                         (list name)))
          (should (syzygy-orrery-pin-json (syzygy-recall-test--b64 name) "pin"))
          (kill-buffer buffer)
          (let ((row (syzygy-recall-test--decode (syzygy-orrery-pin-json))))
            (should (equal (alist-get 'pins row) '()))
            (should-not syzygy-orrery--pins)))
      (when (buffer-live-p buffer)
        (kill-buffer buffer)))))

;;;; Mac-side strict resume

(ert-deftest syzygy-recall-strict-start-resume-routes-catalogued ()
  "A catalogued chat resumed on the Mac must take the strict path, never fallback."
  (let ((agent-recall--index (make-hash-table :test #'equal))
        (file (make-temp-file "syzygy-recall-" nil ".md"))
        (syzygy-recall--starting-session-id nil)
        (syzygy-recall-strict-resume-predicate (lambda (id _file) (equal id "kept")))
        strict original)
    (unwind-protect
        (progn
          (puthash file '(:project "p" :timestamp "2026-09-01-12-00-00"
                          :session-id "kept")
                   agent-recall--index)
          (cl-letf (((symbol-function 'agent-recall--index-ensure) #'ignore)
                    ((symbol-function 'syzygy-recall-resume-strict)
                     (lambda (f) (setq strict f) 'strict-buffer)))
            (let ((orig (lambda (&rest args) (setq original args) 'plain-buffer)))
              ;; Catalogued and indexed: strict.
              (should (eq 'strict-buffer
                          (syzygy-recall--strict-start-resume orig "kept" file)))
              (should (equal strict file))
              (should-not original)
              ;; Not catalogued: agent-recall's own path.
              (should (eq 'plain-buffer
                          (syzygy-recall--strict-start-resume orig "other" file)))
              (should (equal original (list "other" file)))
              ;; Already inside a strict resume: no recursion.
              (setq original nil)
              (let ((syzygy-recall--starting-session-id "kept"))
                (should (eq 'plain-buffer
                            (syzygy-recall--strict-start-resume orig "kept" file))))
              (should (equal original (list "kept" file))))))
      (delete-file file))))

(defmacro syzygy-recall-test--without-catalogue (&rest body)
  "Run BODY as on a machine whose agent-recall has no catalogue API.
The four catalogue functions are unbound, as in a stock agent-recall
that predates the catalogue."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'agent-recall--index-ensure) #'ignore)
             ((symbol-function 'syzygy-recall--resume-readiness)
              (lambda (_file _entry) (cons t "")))
             ((symbol-function 'agent-recall-session-label) (lambda (_id) nil))
             ((symbol-function 'syzygy-recall--agent) (lambda (_file) "Claude"))
             ((symbol-function 'agent-recall-catalogue-get) nil)
             ((symbol-function 'agent-recall-catalogue-put) nil)
             ((symbol-function 'agent-recall-catalogue-remove) nil)
             ((symbol-function 'agent-recall-catalogue-tags) nil))
     ,@body))

(ert-deftest syzygy-recall-transcripts-json-without-a-catalogue ()
  "History must still list on a machine whose agent-recall has no catalogue."
  (let ((agent-recall--index (make-hash-table :test #'equal))
        (file (make-temp-file "syzygy-recall-" nil ".md")))
    (unwind-protect
        (progn
          (puthash file
                   '(:project "syzygy" :timestamp "2026-09-01-12-00-00"
                     :preview "Search the archive" :session-id "session-1")
                   agent-recall--index)
          (syzygy-recall-test--without-catalogue
            (should-not (fboundp 'agent-recall-catalogue-get))
            (let ((row (car (syzygy-recall-test--decode
                             (syzygy-recall-transcripts-json 1)))))
              (should (equal (alist-get 'sessionId row) "session-1"))
              (should (equal (alist-get 'catalogued row) ""))
              (should (equal (alist-get 'note row) ""))
              (should (equal (alist-get 'tags row) nil)))))
      (delete-file file))))

(ert-deftest syzygy-recall-catalogue-get-json-without-a-catalogue ()
  "Reading catalogue state without a catalogue answers not catalogued."
  (let ((agent-recall--index (make-hash-table :test #'equal))
        (file (make-temp-file "syzygy-recall-" nil ".md")))
    (unwind-protect
        (progn
          (puthash file '(:session-id "session-1") agent-recall--index)
          (syzygy-recall-test--without-catalogue
            (let ((row (syzygy-recall-test--decode
                        (syzygy-recall-catalogue-get-json
                         (syzygy-recall-test--b64 "session-1")))))
              (should (equal (alist-get 'sessionId row) "session-1"))
              (should (equal (alist-get 'catalogued row) ""))
              (should (equal (alist-get 'allTags row) nil)))))
      (delete-file file))))

(ert-deftest syzygy-recall-catalogue-json-without-a-catalogue-says-so ()
  "Cataloguing without a catalogue fails with a message a person can read."
  (let ((agent-recall--index (make-hash-table :test #'equal))
        (file (make-temp-file "syzygy-recall-" nil ".md")))
    (unwind-protect
        (progn
          (puthash file '(:session-id "session-1") agent-recall--index)
          (syzygy-recall-test--without-catalogue
            (let ((err (should-error
                        (syzygy-recall-catalogue-json
                         (syzygy-recall-test--b64 "session-1")
                         (syzygy-recall-test--b64 "why kept")
                         (syzygy-recall-test--b64 "[]"))
                        :type 'user-error)))
              (should (equal (cadr err)
                             "Catalogue is not available on this machine")))
            (should-error (syzygy-recall-uncatalogue-json
                           (syzygy-recall-test--b64 "session-1"))
                          :type 'user-error)))
      (delete-file file))))

(provide 'syzygy-recall-test)
;;; syzygy-recall-test.el ends here

;;;; Phone fork

(defvar major-pane--labels)

;; Scoped stand-in for major-pane: binds a fresh label table and a fake
;; setter for the duration of BODY only, so production guards still see
;; the real (absent) state in every other test.
(defmacro syzygy-recall-test--with-fake-major-pane (bindings &rest body)
  "Run BODY with `let' BINDINGS and a fake `major-pane-set-buffer-label'."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'major-pane-set-buffer-label)
              (lambda (buffer label)
                (puthash buffer label major-pane--labels))))
     (let ,bindings ,@body)))

;; The fork tests cover a machine without the rig: no
;; `mr-x/agent-shell--clone-config', `mr-x/agent-spawn--send-when-ready'
;; or `mr-x/agent-shell--display-new'.  syzygy-rig defines them when the
;; combined suite (or a daemon) has loaded it, so hide them per test and
;; put them back before the test returns.
(defconst syzygy-recall-test--rig-functions
  '(mr-x/agent-shell--clone-config mr-x/agent-spawn--send-when-ready
    mr-x/agent-shell--display-new)
  "Rig helpers the fork path calls when they are defined.")

(defmacro syzygy-recall-test--without-rig (&rest body)
  "Run BODY with `syzygy-recall-test--rig-functions' unbound, then restore them."
  (declare (indent 0))
  (let ((saved (make-symbol "saved")))
    `(let ((,saved (mapcar (lambda (f) (cons f (and (fboundp f) (symbol-function f))))
                           syzygy-recall-test--rig-functions)))
       (unwind-protect
           (progn (mapc #'fmakunbound syzygy-recall-test--rig-functions)
                  ,@body)
         (dolist (def ,saved)
           (when (cdr def) (fset (car def) (cdr def))))))))

(ert-deftest syzygy-fork-json-rejects-non-chat-buffers ()
  "Unknown names and live non-agent buffers must return nil."
  (let ((missing (generate-new-buffer-name "syzygy-fork-test-missing"))
        (buffer (generate-new-buffer "syzygy-fork-test-plain")))
    (unwind-protect
        (progn
          (should-not (get-buffer missing))
          (should-not (syzygy-fork-json (syzygy-recall-test--b64 missing)))
          (with-current-buffer buffer
            (setq-local major-mode 'fundamental-mode))
          (should-not
           (syzygy-fork-json
            (syzygy-recall-test--b64 (buffer-name buffer)))))
      (kill-buffer buffer))))

(ert-deftest syzygy-fork-json-probe ()
  "Probing reports support without trying to fork."
  (dolist (renamed '(nil t))
  (let ((buffer (generate-new-buffer "syzygy-fork-test-probe")))
    (unwind-protect
        (progn
          (with-current-buffer buffer
            (setq-local major-mode 'agent-shell-mode))
          (cl-letf (((symbol-function 'agent-shell-fork)
                     (lambda () (ert-fail "Probe attempted to fork"))))
            (dolist (supported '(t nil))
              (with-current-buffer buffer
                (setq-local agent-shell--state
                            (list '(:client . ((:environment-variables . ("ACP_MULTIPLEX_NAME=syzygy-fork-startup"))))
                                  (cons :supports-session-fork supported)
                                  '(:session . ((:id . "sess-1"))))))
              (let ((row (syzygy-recall-test--decode
                          (syzygy-fork-json
                           (syzygy-recall-test--b64 (if renamed "syzygy-fork-startup" (buffer-name buffer))) t))))
                (should (eq (alist-get 'ok row) t))
                (should (eq (alist-get 'supported row)
                            (if supported t :false)))
                (should (equal (alist-get 'bufferName row)
                               "syzygy-fork-startup"))))))
      (kill-buffer buffer)))))

(ert-deftest syzygy-fork-json-unsupported ()
  "Unsupported forks return an error without creating a buffer."
  (let ((buffer (generate-new-buffer "syzygy-fork-test-unsupported")))
    (unwind-protect
        (progn
          (with-current-buffer buffer
            (setq-local major-mode 'agent-shell-mode)
            (setq-local agent-shell--state
                        '((:supports-session-fork . nil)
                          (:session . ((:id . "sess-1"))))))
          (cl-letf (((symbol-function 'agent-shell-fork)
                     (lambda () (ert-fail "Unsupported agent was forked"))))
            (let* ((existing (buffer-list))
                   (row (syzygy-recall-test--decode
                         (syzygy-fork-json
                          (syzygy-recall-test--b64 (buffer-name buffer))))))
              (should (eq (alist-get 'ok row) :false))
              (should (eq (alist-get 'supported row) :false))
              (should (stringp (alist-get 'error row)))
              (should-not (equal (alist-get 'error row) ""))
              (should-not (cl-set-difference (buffer-list) existing)))))
      (kill-buffer buffer))))

(ert-deftest syzygy-fork-json-no-session-yet ()
  "A supported chat whose session has not initialised cannot be forked."
  (let ((buffer (generate-new-buffer "syzygy-fork-test-early")))
    (unwind-protect
        (progn
          (with-current-buffer buffer
            (setq-local major-mode 'agent-shell-mode)
            (setq-local agent-shell--state '((:supports-session-fork . t))))
          (cl-letf (((symbol-function 'syzygy-fork--request)
                     (lambda (&rest _) (ert-fail "Fork requested without a session"))))
            (let ((row (syzygy-recall-test--decode
                        (syzygy-fork-json
                         (syzygy-recall-test--b64 (buffer-name buffer))))))
              (should (eq (alist-get 'ok row) :false))
              (should (eq (alist-get 'supported row) t))
              (should (equal (alist-get 'error row) "No active session to fork")))))
      (kill-buffer buffer))))

(ert-deftest syzygy-fork-json-round-trip ()
  "Fork natively in the new chat's own client, carry the label."
  (dolist (renamed '(nil t))
  (syzygy-recall-test--without-rig
    (syzygy-recall-test--with-fake-major-pane ((source (generate-new-buffer "syzygy-fork-test-source"))
          (major-pane--labels (make-hash-table :test #'eq))
          (start-args nil)
          new)
      (unwind-protect
          (progn
            (with-current-buffer source
              (setq-local major-mode 'agent-shell-mode)
              (setq-local default-directory (file-name-as-directory temporary-file-directory))
              (setq-local agent-shell--state
                          '((:client . ((:environment-variables . ("ACP_MULTIPLEX_NAME=syzygy-fork-startup"))))
                            (:supports-session-fork . t)
                            (:agent-config . ((:name . "Fake")))
                            (:session . ((:id . "sess-1"))))))
            (puthash source "Lab" major-pane--labels)
            (should-not (fboundp 'mr-x/agent-spawn--send-when-ready))
            (should-not (fboundp 'mr-x/agent-shell--clone-config))
            (cl-letf (((symbol-function 'syzygy-fork--turns) (lambda (_) 3))
                      ((symbol-function 'syzygy-fork--request)
                       (lambda (_) (ert-fail "Native fork went through the source client")))
                      ((symbol-function 'agent-shell--start)
                       (lambda (&rest args)
                         (setq start-args args)
                         (should (equal default-directory (file-name-as-directory temporary-file-directory)))
                         (setq new (generate-new-buffer "syzygy-fork-test-new"))
                         (with-current-buffer new
                           (setq-local agent-shell--state
                            '((:client . ((:environment-variables . ("ACP_MULTIPLEX_NAME=fork-new")))))))
                         new))
                      ((symbol-function 'run-at-time)
                       (lambda (&rest _) (ert-fail "Fork scheduled a timer"))))
              (let ((row (syzygy-recall-test--decode
                          (syzygy-fork-json
                           (syzygy-recall-test--b64 (if renamed "syzygy-fork-startup" (buffer-name source)))))))
                (should (equal (plist-get start-args :fork-session-id) "sess-1"))
                (should-not (plist-member start-args :session-id))
                (should (equal (plist-get start-args :config) '((:name . "Fake"))))
                (should (eq (plist-get start-args :no-focus) t))
                (should (eq (plist-get start-args :new-session) t))
                (should (eq (alist-get 'ok row) t))
                (should (eq (alist-get 'supported row) t))
                (should (equal (alist-get 'forkedFrom row) "syzygy-fork-startup"))
                (should (equal (alist-get 'bufferName row) "fork-new"))
                (should (equal (gethash new major-pane--labels) "Lab fork"))
                (should (equal (gethash source major-pane--labels) "Lab")))))
        (when (buffer-live-p new)
          (kill-buffer new))
        (kill-buffer source))))))

(ert-deftest syzygy-fork-json-request-failure-is-structured ()
  "An agent refusal on the resume strategy comes back as ok false with
its message, no new chat."
  (let ((source (generate-new-buffer "syzygy-fork-test-refused"))
        (syzygy-fork-strategies '((legacy-agent . resume))))
    (unwind-protect
        (progn
          (with-current-buffer source
            (setq-local major-mode 'agent-shell-mode)
            (setq-local agent-shell--state
                        '((:supports-session-fork . t)
                          (:agent-config . ((:identifier . legacy-agent)))
                          (:session . ((:id . "sess-1"))))))
          (cl-letf (((symbol-function 'syzygy-fork--turns) (lambda (_) 3))
                    ((symbol-function 'syzygy-fork--request)
                     (lambda (_) (error "Fork failed: nope")))
                    ((symbol-function 'agent-shell--start)
                     (lambda (&rest _) (ert-fail "Started a chat after a refusal"))))
            (let ((row (syzygy-recall-test--decode
                        (syzygy-fork-json
                         (syzygy-recall-test--b64 (buffer-name source))))))
              (should (eq (alist-get 'ok row) :false))
              (should (equal (alist-get 'error row) "Fork failed: nope")))))
      (kill-buffer source))))

(ert-deftest syzygy-fork-request-timeout-retires-active-request ()
  "An unanswered fork must not leave the source chat looking busy."
  (let ((source (generate-new-buffer "syzygy-fork-test-timeout"))
        (syzygy-fork-timeout 0.1))
    (unwind-protect
        (progn
          (with-current-buffer source
            (setq-local major-mode 'agent-shell-mode)
            (setq-local agent-shell--state
                        (list '(:session . ((:id . "sess-1")))
                              '(:client . ((:process . nil)))
                              '(:active-requests . nil))))
          (cl-letf (((symbol-function 'agent-shell--state)
                     (lambda () agent-shell--state))
                    ((symbol-function 'acp-make-session-fork-request)
                     (lambda (&rest args) (cons 'fork-request args)))
                    ((symbol-function 'agent-shell--resolve-path) #'identity)
                    ((symbol-function 'agent-shell-cwd) (lambda () (file-name-as-directory temporary-file-directory)))
                    ((symbol-function 'agent-shell--mcp-servers) (lambda () nil))
                    ((symbol-function 'agent-shell--send-request)
                     (cl-function
                      (lambda (&key state request &allow-other-keys)
                        ;; What agent-shell does on send; nothing ever replies.
                        (map-put! state :active-requests
                                  (cons request (map-elt state :active-requests)))))))
            (let ((err (should-error (syzygy-fork--request source))))
              (should (string-match-p "timed out" (error-message-string err))))
            (should-not (map-elt (buffer-local-value 'agent-shell--state source)
                                 :active-requests))))
      (kill-buffer source))))

;;;; Unified fork dispatcher

(defun syzygy-fork-test--source (name turns identifier &optional unsupported)
  "Make a fake agent-shell chat NAME with TURNS prompts by agent IDENTIFIER.
UNSUPPORTED non-nil means the agent does not advertise session/fork."
  (let ((buffer (generate-new-buffer name)))
    (with-current-buffer buffer
      (setq-local major-mode 'agent-shell-mode)
      (setq-local default-directory (file-name-as-directory temporary-file-directory))
      (setq-local agent-shell--state
                  `((:supports-session-fork . ,(not unsupported))
                    (:agent-config . ((:name . "Fake")
                                      (:identifier . ,identifier)))
                    (:session . ((:id . "sess-1")))))
      (setq-local syzygy-fork-test--turns turns))
    buffer))

(defvar-local syzygy-fork-test--turns 0)

(defmacro syzygy-fork-test--with-fakes (&rest body)
  "Run BODY with the turn count faked and every start path recorded."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'syzygy-fork--turns)
              (lambda (buffer)
                (buffer-local-value 'syzygy-fork-test--turns buffer)))
             ((symbol-function 'run-at-time) #'ignore))
     ,@body))

(ert-deftest syzygy-fork-run-empty-chat-clones ()
  "A chat with no turns has no history to share: fork means clone."
  (syzygy-recall-test--without-rig
    (syzygy-recall-test--with-fake-major-pane ((source (syzygy-fork-test--source "syzygy-fork-test-empty" 0 'codex))
          (major-pane--labels (make-hash-table :test #'eq))
          (start-args nil)
          new)
      (unwind-protect
          (syzygy-fork-test--with-fakes
            (puthash source "Lab" major-pane--labels)
            (cl-letf (((symbol-function 'syzygy-fork--request)
                       (lambda (_) (ert-fail "Forked an empty chat")))
                      ((symbol-function 'agent-shell--start)
                       (lambda (&rest args)
                         (setq start-args args)
                         (setq new (generate-new-buffer "syzygy-fork-test-new"))
                         new)))
              (should (eq (syzygy-fork--run source) new))
              (should-not (plist-member start-args :session-id))
              (should-not (plist-member start-args :fork-session-id))
              (should (equal (plist-get start-args :config)
                             '((:name . "Fake") (:identifier . codex))))
              (should (eq (plist-get start-args :new-session) t))
              (should (eq (plist-get start-args :no-focus) t))
              (should (equal (gethash new major-pane--labels) "Lab fork"))))
        (when (buffer-live-p new) (kill-buffer new))
        (kill-buffer source)))))

(ert-deftest syzygy-fork-run-empty-chat-clones-without-fork-support ()
  "Cloning needs no session/fork, so unsupported agents still get a copy."
  (syzygy-recall-test--without-rig
    (let ((source (syzygy-fork-test--source "syzygy-fork-test-empty-nofork"
                                            0 'other t))
          new)
      (unwind-protect
          (syzygy-fork-test--with-fakes
            (cl-letf (((symbol-function 'agent-shell--start)
                       (lambda (&rest _)
                         (setq new (generate-new-buffer "syzygy-fork-test-new"))
                         new)))
              (should (eq (syzygy-fork--run source) new))))
        (when (buffer-live-p new) (kill-buffer new))
        (kill-buffer source)))))

(ert-deftest syzygy-fork-run-native-strategy-uses-agent-shell-fork ()
  "An agent whose fork reply is a live session lets agent-shell fork it."
  (syzygy-recall-test--without-rig
    (let ((source (syzygy-fork-test--source "syzygy-fork-test-native"
                                            3 'rich-agent))
          (syzygy-fork-strategies '((rich-agent . native)))
          (start-args nil)
          new)
      (unwind-protect
          (syzygy-fork-test--with-fakes
            (cl-letf (((symbol-function 'syzygy-fork--request)
                       (lambda (_) (ert-fail "Native strategy sent its own fork")))
                      ((symbol-function 'agent-shell--start)
                       (lambda (&rest args)
                         (setq start-args args)
                         (setq new (generate-new-buffer "syzygy-fork-test-new"))
                         new)))
              (should (eq (syzygy-fork--run source) new))
              (should (equal (plist-get start-args :fork-session-id) "sess-1"))
              (should (eq (plist-get start-args :session-strategy) 'new))
              (should-not (plist-member start-args :session-id))
              (should (eq (plist-get start-args :new-session) t))
              (should (eq (plist-get start-args :no-focus) t))))
        (when (buffer-live-p new) (kill-buffer new))
        (kill-buffer source)))))

(ert-deftest syzygy-fork-run-claude-forks-natively ()
  "Claude forks in the new chat's own process: agent-shell 0.84.3+
forks for the id and then resumes it there, so the chat never asks
the source chat's client for anything."
  (syzygy-recall-test--without-rig
    (let ((source (syzygy-fork-test--source "syzygy-fork-test-claude"
                                            3 'claude-code))
          (start-args nil)
          new)
      (unwind-protect
          (syzygy-fork-test--with-fakes
            (cl-letf (((symbol-function 'syzygy-fork--request)
                       (lambda (_) (ert-fail "Claude fork went through the source client")))
                      ((symbol-function 'agent-shell--start)
                       (lambda (&rest args)
                         (setq start-args args)
                         (setq new (generate-new-buffer "syzygy-fork-test-new"))
                         new)))
              (should (eq (syzygy-fork--run source) new))
              (should (equal (plist-get start-args :fork-session-id) "sess-1"))
              (should-not (plist-member start-args :session-id))))
        (when (buffer-live-p new) (kill-buffer new))
        (kill-buffer source)))))


;; A bare defvar is special only inside the file that holds it, so this
;; test file needs its own for `let' to bind agent-shell's version dynamically.
(defvar agent-shell--version)

(ert-deftest syzygy-fork-strategy-downgrades-native-on-old-agent-shell ()
  "agent-shell before 0.84.3 builds the chat from the bare fork reply and
never resumes it, so `native' there is a dead chat: every request after
the fork fails with Internal error (seen 2026-10-18 on 0.78.2, SPC c u a).
The table may say native; the running agent-shell decides."
  (let ((source (syzygy-fork-test--source "syzygy-fork-test-old" 3 'claude-code))
        (syzygy-fork-strategies '((claude-code . native))))
    (unwind-protect
        (progn
          (let ((agent-shell--version "0.78.2"))
            (should (eq (syzygy-fork--strategy source) 'resume)))
          (let ((agent-shell--version "0.84.2"))
            (should (eq (syzygy-fork--strategy source) 'resume)))
          (let ((agent-shell--version "0.84.3"))
            (should (eq (syzygy-fork--strategy source) 'native)))
          (let ((agent-shell--version "0.87.3"))
            (should (eq (syzygy-fork--strategy source) 'native)))
          ;; Unit tests run without agent-shell loaded: trust the table.
          (should (eq (syzygy-fork--strategy source) 'native)))
      (kill-buffer source))))

(ert-deftest syzygy-fork-run-old-agent-shell-resumes-instead ()
  "On an old agent-shell the fork goes through the source client and the
new chat starts as a resume of the forked id."
  (syzygy-recall-test--without-rig
    (let ((source (syzygy-fork-test--source "syzygy-fork-test-old-run"
                                            3 'claude-code))
          (syzygy-fork-strategies '((claude-code . native)))
          (agent-shell--version "0.78.2")
          (start-args nil)
          new)
      (unwind-protect
          (syzygy-fork-test--with-fakes
            (cl-letf (((symbol-function 'syzygy-fork--request)
                       (lambda (_) "sess-2"))
                      ((symbol-function 'agent-shell--start)
                       (lambda (&rest args)
                         (setq start-args args)
                         (setq new (generate-new-buffer "syzygy-fork-test-new"))
                         new)))
              (should (eq (syzygy-fork--run source) new))
              (should (equal (plist-get start-args :session-id) "sess-2"))
              (should-not (plist-member start-args :fork-session-id))))
        (when (buffer-live-p new) (kill-buffer new))
        (kill-buffer source)))))

(ert-deftest syzygy-fork-run-unknown-agent-forks-natively ()
  "An agent with no strategy entry forks natively: that is the ACP
path agent-shell maintains, and resume stays an opt-in escape hatch."
  (syzygy-recall-test--without-rig
    (let ((source (syzygy-fork-test--source "syzygy-fork-test-unknown"
                                            3 'future-agent))
          (start-args nil)
          new)
      (unwind-protect
          (syzygy-fork-test--with-fakes
            (cl-letf (((symbol-function 'syzygy-fork--request)
                       (lambda (_) (ert-fail "Unknown agent fork went through the source client")))
                      ((symbol-function 'agent-shell--start)
                       (lambda (&rest args)
                         (setq start-args args)
                         (setq new (generate-new-buffer "syzygy-fork-test-new"))
                         new)))
              (syzygy-fork--run source)
              (should (equal (plist-get start-args :fork-session-id) "sess-1"))
              (should-not (plist-member start-args :session-id))))
        (when (buffer-live-p new) (kill-buffer new))
        (kill-buffer source)))))

(ert-deftest syzygy-fork-run-resume-strategy-opt-in ()
  "The resume strategy still works when an agent is mapped to it:
fork for the id through the source client, then start a resume of it."
  (syzygy-recall-test--without-rig
    (let ((source (syzygy-fork-test--source "syzygy-fork-test-resume"
                                            3 'legacy-agent))
          (syzygy-fork-strategies '((legacy-agent . resume)))
          (start-args nil)
          new)
      (unwind-protect
          (syzygy-fork-test--with-fakes
            (cl-letf (((symbol-function 'syzygy-fork--request)
                       (lambda (_) "sess-2"))
                      ((symbol-function 'agent-shell--start)
                       (lambda (&rest args)
                         (setq start-args args)
                         (setq new (generate-new-buffer "syzygy-fork-test-new"))
                         new)))
              (should (eq (syzygy-fork--run source) new))
              (should (equal (plist-get start-args :session-id) "sess-2"))
              (should-not (plist-member start-args :fork-session-id))))
        (when (buffer-live-p new) (kill-buffer new))
        (kill-buffer source)))))

(ert-deftest syzygy-fork-run-unsupported-agent-with-history-errors ()
  "History but no session/fork: refuse before sending anything."
  (let ((source (syzygy-fork-test--source "syzygy-fork-test-unsupported-hist"
                                          3 'other t)))
    (unwind-protect
        (syzygy-fork-test--with-fakes
          (cl-letf (((symbol-function 'syzygy-fork--request)
                     (lambda (_) (ert-fail "Sent a fork the agent cannot serve")))
                    ((symbol-function 'agent-shell--start)
                     (lambda (&rest _) (ert-fail "Started a chat anyway"))))
            (let ((err (should-error (syzygy-fork--run source))))
              (should (equal (error-message-string err)
                             "Agent does not support session forking")))))
      (kill-buffer source))))

(ert-deftest syzygy-fork-request-failure-surfaces-details ()
  "The agent's details string beats the bare \"Internal error\"."
  (let ((source (generate-new-buffer "syzygy-fork-test-details")))
    (unwind-protect
        (progn
          (with-current-buffer source
            (setq-local major-mode 'agent-shell-mode)
            (setq-local agent-shell--state
                        (list '(:session . ((:id . "sess-1")))
                              '(:client . ((:process . nil)))
                              '(:active-requests . nil))))
          (cl-letf (((symbol-function 'agent-shell--state)
                     (lambda () agent-shell--state))
                    ((symbol-function 'acp-make-session-fork-request)
                     (lambda (&rest args) (cons 'fork-request args)))
                    ((symbol-function 'agent-shell--resolve-path) #'identity)
                    ((symbol-function 'agent-shell-cwd) (lambda () (file-name-as-directory temporary-file-directory)))
                    ((symbol-function 'agent-shell--mcp-servers) (lambda () nil))
                    ((symbol-function 'agent-shell--send-request)
                     (cl-function
                      (lambda (&key on-failure &allow-other-keys)
                        (funcall on-failure
                                 '((code . -32603)
                                   (message . "Internal error")
                                   (data . ((details . "no rollout found for thread id sess-1"))))
                                 nil)))))
            (let ((err (should-error (syzygy-fork--request source))))
              (should (equal (error-message-string err)
                             "Fork failed: no rollout found for thread id sess-1")))))
      (kill-buffer source))))

(ert-deftest syzygy-fork-command-forks-current-chat-and-shows-it ()
  "The desk command forks the chat at point and displays the new one."
  (syzygy-recall-test--without-rig
    (let ((source (syzygy-fork-test--source "syzygy-fork-test-command" 3 'codex))
          (shown nil)
          new)
      (unwind-protect
          (syzygy-fork-test--with-fakes
            (cl-letf (((symbol-function 'syzygy-fork--request)
                       (lambda (_) "sess-2"))
                      ((symbol-function 'agent-shell--start)
                       (lambda (&rest _)
                         (setq new (generate-new-buffer "syzygy-fork-test-new"))
                         new))
                      ((symbol-function 'pop-to-buffer)
                       (lambda (buffer &rest _) (setq shown buffer))))
              (with-current-buffer source
                (syzygy-fork))
              (should (eq shown new))))
        (when (buffer-live-p new) (kill-buffer new))
        (kill-buffer source)))))

(ert-deftest syzygy-fork-command-rejects-non-chat-buffers ()
  "Outside a chat there is nothing to fork."
  (with-temp-buffer
    (let ((err (should-error (syzygy-fork) :type 'user-error)))
      (should (string-match-p "agent-shell" (error-message-string err))))))

(ert-deftest syzygy-fork-run-codex-forks-natively ()
  "Codex 0.158+ holds a per-thread writer lock, so the fork and its
load must happen inside the new chat's own codex-acp process.  A fork
through the source client leaves the lock with the source, and the new
chat's load fails with \"already has an active writer\"."
  (syzygy-recall-test--without-rig
    (let ((source (syzygy-fork-test--source "syzygy-fork-test-codex" 3 'codex))
          (start-args nil)
          new)
      (unwind-protect
          (syzygy-fork-test--with-fakes
            (cl-letf (((symbol-function 'syzygy-fork--request)
                       (lambda (_) (ert-fail "Codex fork went through the source client")))
                      ((symbol-function 'agent-shell--start)
                       (lambda (&rest args)
                         (setq start-args args)
                         (setq new (generate-new-buffer "syzygy-fork-test-new"))
                         new)))
              (syzygy-fork--run source)
              (should (equal (plist-get start-args :fork-session-id) "sess-1"))
              (should (eq (plist-get start-args :session-strategy) 'new))
              (should-not (plist-member start-args :session-id))))
        (when (buffer-live-p new) (kill-buffer new))
        (kill-buffer source)))))

(ert-deftest syzygy-fork-label-does-not-stack ()
  "Forking a fork numbers the label instead of appending fork again."
  (syzygy-recall-test--with-fake-major-pane ((major-pane--labels (make-hash-table :test #'eq))
        (source (generate-new-buffer "syzygy-fork-test-label-src"))
        (new (generate-new-buffer "syzygy-fork-test-label-new")))
    (unwind-protect
        (cl-letf (((symbol-function 'run-at-time) #'ignore))
          (dolist (case '(("Lab" . "Lab fork")
                          ("Lab fork" . "Lab fork 2")
                          ("Lab fork 2" . "Lab fork 3")
                          ("FORK" . "FORK fork")))
            (puthash source (car case) major-pane--labels)
            (syzygy-fork--label source new)
            (should (equal (gethash new major-pane--labels) (cdr case)))))
      (kill-buffer new)
      (kill-buffer source))))

(ert-deftest syzygy-fork-json-without-major-pane ()
  "Fork natively with no major-pane: a live buffer, no label, no error."
  (syzygy-recall-test--without-rig
    (let ((source (generate-new-buffer "syzygy-fork-nopane-source"))
          (had-labels (boundp 'major-pane--labels))
          (labels (and (boundp 'major-pane--labels) major-pane--labels))
          (had-fn (fboundp 'major-pane-set-buffer-label))
          (fn (and (fboundp 'major-pane-set-buffer-label)
                   (symbol-function 'major-pane-set-buffer-label)))
          new)
      (unwind-protect
          (progn
            (with-current-buffer source
              (setq-local major-mode 'agent-shell-mode)
              (setq-local default-directory (file-name-as-directory temporary-file-directory))
              (setq-local agent-shell--state
                          '((:supports-session-fork . t)
                            (:agent-config . ((:name . "Fake")))
                            (:session . ((:id . "sess-1"))))))
            (makunbound 'major-pane--labels)
            (fmakunbound 'major-pane-set-buffer-label)
            (cl-letf (((symbol-function 'syzygy-fork--turns) (lambda (_) 3))
                      ((symbol-function 'agent-shell--start)
                       (lambda (&rest _)
                         (setq new (generate-new-buffer "syzygy-fork-nopane-new"))
                         new))
                      ((symbol-function 'run-at-time) #'ignore))
              (let ((row (syzygy-recall-test--decode
                          (syzygy-fork-json
                           (syzygy-recall-test--b64 (buffer-name source))))))
                (should (eq (alist-get 'ok row) t))
                (should (buffer-live-p new))
                (should (equal (alist-get 'bufferName row) (buffer-name new))))))
        (when had-labels (set 'major-pane--labels labels))
        (when had-fn (fset 'major-pane-set-buffer-label fn))
        (when (buffer-live-p new) (kill-buffer new))
        (kill-buffer source)))))

(ert-deftest syzygy-recall-loads-without-major-pane ()
  "A batch Emacs with only the syzygy dir on load-path loads recall."
  (let* ((dir (file-name-directory (locate-library "syzygy-recall")))
         (out (with-temp-buffer
                (call-process (expand-file-name invocation-name invocation-directory)
                              nil '(t nil) nil "--batch" "-L" dir "--eval"
                              "(progn (require 'syzygy-recall) (require 'syzygy-launch) (princ (if (featurep 'major-pane) \"pane\" \"no-pane\")))")
                (buffer-string))))
    (should (equal out "no-pane"))))

;; Closest: resume readiness tests; this isolates the identity in both result
;; states so the phone can find an existing or newly renamed conversation.
(ert-deftest syzygy-recall-resume-results-use-socket-identity ()
  (with-temp-buffer
    (setq-local agent-shell--state
                '((:client . ((:environment-variables . ("ACP_MULTIPLEX_NAME=resume-startup"))))))
    (dolist (result (list (syzygy-recall--ready-result (current-buffer) "sid" t)
                          (syzygy-recall--pending-result "token" (list :buffer (current-buffer)))))
      (should (equal (alist-get 'bufferName result) "resume-startup")))))
