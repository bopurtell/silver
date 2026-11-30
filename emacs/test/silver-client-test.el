;;; silver-client-test.el --- Silver client tests -*- lexical-binding: t; -*-

(require 'ert)
(require 'silver-client)

(ert-deftest silver-client-sexp-atoms-and-lists ()
  (should (equal (silver-client-parse "(nil t 001 1.0 . (a) () \"\")")
                 '("nil" "t" "001" "1.0" "." ("a") nil "")))
  (should (equal (silver-client-parse "(a(b c)\"d\")") '("a" ("b" "c") "d")))
  (should (equal (silver-client-parse "; comment\n  (#; discarded #| nested #| x |# |# kept)")
                 '("kept"))))

(ert-deftest silver-client-sexp-escapes ()
  (let ((values '("" "simple" "spaces here" "quote\"" "back\\slash" "line\nfeed"
                  "tab\t" "\r" "a;b" "#|comment" "|#" "#;" "é 🐈" "\0" ("a" nil))))
    (should (equal values (silver-client-parse (silver-client-encode values)))))
  (should (equal (silver-client-parse "\"\\195\\169\\x21\\n\\t\\r\\b\"") "é!\n\t\r\b"))
  (dolist (bad '("" "(" ")" "(a" "a b" "\"unterminated" "\"\\999\"" "#| missing"))
    (should-error (silver-client-parse bad))))

(ert-deftest silver-client-sexp-token-boundaries ()
  ;; Comments are recognized only at token boundaries, except that the
  ;; semicolon itself ends an unquoted atom.
  (should (equal (silver-client-parse
                  "(é(a)\"🐈\" a#; comment\r\nb #| \"|#\" #|nested|# |# #; (x) c)")
                 '("é" ("a") "🐈" "a#" "b" "c")))
  (should (equal (silver-client-parse "#; #; ignored discarded retained") "retained"))
  (should (equal (silver-client-parse "(a\vb\f c)") '("a\vb" "c")))
  (dolist (bad '("a#|invalid" "a|#invalid" "(a#|x|#)" "(a #;)" "(a ;comment"
                 "#| \"unterminated |#" "a #; b c" "#;"))
    (should-error (silver-client-parse bad))))

(ert-deftest silver-client-sexp-quoted-byte-spans ()
  (should (equal (silver-client-parse "\"x\\q\\0a\\xQ0\\x\\\n  y\\\r\nz\\\rw\"")
                 "x\\q\\0a\\xQ0\\xyz\\\rw"))
  (should (equal (silver-client-parse "\"\\255\\x80\\000é🐈\"")
                 (decode-coding-string
                  (concat (unibyte-string 255 128 0)
                          (encode-coding-string "é🐈" 'utf-8-unix))
                  'utf-8-unix)))
  ;; Large quoted atoms mix ordinary spans, escaped delimiters, multibyte
  ;; text, literal comment-like syntax, and adjacent escape sequences.
  (let* ((span "long uninterrupted span é🐈;#|()|#")
         (value (concat (mapconcat #'identity (make-list 1500 span) "\"\\\n")
                        "\"\\\0"))
         (wire (silver-client-encode value)))
    (should (equal (silver-client-parse wire) value))
    (should-error (silver-client-parse (substring wire 0 -1)))))

(ert-deftest silver-client-endpoint-validation ()
  (should (equal (silver-client--endpoint "http://127.0.0.1:123/") "http://127.0.0.1:123"))
  (should (equal (silver-client--endpoint "http://[::1]:123") "http://[::1]:123"))
  (dolist (bad '("https://localhost:1" "http://example.com:1" "http://localhost:0"
                 "http://localhost:65536" "http://localhost:1/anything" "http://localhost:1@evil"))
    (should-error (silver-client--endpoint bad))))

(ert-deftest silver-client-connection-and-request ()
  (let* ((root (directory-file-name (file-truename temporary-file-directory)))
         (endpoint "http://127.0.0.1:8080") binding failure calls response)
    (cl-letf (((symbol-function 'silver-client--http)
               (lambda (host path fields success _failure)
                 (should (equal host endpoint))
                 (push (list path fields) calls)
                 (funcall success
                          (cond
                           ((equal path "/api/hello")
                             '(("instance_id" "daemon") ("protocol_versions" ("1"))
                               ("capabilities" ("asic" "simulation"))))
                           ((equal path "/api/v1/open-project")
                            `("Ok" (("project" (("root" (("path" ,root))) ("id" "project"))))))
                           (t '("Error" (("kind" "Instance_changed") ("message" "restarted")))))))))
      (silver-client-connect endpoint root (lambda (value) (setq binding value))
                             (lambda (value) (setq failure value)))
      (should-not failure)
      (should (equal (silver-client-binding-root binding) root))
      (should (equal (silver-client-binding-project-id binding) "project"))
      (should (equal (silver-client-binding-instance-id binding) "daemon"))
      (should (equal (silver-client-binding-capabilities binding) '("asic" "simulation")))
      (should (equal (car calls) `("/api/v1/open-project"
                                   (("instance_id" "daemon") ("root" ,root)
                                    ("environment" "Inherit_daemon")))))
      (silver-client-request binding "/api/v1/snapshot" nil
                             (lambda (value) (setq response value)) #'ignore)
      (should (equal (car calls) '("/api/v1/snapshot" (("instance_id" "daemon")))))
      (should (equal (car response) "Error"))
      (silver-client-request binding "/api/v1/submit-job" '(("project" "wrong"))
                             #'ignore (lambda (value) (setq failure value)))
      (should failure))))

(ert-deftest silver-client-rejects-mismatched-binding ()
  (let ((endpoint "http://localhost:123")
        (root temporary-file-directory) failure connected)
    (cl-letf (((symbol-function 'silver-client--http)
               (lambda (_endpoint path _fields success _failure)
                 (funcall success
                          (if (equal path "/api/hello")
                              '(("instance_id" "daemon") ("protocol_versions" ("1")))
                            '("Ok" (("project" (("id" "project")
                                                ("root" (("path" "/wrong"))))))))))))
      (silver-client-connect endpoint root (lambda (_) (setq connected t))
                             (lambda (value) (setq failure value)))
      (should failure)
      (should-not connected))
    (setq failure nil)
    (cl-letf (((symbol-function 'silver-client--discover)
               (lambda () `(("endpoint" ,endpoint) ("instance_id" "previous"))))
              ((symbol-function 'silver-client--http)
               (lambda (_endpoint _path _fields success _failure)
                 (funcall success '(("instance_id" "daemon") ("protocol_versions" ("1")))))))
      (silver-client-connect nil root (lambda (_) (setq connected t))
                             (lambda (value) (setq failure value)))
      (should failure)
      (should-not connected))))

(defun silver-client-test--await-http (path)
  "Call the transport and collect its single callback."
  (let ((deadline (+ (float-time) 5))
        result)
    (silver-client--http "http://127.0.0.1:123" path '(("instance_id" "daemon"))
                         (lambda (value) (push (list :ok value) result))
                         (lambda (message) (push (list :error message) result)))
    (while (and (not result) (< (float-time) deadline))
      (accept-process-output nil 0.05))
    (should (= (length result) 1))
    (car result)))

(defmacro silver-client-test--with-curl (script &rest body)
  "Execute BODY with a temporary curl stand-in running SCRIPT."
  (declare (indent 1))
  `(let ((program (make-temp-file "silver-client-curl"))
         (original-find (symbol-function 'executable-find)))
     (unwind-protect
         (progn
           (with-temp-file program
             (insert "#!/bin/sh\ncat >/dev/null\n" ,script "\n"))
           (set-file-modes program #o700)
           (cl-letf (((symbol-function 'executable-find)
                      (lambda (name &rest args)
                        (if (equal name "curl") program
                          (apply original-find name args)))))
             ,@body))
       (delete-file program))))

(ert-deftest silver-client-negotiation-headers ()
  ;; Reflect actual curl --header arguments back as a Sexplib list.
  (silver-client-test--with-curl
      "printf '('
while [ \"$#\" -gt 0 ]; do
  if [ \"$1\" = --header ]; then shift; printf '\"%s\" ' \"$1\"; fi
  shift
done
printf ')\\n200'"
    (let ((base '("Content-Type: application/sexp" "X-Workbench-Protocol: 1")))
      (should (equal (silver-client-test--await-http "/api/v1/snapshot")
                     (list :ok base)))
      (should (equal (silver-client-test--await-http "/api/v1/simulation")
                     (list :ok (append base '("X-Workbench-Testing-Declarations: 1"
                                              "X-Workbench-Execution-Timing: 1")))))
      (should (equal (silver-client-test--await-http "/api/v1/asic")
                     (list :ok (append base '("X-Workbench-Asic-Evidence-Metadata: 1"
                                              "X-Workbench-Asic-Timing-Analysis: 2"
                                              "X-Workbench-Execution-Timing: 1"))))))))

(ert-deftest silver-client-curl-errors ()
  (cl-letf (((symbol-function 'executable-find) (lambda (&rest _) nil)))
    (should (equal (silver-client-test--await-http "/api/v1/snapshot")
                   '(:error "Silver requires curl on PATH"))))
  (silver-client-test--with-curl "kill -TERM $$"
    (pcase-let ((`(:error ,message) (silver-client-test--await-http "/api/v1/snapshot")))
      (should (string-match-p "process terminated" message))))
  (silver-client-test--with-curl "printf 'connection refused' >&2; exit 7"
    (pcase-let ((`(:error ,message) (silver-client-test--await-http "/api/v1/snapshot")))
      (should (string-match-p "curl exit 7" message))
      (should (string-match-p "connection refused" message)))))

(ert-deftest silver-client-response-size-limit ()
  (let ((silver-client-max-response-bytes 16))
    (silver-client-test--with-curl "printf '012345678901234567890123456789\\n200'"
      (should (equal (silver-client-test--await-http "/api/v1/snapshot")
                     '(:error "Silver HTTP response exceeded 16 bytes"))))
    (silver-client-test--with-curl "exit 63"
      (should (equal (silver-client-test--await-http "/api/v1/snapshot")
                     '(:error "Silver HTTP response exceeded 16 bytes"))))))

;;; silver-client-test.el ends here
