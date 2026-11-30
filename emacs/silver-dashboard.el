;;; silver-dashboard.el --- Silver dashboard tiles -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'subr-x)
(require 'tabulated-list)
(require 'silver-data)
(require 'silver-client)

(declare-function silver--source-file "silver" (root path))
(declare-function silver-show "silver" ())
(declare-function silver-dashboard-data "silver" (binding tile selection success failure))
(declare-function silver-dashboard-launch "silver" (binding tile row selection success failure))
(declare-function evil-set-initial-state "evil-core" (mode state))
(defvar silver--binding)
(defvar silver--connecting)
(defvar silver--connect-generation)

(defgroup silver-dashboard nil "Silver dashboard." :group 'tools)
(defface silver-dashboard-success '((t :inherit success)) "Successful status.")
(defface silver-dashboard-warning '((t :inherit warning)) "Pending status.")
(defface silver-dashboard-running '((t :inherit font-lock-keyword-face)) "Running status.")
(defface silver-dashboard-error '((t :inherit error)) "Failed status.")
(defface silver-dashboard-neutral '((t :inherit shadow)) "Neutral status.")
(defface silver-dashboard-active '((t :inherit highlight)) "Selected flow.")

(defcustom silver-dashboard-min-width 105
  "Minimum frame width for showing all three tiles together."
  :type 'integer)

(defcustom silver-dashboard-stage-refresh-interval 15
  "Seconds between visible stage refreshes, or nil to disable."
  :type '(choice (const :tag "Disabled" nil) (number :tag "Seconds")))

(defconst silver-dashboard--tiles
  '((overview . "Overview") (stages . "Stage Checklist") (flows . "Flow Runner")))
(defvar silver-dashboard--binding nil)
(defvar silver-dashboard--connection nil)
(defvar silver-dashboard--selection nil)
(defvar silver-dashboard--last-tile 'overview)
(defvar silver-dashboard--timer nil)
(defvar-local silver-dashboard--tile nil)
(defvar-local silver-dashboard--rows nil)
(defvar-local silver-dashboard--generation 0)
(defvar-local silver-dashboard--ready nil)
(defvar-local silver-dashboard--state "")
(defvar-local silver-dashboard--pending-action nil)
(defvar-local silver-dashboard--loading nil)

(defun silver-dashboard--buffer (tile)
  (get-buffer (format "*Silver %s*" (alist-get tile silver-dashboard--tiles))))

(defun silver-dashboard--verified-binding ()
  (let ((buffer (get-buffer "*Silver*")))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (unless silver--connecting silver--binding)))))

(defun silver-dashboard--current-binding-p ()
  (and silver-dashboard--binding
       (eq silver-dashboard--binding (silver-dashboard--verified-binding))
       (equal silver-dashboard--connection silver--connect-generation)))

(defun silver-dashboard--status (status)
  (let* ((text (format "%s" (or status "")))
         (key (downcase text))
         (style (cond
                 ((member key '("failed" "error" "blocked" "timed_out" "launch_failed"))
                  '("✗" . silver-dashboard-error))
                 ((member key '("passed" "success" "completed" "succeeded" "done" "ready" "launchable"))
                  '("✓" . silver-dashboard-success))
                 ((member key '("running" "cancelling" "in_progress" "building" "emitting"
                                "physical" "preparing" "finalizing"))
                  '("▶" . silver-dashboard-running))
                 ((member key '("pending" "queued" "warning" "waiting" "cancelled"
                                "interrupted" "skipped" "reserved" "prepared"))
                  '("…" . silver-dashboard-warning))
                 (t '("·" . silver-dashboard-neutral)))))
    (propertize (concat (car style) " " text) 'face (cdr style))))

(defun silver-dashboard--header (state)
  (setq silver-dashboard--state state
        header-line-format
        (list " " (alist-get silver-dashboard--tile silver-dashboard--tiles)
              " — " state))
  (force-mode-line-update))

(defun silver-dashboard--render (rows)
  (setq silver-dashboard--rows rows
        tabulated-list-entries
        (mapcar (lambda (row)
                  (let* ((active (and (eq silver-dashboard--tile 'flows)
                                      silver-dashboard--selection
                                      (equal (plist-get row :id)
                                             (plist-get silver-dashboard--selection :id))))
                         (label (format "%s" (or (plist-get row :label) ""))))
                    (list (plist-get row :id)
                          (vector (if active (propertize (concat "▶ " label)
                                                        'face 'silver-dashboard-active)
                                    label)
                                  (silver-dashboard--status (plist-get row :status))
                                  (format "%s" (or (plist-get row :detail) ""))))))
                rows))
  (tabulated-list-print t))

(defun silver-dashboard--row ()
  (cl-find (tabulated-list-get-id) silver-dashboard--rows
           :key (lambda (row) (plist-get row :id)) :test #'equal))

(defun silver-dashboard--goto-row (row)
  (goto-char (point-min))
  (while (and (not (eobp))
              (not (equal (tabulated-list-get-id) (plist-get row :id))))
    (forward-line 1)))

(defun silver-dashboard--refresh-stages ()
  (when-let ((buffer (silver-dashboard--buffer 'stages)))
    (with-current-buffer buffer (silver-dashboard-refresh))))

(defun silver-dashboard--no-flow ()
  (cl-incf silver-dashboard--generation)
  (setq silver-dashboard--ready nil
        silver-dashboard--loading nil
        silver-dashboard--pending-action nil)
  (silver-dashboard--render nil)
  (silver-dashboard--header "No active flow"))

(defun silver-dashboard--select (row)
  (let ((changed (not (equal row silver-dashboard--selection))))
    (setq silver-dashboard--selection row)
    (when changed
      (dolist (tile '(stages flows))
        (when-let ((buffer (silver-dashboard--buffer tile)))
          (with-current-buffer buffer
            (setq silver-dashboard--pending-action nil))))
      (when-let ((buffer (silver-dashboard--buffer 'flows)))
        (with-current-buffer buffer
          (silver-dashboard--render silver-dashboard--rows)
          (when row (silver-dashboard--goto-row row)))))
    (when (or changed (not row))
      (silver-dashboard--refresh-stages))))

(defun silver-dashboard--request-current-p (buffer generation binding connection)
  (and (buffer-live-p buffer)
       (eq binding silver-dashboard--binding)
       (equal connection silver-dashboard--connection)
       (silver-dashboard--current-binding-p)
       (with-current-buffer buffer
         (and (eq major-mode 'silver-dashboard-mode)
              (= generation silver-dashboard--generation)))))

(defun silver-dashboard-refresh (&optional automatic)
  "Refresh this tile from the verified project."
  (interactive)
  (unless (silver-dashboard--current-binding-p)
    (user-error "Connect to Silver first"))
  (if (and (eq silver-dashboard--tile 'stages) (not silver-dashboard--selection))
      (silver-dashboard--no-flow)
    (let ((buffer (current-buffer))
          (generation (cl-incf silver-dashboard--generation))
          (binding silver-dashboard--binding)
          (connection silver-dashboard--connection)
          (tile silver-dashboard--tile)
          (selection (unless (eq silver-dashboard--tile 'overview)
                       silver-dashboard--selection)))
      (setq silver-dashboard--ready nil
            silver-dashboard--loading t
            silver-dashboard--pending-action nil)
      (unless automatic (silver-dashboard--header "Loading…"))
      (silver-dashboard-data
       binding tile selection
       (lambda (rows)
         (when (silver-dashboard--request-current-p buffer generation binding connection)
           (with-current-buffer buffer
             (setq silver-dashboard--ready t
                   silver-dashboard--loading nil)
             (silver-dashboard--render rows)
             (silver-dashboard--header (format "%d items" (length rows)))
             (when (eq tile 'flows)
               (silver-dashboard--select
                (or (and silver-dashboard--selection
                         (cl-find (plist-get silver-dashboard--selection :id) rows
                                  :key (lambda (row) (plist-get row :id)) :test #'equal))
                    (cl-find-if (lambda (row) (eq (plist-get row :active) t)) rows)
                    (car rows)))
               (when silver-dashboard--selection
                 (silver-dashboard--goto-row silver-dashboard--selection))))))
       (lambda (error)
         (when (silver-dashboard--request-current-p buffer generation binding connection)
           (with-current-buffer buffer
             (setq silver-dashboard--loading nil)
             (unless automatic (silver-dashboard--render nil))
             (silver-dashboard--header (format "%s" error))
             (when (eq tile 'flows) (silver-dashboard--select nil)))))))))

(defun silver-dashboard--move (count)
  (when silver-dashboard--rows
    (let ((first (save-excursion
                   (goto-char (point-min))
                   (while (and (not (eobp)) (not (tabulated-list-get-id)))
                     (forward-line 1))
                   (point)))
          (last (save-excursion
                  (goto-char (point-max))
                  (forward-line -1)
                  (point)))
          (limit (1+ (length silver-dashboard--rows))))
      (forward-line (max (- limit) (min count limit)))
      (goto-char (max first (min (point) last)))))
  (when (and silver-dashboard--pending-action
             (not (equal (car silver-dashboard--pending-action)
                         (silver-dashboard--row))))
    (setq silver-dashboard--pending-action nil))
  (when (and silver-dashboard--ready (eq silver-dashboard--tile 'flows))
    (when (silver-dashboard--row)
      (silver-dashboard--select (silver-dashboard--row)))))

(defun silver-dashboard-next (&optional count)
  "Move forward COUNT rows (one by default)."
  (interactive "p")
  (silver-dashboard--move (or count 1)))
(defun silver-dashboard-previous (&optional count)
  "Move backward COUNT rows (one by default)."
  (interactive "p")
  (silver-dashboard--move (- (or count 1))))

(defun silver-dashboard-activate ()
  "Select a flow, or visit source or show row details."
  (interactive)
  (unless (and silver-dashboard--ready (silver-dashboard--current-binding-p))
    (user-error "Refresh the tile first"))
  (let ((row (or (silver-dashboard--row) (user-error "No item at point"))))
    (cond
     ((eq silver-dashboard--tile 'flows) (silver-dashboard--select row))
     ((plist-get row :path)
      (let ((file (silver--source-file
                   (silver-client-binding-root silver-dashboard--binding)
                   (plist-get row :path))))
        (find-file-other-window file)
        (widen)
        (goto-char (point-min))
        (forward-line (1- (max 1 (or (plist-get row :line) 1))))
        (move-to-column (1- (max 1 (or (plist-get row :column) 1))))))
     (t (with-help-window "*Silver Dashboard Details*"
          (princ (format "%s\n\n%s\n\n%s" (plist-get row :label)
                         (plist-get row :status) (plist-get row :detail))))))))

(defun silver-dashboard-launch-row ()
  "Explicitly launch the action on the current row."
  (interactive)
  (unless (and silver-dashboard--ready (silver-dashboard--current-binding-p))
    (user-error "Refresh the tile first"))
  (let ((row (silver-dashboard--row))
        (buffer (current-buffer))
        (binding silver-dashboard--binding)
        (selection (unless (eq silver-dashboard--tile 'overview)
                     silver-dashboard--selection))
        (connection silver-dashboard--connection)
        (generation (cl-incf silver-dashboard--generation)))
    (unless (plist-get row :action) (user-error "No launch action on this row"))
    (setq silver-dashboard--ready nil
          silver-dashboard--pending-action
          (list row selection generation))
    (silver-dashboard--header "Launching…")
    (silver-dashboard-launch
     binding silver-dashboard--tile row selection
     (lambda (diagnostic)
       (when (silver-dashboard--request-current-p buffer generation binding connection)
         (with-current-buffer buffer
           (message "Silver: %s" diagnostic)
           (silver-dashboard-refresh))))
     (lambda (diagnostic)
       (when (silver-dashboard--request-current-p buffer generation binding connection)
         (with-current-buffer buffer
           (setq silver-dashboard--pending-action nil)
           (silver-dashboard--header diagnostic)
           (when (eq silver-dashboard--tile 'flows)
             (silver-dashboard--select nil))
           (message "Silver: %s" diagnostic)))))))

(defun silver-dashboard-action-current-p (binding row selection)
  "Whether a pending explicit launch still belongs to the visible dashboard."
  (and (eq binding silver-dashboard--binding)
       (silver-dashboard--current-binding-p)
       (cl-some
        (lambda (entry)
          (when-let ((buffer (silver-dashboard--buffer (car entry))))
            (and (get-buffer-window buffer t)
                 (equal selection (unless (eq (car entry) 'overview)
                                    silver-dashboard--selection))
                 (with-current-buffer buffer
                   (and (equal silver-dashboard--pending-action
                               (list row selection silver-dashboard--generation))
                        (equal row (silver-dashboard--row)))))))
        silver-dashboard--tiles)))

(defun silver-dashboard-hide-tile (&optional tile)
  "Hide TILE (the current tile by default) and invalidate its pending launch."
  (interactive)
  (when-let* ((buffer (silver-dashboard--buffer
                       (or tile silver-dashboard--tile silver-dashboard--last-tile)))
              (window (get-buffer-window buffer)))
    (with-current-buffer buffer (setq silver-dashboard--pending-action nil))
    (delete-window window))
  (unless (silver-dashboard--visible-p) (silver-dashboard--stop-timer)))

(defun silver-dashboard-hide ()
  "Hide dashboard tiles in this frame, retaining their contents."
  (interactive)
  (dolist (entry silver-dashboard--tiles)
    (silver-dashboard-hide-tile (car entry))))

(defun silver-dashboard-source ()
  "Return focus to the source editor."
  (interactive)
  (let ((window (frame-parameter nil 'silver-dashboard-source)))
    (unless (and (window-live-p window) (not (window-parameter window 'window-side)))
      (setq window (cl-find-if (lambda (w) (not (window-parameter w 'window-side)))
                               (window-list))))
    (when (window-live-p window) (select-window window))))

(defun silver-dashboard--fit (window)
  (with-current-buffer (window-buffer window)
    (let* ((width (window-body-width window))
           (item (max 8 (min 26 (/ width 3))))
           (status (max 10 (min 17 (/ width 3))))
           (detail (max 5 (- width item status 5)))
           (format (vector (list "Item" item nil) (list "Status" status nil)
                           (list "Detail" detail nil))))
      (unless (equal format tabulated-list-format)
        (setq tabulated-list-format format)
        (tabulated-list-init-header)
        (silver-dashboard--render silver-dashboard--rows)))))

(defun silver-dashboard--resize (frame)
  (dolist (entry silver-dashboard--tiles)
    (when-let* ((buffer (silver-dashboard--buffer (car entry)))
                (window (get-buffer-window buffer frame)))
      (silver-dashboard--fit window))))

(add-hook 'window-size-change-functions #'silver-dashboard--resize)

(defun silver-dashboard--visible-p ()
  (cl-some (lambda (entry)
             (when-let ((buffer (silver-dashboard--buffer (car entry))))
               (get-buffer-window buffer t)))
           silver-dashboard--tiles))

(defun silver-dashboard--stop-timer ()
  (when (timerp silver-dashboard--timer)
    (cancel-timer silver-dashboard--timer))
  (setq silver-dashboard--timer nil))

(defun silver-dashboard--poll ()
  (cond
   ((or (not silver-dashboard-stage-refresh-interval)
        (not (silver-dashboard--visible-p)))
    (silver-dashboard--stop-timer))
   ((and (silver-dashboard--current-binding-p)
         silver-dashboard--selection
         (not (active-minibuffer-window))
         (not (cl-some (lambda (entry)
                         (when-let ((buffer (silver-dashboard--buffer (car entry))))
                           (buffer-local-value 'silver-dashboard--pending-action buffer)))
                       silver-dashboard--tiles)))
    (when-let ((buffer (silver-dashboard--buffer 'stages)))
      (when (get-buffer-window buffer t)
        (with-current-buffer buffer
          (unless silver-dashboard--loading (silver-dashboard-refresh t))))))))

(defun silver-dashboard--start-timer ()
  (when (and silver-dashboard-stage-refresh-interval
             (> silver-dashboard-stage-refresh-interval 0)
             (not (timerp silver-dashboard--timer)))
    (setq silver-dashboard--timer
          (run-at-time silver-dashboard-stage-refresh-interval
                       silver-dashboard-stage-refresh-interval
                       #'silver-dashboard--poll))))

(defun silver-dashboard--display (tile &optional all)
  (let ((wide (>= (frame-width) silver-dashboard-min-width)))
    (unless (window-parameter (selected-window) 'window-side)
      (set-frame-parameter nil 'silver-dashboard-source (selected-window)))
    (unless wide
      (dolist (entry silver-dashboard--tiles)
        (unless (eq tile (car entry)) (silver-dashboard-hide-tile (car entry)))))
    (dolist (entry silver-dashboard--tiles)
      (when (or (and all wide) (eq tile (car entry)))
        (unless (get-buffer-window (silver-dashboard--buffer (car entry)) t)
          (with-current-buffer (silver-dashboard--buffer (car entry))
            (setq silver-dashboard--pending-action nil)))
        (display-buffer-in-side-window
         (silver-dashboard--buffer (car entry))
         `((side . bottom) (slot . ,(cl-position entry silver-dashboard--tiles))
           (window-height . 0.30)))))
    (silver-dashboard--resize (selected-frame))
    (silver-dashboard--start-timer)))

(defun silver-dashboard-focus (&optional tile)
  "Focus TILE, showing the dashboard if hidden."
  (interactive (list (silver-dashboard--read-tile)))
  (setq tile (or tile silver-dashboard--last-tile))
  (unless (silver-dashboard--buffer tile) (user-error "Open the Silver dashboard first"))
  (silver-dashboard--display tile)
  (setq silver-dashboard--last-tile tile)
  (select-window (get-buffer-window (silver-dashboard--buffer tile))))

(defun silver-dashboard--read-tile ()
  (car (rassoc (completing-read "Silver tile: " (mapcar #'cdr silver-dashboard--tiles)
                               nil t)
              silver-dashboard--tiles)))

(defun silver-dashboard-toggle-tile (tile)
  "Toggle visibility of TILE without affecting the other tiles."
  (interactive (list (silver-dashboard--read-tile)))
  (unless (silver-dashboard--buffer tile) (user-error "Open the Silver dashboard first"))
  (if (get-buffer-window (silver-dashboard--buffer tile))
      (silver-dashboard-hide-tile tile)
    (silver-dashboard--display tile)))

(defun silver-dashboard-focus-overview () (interactive) (silver-dashboard-focus 'overview))
(defun silver-dashboard-focus-stages () (interactive) (silver-dashboard-focus 'stages))
(defun silver-dashboard-focus-flows () (interactive) (silver-dashboard-focus 'flows))

(defun silver-dashboard-keys ()
  "Show dashboard key hints."
  (interactive)
  (message "Silver: j/k move (e.g. 10j), r/g refresh, RET select/details, R launch, M-1/2/3 focus, TAB cycle, q hide tile, Q hide all, T toggle tile, Esc source, e explorer"))

(defun silver-dashboard-cycle ()
  "Focus the next tile, including on narrow frames."
  (interactive)
  (let* ((tile (or silver-dashboard--tile silver-dashboard--last-tile))
         (index (cl-position tile silver-dashboard--tiles :key #'car)))
    (silver-dashboard-focus (car (nth (% (1+ index) 3) silver-dashboard--tiles)))))

(defvar silver-dashboard-mode-map
  (let ((map (make-sparse-keymap)))
    (dolist (binding '(("g" . silver-dashboard-refresh) ("r" . silver-dashboard-refresh)
                       ("j" . silver-dashboard-next) ("k" . silver-dashboard-previous)
                       ("n" . silver-dashboard-next) ("p" . silver-dashboard-previous)
                       ("<down>" . silver-dashboard-next) ("<up>" . silver-dashboard-previous)
                       ("RET" . silver-dashboard-activate) ("R" . silver-dashboard-launch-row)
                       ("TAB" . silver-dashboard-cycle) ("q" . silver-dashboard-hide-tile)
                       ("Q" . silver-dashboard-hide) ("T" . silver-dashboard-toggle-tile)
                        ("M-1" . silver-dashboard-focus-overview)
                        ("M-2" . silver-dashboard-focus-stages)
                        ("M-3" . silver-dashboard-focus-flows)
                       ("<escape>" . silver-dashboard-source)
                       ("?" . silver-dashboard-keys)
                       ("e" . silver-show)))
      (define-key map (kbd (car binding)) (cdr binding)))
    (dotimes (digit 10)
      (define-key map (number-to-string digit) #'digit-argument))
    (define-key map [remap next-line] #'silver-dashboard-next)
    (define-key map [remap previous-line] #'silver-dashboard-previous)
    map))

(define-derived-mode silver-dashboard-mode tabulated-list-mode "Silver Dashboard"
  "Browse a Silver dashboard tile."
  (setq tabulated-list-format [("Item" 20 nil) ("Status" 15 nil) ("Detail" 40 nil)]
        tabulated-list-padding 1
        truncate-lines t
        mode-line-format '(" ? keys | [count]j/k r RET R | M-1/2/3 TAB | q/Q T Esc e"))
  (tabulated-list-init-header))

(with-eval-after-load 'evil
  (evil-set-initial-state 'silver-dashboard-mode 'emacs))

(defun silver-dashboard-open (binding)
  "Show dashboard for BINDING without moving focus away from the editor."
  (let ((rebind (or (not (eq binding silver-dashboard--binding))
                    (not (equal silver-dashboard--connection silver--connect-generation))
                    (cl-some (lambda (entry) (not (silver-dashboard--buffer (car entry))))
                             silver-dashboard--tiles))))
    (setq silver-dashboard--binding binding
          silver-dashboard--connection silver--connect-generation)
    (when rebind (setq silver-dashboard--selection nil))
    (dolist (entry silver-dashboard--tiles)
      (with-current-buffer (get-buffer-create (format "*Silver %s*" (cdr entry)))
        (unless (eq major-mode 'silver-dashboard-mode) (silver-dashboard-mode))
        (setq silver-dashboard--tile (car entry))
        (when rebind
          (setq silver-dashboard--ready nil
                silver-dashboard--loading nil
                silver-dashboard--pending-action nil)
          (cl-incf silver-dashboard--generation)
          (silver-dashboard--render nil))))
    (when-let* ((explorer (get-buffer "*Silver*"))
                (window (get-buffer-window explorer)))
      (when (window-parameter window 'window-side)
        (delete-window window)))
    (save-selected-window (silver-dashboard--display silver-dashboard--last-tile t))
    (silver-dashboard-keys)
    (when rebind
      (with-current-buffer (silver-dashboard--buffer 'stages)
        (silver-dashboard--header "Waiting for flow catalog"))
      (dolist (tile '(overview flows))
        (with-current-buffer (silver-dashboard--buffer tile) (silver-dashboard-refresh))))))

;;;###autoload
(defun silver-dashboard ()
  "Show the dashboard for the current verified Silver connection."
  (interactive)
  (require 'silver)
  (let ((binding (silver-dashboard--verified-binding)))
    (unless binding (user-error "Connect to Silver first"))
    (silver-dashboard-open binding)))

(provide 'silver-dashboard)
;;; silver-dashboard.el ends here
