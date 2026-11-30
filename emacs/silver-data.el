;;; silver-data.el --- Silver daemon evidence views -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'subr-x)
(require 'silver-client)

(defun silver-data--field (record key)
  (cadr (assoc key record)))

(defun silver-data--option (record key)
  (car (silver-data--field record key)))

(defun silver-data--text (value)
  (cond ((stringp value) value)
        ((null value) "unknown")
        ((listp value) (mapconcat #'silver-data--text value ": "))
        (t (format "%s" value))))

(defun silver-data--row (id label status detail &optional context)
  (list :id id :label label :status (silver-data--text status)
        :detail detail :context context))

(defun silver-data--request (binding service operation success failure)
  (silver-client-request
   binding (concat "/api/v1/" service)
   (list (list "project" (silver-client-binding-project-id binding))
         (list "operation" operation))
   (lambda (response)
     (condition-case err
         (pcase response
           (`("Ok" ,snapshot) (funcall success snapshot))
           (`("Error" ,data)
            (funcall failure (silver-data--text
                              (silver-data--field data "message"))))
           (_ (funcall failure "Malformed Silver response")))
       (error (funcall failure (error-message-string err)))))
   failure))

(defun silver-data--asic-scope (run)
  (let* ((reference (silver-data--field run "run"))
         (selection (silver-data--option run "selection"))
         (target (silver-data--option selection "chip_target")))
    (mapconcat #'identity
               (delq nil
                     (list (format "ASIC run: %s" (silver-data--field reference "id"))
                           (when target
                             (format "Chip: %s / Variant: %s"
                                     (silver-data--field target "chip")
                                     (silver-data--field target "variant")))
                           (when selection
                             (format "Flow: %s / Profile: %s"
                                     (silver-data--field selection "flow")
                                     (silver-data--field selection "profile")))
                           (when-let ((reason (silver-data--option run "error")))
                             (format "Error: %s" reason))))
               " · ")))

(defun silver-data--asic-run-row (run)
  (let* ((reference (silver-data--field run "run"))
         (id (silver-data--field reference "id")))
    (silver-data--row
     (concat "asic:" id)
     (or (silver-data--option reference "label") id)
     (silver-data--field run "status")
     (silver-data--asic-scope run)
     (list :view 'stages :run reference))))

(defun silver-data--simulation-row (attempt)
  (let ((id (silver-data--field attempt "id")))
    (silver-data--row
     (concat "simulation:" id) (silver-data--field attempt "suite")
     (silver-data--field attempt "lifecycle")
     (format "Simulation %s · outcome: %s · seed: %s · %s"
             id (silver-data--field attempt "outcome")
             (silver-data--field attempt "seed")
             (silver-data--field attempt "created_at"))
     (list :view 'runs :attempt-id id))))

(defun silver-data--history (binding operation seen rows success failure)
  (silver-data--request
   binding "simulation" operation
   (lambda (snapshot)
     (let ((cursor (silver-data--option snapshot "next_before"))
           (history-error (silver-data--option snapshot "history_error"))
           (all (append rows (mapcar #'silver-data--simulation-row
                                     (silver-data--field snapshot "attempts")))))
       (cond
        (history-error (funcall failure history-error))
        ((null cursor) (funcall success all))
        ((member cursor seen) (funcall failure "Repeated Silver history cursor"))
        (t (silver-data--history
            binding (list "History" (list (list "before" (list cursor))
                                          (list "limit" "25")))
            (cons cursor seen) all success failure)))))
   failure))

(defun silver-data--runs (binding context success failure)
  (if-let ((attempt (plist-get context :attempt-id)))
      (silver-data--request
       binding "simulation" (list "Observe" attempt)
       (lambda (snapshot)
         (let ((detail (silver-data--option snapshot "detail")))
           (unless (equal attempt (silver-data--field detail "id"))
             (error "Selected simulation attempt unavailable"))
           (funcall success
                    (cons
                     (silver-data--row
                      (concat "attempt:" attempt) attempt
                      (silver-data--field detail "lifecycle")
                      (format "Outcome: %s · %s"
                              (silver-data--field detail "outcome")
                              (or (silver-data--option detail "diagnostic") "")))
                     (mapcar
                      (lambda (case-result)
                        (let ((id (silver-data--field case-result "case_id")))
                          (silver-data--row
                           (concat "case:" id) id
                           (silver-data--field case-result "status")
                           (or (silver-data--option case-result "message") ""))))
                      (silver-data--field detail "cases"))))))
       failure)
    (silver-data--request
     binding "asic" "Get"
     (lambda (snapshot)
       (let ((rows (mapcar #'silver-data--asic-run-row
                           (silver-data--field snapshot "runs"))))
         (silver-data--history binding "Get" nil rows success failure)))
      (lambda (asic-error)
        (silver-data--history
         binding "Get" nil
         (list (silver-data--row "asic:unavailable" "ASIC runs" "Unavailable"
                                (silver-data--text asic-error)))
         success
         (lambda (simulation-error)
           (funcall failure (format "ASIC: %s; simulation: %s"
                                    asic-error simulation-error))))))))

(defun silver-data--stage-rows (run)
  ;; Only explicit stage observations supply statuses.  Aggregate completion,
  ;; acceptance and process status cannot provide stage evidence.
  (let* ((stages (silver-data--field run "stages"))
         (selection (silver-data--option run "selection"))
         (endpoint (silver-data--field selection "endpoint"))
         (rows
          (mapcar
           (lambda (stage)
             (let* ((id (silver-data--field stage "id"))
                    (duplicate (> (cl-count id stages :test #'equal
                                            :key (lambda (s) (silver-data--field s "id"))) 1)))
               (silver-data--row
                (concat "stage:" id) (silver-data--field stage "name")
                (if duplicate "Unknown" (silver-data--field stage "status"))
                (if duplicate "Conflicting stage observations"
                  (or (silver-data--option stage "reason") "")))))
           (cl-remove-duplicates stages :test #'equal
                                 :key (lambda (stage) (silver-data--field stage "id"))))))
    (unless (or (null endpoint)
                (cl-find endpoint stages :test #'equal
                         :key (lambda (stage) (silver-data--field stage "id"))))
      (setq rows (append rows
                         (list (silver-data--row
                                (concat "endpoint:" endpoint) endpoint "Unconfirmed"
                                "Requested endpoint; no explicit stage observation")))))
    (append rows
            (unless rows
              (list (silver-data--row "stages:unavailable" "Stages" "Unknown"
                                     "No explicit stage observations reported")))
            (list (silver-data--row
                   "process" "Process" (silver-data--field run "status")
                   (concat "Process observation; not stage evidence. "
                           (silver-data--asic-scope run)))))))

(defun silver-data--stages (binding context success failure)
  (let ((reference (plist-get context :run)))
    (silver-data--request
     binding "asic" "Get"
     (lambda (snapshot)
       (let ((runs (silver-data--field snapshot "runs")))
         (if reference
             (let ((matches (cl-remove-if-not
                             (lambda (run)
                               (equal reference (silver-data--field run "run")))
                             runs)))
               (unless (= (length matches) 1)
                 (error "Pinned ASIC run unavailable or ambiguous"))
               (funcall success (silver-data--stage-rows (car matches))))
           (funcall success (mapcar #'silver-data--asic-run-row runs)))))
     failure)))

(defun silver-data--positive-integer (value)
  (when (and (stringp value) (string-match-p "\\`[1-9][0-9]*\\'" value))
    (string-to-number value)))

(defun silver-data--case-row (binding suite case declarations)
  (let* ((id (silver-data--field case "id"))
         (matches
          (cl-remove-if-not
           (lambda (decl)
             (and (equal suite (silver-data--field decl "suite_id"))
                  (equal id (silver-data--field decl "case_id"))))
           declarations))
         (decl (and (= (length matches) 1) (car matches)))
         (path (silver-data--field decl "relative_path"))
         (line (silver-data--positive-integer (silver-data--field decl "line")))
         (column (silver-data--positive-integer (silver-data--field decl "column")))
         (row (silver-data--row (concat "case:" id)
                                (silver-data--field case "label") "Declared" id)))
    (if (and (stringp path) (not (string-empty-p path))
             (not (file-remote-p path)) (not (file-name-absolute-p path))
             (not (member ".." (split-string path "/"))) line column)
        (append row (list :path (expand-file-name path (silver-client-binding-root binding))
                          :line line :column column))
      row)))

(defun silver-data--test-rows (binding context snapshot)
  (let* ((suite-id (plist-get context :suite-id))
         (discovery (silver-data--option snapshot "discovery"))
         (suites (silver-data--field discovery "suites")))
    (if suite-id
        (let ((suite (cl-find suite-id suites :test #'equal
                              :key (lambda (s) (silver-data--field s "id")))))
          (unless suite (error "Selected suite is no longer in the catalog"))
          (mapcar (lambda (case)
                    (silver-data--case-row binding suite-id case
                                           (silver-data--field snapshot "declarations")))
                  (silver-data--field suite "cases")))
      (mapcar
       (lambda (suite)
         (let ((id (silver-data--field suite "id")))
           (silver-data--row
            (concat "suite:" id) (silver-data--field suite "label") "Declared"
            (format "%s · %d cases" id (length (silver-data--field suite "cases")))
            (list :view 'tests :suite-id id))))
       suites))))

(defun silver-data--tests (binding context success failure)
  (silver-data--request
   binding "simulation" "Get"
   (lambda (snapshot)
     (cond
      ((equal (silver-data--field snapshot "configured") "false")
       (funcall success nil))
      ((silver-data--option snapshot "discovery_error")
       (funcall failure
                (format "%s; discover tests in Silver and refresh"
                        (silver-data--option snapshot "discovery_error"))))
      ((silver-data--option snapshot "discovery_digest")
       (funcall success (silver-data--test-rows binding context snapshot)))
      ((silver-data--option snapshot "discovery_job")
       (funcall success
                (list (silver-data--row "discovering" "Test catalog" "Pending"
                                       "Discovery pending; refresh when complete"))))
      (t (funcall failure "No cached test catalog; discover tests in Silver and refresh"))))
   failure))

;;;###autoload
(defun silver-data-load (binding view context success failure)
  "Load VIEW from BINDING, calling SUCCESS with rows or FAILURE with a message.
CONTEXT is nil, or a row's drilldown plist: :run holds the exact ASIC
run reference; :attempt-id and :suite-id select simulation evidence
and test catalog entries respectively.  :view identifies the target view."
  (pcase view
    ('runs (silver-data--runs binding context success failure))
    ('stages (silver-data--stages binding context success failure))
    ('tests (silver-data--tests binding context success failure))
    (_ (funcall failure (format "Unknown Silver view: %s" view)))))

(provide 'silver-data)
;;; silver-data.el ends here
