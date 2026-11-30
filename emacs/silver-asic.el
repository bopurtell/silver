;;; silver-asic.el --- ASIC dashboard evidence and launches -*- lexical-binding: t; -*-

(require 'silver-data)

(declare-function silver-dashboard-action-current-p "silver" (binding row selection))
(declare-function silver-client-binding-capabilities "silver-client" (binding))

(defconst silver-asic--context "emacs-dashboard-v1")

(defun silver-asic--capable (binding capability)
  (member capability (silver-client-binding-capabilities binding)))

(defun silver-asic--request (binding operation success failure &optional plain)
  (silver-data--request
   binding "asic"
   (if plain operation
     (list "In_context" (list "context" silver-asic--context)
           '("initial_target" nil) (list "operation" operation)))
   success failure))

(defun silver-asic--operation (snapshot kind)
  (cl-find kind (silver-data--field snapshot "operations") :test #'equal
           :key (lambda (op) (silver-data--field op "key"))))

(defun silver-asic--machine-sexp (value)
  ;; Sexplib's machine form separates adjacent unquoted atoms only.
  (if (stringp value) (silver-client-encode value)
    (let ((previous nil) (parts nil))
      (dolist (item value)
        (let ((encoded (silver-asic--machine-sexp item)))
          (when (and previous (not (string-prefix-p "(" encoded))
                     (not (string-prefix-p "\"" encoded)))
            (push " " parts))
          (push encoded parts)
          (setq previous (and (stringp item) (not (string-prefix-p "\"" encoded))))))
      (concat "(" (apply #'concat (nreverse parts)) ")"))))

(defun silver-asic--poll (binding snapshot kind receipt remaining success failure)
  (let* ((op (silver-asic--operation snapshot kind))
         (problem (silver-data--option op "error")))
    (cond
     ((funcall receipt snapshot) (funcall success snapshot))
     (problem (funcall failure problem))
     ((member (silver-data--field op "state") '("failed" "detached" "cancelled"))
      (funcall failure (format "ASIC %s failed" kind)))
     ((<= remaining 0) (funcall failure (format "ASIC %s unconfirmed; refresh" kind)))
     (t (run-at-time
         0.5 nil
         (lambda ()
           (silver-asic--request
            binding "Get"
            (lambda (next) (silver-asic--poll binding next kind receipt (1- remaining)
                                             success failure))
            failure)))))))

(defun silver-asic--catalog (binding success failure)
  (silver-asic--request
   binding "Get"
   (lambda (snapshot)
     (if (or (equal (silver-data--field snapshot "configured") "false")
             (silver-data--field snapshot "flows")
             (equal (silver-data--field (silver-asic--operation snapshot "discover") "state")
                    "completed"))
         (funcall success snapshot)
       (let ((operation (if (silver-asic--capable binding "asic-ensure-discovered-v1")
                            "Ensure_discovered" "Discover")))
         (silver-asic--request
          binding operation
          (lambda (next)
            (silver-asic--poll
             binding next "discover"
             (lambda (s) (or (silver-data--field s "flows")
                             (equal (silver-data--field (silver-asic--operation s "discover") "state")
                                    "completed")))
             60 success failure))
          failure)))) failure))

(defun silver-asic--selection (flow profile endpoint target)
  (append `(("flow" ,flow) ("profile" ,profile) ("endpoint" ,endpoint) ("assignments" nil))
          (when target (list (list "chip_target" target)))))

(defun silver-asic--scope (selection)
  (mapcar (lambda (key) (silver-data--field selection key)) '("chip_target" "flow" "profile")))

(defun silver-asic--flow-rows (catalog available)
  (let ((default (silver-data--option catalog "catalog_default"))
        (target (silver-data--field catalog "chip_target")))
    (mapcar
     (lambda (flow)
       (let* ((id (silver-data--field flow "id"))
              (active (equal id (silver-data--field default "flow")))
              (profile (if active (silver-data--field default "profile")
                         (silver-data--field flow "default_profile")))
              (endpoints (silver-data--field flow "fresh_stage_endpoints"))
              (endpoint (if (member "synthesis" endpoints) "synthesis" (car endpoints)))
              (settings (when (member profile (silver-data--field flow "profiles"))
                          (silver-asic--selection id profile endpoint target))))
         (list :id id :label id :active active :settings settings :endpoints endpoints
               :status (if (and available settings endpoint) "Launchable" "Reported")
               :detail (format "Profile: %s · endpoints: %s%s" profile
                               (or (and endpoints (string-join endpoints ", ")) "not advertised")
                               (if available "" " · source preparation unavailable"))
               :action (and available endpoint settings))))
     (silver-data--field catalog "flows"))))

(defun silver-asic--active (rows selection)
  (if selection
      (let ((row (cl-find (plist-get selection :id) rows :test #'equal
                          :key (lambda (r) (plist-get r :id)))))
        (when (equal (plist-get row :settings) (plist-get selection :settings)) row))
    (let ((defaults (cl-remove-if-not (lambda (row) (plist-get row :active)) rows)))
      (when (= (length defaults) 1) (car defaults)))))

(defun silver-asic--time (text)
  (when (stringp text)
    (condition-case nil (date-to-time text) (error nil))))

(defun silver-asic--latest (snapshot settings)
  ;; Run registry order reflects updates. Compare producer start/reservation times.
  (let ((scope (silver-asic--scope settings)) candidates
        (runs (silver-data--field snapshot "runs"))
        (workflows (silver-data--field snapshot "workflows")))
    (when settings
      (dolist (run runs)
        (let* ((reference (silver-data--field run "run"))
               (linked (and reference
                            (cl-remove-if-not
                             (lambda (w) (equal reference (silver-data--option w "run")))
                             workflows)))
               (workflow (and (= (length linked) 1) (car linked)))
               (observed (or (silver-data--option run "selection")
                             (silver-data--field (silver-data--field workflow "intent") "selection"))))
          (when (equal scope (silver-asic--scope observed))
            (push (cons (or (silver-asic--time (silver-data--option
                                               (silver-data--option run "execution_timing") "started_at"))
                            (silver-asic--time (silver-data--field workflow "created_at")))
                        (list run workflow))
                  candidates))))
      (dolist (workflow workflows)
        (let ((intent (silver-data--field workflow "intent")))
          (when (and (equal scope (silver-asic--scope (silver-data--field intent "selection")))
                     (equal (silver-data--field intent "elaboration_only") "false")
                     (not (cl-find (silver-data--option workflow "run") runs :test #'equal
                                   :key (lambda (r) (silver-data--field r "run")))))
            (push (cons (silver-asic--time (silver-data--field workflow "created_at"))
                        (list nil workflow)) candidates)))))
    (cond ((null candidates) (list nil "No matching ASIC run"))
          ((= (length candidates) 1)
           (list (cadar candidates) "No physical stage evidence" (caddar candidates)))
          ((cl-some (lambda (c) (null (car c))) candidates)
           (list nil "Latest matching ASIC run ambiguous (missing start time)"))
          (t (setq candidates (sort candidates (lambda (a b) (time-less-p (car b) (car a)))))
             (if (time-equal-p (caar candidates) (caadr candidates))
                 (list nil "Latest matching ASIC run ambiguous")
               (list (cadar candidates) "No physical stage evidence" (caddar candidates)))))))

(defun silver-asic--elaboration-row (workflow)
  (let* ((status (silver-data--field workflow "elaboration_status"))
         (phase (silver-data--field workflow "phase"))
         (job (silver-data--option workflow (if (equal phase "Building") "build_job" "emission_job"))))
    (list :id "preparation:elaboration" :label "Elaboration"
          :status (cond ((equal status "completed") "Completed")
                        ((member status '("build_failed" "emission_failed")) "Failed")
                        ((equal status "cancelled") "Cancelled")
                        ((equal status "interrupted") "Interrupted")
                        ((member status '("building" "emitting"))
                         (cond ((equal "true" (silver-data--field workflow "cancel_requested")) "Cancelling")
                               ((or (null job) (equal "Queued" (silver-data--field job "state"))) "Pending")
                               (t "Running")))
                        (t "Unknown"))
          :detail (or (silver-data--option workflow "error") "Linked source preparation workflow")
          :action nil)))

(defun silver-asic--stage-rows (snapshot active)
  (let* ((settings (plist-get active :settings))
         (latest (silver-asic--latest snapshot settings))
         (run (car latest))
         (workflow (nth 2 latest))
         (target (silver-data--option settings "chip_target"))
         (observations (silver-data--field run "stages"))
         (endpoint (silver-data--field (or (silver-data--option run "selection")
                                          (silver-data--field (silver-data--field workflow "intent") "selection"))
                                      "endpoint"))
         (ids (delete-dups (append (copy-sequence (plist-get active :endpoints))
                                   (mapcar (lambda (s) (silver-data--field s "id")) observations)
                                   (when endpoint (list endpoint))))))
    (append
     (list (list :id "scope" :label "Active ASIC scope" :status (if settings "Selected" "Unknown")
                 :detail (if settings
                             (format "%s / %s · %s · %s"
                                     (silver-data--field settings "flow")
                                     (silver-data--field settings "profile")
                                     (if target
                                         (format "Chip %s / Variant %s" (silver-data--field target "chip")
                                                 (silver-data--field target "variant"))
                                       "Legacy target")
                                     (cond (run (format "Run %s" (silver-data--field (silver-data--field run "run") "id")))
                                           (workflow (format "Workflow %s" (silver-data--field workflow "id")))
                                           (t (cadr latest))))
                           "No active catalog flow/profile")
                 :action nil))
     (when workflow (list (silver-asic--elaboration-row workflow)))
     (mapcar
     (lambda (id)
       (let* ((matches (cl-remove-if-not (lambda (s) (equal id (silver-data--field s "id"))) observations))
              (stage (and (= (length matches) 1) (car matches)))
              (action (and (plist-get active :action) (member id (plist-get active :endpoints))
                           (silver-asic--selection (silver-data--field settings "flow")
                                                   (silver-data--field settings "profile") id
                                                   (silver-data--field settings "chip_target")))))
         (list :id id :label (or (silver-data--field stage "name") (capitalize id))
               :status (cond ((> (length matches) 1) "Unknown")
                             (stage (silver-data--text (silver-data--field stage "status")))
                             ((equal id endpoint) "Unconfirmed") (t "Unknown"))
               :detail (concat (cond ((> (length matches) 1) "Conflicting stage observations")
                                     (stage (or (silver-data--option stage "reason") "Explicit stage observation"))
                                     ((equal id endpoint) "Requested endpoint; no stage observation")
                                     (t (cadr latest)))
                               (if action " · Fresh launch available" " · No advertised fresh launch"))
               :action action))) ids))))

(defun silver-asic--with-catalog (binding success failure)
  (silver-asic--catalog
   binding
   (lambda (catalog)
     (if (and (equal (silver-data--field catalog "configured") "true")
              (silver-asic--capable binding "source-bundle-preparation-v1"))
         (silver-data--request binding "preparation" "Get"
                               (lambda (p) (funcall success catalog
                                                    (equal (silver-data--field p "availability") "Available")))
                               (lambda (_) (funcall success catalog nil)))
       (funcall success catalog nil))) failure))

(defun silver-asic-dashboard-data (binding tile selection success failure)
  "Load TILE rows using the selected flow or the declared catalog default."
  (if (not (silver-asic--capable binding "asic"))
      (funcall failure "Daemon does not advertise ASIC support")
    (silver-asic--with-catalog
     binding
     (lambda (catalog available)
       (let ((rows (silver-asic--flow-rows catalog available)))
         (if (or (eq tile 'flows) (equal (silver-data--field catalog "configured") "false"))
             (funcall success rows)
           (silver-asic--request binding "Get"
                                 (lambda (snapshot)
                                   (funcall success (silver-asic--stage-rows snapshot
                                                                             (silver-asic--active rows selection))))
                                 failure t)))) failure)))

(defun silver-asic--acknowledge (snapshot key settings identity stage success failure)
  (let* ((matches (cl-remove-if-not (lambda (w) (equal key (silver-data--field w "key")))
                                    (silver-data--field snapshot "workflows")))
         (workflow (and (= (length matches) 1) (car matches)))
         (intent (silver-data--field workflow "intent"))
         (id (silver-data--field workflow "id")))
    (if (and (stringp id) (not (string-empty-p id))
             (equal settings (silver-data--field intent "selection"))
             (equal "false" (silver-data--field intent "elaboration_only"))
             (if stage (equal identity (silver-data--field intent "id"))
               (equal identity (silver-data--option intent "expected_plan_identity"))))
        (funcall success (format "Reserved ASIC workflow %s%s" id
                                 (if-let ((run (silver-data--option workflow "run")))
                                     (format " · run %s" (silver-data--field run "id")) "")))
      (funcall failure "ASIC submission unconfirmed; consult Silver history"))))

(defun silver-asic--submit (binding row selection settings stage receipt success failure)
  (let* ((identity (silver-data--field receipt (if stage "id" "plan_identity")))
         (key (concat "emacs-" (secure-hash 'sha256 (format "%s:%s:%s" (current-time) (emacs-pid) (random)))))
         (field (if stage "fresh_intent" "preview")))
    (if (not (silver-dashboard-action-current-p binding row selection))
        (funcall failure "ASIC action superseded")
      (silver-asic--request
       binding "Get"
       (lambda (snapshot)
         (cond
          ((not (equal receipt (silver-data--option snapshot field)))
           (funcall failure "ASIC preparation superseded"))
          ((not (let* ((rows (silver-asic--flow-rows snapshot t))
                       (flow (silver-asic--active rows (if stage selection row))))
                  (and (equal (silver-asic--scope settings)
                              (silver-asic--scope (plist-get flow :settings)))
                       (member (silver-data--field settings "endpoint") (plist-get flow :endpoints)))))
           (funcall failure "ASIC launch catalog changed; refresh"))
          ((not (silver-dashboard-action-current-p binding row selection))
           (funcall failure "ASIC action superseded"))
          (t
           (silver-asic--request
            binding (if stage `("Launch_fresh" ("key" ,key) ("intent_id" ,identity))
                      `("Run" ("key" ,key) ("preview" ,receipt)))
            (lambda (reply) (silver-asic--acknowledge reply key settings identity stage success failure))
            (lambda (message) (funcall failure (concat "ASIC submission unconfirmed; consult Silver history: " message)))))))
       failure))))

(defun silver-asic--review (binding row selection settings stage snapshot success failure)
  (let* ((receipt (silver-data--option snapshot (if stage "fresh_intent" "preview")))
         (identity (silver-data--field receipt (if stage "id" "plan_identity"))))
    (cond
     ((not (and (stringp identity) (not (string-empty-p identity))
                (equal settings (silver-data--field receipt "selection"))
                (if stage (and (equal "false" (silver-data--field receipt "elaboration_only"))
                               (null (silver-data--field receipt "expected_plan_identity")))
                  (stringp (silver-data--field receipt "plan_json")))))
      (funcall failure "ASIC preparation did not match requested settings"))
     ((not (silver-dashboard-action-current-p binding row selection))
      (funcall failure "ASIC action superseded"))
     (t
      (let ((approved
             (condition-case nil
                 (if stage
                     (yes-or-no-p (format "Launch fresh ASIC stage with %s? " (silver-client-encode settings)))
                   (save-window-excursion
                     (with-current-buffer (get-buffer-create "*Silver ASIC Preview*")
                       (let ((inhibit-read-only t))
                         (erase-buffer)
                         (insert (silver-client-encode settings) "\n\nPlan identity: " identity "\n\n"
                                 (silver-data--field receipt "plan_json"))
                         (goto-char (point-min)) (special-mode))
                       (display-buffer (current-buffer)))
                     (yes-or-no-p "Launch the reviewed ASIC plan? ")))
               (quit nil))))
        (if approved (silver-asic--submit binding row selection settings stage receipt success failure)
          (funcall failure "ASIC launch cancelled")))))))

(defun silver-asic-dashboard-launch (binding tile row selection success failure)
  "Prepare and explicitly confirm a fresh action captured from ROW."
  (let ((settings (plist-get row :action)) (stage (eq tile 'stages)))
    (if (not (and settings (silver-asic--capable binding "asic")
                  (silver-asic--capable binding "source-bundle-preparation-v1")))
        (funcall failure "No advertised ASIC launch for this row")
      (silver-asic--with-catalog
       binding
       (lambda (catalog available)
         (let* ((flows (silver-asic--flow-rows catalog available))
                (flow (if stage (silver-asic--active flows selection)
                        (silver-asic--active flows row))))
           (if (not (and (plist-get flow :action)
                         (equal (silver-asic--scope settings)
                                (silver-asic--scope (plist-get flow :action)))
                         (member (silver-data--field settings "endpoint") (plist-get flow :endpoints))
                         (silver-dashboard-action-current-p binding row selection)))
               (funcall failure "ASIC launch settings changed; refresh")
             (silver-asic--request
              binding (if stage `("Stage_fresh" ("selection" ,settings) ("elaboration_only" "false")
                                   ("expected_plan_identity" nil))
                        (list "Plan" settings))
              (lambda (snapshot)
                (if stage (silver-asic--review binding row selection settings stage snapshot success failure)
                  (silver-asic--poll
                   binding snapshot
                   (concat "plan:" (secure-hash 'sha256 (silver-asic--machine-sexp settings)))
                   (lambda (s) (silver-data--option s "preview")) 60
                   (lambda (s) (silver-asic--review binding row selection settings stage s success failure))
                   failure))) failure)))) failure))))

(provide 'silver-asic)
;;; silver-asic.el ends here
