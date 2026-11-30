;;; silver-overview-test.el --- Dashboard tests -*- lexical-binding: t; -*-

(require 'ert)
(require 'silver-overview)

(defconst silver-overview-test--binding
  (make-silver-client-binding :endpoint "http://127.0.0.1:8080"
                              :root "/project" :project-id "project"
                              :instance-id "instance"))

(defconst silver-overview-test--snapshot
  (silver-client-parse
   "((configured true) (discovery_digest (digest))
     (discovery (((protocol_version 1)
                  (suites (((id fifo) (label FIFO)
                            (cases (((id b) (label B)) ((id a) (label A))))
                            (parameters (((key cycles) (label Cycles)
                                          (default 32) (choices ()))))
                            (default_seed 42))
                           ((id mem) (label Memory)
                            (cases (((id a) (label A))))
                            (parameters ()) (default_seed 99)))))))
     (declarations (((suite_id fifo) (case_id a) (relative_path src/test.ml)
                     (line 3) (column 5)))))"))

(defmacro silver-overview-test--with-rpc (&rest body)
  `(let ((binding silver-overview-test--binding)
         (silver-overview--pending (make-hash-table :test 'equal))
         requests rows failure accepted
         (replies nil)
         (confirmed t)
         (current t))
     (cl-letf (((symbol-function 'silver-client-request)
                (lambda (actual path fields success fail)
                  (should (eq actual binding))
                  (should (equal path "/api/v1/simulation"))
                  (should (equal (silver-data--field fields "project") "project"))
                  (push (silver-data--field fields "operation") requests)
                  (should replies)
                  (let ((reply (pop replies)))
                    (if (stringp reply) (funcall fail reply)
                      (funcall success reply)))))
               ((symbol-function 'yes-or-no-p) (lambda (_) confirmed))
               ((symbol-function 'silver-dashboard-action-current-p)
                (lambda (_binding _row _context) current))
               ((symbol-function 'run-at-time)
                (lambda (_delay _repeat callback &rest args)
                  (apply callback args))))
       ,@body
       (should-not replies))))

(ert-deftest silver-overview-catalog-order-defaults-and-source ()
  (silver-overview-test--with-rpc
   (setq replies (list (list "Ok" silver-overview-test--snapshot)))
   (silver-overview-dashboard-data binding (lambda (r) (setq rows r))
                                  (lambda (e) (setq failure e)))
   (should-not failure)
   (should (equal (mapcar (lambda (r) (plist-get r :id)) rows)
                  '("(suite fifo)" "(variant fifo b)" "(variant fifo a)"
                    "(suite mem)" "(variant mem a)")))
   (should (equal (plist-get (nth 2 rows) :path) "/project/src/test.ml"))
   (should (= (plist-get (nth 2 rows) :line) 3))
   (should (equal
            (plist-get (plist-get (car rows) :action) :selection)
            '(("suite" "fifo") ("cases" ("b" "a")) ("seed" "42")
              ("parameters" (("cycles" "32"))) ("asic_inputs" nil))))
   (should (equal requests '("Get")))))

(ert-deftest silver-overview-discovers-and-polls-legacy-catalog ()
  (silver-overview-test--with-rpc
   (setq replies
         (list '("Ok" (("configured" "true")))
               '("Ok" (("configured" "true") ("discovery_job" ("job"))))
               (list "Ok" silver-overview-test--snapshot)))
   (silver-overview-dashboard-data binding (lambda (r) (setq rows r))
                                  (lambda (e) (setq failure e)))
   (should-not failure)
   (should (= (length rows) 5))
   (should (equal (reverse requests) '("Get" "Discover" "Get")))))

(ert-deftest silver-overview-uses-negotiated-ensure-discovered ()
  (silver-overview-test--with-rpc
   (setq binding (copy-silver-client-binding binding))
   (setf (silver-client-binding-capabilities binding)
         '("simulation-ensure-discovered-v1"))
   (setq replies (list '("Ok" (("configured" "true")))
                       (list "Ok" silver-overview-test--snapshot)))
   (silver-overview-dashboard-data binding (lambda (r) (setq rows r))
                                  (lambda (e) (setq failure e)))
   (should-not failure)
   (should (= (length rows) 5))
   (should (equal (reverse requests) '("Get" "Ensure_discovered")))))

(ert-deftest silver-overview-disabled-and-empty ()
  (silver-overview-test--with-rpc
   (setq replies '(("Ok" (("configured" "false")))
                   ("Ok" (("configured" "true") ("discovery_digest" ("digest"))
                          ("discovery" ((("protocol_version" "1") ("suites" nil))))))))
   (dotimes (_ 2)
     (setq rows t)
     (silver-overview-dashboard-data binding (lambda (r) (setq rows r))
                                    (lambda (e) (setq failure e)))
     (should-not rows)
     (should-not failure))
   (should (equal requests '("Get" "Get")))))

(ert-deftest silver-overview-launch-confirmation-and-stale-guard ()
  (silver-overview-test--with-rpc
   (let ((row (car (silver-overview--rows binding silver-overview-test--snapshot))))
     (setq confirmed nil)
     (silver-overview-dashboard-launch binding row (lambda (a) (setq accepted a))
                                      (lambda (e) (setq failure e)))
     (should-not requests)
     (should (string-match-p "cancelled" failure))
     (setq confirmed t current nil
           replies (list (list "Ok" silver-overview-test--snapshot)))
     (silver-overview-dashboard-launch binding row (lambda (a) (setq accepted a))
                                      (lambda (e) (setq failure e)))
     (should (equal requests '("Get")))
     (should (string-match-p "changed" failure))
     (should-not accepted))))

(ert-deftest silver-overview-launch-changed-catalog-and-pending-guard ()
  (silver-overview-test--with-rpc
   (let* ((row (car (silver-overview--rows binding silver-overview-test--snapshot)))
          (changed (copy-tree silver-overview-test--snapshot))
          (scope (silver-overview--scope binding)))
     (setf (cadr (assoc "discovery_digest" changed)) '("different"))
     (puthash scope t silver-overview--pending)
     (silver-overview-dashboard-launch binding row (lambda (a) (setq accepted a))
                                      (lambda (e) (setq failure e)))
     (should-not requests)
     (should (string-match-p "pending" failure))
     (remhash scope silver-overview--pending)
     (setq replies (list (list "Ok" changed)))
     (silver-overview-dashboard-launch binding row (lambda (a) (setq accepted a))
                                      (lambda (e) (setq failure e)))
     (should (equal requests '("Get")))
     (should (string-match-p "changed" failure))
     (should-not accepted)
     (should-not (gethash scope silver-overview--pending)))))

(ert-deftest silver-overview-launch-variant-and-fresh-key-no-retry ()
  (silver-overview-test--with-rpc
   (let* ((row (nth 2 (silver-overview--rows binding silver-overview-test--snapshot)))
          (selection (plist-get (plist-get row :action) :selection))
          (receipt (list "Ok"
                         (list
                          (list "detail"
                                (list
                                 (list (list "id" "attempt")
                                       (list "job" "job")
                                       (list "project_root" "/project")
                                       (list "captured"
                                             (list (list "discovery_digest" "digest")
                                                   (list "selection" selection))))))))))
     (setq replies (list (list "Ok" silver-overview-test--snapshot) receipt
                         (list "Ok" silver-overview-test--snapshot) "connection lost"))
     (silver-overview-dashboard-launch binding row (lambda (a) (setq accepted a))
                                      (lambda (e) (setq failure e)))
     (should-not failure)
     (should (string-match-p "Accepted.*attempt attempt" accepted))
     (let ((first (car requests)))
       (should (equal (car first) "Launch"))
       (should (equal (silver-data--field (cdr first) "selection") selection))
       (should (equal (silver-data--field selection "cases") '("a")))
       (silver-overview-dashboard-launch binding row (lambda (a) (setq accepted a))
                                        (lambda (e) (setq failure e)))
       (should (string-match-p "delivery unconfirmed" failure))
       (should (= 4 (length requests)))
       (should-not (equal (silver-data--field (cdr first) "submission_key")
                          (silver-data--field (cdar requests) "submission_key")))))))

(provide 'silver-overview-test)
;;; silver-overview-test.el ends here
