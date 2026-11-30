;;; silver-client.el --- Silver v1 loopback client -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(defgroup silver-client nil "Silver daemon connections." :group 'tools)
(defcustom silver-client-timeout 40
  "Maximum seconds for an HTTP request, including long polls."
  :type 'number)

(defcustom silver-client-max-response-bytes (* 40 1024 1024)
  "Maximum bytes accepted in a daemon HTTP response.
This includes space for the largest v1 hierarchy and its Sexplib escaping."
  :type 'integer)

(cl-defstruct silver-client-binding endpoint root project-id instance-id capabilities)

(defun silver-client-parse (text)
  "Parse one Sexplib expression from TEXT; every atom is a string.
Reject trailing expressions.  Lists are ordinary Lisp lists, including nil."
  (let* ((text (encode-coding-string text 'utf-8-unix))
         (end (length text)) (pos 0))
    (cl-labels
        ((at (s) (and (<= (+ pos (length s)) end)
                      (string= s (substring text pos (+ pos (length s))))))
         (take () (when (>= pos end) (error "Unexpected end of S-expression"))
           (prog1 (aref text pos) (cl-incf pos)))
         (space ()
           (while (and (< pos end)
                       (cond
                        ((memq (aref text pos) '(32 9 10 13 12)) (cl-incf pos))
                        ((= (aref text pos) ?\;)
                         (setq pos (or (string-match "[\n\r]" text pos) end)) t)
                        ((and (= (aref text pos) ?#) (at "#|"))
                         (cl-incf pos 2)
                         (let ((depth 1))
                           (while (> depth 0)
                             (cond ((at "#|") (cl-incf depth) (cl-incf pos 2))
                                   ((at "|#") (cl-decf depth) (cl-incf pos 2))
                                   ((at "\"") (quoted))
                                   (t (take))))) t)
                        ((and (= (aref text pos) ?#) (at "#;"))
                         (cl-incf pos 2) (expr) t)))))
         (quoted ()
           (take)
           (let (chunks done)
             (while (not done)
               ;; Ordinary spans potentially contain large embedded JSON values.
               ;; Find their next delimiter in C instead of consing each byte.
               (let ((stop (string-match "[\"\\\\]" text pos)))
                 (unless stop (error "Unexpected end of S-expression"))
                 (when (> stop pos) (push (substring text pos stop) chunks))
                 (setq pos (1+ stop))
                 (if (= (aref text stop) ?\")
                     (setq done t)
                   (let* ((escaped (take))
                          (simple (assq escaped
                                        '((?n . 10) (?r . 13) (?t . 9) (?b . 8)
                                          (?\\ . 92) (?\" . 34) (?' . 39) (32 . 32)))))
                     (cond
                      (simple (push (unibyte-string (cdr simple)) chunks))
                      ((and (<= ?0 escaped ?9) (<= (+ pos 2) end)
                            (string-match-p "\\`[0-9][0-9]\\'" (substring text pos (+ pos 2))))
                       (let ((digits (string escaped (take) (take))))
                         (let ((byte (string-to-number digits)))
                           (when (> byte 255) (error "Invalid byte escape"))
                           (push (unibyte-string byte) chunks))))
                      ((and (= escaped ?x) (<= (+ pos 2) end)
                            (string-match-p "\\`[0-9a-fA-F][0-9a-fA-F]\\'"
                                            (substring text pos (+ pos 2))))
                       (let ((digits (string (take) (take))))
                         (push (unibyte-string (string-to-number digits 16)) chunks)))
                      ((or (= escaped 10) (and (= escaped 13) (at "\n")))
                       (when (and (= escaped 13) (at "\n")) (take))
                       (while (and (< pos end) (memq (aref text pos) '(32 9))) (take)))
                      (t (push (unibyte-string ?\\ escaped) chunks)))))))
             (decode-coding-string (apply #'concat (nreverse chunks)) 'utf-8-unix)))
         (expr ()
           (space)
           (cond
            ((and (< pos end) (= (aref text pos) ?\()) (cl-incf pos)
             (let (items)
               (space)
               (while (and (< pos end) (/= (aref text pos) ?\)))
                 (push (expr) items) (space))
               (take) (nreverse items)))
            ((and (< pos end) (= (aref text pos) ?\")) (quoted))
            (t (let ((start pos))
                 (setq pos (if (< pos end)
                               (or (string-match "[ \t\n\r\f();\"]" text pos) end)
                             end))
                 (when (= start pos) (error "Expected S-expression atom"))
                 (let ((atom (substring text start pos)))
                   (when (string-match-p "#|\\||#" atom)
                     (error "Comment token in unquoted atom"))
                   (decode-coding-string atom 'utf-8-unix)))))))
      (let ((value (expr)))
        (space)
        (unless (= pos end) (error "Trailing S-expression data"))
        value))))

(defun silver-client-encode (value)
  "Encode VALUE, a tree of strings and lists, in Sexplib syntax."
  (cond
   ((stringp value)
    (if (and (string-match-p "\\`[!-~]+\\'" value)
             (not (string-match-p "[()\";\\\\]\\|#|\\||#\\|#;" value)))
        value
      (concat "\""
              (mapconcat (lambda (byte)
                           (cond ((= byte ?\") "\\\"")
                                 ((= byte ?\\) "\\\\")
                                 ((<= 32 byte 126) (string byte))
                                 (t (format "\\%03d" byte))))
                         (encode-coding-string value 'utf-8-unix) "")
              "\"")))
   ((listp value) (concat "(" (mapconcat #'silver-client-encode value " ") ")"))
   (t (error "Not a Sexplib value: %S" value))))

(defun silver-client-field (record key)
  "Return KEY's value in a parsed Sexplib RECORD."
  (when (listp record)
    (let ((entry (assoc key record)))
      (when (and (consp entry) (consp (cdr entry)) (null (cddr entry)))
        (cadr entry)))))

(defun silver-client--endpoint (endpoint)
  (unless (and (stringp endpoint)
               (string-match "\\`http://\\(127\\.0\\.0\\.1\\|localhost\\|\\[::1\\]\\):\\([0-9]+\\)/?\\'" endpoint)
               (<= 1 (string-to-number (match-string 2 endpoint)) 65535))
    (error "Silver requires a loopback HTTP endpoint with a port"))
  (string-remove-suffix "/" endpoint))

(defun silver-client--discover ()
  (let* ((base (or (seq-find (lambda (s) (and s (not (string-empty-p s))))
                             (list (getenv "XDG_RUNTIME_DIR") (getenv "XDG_STATE_HOME")))
                   (expand-file-name "~/.local/state")))
         (current (expand-file-name "silver" base))
         (legacy (expand-file-name "hardcaml-workbench" base)))
    (when (and (file-exists-p current) (file-exists-p legacy))
      (error "Conflicting Silver discovery directories"))
    (with-temp-buffer
      (insert-file-contents (expand-file-name "daemon.sexp"
                                              (if (file-exists-p legacy) legacy current)))
      (silver-client-parse (buffer-string)))))

(defun silver-client--headers (path)
  "Return HTTP request headers for a Silver v1 PATH."
  (append
   '("Content-Type: application/sexp" "X-Workbench-Protocol: 1")
   (cond
    ((equal path "/api/v1/asic")
     '("X-Workbench-Asic-Evidence-Metadata: 1"
       "X-Workbench-Asic-Timing-Analysis: 2"
       "X-Workbench-Execution-Timing: 1"))
    ((equal path "/api/v1/simulation")
     '("X-Workbench-Testing-Declarations: 1"
       "X-Workbench-Execution-Timing: 1")))))

(defun silver-client--http (endpoint path fields success failure)
  "Run one asynchronous HTTP call.  FIELDS nil means GET."
  (condition-case err
      (let* ((endpoint (silver-client--endpoint endpoint))
             (body (and fields (silver-client-encode fields)))
             (curl (or (executable-find "curl") (error "Silver requires curl on PATH")))
             (limit silver-client-max-response-bytes)
             (_ (unless (and (numberp silver-client-timeout)
                             (> silver-client-timeout 0)
                             (integerp limit) (> limit 0))
                  (error "Silver HTTP timeout and response limit must be positive")))
             (buffer (generate-new-buffer " *silver-http*"))
             (stderr (generate-new-buffer " *silver-http-errors*"))
             (default-directory temporary-file-directory)
             process finished oversized)
        (with-current-buffer buffer (set-buffer-multibyte nil))
        (condition-case start-error
            (progn
              (setq process
                    (make-process
                     :name "silver-http" :buffer buffer :stderr stderr
                     :coding 'binary :connection-type 'pipe :noquery t
                     :command (append
                               (list curl "-q" "--silent" "--show-error" "--fail-with-body"
                                     "--noproxy" "*" "--proto" "=http" "--max-time"
                                     (number-to-string silver-client-timeout)
                                     "--connect-timeout" "5"
                                     "--max-filesize" (number-to-string limit)
                                     "--write-out" "\n%{http_code}")
                               (cl-mapcan (lambda (header) (list "--header" header))
                                          (silver-client--headers path))
                               (when body '("--data-binary" "@-"))
                               (list (concat endpoint path)))
                     :filter
                     (lambda (proc chunk)
                       ;; Older curl versions only check a declared Content-Length.
                       ;; Enforce the bound for streamed/chunked responses as well.
                       (unless (or finished oversized)
                         (with-current-buffer buffer
                           (if (> (+ (buffer-size) (string-bytes chunk)) (+ limit 4))
                               (progn (setq oversized t) (delete-process proc))
                             (goto-char (point-max))
                             (insert chunk)))))
                     :sentinel
                     (lambda (proc event)
                       (when (and (not finished) (memq (process-status proc) '(exit signal)))
                         (setq finished t)
                         (let (response problem)
                           (unwind-protect
                               (condition-case parse-error
                                   (let ((output (decode-coding-string
                                                  (with-current-buffer buffer (buffer-string))
                                                  'utf-8-unix)))
                                     (cond
                                      ((or oversized
                                           (and (eq (process-status proc) 'exit)
                                                (= (process-exit-status proc) 63)))
                                       (error "Silver HTTP response exceeded %d bytes" limit))
                                      ((eq (process-status proc) 'signal)
                                       (error "Silver HTTP process terminated: %s" (string-trim event)))
                                      ((and (= (process-exit-status proc) 0)
                                            (string-match "\n2[0-9][0-9]\\'" output))
                                       (setq response (silver-client-parse
                                                       (substring output 0 (match-beginning 0)))))
                                      (t
                                       (error "Silver HTTP failed (curl exit %d): %s"
                                              (process-exit-status proc)
                                              (string-trim
                                               (concat (substring output 0 (min (length output) 1024))
                                                       " " (with-current-buffer stderr (buffer-string))))))))
                                 (error (setq problem (error-message-string parse-error))))
                             (kill-buffer buffer) (kill-buffer stderr))
                           (if problem (funcall failure problem) (funcall success response)))))))
              (unless finished
                (when body (process-send-string process body))
                (unless finished (process-send-eof process))))
          (error
           (unless finished
             (setq finished t)
             (when (and process (process-live-p process))
               (set-process-sentinel process #'ignore)
               (delete-process process))
             (when (buffer-live-p buffer) (kill-buffer buffer))
             (when (buffer-live-p stderr) (kill-buffer stderr))
             (signal (car start-error) (cdr start-error))))))
    (error (funcall failure (error-message-string err)))))

(defun silver-client-connect (endpoint root success failure)
  "Open ROOT with ENDPOINT (nil discovers the running daemon).
SUCCESS receives a binding; FAILURE receives a diagnostic string."
  (condition-case err
      (let* ((root (progn
                     (unless (and (stringp root) (not (file-remote-p root))
                                  (file-directory-p root))
                       (error "Silver requires a local project directory"))
                     (directory-file-name (file-truename root))))
             (metadata (unless endpoint (silver-client--discover)))
             (endpoint (silver-client--endpoint (or endpoint (silver-client-field metadata "endpoint"))))
             (expected (silver-client-field metadata "instance_id")))
        (silver-client--http
         endpoint "/api/hello" nil
         (lambda (hello)
           (let ((instance (silver-client-field hello "instance_id")))
             (if (not (and (listp (silver-client-field hello "protocol_versions"))
                           (member "1" (silver-client-field hello "protocol_versions"))
                           (stringp instance) (not (string-empty-p instance))
                           (or (not metadata) (equal expected instance))))
                 (funcall failure "Silver hello has incompatible version or daemon instance")
               (silver-client--http
                endpoint "/api/v1/open-project"
                `(("instance_id" ,instance) ("root" ,root) ("environment" "Inherit_daemon"))
                (lambda (response)
                  (let* ((project (and (consp response) (= (length response) 2)
                                       (equal (car-safe response) "Ok")
                                       (silver-client-field (cadr response) "project")))
                         (id (silver-client-field project "id"))
                         (opened-root (silver-client-field (silver-client-field project "root") "path")))
                    (if (and (stringp id) (not (string-empty-p id)) (equal root opened-root))
                        (funcall success (make-silver-client-binding :endpoint endpoint :root root
                                                                     :project-id id :instance-id instance
                                                                     :capabilities (silver-client-field hello "capabilities")))
                      (funcall failure (format "Silver open-project failed or returned a different project: %S" response)))))
                failure))))
         failure))
    (error (funcall failure (error-message-string err)))))

(defun silver-client-request (binding path fields success failure)
  "POST PATH with FIELDS and BINDING's instance ID.
FIELDS are two-element lists with string keys.
The caller supplies project when required.
SUCCESS receives the raw parsed response, including any Ok or Error envelope.
FAILURE receives a transport or validation diagnostic string."
  (if (and (silver-client-binding-p binding)
           (stringp path) (string-match-p "\\`/api/v1/[a-z-]+\\'" path)
           (stringp (silver-client-binding-instance-id binding))
           (not (string-empty-p (silver-client-binding-instance-id binding)))
           (listp fields)
           (cl-every (lambda (field)
                       (and (consp field) (stringp (car field))
                            (consp (cdr field)) (null (cddr field))))
                     fields)
           (not (assoc "instance_id" fields))
           (or (not (assoc "project" fields))
               (equal (silver-client-field fields "project") (silver-client-binding-project-id binding))))
      (silver-client--http (silver-client-binding-endpoint binding) path
                           (cons (list "instance_id" (silver-client-binding-instance-id binding)) fields)
                           success failure)
    (funcall failure "Invalid Silver binding, request path or scoped fields")))

(provide 'silver-client)
;;; silver-client.el ends here
