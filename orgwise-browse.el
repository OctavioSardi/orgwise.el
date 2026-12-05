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

(defvar-local orgwise-browse--filters nil
  "Plist of active browse filters: :color :tag :source :text :muted.")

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
     (list (plist-get hl :id)
           (vector
            (propertize (or (plist-get hl :color) "")
                        'face (orgwise-color-face (plist-get hl :color)))
            (orgwise-truncate (or (plist-get hl :text) "") 64)
            (orgwise-truncate (or (plist-get hl :source-title) "") 32)
            (orgwise-truncate (string-join (or (plist-get hl :tags) '()) ",") 24)
            (or (plist-get hl :due) ""))))
   (orgwise-browse--filtered)))

(defvar orgwise-browse-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "RET") #'orgwise-browse-open)
    (define-key map (kbd "o") #'orgwise-browse-open)
    (define-key map (kbd "n") #'orgwise-browse-edit-note)
    (define-key map (kbd "d") #'orgwise-browse-mute)
    (define-key map (kbd "u") #'orgwise-browse-unmute)
    (define-key map (kbd "t") #'orgwise-browse-tag)
    (define-key map (kbd "/") #'orgwise-browse-filter-text)
    (define-key map (kbd "c") #'orgwise-browse-filter-color)
    (define-key map (kbd "s") #'orgwise-browse-filter-source)
    (define-key map (kbd "T") #'orgwise-browse-filter-tag)
    (define-key map (kbd "m") #'orgwise-browse-toggle-muted)
    (define-key map (kbd "DEL") #'orgwise-browse-clear-filters)
    map)
  "Keymap for `orgwise-browse-mode'.")

(define-derived-mode orgwise-browse-mode tabulated-list-mode "Orgwise"
  "Browse indexed highlights.

\\<orgwise-browse-mode-map>
\\[orgwise-browse-open] opens the source, \\[orgwise-browse-edit-note]
edits the note, \\[orgwise-browse-mute] mutes, \\[orgwise-browse-unmute]
unmutes, \\[orgwise-browse-tag] adds a review tag.
\\[orgwise-browse-filter-text], \\[orgwise-browse-filter-color],
\\[orgwise-browse-filter-source] and \\[orgwise-browse-filter-tag]
filter the list.  \\[orgwise-browse-clear-filters] clears filters.
\\[tabulated-list-revert] reloads the list."
  :group 'orgwise
  (setq tabulated-list-format
        [("Color" 8 t)
         ("Text" 64 t)
         ("Source" 32 t)
         ("Tags" 24 t)
         ("Due" 12 t)])
  (setq tabulated-list-entries #'orgwise-browse--entries)
  (setq tabulated-list-sort-key '("Due" . nil))
  (setq tabulated-list-padding 1)
  (tabulated-list-init-header)
  (orgwise--enter-evil-normal-state))

(orgwise--install-evil-keys
 'orgwise-browse-mode orgwise-browse-mode-map
 (kbd "RET") #'orgwise-browse-open
 "o" #'orgwise-browse-open
 "n" #'orgwise-browse-edit-note
 "d" #'orgwise-browse-mute
 "u" #'orgwise-browse-unmute
 "t" #'orgwise-browse-tag
 "/" #'orgwise-browse-filter-text
 "c" #'orgwise-browse-filter-color
 "s" #'orgwise-browse-filter-source
 "T" #'orgwise-browse-filter-tag
 "m" #'orgwise-browse-toggle-muted
 (kbd "DEL") #'orgwise-browse-clear-filters
 "g" #'revert-buffer
 "q" #'quit-window
 "?" #'describe-mode)

(unless (eq (keymap-parent orgwise-browse-mode-map) tabulated-list-mode-map)
  (set-keymap-parent orgwise-browse-mode-map tabulated-list-mode-map)
  (define-key orgwise-browse-mode-map (kbd "RET") #'orgwise-browse-open)
  (define-key orgwise-browse-mode-map (kbd "o") #'orgwise-browse-open)
  (define-key orgwise-browse-mode-map (kbd "n") #'orgwise-browse-edit-note)
  (define-key orgwise-browse-mode-map (kbd "d") #'orgwise-browse-mute)
  (define-key orgwise-browse-mode-map (kbd "u") #'orgwise-browse-unmute)
  (define-key orgwise-browse-mode-map (kbd "t") #'orgwise-browse-tag)
  (define-key orgwise-browse-mode-map (kbd "/") #'orgwise-browse-filter-text)
  (define-key orgwise-browse-mode-map (kbd "c") #'orgwise-browse-filter-color)
  (define-key orgwise-browse-mode-map (kbd "s") #'orgwise-browse-filter-source)
  (define-key orgwise-browse-mode-map (kbd "T") #'orgwise-browse-filter-tag)
  (define-key orgwise-browse-mode-map (kbd "m") #'orgwise-browse-toggle-muted)
  (define-key orgwise-browse-mode-map (kbd "DEL") #'orgwise-browse-clear-filters))

(defun orgwise-browse--id ()
  "Return the id of the highlight at point."
  (or (tabulated-list-get-id)
      (user-error "No highlight on this line")))

(defun orgwise-browse--refresh ()
  "Redraw the browse list and its filter header."
  (let ((filters orgwise-browse--filters))
    (setq header-line-format
          (format "Orgwise  color:%s  tag:%s  source:%s  text:%s  muted:%s"
                  (or (plist-get filters :color) "*")
                  (or (plist-get filters :tag) "*")
                  (or (plist-get filters :source) "*")
                  (or (plist-get filters :text) "*")
                  (if (plist-get filters :muted) "yes" "no"))))
  (tabulated-list-revert)
  (tabulated-list-print t))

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
  "Add a review tag to the highlight at point."
  (interactive)
  (orgwise-add-tag (orgwise-browse--id) (string-trim (read-string "Tag: ")))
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
