;;; orgwise-browse.el --- Browse, search stats and JSON export -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Octavio Sardi

;; Author: Octavio Sardi
;; URL: https://github.com/OctavioSardi/orgwise.el
;; SPDX-License-Identifier: MIT

;; This file is part of Orgwise.  See orgwise.el for the license.

;;; Commentary:

;; A tabulated list of highlights, a stats buffer, and a JSON export
;; of the public highlight records.  Completion search lives in
;; `orgwise-search'.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'orgwise-review)

(defvar orgwise-version)
(defvar orgwise-browse-preview)

(defconst orgwise-browse-preview-buffer "*orgwise-browse-preview*"
  "Name of the live preview buffer used by `orgwise-browse'.")

(defvar-local orgwise-browse--filters nil
  "Plist of active browse filters: :color :tag :source :text :muted.")

(defvar-local orgwise-browse--preview-enabled nil
  "Non-nil when the live preview pane is active in this browse buffer.")

(defvar-local orgwise-browse--preview-id nil
  "Highlight id currently rendered in `orgwise-browse-preview-buffer'.")

(defvar-local orgwise-browse--preview-window nil
  "Window created by this browse buffer for `orgwise-browse-preview-buffer'.")

(defvar-local orgwise-browse--marked nil
  "Hash table of marked highlight ids in this browse buffer.")

(declare-function orgwise-digest "orgwise-digest" (&optional scope))
(declare-function orgwise-set-color "orgwise-author" (id color))
(declare-function orgwise-act "orgwise-actions" ())

(defun orgwise-browse--filtered ()
  "Return public highlights matching the buffer's filters."
  (let ((filters orgwise-browse--filters))
    (orgwise-highlights
     :color (plist-get filters :color)
     :tag (plist-get filters :tag)
     :source (plist-get filters :source)
     :text (plist-get filters :text)
     :include-muted (plist-get filters :muted))))

