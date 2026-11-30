;;; silver-share.el --- Discover live Silver editor shares -*- lexical-binding: t; -*-

(require 'silver-client)
(require 'json)

(defconst silver-share--helper
  (expand-file-name "silver-share-fs.py" (file-name-directory (or load-file-name buffer-file-name))))

(defun silver-share--safe-text-p (text)
  (and (stringp text) (<= 1 (string-bytes text) 4096)
       (not (string-match-p "[\x00-\x1f\x7f]" text))))

(defun silver-share--offer (publication)
  (pcase-let* ((record (silver-client-parse
                       (decode-coding-string (base64-decode-string (alist-get 'body publication))
                                             'utf-8-unix)))
               (`(,version ,fields) record)
               (id (silver-client-field fields "offer_id"))
               (instance (silver-client-field fields "instance_id"))
               (project (silver-client-field fields "project_id"))
               (root (silver-client-field fields "project_root"))
               (mode (silver-client-field fields "mode"))
               (endpoint (silver-client-field fields "endpoint")))
    (unless (and (= (length record) 2)
                 (equal version "silver-editor-share-v1")
                 (= (length fields) 6)
                 (equal (sort (mapcar #'car fields) #'string<)
                        '("endpoint" "instance_id" "mode" "offer_id" "project_id" "project_root"))
                 (cl-every #'silver-share--safe-text-p (list id instance project root))
                 (equal id (alist-get 'id publication))
                 (string-prefix-p "/" root)
                 (member mode '("embedded" "attached"))
                 (stringp endpoint)
                 (string-match "\\`http://\\(127\\.0\\.0\\.1\\|localhost\\|\\[::1\\]\\):\\([0-9]\\{1,5\\}\\)/?\\'" endpoint))
      (error "Malformed Silver share"))
    (let ((host (match-string 1 endpoint)) (port (string-to-number (match-string 2 endpoint))))
      (unless (<= 1 port 65535) (error "Invalid Silver share port"))
      (list :id id :name (if (equal root "/") root
                           (file-name-nondirectory (directory-file-name root)))
            :root root :mode mode :endpoint (format "http://%s:%d" host port)
            :instance-id instance :project-id project :publication publication))))

(defun silver-share-list (success failure)
  "Asynchronously discover live shares; SUCCESS receives a list of offer plists."
  (let ((buffer (generate-new-buffer " *silver-shares*"))
        (stderr (generate-new-buffer " *silver-shares-errors*")))
    (condition-case err
        (let ((default-directory temporary-file-directory))
          (make-process
           :name "silver-shares" :buffer buffer :stderr stderr :noquery t
           :connection-type 'pipe :coding 'utf-8-unix
           :command (list (or (executable-find "python3") (error "Silver sharing requires python3"))
                          "-I" silver-share--helper)
           :sentinel
           (lambda (proc _event)
             (when (memq (process-status proc) '(exit signal))
               (let (offers diagnostic)
                 (unwind-protect
                     (condition-case err
                         (if (zerop (process-exit-status proc))
                             (setq offers
                                   (with-current-buffer buffer
                                     (goto-char (point-min))
                                     (delq nil (mapcar (lambda (row)
                                                        (condition-case nil (silver-share--offer row)
                                                          (error nil)))
                                                      (json-parse-buffer :object-type 'alist :array-type 'list)))))
                           (error "Cannot read Silver shares: %s"
                                  (with-current-buffer stderr (string-trim (buffer-string)))))
                       (error (setq diagnostic (error-message-string err))))
                   (kill-buffer buffer) (kill-buffer stderr))
                 (if diagnostic (funcall failure diagnostic) (funcall success offers)))))))
      (error (kill-buffer buffer) (kill-buffer stderr)
             (funcall failure (error-message-string err))))))

(defun silver-share--revalidate (offer success failure)
  (silver-share-list
   (lambda (offers)
     (if (member offer offers) (funcall success)
       (funcall failure "Silver share was withdrawn or changed; rediscover")))
   failure))

(defun silver-share-connect (offer success failure)
  "Verify OFFER and attach to its existing project, without opening a project."
  (silver-share--revalidate
   offer
   (lambda ()
     (let ((endpoint (plist-get offer :endpoint)) (instance (plist-get offer :instance-id))
           (project (plist-get offer :project-id)) (root (plist-get offer :root)))
       (silver-client--http
        endpoint "/api/hello" nil
        (lambda (hello)
          (let ((caps (silver-client-field hello "capabilities")))
            (if (not (and (equal instance (silver-client-field hello "instance_id"))
                          (listp (silver-client-field hello "protocol_versions"))
                          (member "1" (silver-client-field hello "protocol_versions"))
                          (listp caps) (cl-every #'silver-share--safe-text-p caps)
                          (member "snapshot" caps) (member "simulation" caps)))
                (funcall failure "Silver share hello has incompatible capabilities or instance")
              (silver-client--http
               endpoint "/api/v1/snapshot" `(("instance_id" ,instance))
               (lambda (response)
                 (let* ((payload (and (listp response) (= (length response) 2)
                                      (equal (car response) "Ok") (cadr response)))
                        (projects (silver-client-field payload "projects"))
                        (matches (and (listp projects)
                                      (seq-filter (lambda (p) (equal project (silver-client-field p "id")))
                                                  projects))))
                   (if (not (and (equal instance (silver-client-field (silver-client-field payload "cursor") "instance_id"))
                                 (= (length matches) 1)
                                 (equal root (silver-client-field (silver-client-field (car matches) "root") "path"))))
                       (funcall failure "Silver share snapshot did not confirm the existing project")
                     (silver-share--revalidate
                      offer (lambda ()
                              (funcall success (make-silver-client-binding
                                                :endpoint endpoint :root root :project-id project
                                                :instance-id instance :capabilities caps))) failure))))
               failure))))
        failure))) failure))

(provide 'silver-share)
;;; silver-share.el ends here
