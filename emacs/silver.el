;;; silver.el --- Silver hardware workbench for Emacs -*- lexical-binding: t; -*-

;; Version: 0.2.0
;; Package-Requires: ((emacs "28.2"))

;;; Commentary:
;; M-x silver-connect opens a project dashboard below the editor.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'tabulated-list)
(require 'silver-client)
(require 'silver-data)
(require 'silver-asic)
(require 'silver-overview)
(require 'silver-dashboard)

(defgroup silver nil
  "Silver hardware workbench."
  :group 'tools)

(defcustom silver-endpoint "http://127.0.0.1:8080"
  "Explicit endpoint offered in `silver-connect' minibuffer history."
  :type 'string)

(defvar silver-endpoint-history nil)

(defvar silver--buffer-name "*Silver*")
(defvar silver--connect-generation 0)
(defvar-local silver--binding nil)
(defvar-local silver--view 'runs)
(defvar-local silver--context nil)
(defvar-local silver--history nil)
(defvar-local silver--rows nil)
(defvar-local silver--generation 0)
(defvar-local silver--state "Disconnected")
(defvar-local silver--connecting nil)

(defun silver-dashboard-data (binding tile selection success failure)
  "Fetch rows for TILE in BINDING and the current flow SELECTION."
  (pcase tile
    ('overview (silver-overview-dashboard-data binding success failure))
    ((or 'stages 'flows)
     (silver-asic-dashboard-data binding tile selection success failure))
    (_ (funcall failure "Unknown Silver tile"))))

(defun silver-dashboard-launch (binding tile row selection success failure)
  "Request an explicit launch from ROW of TILE."
  (pcase tile
    ('overview (silver-overview-dashboard-launch binding row success failure))
    ((or 'stages 'flows)
     (silver-asic-dashboard-launch binding tile row selection success failure))
    (_ (funcall failure "Unknown Silver tile"))))

(defun silver--display (buffer)
  (display-buffer-in-side-window
   buffer '((side . right) (slot . 0) (window-width . 0.4))))

(defun silver--update-header ()
  (let* ((root (and silver--binding
                    (silver-client-binding-root silver--binding)))
         (project (and root
                       (file-name-nondirectory (directory-file-name root))))
         (tooltip (and root
                       (format "Verified project: %s\nRoot: %s\nEndpoint: %s"
                               (silver-client-binding-project-id silver--binding)
                               root
                               (silver-client-binding-endpoint silver--binding)))))
    (setq header-line-format
          (propertize (format " Silver / %s — %s%s"
                              (capitalize (symbol-name silver--view))
                              silver--state
                              (if root (concat " | " project) ""))
                      'help-echo tooltip)
          mode-line-process
          (when root
            (list (propertize (concat " " project)
                              'help-echo tooltip))))
    (force-mode-line-update)))

(defun silver--render (rows)
  (setq silver--rows rows
        tabulated-list-entries
        (mapcar (lambda (row)
                  (list (plist-get row :id)
                        (vector (or (plist-get row :label) "")
                                (or (plist-get row :status) "")
                                (or (plist-get row :detail) ""))))
                rows))
  (tabulated-list-print t))

(defun silver--current-request-p (buffer generation binding connection)
  (and (= connection silver--connect-generation)
       (buffer-live-p buffer)
       (with-current-buffer buffer
         (and (eq major-mode 'silver-mode)
              (= generation silver--generation)
              (eq binding silver--binding)))))

(defun silver--error-text (error)
  (if (stringp error) error (format "%s" error)))

(defun silver--require-binding ()
  (when silver--connecting (user-error "Silver connection pending"))
  (unless silver--binding (user-error "Connect to Silver first")))

(defun silver-refresh ()
  "Refresh the current view asynchronously."
  (interactive)
  (silver--require-binding)
  (let ((buffer (current-buffer))
        (generation (cl-incf silver--generation))
        (connection silver--connect-generation)
        (binding silver--binding))
    (setq silver--state "Loading…")
    (silver--update-header)
    (silver-data-load
     binding silver--view silver--context
     (lambda (rows)
       (when (silver--current-request-p buffer generation binding connection)
         (with-current-buffer buffer
           (setq silver--state (format "%d items" (length rows)))
           (silver--render rows)
           (silver--update-header))))
     (lambda (error)
       (when (silver--current-request-p buffer generation binding connection)
         (with-current-buffer buffer
           (setq silver--state (silver--error-text error))
           (silver--update-header)))))))

(defun silver--open-view (view &optional context)
  (unless (memq view '(runs stages tests))
    (user-error "Unknown Silver view: %s" view))
  (silver--require-binding)
  (setq silver--view view silver--context context)
  (silver--render nil)
  (silver-refresh))

(defun silver-runs ()
  "Show project runs."
  (interactive)
  (silver--open-view 'runs)
  (setq silver--history nil))

(defun silver-stages ()
  "Show project stages."
  (interactive)
  (silver--open-view 'stages)
  (setq silver--history nil))

(defun silver-tests ()
  "Show project tests."
  (interactive)
  (silver--open-view 'tests)
  (setq silver--history nil))

(defun silver--row ()
  (or (cl-find (tabulated-list-get-id) silver--rows
               :key (lambda (row) (plist-get row :id)) :test #'equal)
      (user-error "No Silver item at point")))

(defun silver-drill-down ()
  "Open the selected item's child view, source location or details."
  (interactive)
  (let* ((row (silver--row))
         (context (plist-get row :context)))
    (cond
     (context
      (let ((previous (cons silver--view silver--context)))
        (silver--open-view (or (plist-get context :view) silver--view)
                           context)
        (push previous silver--history)))
     ((plist-get row :path) (silver-visit-source))
     (t (silver-details)))))

(defun silver-back ()
  "Return to the preceding view."
  (interactive)
  (silver--require-binding)
  (unless silver--history (user-error "No preceding Silver view"))
  (let ((previous (pop silver--history)))
    (silver--open-view (car previous) (cdr previous))))

(defun silver-details ()
  "Display details for the selected item."
  (interactive)
  (let ((row (silver--row))
        (buffer (get-buffer-create "*Silver Details*")))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (format "%s\n\nStatus: %s\n\n%s\n"
                        (plist-get row :label)
                        (plist-get row :status)
                        (or (plist-get row :detail) "")))
        (when (plist-get row :path)
          (insert (format "\nSource: %s:%s:%s\n"
                          (plist-get row :path)
                          (or (plist-get row :line) 1)
                          (or (plist-get row :column) 1))))
        (goto-char (point-min))
        (special-mode)))
    (display-buffer buffer '((display-buffer-in-side-window)
                             (side . bottom) (slot . 0)))))

(defun silver--source-file (root path)
  "Resolve PATH to an existing local regular file inside ROOT."
  (unless (and (stringp root) (stringp path)
               (not (file-remote-p root)) (not (file-remote-p path)))
    (user-error "No local Silver source location"))
  (let* ((directory (file-name-as-directory (file-truename root)))
         (file (expand-file-name path directory)))
    (unless (and (not (file-remote-p file))
                 (file-in-directory-p file directory)
                 (file-regular-p file))
      (user-error "Source file is unavailable or outside the project"))
    (file-truename file)))

(defun silver-visit-source ()
  "Visit the selected item's source in another window."
  (interactive)
  (let* ((row (silver--row))
         (file (silver--source-file (silver-client-binding-root silver--binding)
                                    (plist-get row :path)))
         (line (plist-get row :line))
         (column (plist-get row :column)))
    (find-file-other-window file)
    (widen)
    (goto-char (point-min))
    (when (and (integerp line) (> line 0))
      (forward-line (1- line)))
    (when (and (integerp column) (> column 0))
      (move-to-column (1- column)))))

;;;###autoload
(defun silver-hide ()
  "Hide the Silver side window without disconnecting."
  (interactive)
  (let ((window (get-buffer-window silver--buffer-name)))
    (when (window-live-p window)
      (delete-window window))))

;;;###autoload
(defun silver-show ()
  "Reopen the existing Silver side window."
  (interactive)
  (let ((buffer (get-buffer silver--buffer-name)))
    (unless buffer (user-error "Connect to Silver first"))
    (select-window (silver--display buffer))))

(defvar silver-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "g") #'silver-refresh)
    (define-key map (kbd "r") #'silver-runs)
    (define-key map (kbd "s") #'silver-stages)
    (define-key map (kbd "t") #'silver-tests)
    (define-key map (kbd "RET") #'silver-drill-down)
    (define-key map (kbd "b") #'silver-back)
    (define-key map (kbd "d") #'silver-details)
    (define-key map (kbd "o") #'silver-visit-source)
    (define-key map (kbd "q") #'silver-hide)
    (define-key map (kbd "D") #'silver-dashboard)
    map))

(define-derived-mode silver-mode tabulated-list-mode "Silver"
  "Browse Silver project evidence.
\\{silver-mode-map}"
  (setq tabulated-list-format [("Item" 26 t)
                               ("Status" 13 t)
                               ("Detail" 40 t)]
        tabulated-list-padding 1)
  (tabulated-list-init-header)
  (silver--update-header))

;;;###autoload
(defun silver-connect (endpoint root)
  "Connect asynchronously to ENDPOINT for the explicit local project ROOT.
If ENDPOINT is nil, discover the running Silver daemon."
  (interactive
   (progn
     (unless (or (string-empty-p silver-endpoint)
                 (member silver-endpoint silver-endpoint-history))
       (add-to-history 'silver-endpoint-history silver-endpoint))
     (let ((endpoint (string-trim
                      (read-string "Silver endpoint (empty = discover): "
                                   nil 'silver-endpoint-history))))
       (list (unless (string-empty-p endpoint) endpoint)
             (read-directory-name "Silver project directory: "
                                  (if (file-remote-p default-directory)
                                      (expand-file-name "~/")
                                    default-directory)
                                  nil nil)))))
  (when (file-remote-p root)
    (user-error "Silver requires a local project directory"))
  (setq root (expand-file-name root))
  (when (file-remote-p root)
    (user-error "Silver requires a local project directory"))
  (unless (file-directory-p root)
    (user-error "Project directory does not exist: %s" root))
  (let ((buffer (get-buffer-create silver--buffer-name))
        (generation (cl-incf silver--connect-generation)))
    (with-current-buffer buffer
      (unless (eq major-mode 'silver-mode)
        (silver-mode))
      (setq silver--connecting t
            silver--state "Connecting…")
      (silver--update-header))
    (silver--display buffer)
    (silver-client-connect
     endpoint root
     (lambda (binding)
       (when (and (= generation silver--connect-generation)
                  (buffer-live-p buffer)
                  (eq (buffer-local-value 'major-mode buffer) 'silver-mode))
         (with-current-buffer buffer
            (setq silver--connecting nil
                  silver--binding binding)
             (silver-runs)
             (silver-hide)
             (silver-dashboard-open binding))))
     (lambda (error)
       (when (and (= generation silver--connect-generation)
                  (buffer-live-p buffer)
                  (eq (buffer-local-value 'major-mode buffer) 'silver-mode))
         (with-current-buffer buffer
            (setq silver--connecting nil
                  silver--state (format "Connection failed: %s"
                                        (silver--error-text error)))
            (silver--update-header)
            (message "Silver: %s" silver--state)))))))

(provide 'silver)
;;; silver.el ends here
