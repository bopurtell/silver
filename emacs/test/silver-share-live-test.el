;;; silver-share-live-test.el --- Real Silver share interoperability -*- lexical-binding: t; -*-

;; Run through run-live-share.py, which controls real publishing frontends.

(require 'ert)
(require 'cl-lib)
(require 'silver-client)
(require 'silver-share)

(defun silver-share-live--await (start)
  "Return (success . RESULT) or (failure . ERROR) from START."
  (let ((deadline (+ (float-time) 30))
        result)
    (funcall start
             (lambda (value)
               (should-not result)
               (setq result (cons 'success value)))
             (lambda (error)
               (should-not result)
               (setq result (cons 'failure error))))
    (while (and (not result) (< (float-time) deadline))
      (accept-process-output nil 0.05))
    (unless result (ert-fail "Silver share callback timed out"))
    result))

(defun silver-share-live--expected (prefix field)
  (getenv (concat "SILVER_SHARE_" prefix "_" field)))

(defun silver-share-live--find (offers prefix)
  (let ((offer (cl-find (silver-share-live--expected prefix "OFFER_ID")
                        offers :key (lambda (item) (plist-get item :id))
                        :test #'equal)))
    (should offer)
    (should (equal (plist-get offer :root)
                   (silver-share-live--expected prefix "PROJECT_ROOT")))
    (should (equal (format "%s" (plist-get offer :mode))
                   (silver-share-live--expected prefix "MODE")))
    offer))

(defun silver-share-live--connect (offer prefix)
  (let* ((result (silver-share-live--await
                  (lambda (success failure)
                    (silver-share-connect offer success failure))))
         (binding (cdr result)))
    (should (eq (car result) 'success))
    (should (silver-client-binding-p binding))
    (should (equal (silver-client-binding-root binding)
                   (silver-share-live--expected prefix "PROJECT_ROOT")))
    (should (equal (silver-client-binding-endpoint binding)
                   (silver-share-live--expected prefix "ENDPOINT")))
    (should (equal (silver-client-binding-instance-id binding)
                   (silver-share-live--expected prefix "INSTANCE_ID")))
    (should (equal (silver-client-binding-project-id binding)
                   (silver-share-live--expected prefix "PROJECT_ID")))))

(ert-deftest silver-share-live-publication ()
  (let ((control (getenv "SILVER_SHARE_CONTROL")))
    (skip-unless control)
    ;; The same real helper must report an explicitly invalid discovery root
    ;; through FAILURE rather than accidentally falling back to another registry.
    (let ((process-environment (copy-sequence process-environment)))
      (setenv "XDG_RUNTIME_DIR" "relative-runtime-not-allowed")
      (should (eq (car (silver-share-live--await #'silver-share-list))
                  'failure))
      (setenv "XDG_RUNTIME_DIR" (expand-file-name "absent-runtime" control))
      (should (equal (silver-share-live--await #'silver-share-list)
                     '(success))))
    (let* ((result (silver-share-live--await #'silver-share-list))
           (offers (cdr result)))
      (should (eq (car result) 'success))
      (should (= (length offers) 3))
      (let ((live (silver-share-live--find offers "LIVE"))
            (revoked (silver-share-live--find offers "REVOKED"))
            (stale (silver-share-live--find offers "STALE")))
        (silver-share-live--connect live "LIVE")
        (silver-share-live--connect revoked "REVOKED")
        (silver-share-live--connect stale "STALE")
        ;; Keep the actual offered objects in memory while Python withdraws one
        ;; frontend's share and kills a second frontend, leaving its stale file.
        (write-region "" nil (expand-file-name "selected" control))
        (let ((deadline (+ (float-time) 45)))
          (while (and (not (file-exists-p (expand-file-name "withdrawn" control)))
                      (< (float-time) deadline))
            (accept-process-output nil 0.05)))
        (should (file-exists-p (expand-file-name "withdrawn" control)))
        (dolist (offer (list revoked stale))
          (should (eq (car (silver-share-live--await
                            (lambda (success failure)
                              (silver-share-connect offer success failure))))
                      'failure)))
        (let ((fresh (silver-share-live--await #'silver-share-list)))
          (should (eq (car fresh) 'success))
          (should (= (length (cdr fresh)) 1))
          (silver-share-live--connect
           (silver-share-live--find (cdr fresh) "LIVE") "LIVE"))
        ;; Selecting a survivor from the original list must also still work.
        (silver-share-live--connect live "LIVE")))))
