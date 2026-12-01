;;; mr-x-agent-send-tests.el --- Tests for mr-x-agent-send -*- lexical-binding: t; -*-

;; No existing test covers mr-x-agent-send.el; this starts with the one
;; piece of pure logic, the screen resolver behind SPC c M.

(require 'ert)
(add-to-list 'load-path (expand-file-name "../lisp" (file-name-directory
                                                     (or load-file-name
                                                         buffer-file-name))))
(require 'mr-x-agent-send)

(defun mr-x-agent-send-test--display (uuid x y w h)
  (list :uuid uuid :frame (list :x x :y y :w w :h h)))

(ert-deftest mr-x-agent-send-test-resolve-screens ()
  "Known UUIDs map by name; unknown portrait is LUPA, unknown landscape NYX."
  (let ((mr-x/agent-send-screens
         '((?1 "TIBER" "T") (?2 "LUPA" "L-OLD") (?3 "ROMULUS" "R")
           (?4 "REMUS" "M") (?5 "NYX" nil))))
    (let ((got (mr-x/agent-send--resolve-screens
                (list (mr-x-agent-send-test--display "T" 0 0 1728 1117)
                      (mr-x-agent-send-test--display "R" -413 -1440 2560 1440)
                      ;; LUPA replugged: new UUID, portrait.
                      (mr-x-agent-send-test--display "L-NEW" -1493 -1741 1080 1920)
                      ;; Sidecar iPad: unknown UUID, landscape.
                      (mr-x-agent-send-test--display "IPAD" 1728 0 1366 1024)))))
      (should (equal (mapcar #'car got) '("TIBER" "ROMULUS" "LUPA" "NYX")))
      (should (equal (cdr (assoc "ROMULUS" got))
                     '(:x -413 :y -1440 :w 2560 :h 1440)))
      (should (equal (plist-get (cdr (assoc "LUPA" got)) :x) -1493))
      (should-not (assoc "REMUS" got)))))

(ert-deftest mr-x-agent-send-test-resolve-screens-lupa-known ()
  "A LUPA found by UUID is not displaced by an unknown portrait screen."
  (let ((mr-x/agent-send-screens
         '((?2 "LUPA" "L") (?5 "NYX" nil))))
    (let ((got (mr-x/agent-send--resolve-screens
                (list (mr-x-agent-send-test--display "L" 0 0 1080 1920)
                      (mr-x-agent-send-test--display "X" 9 9 1080 1920)))))
      (should (equal (plist-get (cdr (assoc "LUPA" got)) :x) 0))
      (should-not (assoc "NYX" got)))))

(provide 'mr-x-agent-send-tests)
;;; mr-x-agent-send-tests.el ends here