(defun orgwise-browse--entries ()
  "Build `tabulated-list-entries' for the current filters."
  (mapcar
   (lambda (hl)
     (let ((id (plist-get hl :id)))
       (list id
             (vector
              (if (and orgwise-browse--marked
                       (gethash id orgwise-browse--marked))
                  "*"
                " ")
              (propertize (or (plist-get hl :color) "")
                          'face (orgwise-color-face (plist-get hl :color)))
              (orgwise-truncate (or (plist-get hl :text) "") 64)
              (orgwise-truncate (or (plist-get hl :source-title) "") 32)
              (orgwise-truncate (string-join (or (plist-get hl :tags) '()) ",") 24)
              (or (plist-get hl :due) "")))))
   (orgwise-browse--filtered)))

(defvar orgwise-browse-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "RET") #'orgwise-browse-open)
    (define-key map (kbd "o") #'orgwise-browse-open)
    (define-key map (kbd "n") #'orgwise-browse-edit-note)
    (define-key map (kbd "c") #'orgwise-browse-recolor)
    (define-key map (kbd "t") #'orgwise-browse-tag)
    (define-key map (kbd ".") #'orgwise-act)
    (define-key map (kbd "a") #'orgwise-act)
    (define-key map (kbd "m") #'orgwise-browse-mark)
    (define-key map (kbd "u") #'orgwise-browse-unmark)
    (define-key map (kbd "U") #'orgwise-browse-unmark-all)
    (define-key map (kbd "*") #'orgwise-browse-mark-all)
    (define-key map (kbd "d") #'orgwise-browse-bulk-mute)
    (define-key map (kbd "D") #'orgwise-browse-bulk-unmute)
    (define-key map (kbd "+") #'orgwise-browse-bulk-add-tag)
    (define-key map (kbd "-") #'orgwise-browse-bulk-remove-tag)
    (define-key map (kbd "E") #'orgwise-browse-bulk-export)
    (define-key map (kbd "R") #'orgwise-browse-review-marked)
    (define-key map (kbd "W") #'orgwise-browse-digest-marked)
    (define-key map (kbd "/") #'orgwise-browse-filter-text)
    (define-key map (kbd "C") #'orgwise-browse-filter-color)
    (define-key map (kbd "s") #'orgwise-browse-filter-source)
    (define-key map (kbd "T") #'orgwise-browse-filter-tag)
    (define-key map (kbd "M") #'orgwise-browse-toggle-muted)
    (define-key map (kbd "p") #'orgwise-browse-toggle-preview)
    (define-key map (kbd "SPC") #'orgwise-browse-toggle-preview)
    (define-key map (kbd "q") #'orgwise-browse-quit)
    (define-key map (kbd "DEL") #'orgwise-browse-clear-filters)
    map)
  "Keymap for `orgwise-browse-mode'.")

(define-derived-mode orgwise-browse-mode tabulated-list-mode "Orgwise"
  "Browse indexed highlights.

\\<orgwise-browse-mode-map>
\\[orgwise-browse-open] opens the source, \\[orgwise-browse-edit-note]
edits the note, \\[orgwise-browse-recolor] recolours,
\\[orgwise-browse-tag] edits review tags, \\[orgwise-act] opens
synthesis actions.
\\[orgwise-browse-mark] marks, \\[orgwise-browse-unmark] unmarks,
\\[orgwise-browse-mark-all] marks all, \\[orgwise-browse-unmark-all]
unmarks all.  \\[orgwise-browse-bulk-mute] mutes,
\\[orgwise-browse-bulk-unmute] unmutes, \\[orgwise-browse-bulk-add-tag]
and \\[orgwise-browse-bulk-remove-tag] bulk-tag,
\\[orgwise-browse-bulk-export] exports, \\[orgwise-browse-review-marked]
reviews marked, \\[orgwise-browse-digest-marked] digests marked.
\\[orgwise-browse-toggle-preview] toggles the live preview pane.
\\[orgwise-browse-filter-text], \\[orgwise-browse-filter-color],
\\[orgwise-browse-filter-source] and \\[orgwise-browse-filter-tag]
filter the list.  \\[orgwise-browse-clear-filters] clears filters.
\\[tabulated-list-revert] reloads the list."
  :group 'orgwise
  (setq tabulated-list-format
        [("*" 1 t)
         ("Color" 8 t)
         ("Text" 64 t)
         ("Source" 32 t)
         ("Tags" 24 t)
         ("Due" 12 t)])
  (setq tabulated-list-entries #'orgwise-browse--entries)
  (setq tabulated-list-sort-key '("Due" . nil))
  (setq tabulated-list-padding 1)
  (setq orgwise-browse--marked (make-hash-table :test #'equal))
  (setq orgwise-browse--preview-enabled orgwise-browse-preview)
  (add-hook 'post-command-hook #'orgwise-browse--update-preview nil t)
  (add-hook 'kill-buffer-hook #'orgwise-browse--close-preview nil t)
  (tabulated-list-init-header)
  (orgwise--enter-evil-normal-state))

(orgwise--install-evil-keys
 'orgwise-browse-mode orgwise-browse-mode-map
 (kbd "RET") #'orgwise-browse-open
 "o" #'orgwise-browse-open
 "n" #'orgwise-browse-edit-note
 "c" #'orgwise-browse-recolor
 "t" #'orgwise-browse-tag
 "." #'orgwise-act
 "a" #'orgwise-act
 "m" #'orgwise-browse-mark
 "u" #'orgwise-browse-unmark
 "U" #'orgwise-browse-unmark-all
 "*" #'orgwise-browse-mark-all
 "d" #'orgwise-browse-bulk-mute
 "D" #'orgwise-browse-bulk-unmute
 "+" #'orgwise-browse-bulk-add-tag
 "-" #'orgwise-browse-bulk-remove-tag
 "E" #'orgwise-browse-bulk-export
 "R" #'orgwise-browse-review-marked
 "W" #'orgwise-browse-digest-marked
 "/" #'orgwise-browse-filter-text
 "C" #'orgwise-browse-filter-color
 "s" #'orgwise-browse-filter-source
 "T" #'orgwise-browse-filter-tag
 "M" #'orgwise-browse-toggle-muted
 "p" #'orgwise-browse-toggle-preview
 (kbd "SPC") #'orgwise-browse-toggle-preview
 (kbd "DEL") #'orgwise-browse-clear-filters
 "g" #'revert-buffer
 "q" #'orgwise-browse-quit
 "?" #'describe-mode)

(defun orgwise-browse--id ()
  "Return the id of the highlight at point."
  (or (tabulated-list-get-id)
      (user-error "No highlight on this line")))

(defun orgwise-browse--schedule-summary (hl)
  "Return a human-readable schedule summary string for highlight HL."
  (let* ((today (orgwise-today))
         (muted (plist-get hl :muted))
         (due (plist-get hl :due))
         (interval (or (plist-get hl :interval) 0))
         (reps (or (plist-get hl :repetitions) 0))
         (last (plist-get hl :last-review))
         (tuning (plist-get hl :tuning))
         (excluded (plist-get tuning :excluded))
         (mult (plist-get tuning :multiplier))
         (status (cond
                  (muted "muted")
                  (excluded "excluded")
                  ((null last) "new")
                  ((and due (not (string-lessp today due))) "due")
                  (t "scheduled"))))
    (format "%s | due %s | interval %s | reps %d | tuning %s | muted %s"
            status
            (or due "none")
            (if (> interval 0) (orgwise--format-interval interval) "0d")
            reps
            (cond
             (excluded "never")
             ((numberp mult) (format "%.2gx" mult))
             (t "1x"))
            (if muted "yes" "no"))))

(defun orgwise-browse--render-preview (hl)
  "Render highlight plist HL into `orgwise-browse-preview-buffer'."
  (let ((buf (get-buffer-create orgwise-browse-preview-buffer)))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (unless (derived-mode-p 'special-mode)
          (special-mode))
        (erase-buffer)
        (if (null hl)
            (insert (propertize "No highlight selected.\n" 'face 'orgwise-meta))
          (let* ((color (plist-get hl :color))
                 (role (orgwise-color-display-label color))
                 (text (or (plist-get hl :text) ""))
                 (note (plist-get hl :note))
                 (title (plist-get hl :source-title))
                 (author (plist-get hl :author))
                 (site (plist-get hl :site))
                 (url (plist-get hl :source-url))
                 (heading (plist-get hl :heading))
                 (file (plist-get hl :file))
                 (promoted (plist-get hl :promoted-to))
                 (org-tags (cl-remove-duplicates
                            (append (plist-get hl :file-tags)
                                    (plist-get hl :heading-tags))
                            :test #'equal))
                 (review-tags (plist-get hl :review-tags)))
            (insert (propertize (format " %s " role)
                                'face (orgwise-color-face color))
                    "\n\n")
            (insert (propertize text 'face (orgwise-color-face color)) "\n\n")
            (when (and note (not (string-empty-p note)))
              (insert (propertize "Note: " 'face 'orgwise-meta)
                      (propertize note 'face 'orgwise-note)
                      "\n\n"))
            (when (and title (not (string-empty-p title)))
              (insert (propertize "Source: " 'face 'orgwise-meta)
                      (propertize title 'face 'orgwise-title) "\n"))
            (when (or (and author (not (string-empty-p author)))
                      (and site (not (string-empty-p site))))
              (insert (propertize "By: " 'face 'orgwise-meta)
                      (string-join (cl-remove-if
                                    (lambda (s) (or (null s) (string-empty-p s)))
                                    (list author site))
                                   " · ")
                      "\n"))
            (when (and url (not (string-empty-p url)))
              (insert (propertize "URL: " 'face 'orgwise-meta) url "\n"))
            (when heading
              (let ((hstr (if (listp heading)
                              (string-join heading " / ")
                            heading)))
                (unless (string-empty-p hstr)
                  (insert (propertize "Heading: " 'face 'orgwise-meta)
                          hstr "\n"))))
            (when (and file (not (string-empty-p file)))
              (insert (propertize "File: " 'face 'orgwise-meta) file "\n"))
            (when promoted
              (insert (propertize "Promoted → " 'face 'orgwise-meta)
                      (string-join promoted ", ") "\n"))
            (insert (propertize "Org tags: " 'face 'orgwise-meta)
                    (if org-tags (string-join org-tags ", ") "(none)") "\n")
            (insert (propertize "Review tags: " 'face 'orgwise-meta)
                    (if review-tags (string-join review-tags ", ") "(none)") "\n")
            (insert (propertize "Schedule: " 'face 'orgwise-meta)
                    (orgwise-browse--schedule-summary hl) "\n")))
        (goto-char (point-min))))
    buf))

(defun orgwise-browse--show-preview ()
  "Display `orgwise-browse-preview-buffer' in a bottom window."
  (let* ((buf (get-buffer-create orgwise-browse-preview-buffer))
         (win (or (and (window-live-p orgwise-browse--preview-window)
                       orgwise-browse--preview-window)
                  (get-buffer-window buf))))
    (unless (window-live-p win)
      (setq win (display-buffer
                 buf
                 '((display-buffer-in-side-window)
                   (side . bottom)
                   (slot . 0)
                   (window-height . 0.35)))))
    (setq orgwise-browse--preview-window win)))

(defun orgwise-browse--close-preview ()
  "Close the live preview window if this browse buffer created it."
  (when (window-live-p orgwise-browse--preview-window)
    (ignore-errors (delete-window orgwise-browse--preview-window)))
  (setq orgwise-browse--preview-window nil)
  (setq orgwise-browse--preview-id nil))

(defun orgwise-browse--update-preview (&optional force)
  "Update `orgwise-browse-preview-buffer' for the highlight at point.
When FORCE is non-nil, re-render even if the highlight id did not change."
  (when (and (derived-mode-p 'orgwise-browse-mode)
             orgwise-browse--preview-enabled)
    (let ((id (tabulated-list-get-id)))
      (when (or force (not (equal id orgwise-browse--preview-id)))
        (setq orgwise-browse--preview-id id)
        (orgwise-browse--render-preview (and id (orgwise--public id)))
        (orgwise-browse--show-preview)))))

(defun orgwise-browse-toggle-preview ()
  "Toggle the live preview pane in `orgwise-browse'."
  (interactive)
  (setq orgwise-browse--preview-enabled (not orgwise-browse--preview-enabled))
  (if orgwise-browse--preview-enabled
      (orgwise-browse--update-preview t)
    (orgwise-browse--close-preview)))

(defun orgwise-browse-quit ()
  "Close the live preview pane and quit `orgwise-browse'."
  (interactive)
  (orgwise-browse--close-preview)
  (quit-window))

(defun orgwise-browse--refresh ()
  "Redraw the browse list and its filter header."
  (let ((filters orgwise-browse--filters)
        (marked (if orgwise-browse--marked
                    (hash-table-count orgwise-browse--marked)
                  0)))
    (setq header-line-format
          (format "Orgwise  color:%s  tag:%s  source:%s  text:%s  muted:%s%s"
                  (or (plist-get filters :color) "*")
                  (or (plist-get filters :tag) "*")
                  (or (plist-get filters :source) "*")
                  (or (plist-get filters :text) "*")
                  (if (plist-get filters :muted) "yes" "no")
                  (if (> marked 0) (format "  marked:%d" marked) ""))))
  (tabulated-list-revert)
  (tabulated-list-print t)
  (orgwise-browse--update-preview t))

(defun orgwise-browse--target-ids ()
  "Return marked highlight ids, or a list of the id at point if none marked."
  (if (and orgwise-browse--marked
           (> (hash-table-count orgwise-browse--marked) 0))
      (let ((visible (mapcar (lambda (hl) (plist-get hl :id))
                             (orgwise-browse--filtered)))
            (ids nil))
        (dolist (id visible)
          (when (gethash id orgwise-browse--marked)
            (push id ids)))
        (maphash (lambda (id _v)
                   (unless (member id ids)
                     (push id ids)))
                 orgwise-browse--marked)
        (nreverse ids))
    (list (orgwise-browse--id))))

(defun orgwise-browse-mark ()
  "Mark the highlight at point and move to the next line."
  (interactive)
  (unless orgwise-browse--marked
    (setq orgwise-browse--marked (make-hash-table :test #'equal)))
  (let ((id (orgwise-browse--id)))
    (puthash id t orgwise-browse--marked)
    (orgwise-browse--refresh)
    (forward-line 1)))

(defun orgwise-browse-unmark ()
  "Unmark the highlight at point and move to the next line."
  (interactive)
  (when orgwise-browse--marked
    (remhash (orgwise-browse--id) orgwise-browse--marked))
  (orgwise-browse--refresh)
  (forward-line 1))

(defun orgwise-browse-unmark-all ()
  "Clear all row marks in `orgwise-browse'."
  (interactive)
  (when orgwise-browse--marked
    (clrhash orgwise-browse--marked))
  (orgwise-browse--refresh))

(defun orgwise-browse-mark-all ()
  "Toggle marking all visible highlights in `orgwise-browse'."
  (interactive)
  (unless orgwise-browse--marked
    (setq orgwise-browse--marked (make-hash-table :test #'equal)))
  (let* ((visible (mapcar (lambda (hl) (plist-get hl :id))
                          (orgwise-browse--filtered)))
         (all-marked (and visible
                          (cl-every (lambda (id)
                                      (gethash id orgwise-browse--marked))
                                    visible))))
    (if all-marked
        (clrhash orgwise-browse--marked)
      (dolist (id visible)
        (puthash id t orgwise-browse--marked)))
    (orgwise-browse--refresh)))

(defun orgwise-browse-bulk-add-tag (tag)
  "Add review TAG to all marked highlights (or the highlight at point)."
  (interactive
   (list (completing-read "Add review tag: " (orgwise-all-tags) nil nil)))
  (let ((clean (string-trim tag))
        (ids (orgwise-browse--target-ids)))
    (when (string-empty-p clean)
      (user-error "Tag cannot be empty"))
    (dolist (id ids)
      (orgwise-add-tag id clean))
    (orgwise-browse--refresh)))

(defun orgwise-browse-bulk-remove-tag (tag)
  "Remove review TAG from all marked highlights (or the highlight at point)."
  (interactive
   (list (completing-read "Remove review tag: " (orgwise-all-tags) nil nil)))
  (let ((clean (string-trim tag))
        (ids (orgwise-browse--target-ids)))
    (when (string-empty-p clean)
      (user-error "Tag cannot be empty"))
    (dolist (id ids)
      (orgwise-remove-tag id clean))
    (orgwise-browse--refresh)))

(defun orgwise-browse-bulk-mute ()
  "Mute all marked highlights (or the highlight at point)."
  (interactive)
  (let ((ids (orgwise-browse--target-ids)))
    (dolist (id ids)
      (orgwise-mute id))
    (when orgwise-browse--marked
      (clrhash orgwise-browse--marked))
    (orgwise-browse--refresh)))

(defun orgwise-browse-bulk-unmute ()
  "Unmute all marked highlights (or the highlight at point)."
  (interactive)
  (let ((ids (orgwise-browse--target-ids)))
    (dolist (id ids)
      (orgwise-unmute id))
    (when orgwise-browse--marked
      (clrhash orgwise-browse--marked))
    (orgwise-browse--refresh)))

(defun orgwise-browse--format-bulk (highlights format)
  "Format HIGHLIGHTS list as FORMAT (`org', `markdown', or `json')."
  (pcase format
    ('json
     (let ((json-encoding-pretty-print t))
       (json-encode
        (list (cons "version" orgwise-version)
              (cons "generated" (format-time-string "%Y-%m-%dT%H:%M:%S"))
              (cons "highlights"
                    (mapcar #'orgwise--highlight-alist highlights))))))
    ('markdown
     (concat
      "# Orgwise Highlights\n\n"
      (mapconcat
       (lambda (hl)
         (let ((text (or (plist-get hl :text) ""))
               (note (plist-get hl :note))
               (src (or (plist-get hl :source-title) "")))
           (concat "> " text "\n"
                   (when (and note (not (string-empty-p note)))
                     (format "\nNote: %s\n" note))
                   (unless (string-empty-p src)
                     (format "\n— *%s*\n" src)))))
       highlights
       "\n")))
    (_
     (concat
      "#+title: Orgwise Highlights\n\n"
      (mapconcat
       (lambda (hl)
         (let ((text (or (plist-get hl :text) ""))
               (note (plist-get hl :note))
               (src (or (plist-get hl :source-title) "")))
           (concat "#+begin_quote\n" text "\n#+end_quote\n"
                   (when (and note (not (string-empty-p note)))
                     (format "Note: %s\n" note))
                   (unless (string-empty-p src)
                     (format "Source: %s\n" src)))))
       highlights
       "\n")))))

(defun orgwise-browse-bulk-export (format &optional file)
  "Export marked highlights (or highlight at point) in FORMAT to FILE.
FORMAT is one of `org', `markdown', or `json'.  When FILE is nil,
display the exported text in `*orgwise-export*'."
  (interactive
   (let* ((fmt (intern (completing-read "Export format: "
                                        '("org" "markdown" "json") nil t)))
          (default-name (pcase fmt
                          ('json "orgwise-selection.json")
                          ('markdown "orgwise-selection.md")
                          (_ "orgwise-selection.org")))
          (dest (read-file-name "Export to file: " nil nil nil default-name)))
     (list fmt dest)))
  (let* ((ids (orgwise-browse--target-ids))
         (highlights (delq nil (mapcar #'orgwise--public ids)))
         (content (orgwise-browse--format-bulk highlights format)))
    (if (and file (not (string-empty-p file)))
        (let ((coding-system-for-write 'utf-8-unix))
          (write-region content nil file nil 'silent)
          (when (called-interactively-p 'interactive)
            (message "Orgwise: exported %d highlights to %s"
                     (length highlights) file))
          file)
      (let ((buf (get-buffer-create "*orgwise-export*")))
        (with-current-buffer buf
          (let ((inhibit-read-only t))
            (erase-buffer)
            (insert content)
            (goto-char (point-min))))
        (pop-to-buffer buf)
        buf))))

(defun orgwise-browse-review-marked ()
  "Launch a scoped `orgwise-review' session for the marked highlights."
  (interactive)
  (orgwise-review (list :ids (orgwise-browse--target-ids))))

(defun orgwise-browse-digest-marked ()
  "Launch a scoped digest (or review fallback) for the marked highlights."
  (interactive)
  (let ((scope (list :ids (orgwise-browse--target-ids))))
    (if (fboundp 'orgwise-digest)
        (orgwise-digest scope)
      (orgwise-review scope))))

(defun orgwise-browse-open ()
  "Open the highlight at point."
  (interactive)
  (orgwise-open (orgwise-browse--id)))

(declare-function orgwise-edit-note "orgwise-author" (&optional id on-save))

(defun orgwise-browse-edit-note ()
  "Edit the note of the highlight at point using the popup note editor."
  (interactive)
  (let ((id (orgwise-browse--id))
        (buf (current-buffer)))
    (orgwise-edit-note
     id
     (lambda ()
       (when (buffer-live-p buf)
         (with-current-buffer buf
           (orgwise-browse--refresh)))))))

(defun orgwise-browse-recolor (color)
  "Recolour the highlight at point to COLOR."
  (interactive
   (let* ((choices (mapcar (lambda (c)
                             (cons (orgwise-color-display-label c) c))
                           orgwise-colors))
          (pick (completing-read "Recolour to: " choices nil nil)))
     (list (or (cdr (assoc pick choices)) pick))))
  (orgwise-set-color (orgwise-browse--id) color)
  (orgwise-browse--refresh))

(defun orgwise-browse-mute ()
  "Mute the highlight at point."
  (interactive)
  (orgwise-mute (orgwise-browse--id))
  (orgwise-browse--refresh))

(defun orgwise-browse-unmute ()
  "Unmute the highlight at point."
  (interactive)
  (orgwise-unmute (orgwise-browse--id))
  (orgwise-browse--refresh))

(defun orgwise-browse-tag ()
  "Edit review tags for the highlight at point."
  (interactive)
  (orgwise-edit-tags (orgwise-browse--id))
  (orgwise-browse--refresh))

(defun orgwise-browse--set (key value)
  "Set browse filter KEY to VALUE and redraw."
  (setq orgwise-browse--filters
        (plist-put orgwise-browse--filters key
                   (and value (not (string-empty-p value)) value)))
  (orgwise-browse--refresh))

(defun orgwise-browse-filter-text (text)
  "Filter the list to highlights containing TEXT."
  (interactive "sText: ")
  (orgwise-browse--set :text (string-trim text)))

(defun orgwise-browse-filter-color (color)
  "Filter the list to COLOR.  Empty input clears the colour filter."
  (interactive
   (let* ((choices (mapcar (lambda (c)
                             (cons (orgwise-color-display-label c) c))
                           orgwise-colors))
          (pick (completing-read "Color / role (empty to clear): "
                                 choices nil nil)))
     (list (or (cdr (assoc pick choices)) pick))))
  (orgwise-browse--set :color (string-trim color)))

(defun orgwise-browse-filter-source (source)
  "Filter the list to highlights whose source matches SOURCE."
  (interactive "sSource: ")
  (orgwise-browse--set :source (string-trim source)))

(defun orgwise-browse-filter-tag (tag)
  "Filter the list to highlights tagged TAG."
  (interactive "sTag: ")
  (orgwise-browse--set :tag (string-trim tag)))

(defun orgwise-browse-toggle-muted ()
  "Toggle whether muted highlights are listed."
  (interactive)
  (orgwise-browse--set :muted (if (plist-get orgwise-browse--filters :muted) nil "yes")))

(defun orgwise-browse-clear-filters ()
  "Remove every browse filter."
  (interactive)
  (setq orgwise-browse--filters nil)
  (orgwise-browse--refresh))

;;;###autoload
(defun orgwise-browse ()
  "List indexed highlights."
  (interactive)
  (orgwise--maybe-sync-before-open)
  (let ((buf (get-buffer-create "*orgwise-browse*")))
    (with-current-buffer buf
      (orgwise-browse-mode)
      (orgwise-browse--refresh))
    (pop-to-buffer buf)))

(defun orgwise--count-by (highlights keyfn)
  "Return an alist of (KEY . COUNT) for HIGHLIGHTS using KEYFN.
KEYFN returns a string or a list of strings."
  (let ((table (make-hash-table :test #'equal)))
    (dolist (hl highlights)
      (let ((key (funcall keyfn hl)))
        (dolist (item (if (listp key) key (list key)))
          (when (and item (not (string-empty-p item)))
            (puthash item (1+ (gethash item table 0)) table)))))
    (sort (let (pairs)
            (maphash (lambda (k v) (push (cons k v) pairs)) table)
            pairs)
          (lambda (a b) (> (cdr a) (cdr b))))))

(defun orgwise--month (date)
  "Return YYYY-MM for DATE, or nil."
  (when (and (stringp date) (>= (length date) 7))
    (substring date 0 7)))

(defun orgwise-stats--render ()
  "Insert the stats report into the current buffer."
  (let* ((inhibit-read-only t)
         (all (orgwise-highlights :include-muted t))
         (active (orgwise-highlights))
         (muted (cl-count-if (lambda (hl) (plist-get hl :muted)) all))
         (missing (length (orgwise-highlights :include-missing t :include-muted t)))
         (today (orgwise-today))
         (due (orgwise-due today))
         (over (cl-count-if (lambda (hl) (string-lessp (plist-get hl :due) today)) due)))
    (setq missing (- missing (length all)))
    (erase-buffer)
    (insert (propertize "Orgwise stats" 'face 'orgwise-title) "\n\n")
    (insert (format "Highlights: %d active, %d muted, %d missing\n"
                    (length active) muted (max 0 missing)))
    (insert (format "Due: %d (%d overdue)    streak: %d day%s\n\n"
                    (length due) over (orgwise-review-streak)
                    (if (= (orgwise-review-streak) 1) "" "s")))
    (orgwise-stats--section "By colour" (orgwise--count-by active (lambda (hl) (orgwise-color-display-label (plist-get hl :color)))))
    (orgwise-stats--section "By tag" (orgwise--count-by active (lambda (hl) (plist-get hl :tags))))
    (orgwise-stats--section "By source" (orgwise--count-by active (lambda (hl) (plist-get hl :source-title))))
    (orgwise-stats--section "By month" (orgwise--count-by active (lambda (hl) (orgwise--month (plist-get hl :first-seen)))))
    (goto-char (point-min))))

(defun orgwise-stats--section (title rows)
  "Insert TITLE and ROWS, an alist of (LABEL . COUNT)."
  (insert (propertize title 'face 'orgwise-title) "\n")
  (if (null rows)
      (insert "  (none)\n\n")
    (let ((width (apply #'max 8 (mapcar (lambda (row) (length (car row))) rows))))
      (dolist (row rows)
        (insert (format "  %s  %d\n" (concat (car row) (make-string (max 0 (- width (length (car row)))) ?\s))
                        (cdr row))))
      (insert "\n"))))

(define-derived-mode orgwise-stats-mode special-mode "Orgwise-Stats"
  "Summary of indexed highlights."
  :group 'orgwise
  (setq-local revert-buffer-function
              (lambda (&rest _)
                (orgwise--ensure)
                (orgwise-stats--render)))
  (orgwise--enter-evil-normal-state))

(orgwise--install-evil-keys
 'orgwise-stats-mode orgwise-stats-mode-map
 "g" #'revert-buffer
 "q" #'quit-window
 "?" #'describe-mode)

;;;###autoload
(defun orgwise-stats ()
  "Show totals, colours, tags, sources, months, streak and due counts."
  (interactive)
  (orgwise--ensure)
  (with-current-buffer (get-buffer-create "*orgwise-stats*")
    (orgwise-stats-mode)
    (orgwise-stats--render)
    (pop-to-buffer (current-buffer))))

(defun orgwise--json-bool (value)
  "Return a JSON boolean for VALUE."
  (if value t :json-false))

(defun orgwise--highlight-alist (hl)
  "Return HL as an alist suitable for `json-encode'."
  (let ((tuning (plist-get hl :tuning)))
    (list (cons "id" (plist-get hl :id))
          (cons "text" (plist-get hl :text))
          (cons "color" (plist-get hl :color))
          (cons "color_role" (plist-get hl :color-role))
          (cons "note" (plist-get hl :note))
          (cons "source_title" (plist-get hl :source-title))
          (cons "source_url" (plist-get hl :source-url))
          (cons "source_key" (plist-get hl :source-key))
          (cons "author" (plist-get hl :author))
          (cons "file" (plist-get hl :file))
          (cons "heading" (or (plist-get hl :heading) []))
          (cons "position" (or (plist-get hl :position) 0))
          (cons "tags" (or (plist-get hl :tags) []))
          (cons "file_tags" (or (plist-get hl :file-tags) []))
          (cons "heading_tags" (or (plist-get hl :heading-tags) []))
          (cons "first_seen" (plist-get hl :first-seen))
          (cons "due" (plist-get hl :due))
          (cons "interval" (or (plist-get hl :interval) 0))
          (cons "repetitions" (or (plist-get hl :repetitions) 0))
          (cons "ease" (or (plist-get hl :ease) 2.5))
          (cons "lapses" (or (plist-get hl :lapses) 0))
          (cons "last_review" (plist-get hl :last-review))
          (cons "muted" (orgwise--json-bool (plist-get hl :muted)))
          (cons "hotd_count" (or (plist-get hl :hotd-count) 0))
          (cons "promoted_to" (or (plist-get hl :promoted-to) []))
          (cons "tuning"
                (list (cons "excluded"
                            (orgwise--json-bool (plist-get tuning :excluded)))
                      (cons "multiplier" (plist-get tuning :multiplier)))))))

;;;###autoload
(defun orgwise-export-json (file &optional include-muted)
  "Write indexed highlights as JSON to FILE.
With a non-nil INCLUDE-MUTED (the interactive prefix argument),
muted highlights are included.  Missing highlights are not.
Review fields are part of each object.  Return FILE."
  (interactive
   (list (read-file-name "Export JSON to: " nil nil nil "orgwise.json")
         current-prefix-arg))
  (orgwise--ensure)
  (let* ((json-encoding-pretty-print t)
         (coding-system-for-write 'utf-8-unix)
         (highlights (mapcar #'orgwise--highlight-alist
                             (orgwise-highlights :include-muted include-muted)))
         (payload (list (cons "version" orgwise-version)
                        (cons "generated" (format-time-string "%Y-%m-%dT%H:%M:%S"))
                        (cons "highlights" highlights))))
    (write-region (json-encode payload) nil file nil 'silent)
    (when (called-interactively-p 'interactive)
      (message "Orgwise: wrote %d highlights to %s" (length highlights) file))
    file))

(provide 'orgwise-browse)

;; Local Variables:
;; package-lint-main-file: "orgwise.el"
;; End:

;;; orgwise-browse.el ends here
