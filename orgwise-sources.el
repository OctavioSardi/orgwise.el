;;; orgwise-sources.el --- Logical Sources library and Reading View -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Octavio Sardi
;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Logical Sources library (`orgwise-sources'), Source Reading View
;; (`orgwise-source-view'), Source Frequency Tuning, and Org/Markdown
;; summary export for Orgwise.  Sources are grouped strictly by
;; portable `:source-key' rather than raw file path.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'tabulated-list)
(require 'orgwise-index)
(require 'orgwise-parse)
(require 'orgwise-review)
(require 'orgwise-actions)

(declare-function orgwise-digest "orgwise-digest" (&optional scope))
(declare-function orgwise-edit-note "orgwise-author" (&optional id on-save))
(declare-function orgwise-set-color "orgwise-author" (id color))

(defun orgwise-sources--reading-order-p (a b)
  "Return non-nil if highlight A precedes highlight B in reading order."
  (let ((fa (or (plist-get a :file) ""))
        (fb (or (plist-get b :file) "")))
    (if (string= fa fb)
        (< (or (plist-get a :position) 0)
           (or (plist-get b :position) 0))
      (string-lessp fa fb))))

;;;###autoload
(defun orgwise-sources-list (&optional date)
  "Return logical Sources grouped strictly by portable `:source-key'.
Each entry is a plist containing `:source-key', `:title', `:author',
`:site', `:source-url', `:file', `:count', `:due', `:tuning', and
`:highlights' (sorted in reading order by `:file' then `:position').
DATE defaults to `orgwise-today' when computing due counts."
  (orgwise--ensure)
  (let* ((day (or date (orgwise-today)))
         (hls (orgwise-highlights))
         (due-ids (make-hash-table :test #'equal))
         (groups (make-hash-table :test #'equal))
         (sources nil))
    (dolist (hl (orgwise-due day))
      (puthash (plist-get hl :id) t due-ids))
    (dolist (hl hls)
      (let ((key (or (plist-get hl :source-key)
                     (orgwise-source-key hl (plist-get hl :file)))))
        (puthash key (cons hl (gethash key groups)) groups)))
    (maphash
     (lambda (key items)
       (let* ((ordered (sort (copy-sequence items)
                             #'orgwise-sources--reading-order-p))
              (first (car ordered))
              (title (or (cl-some (lambda (h)
                                    (let ((s (plist-get h :source-title)))
                                      (and (stringp s) (not (string-empty-p s)) s)))
                                  ordered)
                         (and (plist-get first :file)
                              (file-name-nondirectory (plist-get first :file)))
                         key))
              (author (cl-some (lambda (h) (plist-get h :author)) ordered))
              (site (cl-some (lambda (h) (plist-get h :site)) ordered))
              (url (cl-some (lambda (h) (plist-get h :source-url)) ordered))
              (file (plist-get first :file))
              (due-count (cl-count-if
                          (lambda (h) (gethash (plist-get h :id) due-ids))
                          ordered))
              (tuning (or (orgwise-tuning-level 'source key) 'normal)))
         (push (list :source-key key
                     :title title
                     :author author
                     :site site
                     :source-url url
                     :file file
                     :count (length ordered)
                     :due due-count
                     :tuning tuning
                     :highlights ordered)
               sources)))
     groups)
    (sort sources
          (lambda (a b)
            (string-lessp (downcase (or (plist-get a :title) ""))
                          (downcase (or (plist-get b :title) "")))))))

(defun orgwise-sources--author-or-site (source)
  "Return display string for author and/or site of SOURCE."
  (let ((author (plist-get source :author))
        (site (plist-get source :site)))
    (cond
     ((and author site (not (string-empty-p author)) (not (string-empty-p site)))
      (format "%s (%s)" author site))
     ((and author (not (string-empty-p author))) author)
     ((and site (not (string-empty-p site))) site)
     (t ""))))

(defun orgwise-sources--read-tuning-level ()
  "Prompt for a Frequency Tuning level symbol."
  (intern (completing-read "Frequency tuning: "
                           '("more" "normal" "less" "never")
                           nil t)))

(defun orgwise-sources--launch-review (source-key)
  "Launch a Review session scoped to SOURCE-KEY when supported."
  (let* ((arity (and (fboundp 'orgwise-review) (func-arity #'orgwise-review)))
         (max-args (cdr-safe arity)))
    (if (or (eq max-args 'many) (and (numberp max-args) (>= max-args 1)))
        (funcall #'orgwise-review (list :source-key source-key))
      (orgwise-review))))

(defun orgwise-sources--launch-digest (source-key)
  "Launch a Digest session scoped to SOURCE-KEY, falling back to Review."
  (if (fboundp 'orgwise-digest)
      (orgwise-digest (list :source-key source-key))
    (orgwise-sources--launch-review source-key)))

(defun orgwise-sources--entries ()
  "Build `tabulated-list-entries' for `orgwise-sources-mode'."
  (mapcar
   (lambda (source)
     (let ((key (plist-get source :source-key))
           (tuning (or (plist-get source :tuning) 'normal)))
       (list key
             (vector
              (orgwise-truncate (or (plist-get source :title) "") 42)
              (orgwise-truncate (orgwise-sources--author-or-site source) 26)
              (number-to-string (or (plist-get source :count) 0))
              (number-to-string (or (plist-get source :due) 0))
              (symbol-name tuning)))))
   (orgwise-sources-list)))

(defun orgwise-sources--key-at-point ()
  "Return the `:source-key' at point in `orgwise-sources-mode', or error."
  (or (tabulated-list-get-id)
      (user-error "No source at point")))

(defun orgwise-sources-open ()
  "Open the Source Reading View for the Source at point."
  (interactive)
  (orgwise-source-view (orgwise-sources--key-at-point)))

(defun orgwise-sources-tune (&optional level)
  "Adjust Frequency Tuning to LEVEL for the Source at point."
  (interactive)
  (let ((key (orgwise-sources--key-at-point))
        (lvl (or level (orgwise-sources--read-tuning-level))))
    (orgwise-tune 'source key lvl)
    (tabulated-list-revert)
    (message "Orgwise: tuned source to %s" lvl)))

(defun orgwise-sources-review ()
  "Launch a scoped Review session for the Source at point."
  (interactive)
  (orgwise-sources--launch-review (orgwise-sources--key-at-point)))

(defun orgwise-sources-digest ()
  "Launch a scoped Digest session for the Source at point."
  (interactive)
  (orgwise-sources--launch-digest (orgwise-sources--key-at-point)))

(defun orgwise-sources-export (&optional format file)
  "Export a summary of the Source at point in FORMAT to FILE or a buffer."
  (interactive)
  (let* ((key (orgwise-sources--key-at-point))
         (fmt (or format
                  (intern (completing-read "Export format: "
                                           '("org" "markdown")
                                           nil t)))))
    (orgwise-export-source key fmt file)))

(defvar orgwise-sources-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "RET") #'orgwise-sources-open)
    (define-key map (kbd "f") #'orgwise-sources-tune)
    (define-key map (kbd "r") #'orgwise-sources-review)
    (define-key map (kbd "D") #'orgwise-sources-digest)
    (define-key map (kbd "e") #'orgwise-sources-export)
    (define-key map (kbd "g") #'revert-buffer)
    (define-key map (kbd "q") #'quit-window)
    map)
  "Keymap for `orgwise-sources-mode'.")

(define-derived-mode orgwise-sources-mode tabulated-list-mode "Orgwise-Sources"
  "Browse logical Sources grouped by portable Source Key.

\\<orgwise-sources-mode-map>
\\[orgwise-sources-open] opens the Source Reading View,
\\[orgwise-sources-tune] adjusts Source Frequency Tuning,
\\[orgwise-sources-review] starts a scoped Review,
\\[orgwise-sources-digest] starts a scoped Digest,
\\[orgwise-sources-export] exports a summary,
\\[revert-buffer] refreshes, \\[quit-window] quits."
  :group 'orgwise
  (setq tabulated-list-format
        [("Title" 42 t)
         ("Author/Site" 26 t)
         ("Highlights" 11 nil :right-align t)
         ("Due" 6 nil :right-align t)
         ("Tuning" 8 t)])
  (setq tabulated-list-entries #'orgwise-sources--entries)
  (setq tabulated-list-sort-key '("Title" . nil))
  (setq tabulated-list-padding 1)
  (setq-local revert-buffer-function
              (lambda (&rest _)
                (orgwise--maybe-sync-before-open)
                (tabulated-list-revert)))
  (tabulated-list-init-header)
  (orgwise--enter-evil-normal-state))

(orgwise--install-evil-keys
 'orgwise-sources-mode orgwise-sources-mode-map
 (kbd "RET") #'orgwise-sources-open
 "f" #'orgwise-sources-tune
 "r" #'orgwise-sources-review
 "D" #'orgwise-sources-digest
 "e" #'orgwise-sources-export
 "g" #'revert-buffer
 "q" #'quit-window)

;;;###autoload
(defun orgwise-sources ()
  "Open the logical Sources library buffer."
  (interactive)
  (orgwise--maybe-sync-before-open)
  (let ((buf (get-buffer-create "*orgwise-sources*")))
    (with-current-buffer buf
      (orgwise-sources-mode)
      (tabulated-list-print t))
    (pop-to-buffer buf)
    buf))

;;; Source Reading View

(defvar-local orgwise-source-view--source-key nil
  "Portable `:source-key' displayed in the current Source Reading View.")

(defun orgwise-source-view--find-source (source-key)
  "Return the logical Source plist for SOURCE-KEY, or nil."
  (cl-find source-key (orgwise-sources-list)
           :key (lambda (s) (plist-get s :source-key))
           :test #'equal))

(defun orgwise-source-view--id-at-point ()
  "Return the highlight ID at point in Source Reading View, or nil."
  (get-text-property (point) 'orgwise-highlight-id))

(defun orgwise-source-view--highlight-at-point ()
  "Return the public highlight plist at point in Source Reading View."
  (when-let* ((id (orgwise-source-view--id-at-point)))
    (orgwise--public id)))

(defun orgwise-source-view--require-id ()
  "Return the highlight ID at point in Source Reading View, or signal."
  (or (orgwise-source-view--id-at-point)
      (user-error "No highlight at point")))

(defun orgwise-source-view--render ()
  "Render the current Source Reading View buffer."
  (let ((inhibit-read-only t)
        (pos (point))
        (source (orgwise-source-view--find-source orgwise-source-view--source-key)))
    (erase-buffer)
    (if (not source)
        (insert (propertize "No active highlights for this source.\n"
                            'face 'orgwise-meta))
      (let ((title (or (plist-get source :title) orgwise-source-view--source-key))
            (author-site (orgwise-sources--author-or-site source))
            (url (plist-get source :source-url))
            (count (or (plist-get source :count) 0))
            (due (or (plist-get source :due) 0))
            (tuning (or (plist-get source :tuning) 'normal))
            (hls (plist-get source :highlights)))
        (insert (propertize title 'face 'orgwise-title) "\n")
        (unless (string-empty-p author-site)
          (insert (propertize (format "Author/Site: %s\n" author-site)
                              'face 'orgwise-meta)))
        (when (and url (not (string-empty-p url)))
          (insert (propertize (format "URL: %s\n" url) 'face 'orgwise-meta)))
        (insert (propertize
                 (format "Highlights: %d  Due: %d  Tuning: %s\n"
                         count due (symbol-name tuning))
                 'face 'orgwise-meta))
        (insert (propertize
                 "Keys: [RET/o] open  [./a] act  [n] note  [c] recolour  [f] tune  [r] review  [D] digest  [e] export  ]/[ next/prev\n"
                 'face 'orgwise-meta))
        (insert "\n")
        (dolist (hl hls)
          (let* ((start (point))
                 (id (plist-get hl :id))
                 (color (or (plist-get hl :color) "yellow"))
                 (label (orgwise-color-display-label color))
                 (text (or (plist-get hl :text) ""))
                 (note (plist-get hl :note))
                 (heading (let ((h (plist-get hl :heading)))
                            (cond
                             ((consp h) (string-join h " / "))
                             ((stringp h) h)
                             (t nil))))
                 (tags (plist-get hl :tags))
                 (promoted (plist-get hl :promoted-to)))
            (insert (propertize (format "[%s]" label)
                                'face (orgwise-color-face color)))
            (when (and heading (not (string-empty-p heading)))
              (insert " " (propertize heading 'face 'orgwise-meta)))
            (when tags
              (insert " " (propertize
                           (mapconcat (lambda (tag) (concat ":" tag)) tags "")
                           'face 'orgwise-meta)
                      (propertize ":" 'face 'orgwise-meta)))
            (when promoted
              (insert " " (propertize
                           (format "[promoted: %s]"
                                   (string-join promoted ", "))
                           'face 'orgwise-meta)))
            (insert "\n")
            (insert text "\n")
            (when (and note (not (string-empty-p note)))
              (insert (propertize (format "  Note: %s\n" note)
                                  'face 'orgwise-note)))
            (add-text-properties start (point)
                                 (list 'orgwise-highlight-id id
                                       'orgwise-highlight-start start))
            (insert "\n")))))
    (goto-char (min pos (point-max)))
    (unless (get-text-property (point) 'orgwise-highlight-id)
      (goto-char (or (next-single-property-change (point-min) 'orgwise-highlight-id)
                     (point-min))))))

(defun orgwise-source-view-next ()
  "Move point to the next highlight in Source Reading View."
  (interactive)
  (let* ((cur (orgwise-source-view--id-at-point))
         (pos (point))
         (next nil))
    (while (and (not next) (< pos (point-max)))
      (setq pos (next-single-property-change pos 'orgwise-highlight-id nil (point-max)))
      (let ((id (and (< pos (point-max))
                     (get-text-property pos 'orgwise-highlight-id))))
        (when (and id (not (equal id cur)))
          (setq next pos))))
    (if next
        (goto-char next)
      (message "No next highlight"))))

(defun orgwise-source-view-prev ()
  "Move point to the previous highlight in Source Reading View."
  (interactive)
  (let* ((cur (orgwise-source-view--id-at-point))
         (pos (point))
         (prev nil))
    (when cur
      (setq pos (or (get-text-property pos 'orgwise-highlight-start) pos)))
    (while (and (not prev) (> pos (point-min)))
      (setq pos (previous-single-property-change pos 'orgwise-highlight-id nil (point-min)))
      (let ((id (get-text-property pos 'orgwise-highlight-id)))
        (when (and id (not (equal id cur)))
          (setq prev (or (get-text-property pos 'orgwise-highlight-start) pos)))))
    (if prev
        (goto-char prev)
      (message "No previous highlight"))))

(defun orgwise-source-view-open ()
  "Open the Org source location for the highlight at point."
  (interactive)
  (orgwise-open (orgwise-source-view--require-id)))

(defun orgwise-source-view-edit-note ()
  "Edit the inline note for the highlight at point."
  (interactive)
  (let ((id (orgwise-source-view--require-id))
        (buf (current-buffer)))
    (orgwise-edit-note
     id (lambda ()
          (when (buffer-live-p buf)
            (with-current-buffer buf
              (orgwise-source-view--render)))))))

(defun orgwise-source-view-recolor (&optional color)
  "Recolour the highlight at point to COLOR."
  (interactive)
  (let* ((id (orgwise-source-view--require-id))
         (chosen (or color
                     (orgwise-read-color "Highlight colour or role: "))))
    (orgwise-set-color id chosen)
    (orgwise-source-view--render)))

(defun orgwise-source-view-tune (&optional level)
  "Adjust Frequency Tuning to LEVEL for the current Source."
  (interactive)
  (let ((lvl (or level (orgwise-sources--read-tuning-level))))
    (orgwise-tune 'source orgwise-source-view--source-key lvl)
    (orgwise-source-view--render)
    (message "Orgwise: tuned source to %s" lvl)))

(defun orgwise-source-view-review ()
  "Launch a scoped Review session for the current Source."
  (interactive)
  (orgwise-sources--launch-review orgwise-source-view--source-key))

(defun orgwise-source-view-digest ()
  "Launch a scoped Digest session for the current Source."
  (interactive)
  (orgwise-sources--launch-digest orgwise-source-view--source-key))

(defun orgwise-source-view-export (&optional format file)
  "Export a summary of the current Source in FORMAT to FILE or a buffer."
  (interactive)
  (let ((fmt (or format
                 (intern (completing-read "Export format: "
                                          '("org" "markdown")
                                          nil t)))))
    (orgwise-export-source orgwise-source-view--source-key fmt file)))

(defvar orgwise-source-view-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd ".") #'orgwise-act)
    (define-key map (kbd "a") #'orgwise-act)
    (define-key map (kbd "n") #'orgwise-source-view-edit-note)
    (define-key map (kbd "c") #'orgwise-source-view-recolor)
    (define-key map (kbd "o") #'orgwise-source-view-open)
    (define-key map (kbd "RET") #'orgwise-source-view-open)
    (define-key map (kbd "f") #'orgwise-source-view-tune)
    (define-key map (kbd "e") #'orgwise-source-view-export)
    (define-key map (kbd "r") #'orgwise-source-view-review)
    (define-key map (kbd "D") #'orgwise-source-view-digest)
    (define-key map (kbd "TAB") #'orgwise-source-view-next)
    (define-key map (kbd "<backtab>") #'orgwise-source-view-prev)
    (define-key map (kbd "]") #'orgwise-source-view-next)
    (define-key map (kbd "[") #'orgwise-source-view-prev)
    (define-key map (kbd "M-n") #'orgwise-source-view-next)
    (define-key map (kbd "M-p") #'orgwise-source-view-prev)
    (define-key map (kbd "q") #'quit-window)
    map)
  "Keymap for `orgwise-source-view-mode'.")

(define-derived-mode orgwise-source-view-mode special-mode "Orgwise-Source"
  "Read all active highlights and notes from a single logical Source.

\\<orgwise-source-view-mode-map>
\\[orgwise-act] opens Synthesis Actions, \\[orgwise-source-view-open]
opens the Org source, \\[orgwise-source-view-edit-note] edits the note,
\\[orgwise-source-view-recolor] recolours, \\[orgwise-source-view-tune]
tunes Source frequency, \\[orgwise-source-view-review] starts a scoped
Review, \\[orgwise-source-view-digest] starts a scoped Digest,
\\[orgwise-source-view-export] exports a summary."
  :group 'orgwise
  (setq-local revert-buffer-function
              (lambda (_ignore-auto _noconfirm)
                (orgwise--maybe-sync-before-open)
                (orgwise-source-view--render)))
  (setq-local orgwise-refresh-view-function
              (lambda (&optional _id) (orgwise-source-view--render)))
  (setq-local orgwise-highlight-at-point-function
              #'orgwise-source-view--highlight-at-point)
  (orgwise--enter-evil-normal-state))

(orgwise--install-evil-keys
 'orgwise-source-view-mode orgwise-source-view-mode-map
 "." #'orgwise-act
 "a" #'orgwise-act
 "n" #'orgwise-source-view-edit-note
 "c" #'orgwise-source-view-recolor
 "o" #'orgwise-source-view-open
 (kbd "RET") #'orgwise-source-view-open
 "f" #'orgwise-source-view-tune
 "e" #'orgwise-source-view-export
 "r" #'orgwise-source-view-review
 "D" #'orgwise-source-view-digest
 (kbd "TAB") #'orgwise-source-view-next
 (kbd "<backtab>") #'orgwise-source-view-prev
 "]" #'orgwise-source-view-next
 "[" #'orgwise-source-view-prev
 (kbd "M-n") #'orgwise-source-view-next
 (kbd "M-p") #'orgwise-source-view-prev
 "g" #'revert-buffer
 "q" #'quit-window)

;;;###autoload
(defun orgwise-source-view (source-key)
  "Open the Source Reading View for logical Source SOURCE-KEY."
  (interactive
   (let* ((sources (orgwise-sources-list))
          (choices (mapcar (lambda (s)
                             (cons (format "%s (%s)"
                                           (plist-get s :title)
                                           (plist-get s :source-key))
                                   (plist-get s :source-key)))
                           sources))
          (picked (completing-read "Source: " choices nil t)))
     (list (cdr (assoc picked choices)))))
  (orgwise--maybe-sync-before-open)
  (let* ((source (orgwise-source-view--find-source source-key))
         (title (or (and source (plist-get source :title)) source-key))
         (buf (get-buffer-create (format "*orgwise-source: %s*" title))))
    (with-current-buffer buf
      (orgwise-source-view-mode)
      (setq orgwise-source-view--source-key source-key)
      (orgwise-source-view--render)
      (goto-char (or (next-single-property-change (point-min) 'orgwise-highlight-id)
                     (point-min))))
    (pop-to-buffer buf)
    buf))

;;; Org & Markdown Summary Export

(defun orgwise-sources--format-org (source)
  "Format logical SOURCE plist as an Org summary string."
  (let ((title (or (plist-get source :title) (plist-get source :source-key)))
        (author (plist-get source :author))
        (site (plist-get source :site))
        (url (plist-get source :source-url))
        (hls (plist-get source :highlights)))
    (with-temp-buffer
      (insert (format "#+title: %s\n" title))
      (when (and author (not (string-empty-p author)))
        (insert (format "#+author: %s\n" author)))
      (when (and site (not (string-empty-p site)))
        (insert (format "#+site: %s\n" site)))
      (when (and url (not (string-empty-p url)))
        (insert (format "#+source: %s\n" url)))
      (insert "\n* Highlights\n\n")
      (dolist (hl hls)
        (let ((color (or (plist-get hl :color) "yellow"))
              (text (or (plist-get hl :text) ""))
              (note (plist-get hl :note)))
          (insert (format "- [%s] %s\n"
                          (orgwise-color-display-label color)
                          text))
          (when (and note (not (string-empty-p note)))
            (insert (format "  - Note: %s\n" note)))))
      (buffer-string))))

(defun orgwise-sources--format-markdown (source)
  "Format logical SOURCE plist as a Markdown summary string."
  (let ((title (or (plist-get source :title) (plist-get source :source-key)))
        (author (plist-get source :author))
        (site (plist-get source :site))
        (url (plist-get source :source-url))
        (hls (plist-get source :highlights)))
    (with-temp-buffer
      (insert (format "# %s\n\n" title))
      (when (and author (not (string-empty-p author)))
        (insert (format "- **Author**: %s\n" author)))
      (when (and site (not (string-empty-p site)))
        (insert (format "- **Site**: %s\n" site)))
      (when (and url (not (string-empty-p url)))
        (insert (format "- **URL**: %s\n" url)))
      (when (or author site url)
        (insert "\n"))
      (insert "## Highlights\n\n")
      (dolist (hl hls)
        (let ((color (or (plist-get hl :color) "yellow"))
              (text (or (plist-get hl :text) ""))
              (note (plist-get hl :note)))
          (insert (orgwise--markdown-blockquote text) "\n")
          (insert (format "— *%s*\n" (orgwise-color-display-label color)))
          (when (and note (not (string-empty-p note)))
            (insert (format "\nNote: %s\n" note)))
          (insert "\n")))
      (buffer-string))))

;;;###autoload
(defun orgwise-format-source-summary (source-key format)
  "Return a formatted summary of logical Source SOURCE-KEY in FORMAT.
FORMAT must be `org' or `markdown'."
  (let ((source (orgwise-source-view--find-source source-key)))
    (unless source
      (user-error "Orgwise: unknown source %s" source-key))
    (pcase format
      ('org (orgwise-sources--format-org source))
      ('markdown (orgwise-sources--format-markdown source))
      (_ (user-error "Orgwise: unsupported export format %S" format)))))

;;;###autoload
(defun orgwise-export-source (source-key format &optional file)
  "Export logical Source SOURCE-KEY in FORMAT (`org' or `markdown').
When FILE is non-nil, write the summary to FILE and return FILE.
Otherwise display the summary in a buffer and return that buffer."
  (interactive
   (let* ((sources (orgwise-sources-list))
          (choices (mapcar (lambda (s)
                             (cons (format "%s (%s)"
                                           (plist-get s :title)
                                           (plist-get s :source-key))
                                   (plist-get s :source-key)))
                           sources))
          (picked (completing-read "Source: " choices nil t))
          (fmt (intern (completing-read "Export format: "
                                        '("org" "markdown")
                                        nil t))))
     (list (cdr (assoc picked choices)) fmt nil)))
  (let ((content (orgwise-format-source-summary source-key format)))
    (if file
        (let ((coding-system-for-write 'utf-8-unix))
          (make-directory (file-name-directory (expand-file-name file)) t)
          (write-region content nil file nil 'silent)
          (message "Orgwise: exported %s summary to %s" format file)
          file)
      (let ((buf (get-buffer-create
                  (format "*orgwise-export-%s*" format))))
        (with-current-buffer buf
          (let ((inhibit-read-only t))
            (erase-buffer)
            (insert content)
            (goto-char (point-min))))
        (pop-to-buffer buf)
        buf))))

(provide 'orgwise-sources)
;; Local Variables:
;; package-lint-main-file: "orgwise.el"
;; End:
;;; orgwise-sources.el ends here
