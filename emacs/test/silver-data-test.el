;;; silver-data-test.el --- Evidence query tests -*- lexical-binding: t; -*-

(require 'ert)
(require 'silver-data)

(defconst silver-data-test--binding
  (make-silver-client-binding :root "/project" :project-id "project"
                              :instance-id "instance"))

(defmacro silver-data-test--with-replies (replies &rest body)
  (declare (indent 1))
  `(let ((remaining ,replies) requests rows failure)
     (cl-letf (((symbol-function 'silver-client-request)
                (lambda (binding path fields success _failure)
                  (should (eq binding silver-data-test--binding))
                  (should (equal (cadr (assoc "project" fields)) "project"))
                  (push (list path (cadr (assoc "operation" fields))) requests)
                  (should remaining)
                  (funcall success (silver-client-parse (pop remaining))))))
       ,@body
       (should-not remaining))))

(defun silver-data-test--load (view context success failure)
  (silver-data-load silver-data-test--binding view context success failure))

(ert-deftest silver-data-runs-use-both-services-and-page-history ()
  (silver-data-test--with-replies
      '("(Ok ((runs (((run ((backend asic) (id run1) (label ())) ) (status completed) (selection ()))))))"
        "(Ok ((attempts (((id sim1) (suite fifo) (lifecycle Finished) (outcome Failed) (seed 7) (created_at date)))) (next_before (sim1))))"
        "(Ok ((attempts (((id sim2) (suite fifo) (lifecycle Running) (outcome Unknown)))) (next_before ())))")
    (silver-data-test--load 'runs nil (lambda (r) (setq rows r))
                            (lambda (e) (setq failure e)))
    (should-not failure)
    (should (equal (mapcar (lambda (r) (plist-get r :id)) rows)
                   '("asic:run1" "simulation:sim1" "simulation:sim2")))
    (should (equal (plist-get (car rows) :status) "completed"))
    (should (string-match-p "outcome: Failed" (plist-get (cadr rows) :detail)))
    (should (equal (car requests)
                   '("/api/v1/simulation" ("History" (("before" ("sim1")) ("limit" "25"))))))))

(ert-deftest silver-data-stage-pin-does-not-infer-completion ()
  (let ((reference '(("backend" "asic") ("id" "old") ("label" nil))))
    (silver-data-test--with-replies
        '("(Ok ((runs (((run ((backend asic) (id other))) (status completed) (stages (((id routing) (name Routing) (status Completed))))) ((run ((backend asic) (id old) (label ()))) (status completed) (selection (((endpoint routing)))) (stages (((id synthesis) (name Synthesis) (status (Unknown unavailable)) (reason (not-observed))))))))))")
      (silver-data-test--load 'stages (list :run reference)
                              (lambda (r) (setq rows r))
                              (lambda (e) (setq failure e)))
      (should-not failure)
      (should (equal (mapcar (lambda (r) (plist-get r :status)) rows)
                     '("Unknown: unavailable" "Unconfirmed" "completed")))
      (should (equal (plist-get (car rows) :label) "Synthesis")))))

(ert-deftest silver-data-stage-missing-pin-fails ()
  (silver-data-test--with-replies '("(Ok ((runs ())))")
    (silver-data-test--load 'stages '(:run (("id" "absent")))
                            (lambda (r) (setq rows r))
                            (lambda (e) (setq failure e)))
    (should-not rows)
    (should (string-match-p "Pinned ASIC run" failure))))

(ert-deftest silver-data-stage-picker-and-checklist-show-exact-selection ()
  (let ((snapshot
         "(Ok ((runs
                 (((run ((backend asic) (id original) (label ())))
                   (status completed)
                   (selection (((flow openroad) (profile fast)
                                (endpoint routing)
                                (chip_target (((chip fifo) (variant wide)))))))
                   (stages (((id routing) (name Routing) (status Completed)))))))))"))
    (silver-data-test--with-replies (list snapshot snapshot)
      (silver-data-test--load 'stages nil (lambda (r) (setq rows r))
                              (lambda (e) (setq failure e)))
      (should-not failure)
      (let ((context (plist-get (car rows) :context))
            (scope (plist-get (car rows) :detail)))
        (dolist (part '("original" "Chip: fifo" "Variant: wide"
                        "Flow: openroad" "Profile: fast"))
          (should (string-match-p part scope)))
        (silver-data-test--load 'stages context (lambda (r) (setq rows r))
                                (lambda (e) (setq failure e)))
        (should-not failure)
        (should (equal (plist-get (car rows) :status) "Completed"))
        (should (string-match-p (regexp-quote scope)
                                (plist-get (car (last rows)) :detail)))))))

(ert-deftest silver-data-runs-retain-simulation-when-asic-unavailable ()
  (silver-data-test--with-replies
      '("(Error ((kind Not_found) (message unavailable)))"
        "(Ok ((configured false) (attempts (((id retained) (suite fifo) (lifecycle Finished) (outcome Passed)))) (next_before ())))")
    (silver-data-test--load 'runs nil (lambda (r) (setq rows r))
                            (lambda (e) (setq failure e)))
    (should-not failure)
    (should (equal (mapcar (lambda (r) (plist-get r :id)) rows)
                   '("asic:unavailable" "simulation:retained")))
    (should (equal (plist-get (car rows) :status) "Unavailable"))
    (should (equal (plist-get (cadr rows) :context)
                   '(:view runs :attempt-id "retained")))))

(ert-deftest silver-data-uncached-test-catalog-is-read-only ()
  (silver-data-test--with-replies
      '("(Ok ((configured true) (discovery ()) (discovery_digest ()) (discovery_job ())))")
    (silver-data-test--load 'tests nil (lambda (r) (setq rows r))
                            (lambda (e) (setq failure e)))
    (should-not rows)
    (should (string-match-p "discover tests in Silver and refresh" failure))
    (should (equal requests '(("/api/v1/simulation" "Get"))))))

(ert-deftest silver-data-test-catalog-declarations-match-suite-and-case ()
  (let ((snapshot
         "(Ok ((configured true)
               (discovery_digest (digest))
               (discovery (((suites
                 (((id fifo) (label FIFO)
                   (cases (((id reset) (label Reset))
                           ((id fill) (label Fill))))))))))
               (declarations
                 (((suite_id other) (case_id reset)
                   (relative_path wrong.ml) (line 2) (column 1))
                  ((suite_id fifo) (case_id reset)
                   (relative_path test/fifo.ml) (line 12) (column 3))))))"))
    (silver-data-test--with-replies (list snapshot snapshot)
      (silver-data-test--load 'tests nil (lambda (r) (setq rows r))
                              (lambda (e) (setq failure e)))
      (should-not failure)
      (should (equal (plist-get (car rows) :context) '(:view tests :suite-id "fifo")))
      (silver-data-test--load 'tests (plist-get (car rows) :context)
                              (lambda (r) (setq rows r)) (lambda (e) (setq failure e)))
      (should-not failure)
      (should (equal (plist-get (car rows) :path) "/project/test/fifo.ml"))
      (should (= (plist-get (car rows) :line) 12))
      (should (= (plist-get (car rows) :column) 3))
      (should-not (plist-get (cadr rows) :path)))))

(ert-deftest silver-data-rpc-error-is-failure ()
  (silver-data-test--with-replies '("(Error ((kind Not_found) (message missing)))")
    (silver-data-test--load 'stages nil (lambda (r) (setq rows r))
                            (lambda (e) (setq failure e)))
    (should-not rows)
    (should (equal failure "missing"))))

;;; silver-data-test.el ends here
