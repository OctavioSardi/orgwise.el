;;; orgwise-actions.el --- Synthesis actions and promotion for orgwise -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Octavio Sardi
;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Unified highlight-at-point resolution, extensible Synthesis Action
;; registry, built-in Transient menu, Promotion to permanent notes,
;; Capture/TODO creation, and formatted citation copying for Orgwise.

;;; Code:

(require 'cl-lib)
(require 'org)
(require 'org-id)
(require 'subr-x)
(require 'transient)
(require 'orgwise-parse)
(require 'orgwise-index)
(require 'orgwise-author)

(defvar orgwise-review--id)
(defvar orgwise-actions)
(defvar orgwise-promote-backend)
(defvar orgwise-promote-directory)
(defvar orgwise-promote-ensure-source-id)
(defvar orgwise-promote-format-function)
(defvar orgwise-todo-file)
(defvar orgwise-capture-template)
(declare-function orgwise-missing--id-at-point "orgwise-missing")
(declare-function org-capture "org-capture")
(declare-function org-roam-capture- "org-roam-capture")
(declare-function org-roam-node-create "org-roam-node")
(declare-function org-roam-node-read "org-roam-node")
(declare-function org-roam-node-file "org-roam-node")
(declare-function denote "denote")
(declare-function denote-file-prompt "denote")

;;;; Highlight-at-point resolution

(defvar-local orgwise-highlight-at-point-function nil
  "Buffer-local function returning the highlight plist at point.
When non-nil, `orgwise-highlight-at-point' calls this function
first before consulting `orgwise-highlight-at-point-functions'.")

(defvar orgwise-highlight-at-point-functions
  (list #'orgwise--highlight-at-point-review
        #'orgwise--highlight-at-point-browse
        #'orgwise--highlight-at-point-missing
        #'orgwise--highlight-at-point-org)
  "Functions tried in order by `orgwise-highlight-at-point'.
Each function takes no arguments and returns a highlight plist or nil.
Additional views can plug in by adding a resolver to this list or
setting `orgwise-highlight-at-point-function' buffer-locally.")

(defun orgwise--highlight-at-point-review ()
  "Return the current highlight plist in `orgwise-review-mode'."
  (when (and (derived-mode-p 'orgwise-review-mode)
             (boundp 'orgwise-review--id)
             orgwise-review--id)
    (orgwise--ensure)
    (orgwise--public orgwise-review--id)))

(defun orgwise--highlight-at-point-browse ()
  "Return the highlight plist at point in `orgwise-browse-mode'."
  (when (derived-mode-p 'orgwise-browse-mode)
    (let ((id (tabulated-list-get-id)))
      (when id
        (orgwise--ensure)
        (orgwise--public id)))))

(defun orgwise--highlight-at-point-missing ()
  "Return the highlight plist at point in `orgwise-missing-mode'."
  (when (derived-mode-p 'orgwise-missing-mode)
    (let ((id (get-text-property (point) 'orgwise-missing-id)))
      (when id
        (orgwise--ensure)
        (orgwise--public id)))))

(defun orgwise--find-indexed-highlight-in-file (file pos text)
  "Find an indexed highlight matching FILE, POS, and TEXT, or nil."
  (when file
    (orgwise--ensure)
    (let* ((true (file-truename file))
           (norm (orgwise-normalize-text text))
           (best nil)
           (best-dist most-positive-fixnum))
      (maphash
       (lambda (id hl)
         (when (and (not (plist-get hl :missing))
                    (equal (plist-get hl :file) true)
                    (equal (orgwise-normalize-text (plist-get hl :text)) norm))
           (let ((dist (abs (- (or (plist-get hl :pos) 0) pos))))
             (when (< dist best-dist)
               (setq best-dist dist best id)))))
       orgwise--highlights)
      (when best
        (orgwise--public best)))))

(defun orgwise--highlight-at-point-org ()
  "Return the highlight plist at point in an `org-mode' buffer."
  (when (derived-mode-p 'org-mode)
    (let ((found (orgwise--hl-link-at-point)))
      (when found
        (let* ((file (buffer-file-name))
               (pos (plist-get found :beg))
               (text (plist-get found :text))
               (indexed (orgwise--find-indexed-highlight-in-file file pos text)))
          (or indexed
              (let* ((color (orgwise-resolve-color (plist-get found :color-raw)))
                     (fmeta (orgwise--file-meta))
                     (src (save-excursion
                            (goto-char pos)
                            (orgwise--source-at-point fmeta)))
                     (ftags (plist-get fmeta :file-tags))
                     (htags (save-excursion
                              (goto-char pos)
                              (orgwise--heading-tags)))
                     (heading (save-excursion
                                (goto-char pos)
                                (and (not (org-before-first-heading-p))
                                     (mapcar #'orgwise-clean-heading
                                             (org-get-outline-path t)))))
                     (tags (orgwise--uniq (append ftags htags)))
                     (skey (orgwise-source-key
                            (list :source-url (plist-get src :url)
                                  :source-id (plist-get src :id)
                                  :file file)
                            file)))
                (list :id nil
                      :text text
                      :color color
                      :color-role (orgwise-color-role-label color)
                      :note (plist-get found :note)
                      :source-title (plist-get src :title)
                      :source-url (plist-get src :url)
                      :source-key skey
                      :author (plist-get src :author)
                      :site (plist-get src :site)
                      :file (and file (file-truename file))
                      :heading heading
                      :position pos
                      :line (line-number-at-pos pos)
                      :file-tags ftags
                      :heading-tags htags
                      :review-tags nil
                      :tags tags
                      :missing nil
                      :muted nil
                      :promoted-to nil))))))))

;;;###autoload
(defun orgwise-highlight-at-point ()
  "Return the highlight plist at point, or nil if none is found.
Checks the buffer-local `orgwise-highlight-at-point-function'
first, then each resolver in `orgwise-highlight-at-point-functions'."
  (or (and orgwise-highlight-at-point-function
           (funcall orgwise-highlight-at-point-function))
      (cl-some #'funcall orgwise-highlight-at-point-functions)))

;;;; Action registry & Transient menu

(defun orgwise--require-highlight (&optional hl)
  "Return HL or `orgwise-highlight-at-point', signalling an error if nil."
  (or hl (orgwise-highlight-at-point)
      (user-error "Orgwise: no highlight at point")))

(defun orgwise--dispatch-transient-action (fn)
  "Invoke Synthesis Action FN from the `orgwise-act' Transient menu.
Interactive commands are called via `call-interactively' so their
prompts and echo-area confirmations run; plain functions receive
the highlight at point via `orgwise-run-action'."
  (if (commandp fn)
      (call-interactively fn)
    (orgwise-run-action fn)))

(defun orgwise--action-transient-specs ()
  "Return transient suffix specs built from `orgwise-actions'."
  (mapcar
   (lambda (entry)
     (pcase-let ((`(,key ,desc ,fn . ,_) entry))
       (list key desc
             (lambda ()
               (interactive)
               (orgwise--dispatch-transient-action fn)))))
   orgwise-actions))

(defun orgwise--action-transient-groups ()
  "Return transient group vectors built from `orgwise-actions' by GROUP."
  (let (order groups)
    (dolist (entry orgwise-actions)
      (pcase-let ((`(,key ,desc ,fn . ,rest) entry))
        (let* ((group (or (and (stringp (car rest))
                               (not (string-empty-p (car rest)))
                               (car rest))
                          "Actions"))
               (spec (list key desc
                           (lambda ()
                             (interactive)
                             (orgwise--dispatch-transient-action fn))))
               (cell (assoc group groups)))
          (if cell
              (setcdr cell (append (cdr cell) (list spec)))
            (push group order)
            (push (cons group (list spec)) groups)))))
    (mapcar (lambda (group)
              (vconcat (list group) (cdr (assoc group groups))))
            (nreverse order))))

;;;###autoload
(defun orgwise-run-action (key-or-fn &optional hl)
  "Run a Synthesis Action identified by KEY-OR-FN on highlight HL.
KEY-OR-FN is either a key string registered in `orgwise-actions'
or a handler function accepting a highlight plist.  When HL is nil,
resolve it via `orgwise-highlight-at-point'."
  (let* ((target (orgwise--require-highlight hl))
         (fn (cond
              ((functionp key-or-fn) key-or-fn)
              ((stringp key-or-fn)
               (let ((entry (assoc key-or-fn orgwise-actions)))
                 (unless entry
                   (user-error "Orgwise: unknown action key %S" key-or-fn))
                 (nth 2 entry)))
              (t (user-error "Orgwise: invalid action %S" key-or-fn)))))
    (funcall fn target)))

;;;###autoload (autoload 'orgwise-act "orgwise-actions" nil t)
(transient-define-prefix orgwise-act ()
  "Run a Synthesis Action on the highlight at point."
  [:class transient-columns
   :setup-children
   (lambda (_)
     (transient-parse-suffixes
      'orgwise-act
      (orgwise--action-transient-groups)))])

;;;; Built-in edit & navigation action wrappers

;;;###autoload
(defun orgwise-action-open (&optional hl)
  "Open the source location of highlight HL."
  (interactive)
  (let* ((target (orgwise--require-highlight hl))
         (id (plist-get target :id))
         (file (plist-get target :file))
         (pos (plist-get target :position)))
    (cond
     (id (orgwise-open id))
     ((and file (file-exists-p file))
      (find-file file)
      (when pos (goto-char pos)))
     (t (user-error "Orgwise: highlight has no source file")))))

(defun orgwise--refresh-view-buffer (buf &optional id)
  "Refresh BUF if it is a live Orgwise view buffer.
ID is the optional highlight identifier to keep focused."
  (when (buffer-live-p buf)
    (with-current-buffer buf
      (when (functionp orgwise-refresh-view-function)
        (funcall orgwise-refresh-view-function id)))))

;;;###autoload
(defun orgwise-action-edit-note (&optional hl)
  "Open the popup note editor for highlight HL."
  (interactive)
  (let* ((target (orgwise--require-highlight hl))
         (id (plist-get target :id))
         (buf (current-buffer)))
    (if id
        (orgwise-edit-note
         id
         (lambda ()
           (orgwise--refresh-view-buffer buf id)))
      (orgwise-annotate-highlight))))

;;;###autoload
(defun orgwise-action-recolor (&optional hl color)
  "Recolour highlight HL to COLOR."
  (interactive)
  (let* ((target (orgwise--require-highlight hl))
         (id (plist-get target :id))
         (buf (current-buffer))
         (chosen (or color
                     (orgwise-read-color "Colour or role: "))))
    (if id
        (progn
          (orgwise-set-color id chosen)
          (orgwise--refresh-view-buffer buf id))
      (orgwise-recolor-highlight chosen))))

;;;; Copy quote + citation

;;;###autoload
(defun orgwise-format-citation (hl &optional format)
  "Format highlight HL as a quote with citation in FORMAT.
FORMAT is one of `org' (default), `markdown', or `plain'."
  (let* ((fmt (or format 'org))
         (text (string-trim (or (plist-get hl :text) "")))
         (title (or (plist-get hl :source-title) "Untitled"))
         (author (plist-get hl :author))
         (url (plist-get hl :source-url))
         (note (plist-get hl :note)))
    (pcase fmt
      ('org
       (let ((source (if url (format "[[%s][%s]]" url title) title)))
         (concat "#+begin_quote\n" text "\n#+end_quote\n"
                 "— " (if author (format "%s, %s" author source) source)
                 (if (and note (not (string-empty-p note)))
                     (format "\n\n%s" note)
                   ""))))
      ('markdown
       (let ((quoted (mapconcat (lambda (line) (concat "> " line))
                                (split-string text "\n")
                                "\n"))
             (source (if url (format "[%s](%s)" title url) title)))
         (concat quoted "\n\n— "
                 (if author (format "%s, %s" author source) source)
                 (if (and note (not (string-empty-p note)))
                     (format "\n\n%s" note)
                   ""))))
      ('plain
       (concat "\"" text "\" — "
               (if author (format "%s, %s" author title) title)
               (if url (format " (%s)" url) "")
               (if (and note (not (string-empty-p note)))
                   (format "\n%s" note)
                 "")))
      (_ (user-error "Orgwise: unknown citation format %S" fmt)))))

;;;###autoload
(defun orgwise-copy-citation (&optional hl format)
  "Copy highlight HL as a formatted quote + citation to the kill ring.
FORMAT is `org', `markdown', or `plain'.  Interactively, prompt for
FORMAT.  Return the formatted string."
  (interactive
   (list nil
         (intern (completing-read "Citation format: "
                                  '("org" "markdown" "plain")
                                  nil t nil nil "org"))))
  (let* ((target (orgwise--require-highlight hl))
         (formatted (orgwise-format-citation target (or format 'org))))
    (kill-new formatted)
    (when (called-interactively-p 'any)
      (message "Orgwise: copied %s citation" (or format 'org)))
    formatted))

;;;; Capture / Create TODO

(defun orgwise--append-to-file (file text &optional ensure-newline)
  "Append TEXT to FILE, updating a visiting buffer in place when open.
When ENSURE-NEWLINE is non-nil and existing content does not end
with a newline, insert one before TEXT.  When a buffer is already
visiting FILE, save it iff `orgwise-save-notes' is non-nil.
Return FILE."
  (make-directory (file-name-directory file) t)
  (orgwise--edit-file
   file
   (lambda ()
     (goto-char (point-max))
     (when (and ensure-newline
                (not (bobp))
                (not (eq (char-before) ?\n)))
       (insert "\n"))
     (insert text)))
  file)

(defun orgwise--default-todo-file ()
  "Return the fallback Org file for `orgwise-capture-todo'."
  (or orgwise-todo-file
      (if (and (boundp 'org-directory) org-directory
               (file-directory-p org-directory))
          (expand-file-name "todo.org" org-directory)
        (expand-file-name "todo.org" (orgwise-store-directory)))))

;;;###autoload
(defun orgwise-capture-todo (&optional hl)
  "Create a TODO item from highlight HL.
When `orgwise-capture-template' is non-nil and `org-capture' is
available, invoke `org-capture' with that template key.  Otherwise,
append a `* TODO' entry to `orgwise-todo-file' and return its path."
  (interactive)
  (let* ((target (orgwise--require-highlight hl))
         (text (string-trim (or (plist-get target :text) "")))
         (title (or (plist-get target :source-title) "Untitled"))
         (url (plist-get target :source-url))
         (file (plist-get target :file))
         (note (plist-get target :note)))
    (if (and orgwise-capture-template
             (or (fboundp 'org-capture)
                 (require 'org-capture nil t)))
        (org-capture nil orgwise-capture-template)
      (let* ((dest (orgwise--default-todo-file))
             (heading (orgwise-truncate (replace-regexp-in-string "\n+" " " text) 72))
             (source (cond
                      (url (format "[[%s][%s]]" url title))
                      (file (format "[[file:%s][%s]]" file title))
                      (t title)))
             (entry (concat "\n* TODO " heading "\n"
                            "Source: " source "\n"
                            "#+begin_quote\n" text "\n#+end_quote\n"
                            (if (and note (not (string-empty-p note)))
                                (format "Note: %s\n" note)
                              ""))))
        (orgwise--append-to-file dest entry)
        (when (called-interactively-p 'any)
          (message "Orgwise: added TODO to %s" dest))
        dest))))

;;;; Promotion to permanent notes

;;;###autoload
(defun orgwise-detect-promote-backend ()
  "Return the effective promotion backend symbol.
Honours `orgwise-promote-backend'; when set to `auto', prefers
`org-roam', then `denote', falling back to `plain'."
  (if (not (eq orgwise-promote-backend 'auto))
      orgwise-promote-backend
    (cond
     ((fboundp 'org-roam-capture-) 'org-roam)
     ((fboundp 'denote) 'denote)
     (t 'plain))))

(defun orgwise--promote-directory ()
  "Return the directory for plain-Org promoted notes."
  (or orgwise-promote-directory
      (if (and (boundp 'org-directory) org-directory
               (file-directory-p org-directory))
          (expand-file-name "notes" org-directory)
        (expand-file-name "notes" (orgwise-store-directory)))))

(defun orgwise--slug (title)
  "Convert TITLE into a portable ASCII filename slug."
  (let* ((lower (downcase (string-trim (or title "note"))))
         (clean (replace-regexp-in-string "[^a-z0-9]+" "-" lower))
         (trimmed (string-trim clean "-+" "-+")))
    (if (string-empty-p trimmed) "note" trimmed)))

(defun orgwise--unique-note-path (dir slug)
  "Return a non-existing `.org' file path in DIR based on SLUG.
Appends `-2', `-3', etc. when a file or visiting buffer already exists."
  (let* ((dest (expand-file-name (concat slug ".org") dir))
         (n 2))
    (while (or (file-exists-p dest)
               (find-buffer-visiting dest))
      (setq dest (expand-file-name (format "%s-%d.org" slug n) dir)
            n (1+ n)))
    dest))

(defun orgwise--ensure-source-id (hl)
  "Ensure HL's source heading has an `:ID:' property and return it.
When `orgwise-promote-ensure-source-id' is nil or HL has no
existing source file, return nil without modifying any file."
  (when orgwise-promote-ensure-source-id
    (let ((file (plist-get hl :file))
          (pos (plist-get hl :position)))
      (when (and file (file-exists-p file))
        (let* ((visiting (find-buffer-visiting file))
               (buf (or visiting (find-file-noselect file))))
          (unwind-protect
              (with-current-buffer buf
                (save-excursion
                  (goto-char (min (or pos (point-min)) (point-max)))
                  (let ((id (org-id-get-create)))
                    (when (buffer-modified-p)
                      (save-buffer))
                    id)))
            (unless visiting
              (kill-buffer buf))))))))

(defun orgwise--promote-backlink (hl &optional source-id)
  "Return an Org backlink string for highlight HL.
When SOURCE-ID is non-nil, emit a rename-proof `id:' link.
Otherwise fall back to `:source-url', `:file', or `:source-title'."
  (let ((title (or (plist-get hl :source-title) "Source"))
        (url (plist-get hl :source-url))
        (file (plist-get hl :file)))
    (cond
     (source-id (format "[[id:%s][%s]]" source-id title))
     (url (format "[[%s][%s]]" url title))
     (file (format "[[file:%s][%s]]" file title))
     (t title))))

(defun orgwise--promote-format-body (hl backlink)
  "Format the Org body for promoting HL with BACKLINK."
  (if (functionp orgwise-promote-format-function)
      (funcall orgwise-promote-format-function hl backlink)
    (let ((text (string-trim (or (plist-get hl :text) "")))
          (note (plist-get hl :note)))
      (concat "#+begin_quote\n" text "\n#+end_quote\n\n"
              (if (and note (not (string-empty-p note)))
                  (format "%s\n\n" note)
                "")
              "Source: " backlink "\n"))))

(defun orgwise--record-promotion (hl target-ref)
  "Append a path-free `promote' Journal Event for HL and TARGET-REF."
  (let ((id (plist-get hl :id)))
    (when (and id target-ref (not (string-empty-p target-ref)))
      (orgwise-journal-append 'promote :hid id :target target-ref))))

(defun orgwise--promote-append-to-file (file body)
  "Append BODY to existing Org FILE and return FILE.
Updates a visiting buffer in place when FILE is open in Emacs."
  (orgwise--append-to-file file (concat "\n" body) t))

;;;###autoload
(defun orgwise-promote (&optional hl title)
  "Promote highlight HL into a new permanent note titled TITLE.
Uses `orgwise-detect-promote-backend' (`org-roam', `denote', or
`plain'), optionally ensures an `:ID:' on the source heading, and
records a path-free `promote' Journal Event while keeping HL
active in its Schedule."
  (interactive)
  (let* ((buf (current-buffer))
         (target (orgwise--require-highlight hl))
         (id (plist-get target :id))
         (note-title (or title
                         (let ((default (orgwise-truncate
                                         (replace-regexp-in-string
                                          "\n+" " "
                                          (or (plist-get target :text) ""))
                                         48)))
                           (if (called-interactively-p 'any)
                               (read-string "Note title: " default)
                             default))))
         (backend (orgwise-detect-promote-backend))
         (source-id (orgwise--ensure-source-id target))
         (backlink (orgwise--promote-backlink target source-id))
         (body (orgwise--promote-format-body target backlink))
         (result
          (pcase backend
            ('org-roam
             (let ((node (if (fboundp 'org-roam-node-create)
                             (org-roam-node-create :title note-title)
                           note-title)))
               (org-roam-capture-
                :node node
                :props (list :finalize 'find-file)
                :templates `(("p" "promote" plain ,body
                              :target (file+head "%<%Y%m%d%H%M%S>-${slug}.org"
                                                 ,(format "#+title: %s\n" note-title))
                              :unnarrowed t)))
               (orgwise--record-promotion target (format "roam:%s" note-title))
               (when (called-interactively-p 'any)
                 (message "Orgwise: promoted to %s" note-title))
               note-title))
            ('denote
             (let ((created (denote note-title (plist-get target :tags))))
               (when (and (stringp created) (file-exists-p created))
                 (orgwise--promote-append-to-file created body))
               (orgwise--record-promotion target (format "denote:%s" note-title))
               (when (called-interactively-p 'any)
                 (message "Orgwise: promoted to %s" (or created note-title)))
               created))
            (_
             (let* ((dir (orgwise--promote-directory))
                    (slug (orgwise--slug note-title))
                    (dest (orgwise--unique-note-path dir slug))
                    (filename (file-name-nondirectory dest)))
               (make-directory dir t)
               (with-temp-buffer
                 (insert (format "#+title: %s\n\n" note-title))
                 (insert body)
                 (let ((coding-system-for-write 'utf-8-unix))
                   (write-region (point-min) (point-max) dest nil 'silent)))
               (orgwise--record-promotion target (format "plain:%s" filename))
               (when (called-interactively-p 'any)
                 (message "Orgwise: promoted to %s" dest))
               dest)))))
    (orgwise--refresh-view-buffer buf id)
    result))

(defun orgwise--file-org-title (file)
  "Return the trimmed `#+title:' value of Org FILE, or nil."
  (let ((extract
         (lambda ()
           (save-excursion
             (save-restriction
               (save-match-data
                 (widen)
                 (goto-char (point-min))
                 (let ((case-fold-search t))
                   (when (re-search-forward "^[ \t]*#\\+title:[ \t]*\\(.+\\)$" nil t)
                     (let ((title (string-trim (match-string-no-properties 1))))
                       (unless (string-empty-p title)
                         title)))))))))
        (visiting (and file (find-buffer-visiting file))))
    (cond
     (visiting
      (with-current-buffer visiting
        (funcall extract)))
     ((and file (file-readable-p file))
      (with-temp-buffer
        (insert-file-contents file)
        (funcall extract))))))

(defun orgwise--promote-target-refs (backend dest)
  "Return candidate promotion target refs matching DEST under BACKEND.
Includes both filename-based refs (recorded by `orgwise-promote-append'
and plain-Org `orgwise-promote') and title-based refs (recorded by
`org-roam' and `denote' `orgwise-promote')."
  (let* ((filename (file-name-nondirectory dest))
         (title (orgwise--file-org-title dest))
         (refs (list (format "%s:%s" backend filename)
                     (format "plain:%s" filename)
                     (format "roam:%s" filename)
                     (format "denote:%s" filename))))
    (when title
      (setq refs (append refs
                         (list (format "roam:%s" title)
                               (format "denote:%s" title)
                               (format "%s:%s" backend title)))))
    (delete-dups refs)))

;;;###autoload
(defun orgwise-promote-append (&optional hl target-file)
  "Append highlight HL into an existing permanent note TARGET-FILE.
When TARGET-FILE is nil interactively, prompt using the active
promotion backend (`org-roam', `denote', or plain Org).  Records a
path-free `promote' Journal Event."
  (interactive)
  (let* ((buf (current-buffer))
         (target (orgwise--require-highlight hl))
         (id (plist-get target :id))
         (backend (orgwise-detect-promote-backend))
         (dest (or target-file
                   (pcase backend
                     ('org-roam
                      (when (and (fboundp 'org-roam-node-read)
                                 (fboundp 'org-roam-node-file))
                        (org-roam-node-file (org-roam-node-read))))
                     ('denote
                      (when (fboundp 'denote-file-prompt)
                        (denote-file-prompt)))
                     (_ nil))
                   (read-file-name "Append to note: "
                                   (orgwise--promote-directory) nil t)))
         (target-ref (format "%s:%s" backend (file-name-nondirectory dest)))
         (promoted (if id
                       (progn
                         (orgwise--sync-journal)
                         (plist-get (orgwise--public id) :promoted-to))
                     (plist-get target :promoted-to)))
         (existing-ref
          (cl-find-if (lambda (ref) (member ref promoted))
                      (orgwise--promote-target-refs backend dest))))
    (when existing-ref
      (user-error "Orgwise: highlight is already promoted to %s" existing-ref))
    (let* ((source-id (orgwise--ensure-source-id target))
           (backlink (orgwise--promote-backlink target source-id))
           (body (orgwise--promote-format-body target backlink)))
      (orgwise--promote-append-to-file dest body)
      (orgwise--record-promotion target target-ref)
      (orgwise--refresh-view-buffer buf id)
      (when (called-interactively-p 'any)
        (message "Orgwise: appended highlight to %s" dest))
      dest)))

(provide 'orgwise-actions)

;; Local Variables:
;; package-lint-main-file: "orgwise.el"
;; End:
;;; orgwise-actions.el ends here
