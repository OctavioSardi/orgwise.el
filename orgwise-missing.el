;;; orgwise-missing.el --- Missing highlights triage for Orgwise -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Octavio Sardi
;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Missing highlights triage view (`orgwise-missing') for inspecting
;; highlights whose Org text moved or changed beyond the fuzzy rematch
;; threshold, re-linking them to active highlights without losing review
;; history, or pruning them permanently from active views and stats.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'orgwise-index)
(require 'orgwise-parse)
(require 'orgwise-review)

;;;###autoload
(defun orgwise-relink (from-id to-id)
  "Re-link missing highlight FROM-ID to active highlight TO-ID.
Appends a path-free `relink' Journal Event without modifying any
Org file, transferring schedule, review tags, mute state and
promotion links onto TO-ID and retiring FROM-ID across all hosts."
  (orgwise--ensure)
  (unless (and (stringp from-id) (not (string-empty-p from-id))
               (stringp to-id) (not (string-empty-p to-id)))
    (user-error "Orgwise: invalid highlight id"))
  (when (equal from-id to-id)
    (user-error "Orgwise: cannot re-link a highlight to itself"))
  (orgwise-journal-append 'relink :from from-id :to to-id))

;;;###autoload
(defun orgwise-prune (id)
  "Permanently prune missing highlight ID from active views and stats.
Appends a path-free `prune' Journal Event without modifying any Org file."
  (orgwise--ensure)
  (unless (and (stringp id) (not (string-empty-p id)))
    (user-error "Orgwise: invalid highlight id"))
  (orgwise-journal-append 'prune :hid id))

;;;###autoload
(defun orgwise-relink-candidates (missing-hl)
  "Return active highlights ranked as re-link candidates for MISSING-HL.
Candidates in the same file come first, then highest text similarity
via `orgwise-similarity'."
  (orgwise--ensure)
  (let* ((missing-id (plist-get missing-hl :id))
         (missing-file (plist-get missing-hl :file))
         (missing-text (or (plist-get missing-hl :text) ""))
         (active (cl-remove-if
                  (lambda (hl) (equal (plist-get hl :id) missing-id))
                  (orgwise-highlights :include-muted t)))
         (scored (mapcar
                  (lambda (hl)
                    (list (and missing-file
                               (plist-get hl :file)
                               (string= missing-file (plist-get hl :file)))
                          (orgwise-similarity missing-text
                                              (or (plist-get hl :text) ""))
                          hl))
                  active)))
    (mapcar #'cl-third
            (sort scored
                  (lambda (a b)
                    (cond
                     ((and (car a) (not (car b))) t)
                     ((and (not (car a)) (car b)) nil)
                     ((/= (cadr a) (cadr b)) (> (cadr a) (cadr b)))
                     (t (string-lessp (or (plist-get (cl-third a) :id) "")
                                      (or (plist-get (cl-third b) :id) "")))))))))

(defun orgwise-missing--list ()
  "Return all unpruned, unrelinked missing highlights."
  (cl-remove-if-not
   (lambda (hl) (plist-get hl :missing))
   (orgwise-highlights :include-missing t :include-muted t)))

(defun orgwise-missing--schedule-summary (hl)
  "Return a human-readable schedule summary string for highlight HL."
  (let ((interval (or (plist-get hl :interval) 0)))
    (format "due %s  interval %s  reps %d%s"
            (or (plist-get hl :due) "—")
            (orgwise--format-interval interval)
            (or (plist-get hl :repetitions) 0)
            (if (plist-get hl :muted) "  [muted]" ""))))

(defun orgwise-missing--candidate-label (hl missing-file)
  "Format candidate highlight HL for completion, noting MISSING-FILE match."
  (let* ((same (and missing-file (plist-get hl :file)
                    (string= missing-file (plist-get hl :file))))
         (file-part (if (plist-get hl :file)
                        (file-name-nondirectory (plist-get hl :file))
                      "(unknown)"))
         (text (orgwise-truncate (or (plist-get hl :text) "") 72)))
    (format "%s[%s] %s (%s)"
            (if same "* " "  ")
            file-part
            text
            (plist-get hl :id))))

(defun orgwise-missing--id-at-point ()
  "Return the missing highlight id at point, or signal an error."
  (or (get-text-property (point) 'orgwise-missing-id)
      (user-error "Orgwise: no missing highlight at point")))

(defun orgwise-missing--render ()
  "Render all unpruned missing highlights into the current buffer."
  (let ((inhibit-read-only t)
        (missing (orgwise-missing--list)))
    (erase-buffer)
    (insert (propertize "Orgwise missing highlights" 'face 'orgwise-title)
            (propertize (format "  (%d)\n" (length missing)) 'face 'orgwise-meta))
    (insert (propertize "r re-link   p/d prune   o/RET open file   g refresh   q quit\n\n"
                        'face 'orgwise-meta))
    (if (null missing)
        (insert "No missing highlights.\n")
      (dolist (hl missing)
        (let ((start (point))
              (id (plist-get hl :id))
              (color (or (plist-get hl :color) "yellow"))
              (text (or (plist-get hl :text) ""))
              (note (plist-get hl :note))
              (source (or (plist-get hl :source-title) "—"))
              (file (or (plist-get hl :file) "—"))
              (heading (let ((h (plist-get hl :heading)))
                         (cond
                          ((consp h) (string-join h " / "))
                          ((and (stringp h) (not (string-empty-p h))) h)
                          (t "—")))))
          (insert (propertize (format " %s " (orgwise-color-display-label color))
                              'face (orgwise-color-face color))
                  " " text "\n")
          (when (and note (not (string-empty-p note)))
            (insert (propertize (format "  Note: %s\n" note) 'face 'orgwise-note)))
          (insert (propertize (format "  Source: %s  |  File: %s  |  Heading: %s\n"
                                      source file heading)
                              'face 'orgwise-meta))
          (insert (propertize (format "  Schedule: %s\n"
                                      (orgwise-missing--schedule-summary hl))
                              'face 'orgwise-meta))
          (put-text-property start (point) 'orgwise-missing-id id)
          (insert "\n"))))
    (goto-char (or (next-single-property-change (point-min) 'orgwise-missing-id)
                   (point-min)))))

(defun orgwise-missing-relink-at-point ()
  "Re-link the missing highlight at point to an active highlight."
  (interactive)
  (let* ((id (orgwise-missing--id-at-point))
         (missing-hl (cl-find id (orgwise-missing--list)
                              :key (lambda (h) (plist-get h :id))
                              :test #'equal))
         (cands (and missing-hl (orgwise-relink-candidates missing-hl))))
    (unless cands
      (user-error "Orgwise: no active highlights available to re-link"))
    (let* ((missing-file (plist-get missing-hl :file))
           (table (mapcar (lambda (h)
                            (cons (orgwise-missing--candidate-label h missing-file)
                                  (plist-get h :id)))
                          cands))
           (completion-fn
            (lambda (str pred action)
              (if (eq action 'metadata)
                  '(metadata (display-sort-function . identity))
                (complete-with-action action table str pred))))
           (choice (completing-read "Re-link to highlight: " completion-fn nil t))
           (target-id (cdr (assoc choice table))))
      (when target-id
        (orgwise-relink id target-id)
        (orgwise-missing--render)
        (message "Orgwise: re-linked %s -> %s" id target-id)))))

(defun orgwise-missing-prune-at-point ()
  "Permanently prune the missing highlight at point."
  (interactive)
  (let ((id (orgwise-missing--id-at-point)))
    (when (y-or-n-p "Permanently prune this missing highlight? ")
      (orgwise-prune id)
      (orgwise-missing--render)
      (message "Orgwise: pruned %s" id))))

(defun orgwise-missing-open-at-point ()
  "Open the source file of the missing highlight at point if it still exists."
  (interactive)
  (let* ((id (orgwise-missing--id-at-point))
         (hl (cl-find id (orgwise-missing--list)
                      :key (lambda (h) (plist-get h :id))
                      :test #'equal))
         (file (and hl (plist-get hl :file)))
         (pos (and hl (plist-get hl :position))))
    (unless (and file (file-exists-p file))
      (user-error "Orgwise: source file no longer exists"))
    (find-file-other-window file)
    (when (and (integerp pos) (<= pos (point-max)))
      (goto-char pos))))

(defvar-keymap orgwise-missing-mode-map
  :doc "Keymap for `orgwise-missing-mode'."
  :parent special-mode-map
  "r" #'orgwise-missing-relink-at-point
  "p" #'orgwise-missing-prune-at-point
  "d" #'orgwise-missing-prune-at-point
  "o" #'orgwise-missing-open-at-point
  "RET" #'orgwise-missing-open-at-point
  "g" #'revert-buffer
  "q" #'quit-window
  "?" #'describe-mode)

(define-derived-mode orgwise-missing-mode special-mode "Orgwise-Missing"
  "Triage view for missing Orgwise highlights."
  :group 'orgwise
  (setq-local revert-buffer-function
              (lambda (&rest _)
                (orgwise--maybe-sync-before-open)
                (orgwise-missing--render)))
  (setq-local orgwise-refresh-view-function
              (lambda (&optional _id) (orgwise-missing--render)))
  (orgwise--enter-evil-normal-state))

(orgwise--install-evil-keys
 'orgwise-missing-mode orgwise-missing-mode-map
 "r" #'orgwise-missing-relink-at-point
 "p" #'orgwise-missing-prune-at-point
 "d" #'orgwise-missing-prune-at-point
 "o" #'orgwise-missing-open-at-point
 (kbd "RET") #'orgwise-missing-open-at-point
 "g" #'revert-buffer
 "q" #'quit-window
 "?" #'describe-mode)

;;;###autoload
(defun orgwise-missing ()
  "Open the missing highlights triage buffer."
  (interactive)
  (orgwise--maybe-sync-before-open)
  (with-current-buffer (get-buffer-create "*orgwise-missing*")
    (orgwise-missing-mode)
    (orgwise-missing--render)
    (pop-to-buffer (current-buffer))))

(provide 'orgwise-missing)

;; Local Variables:
;; package-lint-main-file: "orgwise.el"
;; End:

;;; orgwise-missing.el ends here
