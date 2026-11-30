;;; silver-overview.el --- Silver dashboard test targets -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'silver-data)

(declare-function silver-dashboard-action-current-p "silver-dashboard" (binding row context))

(defvar silver-overview--pending (make-hash-table :test 'equal))
(defvar silver-overview--submission-index 0)

(defun silver-overview--scope (binding)
  (list (silver-client-binding-endpoint binding)
        (silver-client-binding-instance-id binding)
        (silver-client-binding-project-id binding)
        (silver-client-binding-root binding)))

(defun silver-overview--catalog-ready-p (snapshot)
  (and (equal (silver-data--field snapshot "configured") "true")
       (silver-data--option snapshot "discovery_digest")
       (not (silver-data--option snapshot "discovery_job"))
       (not (silver-data--option snapshot "discovery_error"))
       (equal (silver-data--field (silver-data--option snapshot "discovery")
                                  "protocol_version") "1")))

(defun silver-overview--selection (suite cases)
  (list (list "suite" (silver-data--field suite "id"))
        (list "cases" cases)
        (list "seed" (silver-data--field suite "default_seed"))
        (list "parameters"
              (mapcar (lambda (p)
                        (list (silver-data--field p "key")
                              (silver-data--field p "default")))
                      (silver-data--field suite "parameters")))
        (list "asic_inputs" nil)))

(defun silver-overview--rows (binding snapshot)
  (let ((digest (silver-data--option snapshot "discovery_digest"))
        (suites (silver-data--field (silver-data--option snapshot "discovery") "suites"))
        (declarations (silver-data--field snapshot "declarations")))
    (cl-loop for suite in suites append
             (let* ((id (silver-data--field suite "id"))
                    (cases (silver-data--field suite "cases"))
                    (ids (mapcar (lambda (c) (silver-data--field c "id")) cases)))
               (cl-labels
                   ((row (case)
                      (let* ((case-id (and case (silver-data--field case "id")))
                             (selection (silver-overview--selection
                                         suite (if case (list case-id) ids)))
                             (location (and case (silver-data--case-row
                                                  binding id case declarations))))
                        (append
                         (list :id (silver-client-encode (if case
                                                            (list "variant" id case-id)
                                                          (list "suite" id)))
                               :label (if case (concat "  " (silver-data--field case "label"))
                                        (silver-data--field suite "label"))
                               :status "Ready"
                               :detail (format "%s%s · %d case(s) · seed: %s · defaults: %s"
                                               id (if case (concat " / " case-id) "")
                                               (length (silver-data--field selection "cases"))
                                               (silver-data--field selection "seed")
                                               (silver-client-encode
                                                (silver-data--field selection "parameters")))
                               :action (list :scope (silver-overview--scope binding)
                                             :digest digest :selection selection))
                         (when (plist-get location :path)
                           (list :path (plist-get location :path)
                                 :line (plist-get location :line)
                                 :column (plist-get location :column)))))))
                 (when cases
                   (cons (row nil) (mapcar #'row cases))))))))

(defun silver-overview-dashboard-data (binding success failure)
  "Load ordered simulation suite and variant rows from BINDING.
Discover a missing catalog and poll only until it settles.  SUCCESS
receives the rows, including nil for a disabled or empty catalog."
  (let ((deadline (+ (float-time) 35)))
    (cl-labels
        ((read-catalog (operation may-start)
           (silver-data--request
            binding "simulation" operation
            (lambda (snapshot)
              (cond
               ((equal (silver-data--field snapshot "configured") "false")
                (funcall success nil))
               ((silver-data--option snapshot "discovery_job")
                (if (> (float-time) deadline)
                    (funcall failure "Silver test catalog discovery timed out")
                  (run-at-time 0.2 nil #'read-catalog "Get" nil)))
               ((silver-overview--catalog-ready-p snapshot)
                (funcall success (silver-overview--rows binding snapshot)))
               ((silver-data--option snapshot "discovery_error")
                (funcall failure (silver-data--option snapshot "discovery_error")))
               ((silver-data--option snapshot "discovery_digest")
                (funcall failure "Unsupported or missing Silver test catalog"))
               (may-start
                (read-catalog
                 (if (member "simulation-ensure-discovered-v1"
                             (silver-client-binding-capabilities binding))
                     "Ensure_discovered" "Discover")
                 nil))
               (t (funcall failure "No current Silver test catalog"))))
            failure)))
      (read-catalog "Get" t))))

(defun silver-overview--submission-key ()
  (format "emacs-test-%d-%s-%d-%08x"
          (emacs-pid) (format-time-string "%s%N")
          (cl-incf silver-overview--submission-index) (random #x10000000)))

(defun silver-overview--same-selection-p (expected actual)
  (and (equal (silver-data--field expected "suite") (silver-data--field actual "suite"))
       (equal (silver-data--field expected "seed") (silver-data--field actual "seed"))
       (equal (sort (copy-sequence (silver-data--field expected "cases")) #'string<)
              (sort (copy-sequence (silver-data--field actual "cases")) #'string<))
       (equal (sort (copy-sequence (silver-data--field expected "parameters"))
                    (lambda (a b) (string< (car a) (car b))))
              (sort (copy-sequence (silver-data--field actual "parameters"))
                    (lambda (a b) (string< (car a) (car b)))))
       (assoc "asic_inputs" actual)
       (null (silver-data--field actual "asic_inputs"))))

(defun silver-overview--receipt (binding action response)
  (let* ((detail (silver-data--option response "detail"))
         (captured (silver-data--field detail "captured"))
         (id (silver-data--field detail "id"))
         (job (silver-data--field detail "job")))
    (unless (and (stringp id) (not (string-empty-p id))
                 (stringp job) (not (string-empty-p job))
                 (equal (silver-client-binding-root binding)
                        (silver-data--field detail "project_root"))
                 (equal (plist-get action :digest)
                        (silver-data--field captured "discovery_digest"))
                 (silver-overview--same-selection-p
                  (plist-get action :selection) (silver-data--field captured "selection")))
      (error "Silver launch acknowledgement does not match the selected inputs"))
    (format "Accepted · attempt %s · job %s" id job)))

(defun silver-overview-dashboard-launch (binding row success failure)
  "Confirm and launch the exact dashboard ROW; never retry a submission.
SUCCESS receives an acceptance message, FAILURE a diagnostic."
  (let* ((action (plist-get row :action))
         (scope (silver-overview--scope binding)))
    (cond
     ((or (not (equal "Ready" (plist-get row :status)))
          (not (equal scope (plist-get action :scope))))
      (funcall failure "Select a current Silver test suite or variant"))
     ((gethash scope silver-overview--pending)
      (funcall failure "A Silver launch acknowledgement is pending"))
     ((not (yes-or-no-p (format "Run %s (%s)? "
                               (string-trim (plist-get row :label))
                               (plist-get row :detail))))
      (funcall failure "Silver launch cancelled"))
     (t
      (puthash scope t silver-overview--pending)
      (cl-labels
          ((finish (callback message)
             (remhash scope silver-overview--pending)
             (funcall callback message))
           (fail (message) (finish failure message))
           (uncertain (message)
             (fail (concat "Silver launch delivery unconfirmed; refresh Runs: " message))))
        (silver-data--request
         binding "simulation" "Get"
         (lambda (snapshot)
           (let ((live (and (silver-overview--catalog-ready-p snapshot)
                            (cl-find (plist-get row :id)
                                     (silver-overview--rows binding snapshot)
                                     :test #'equal :key (lambda (r) (plist-get r :id))))))
             (if (not (and live (equal action (plist-get live :action))
                           (silver-dashboard-action-current-p binding row nil)))
                 (fail "Silver test catalog or selection changed; refresh and reselect")
               (silver-client-request
                binding "/api/v1/simulation"
                (list (list "project" (silver-client-binding-project-id binding))
                      (list "operation"
                            (list "Launch"
                                  (list "submission_key" (silver-overview--submission-key))
                                  (list "discovery_digest" (plist-get action :digest))
                                  (list "selection" (plist-get action :selection)))))
                (lambda (reply)
                  (pcase reply
                    (`("Ok" ,payload)
                     (condition-case err
                         (finish success (silver-overview--receipt binding action payload))
                       (error (uncertain (error-message-string err)))))
                    (`("Error" ,payload)
                     (let ((message (silver-data--text (silver-data--field payload "message"))))
                       (if (member (silver-data--field payload "kind")
                                   '("Invalid_request" "Unsupported_operation" "Not_found"
                                     "Conflict" "Instance_changed"))
                           (fail (concat "Silver launch rejected: " message))
                         (uncertain message))))
                    (_ (uncertain "Malformed Silver launch acknowledgement"))))
                #'uncertain))))
         #'fail))))))

(provide 'silver-overview)
;;; silver-overview.el ends here
