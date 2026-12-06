;;; orgwise-author.el --- Native Org highlight authoring and note editor -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Octavio Sardi

;; Author: Octavio Sardi
;; URL: https://github.com/OctavioSardi/orgwise.el
;; SPDX-License-Identifier: MIT

;; This file is part of Orgwise.  See orgwise.el for the license.

;;; Commentary:

;; Native Org highlight authoring commands (`orgwise-highlight-region',
;; `orgwise-recolor-highlight', `orgwise-unhighlight',
;; `orgwise-annotate-highlight', `orgwise-edit-note'), fallback `hl:'
;; Org link registration, and the popup note editor
;; (`orgwise-note-edit-mode').

;;; Code:

(require 'cl-lib)
(require 'ol)
(require 'org)
(require 'subr-x)
(require 'orgwise-parse)
(require 'orgwise-index)

;;; Fallback `hl:' Org link registration

(defun orgwise--hl-link-face (path)
  "Return the highlight face for `hl:' link PATH."
  (orgwise-color-face (orgwise-resolve-color path)))

(defun orgwise--hl-link-export (path desc format &optional _info)
  "Export an `hl:' link with colour PATH and text DESC for FORMAT."
  (let ((color (orgwise-resolve-color path))
        (text (or desc "")))
    (pcase format
      ('html (format "<mark class=\"orgwise-hl orgwise-hl-%s\">%s</mark>"
                     color text))
      ('latex (format "\\hl{%s}" text))
      ('md (format "==%s==" text))
      (_ text))))

(defun orgwise--hl-link-follow (_path)
  "Follow an `hl:' link by reporting the highlight at point."
  (message "Orgwise highlight"))

;;;###autoload
(defun orgwise-register-hl-link ()
  "Register a fallback `hl:' Org link type when none is registered.
Return non-nil when Orgwise installed the fallback, or nil when
another package (such as `org-reader') already registered `hl:'."
  (unless (assoc "hl" org-link-parameters)
    (org-link-set-parameters
     "hl"
     :face #'orgwise--hl-link-face
     :export #'orgwise--hl-link-export
     :follow #'orgwise--hl-link-follow)
    t))

(orgwise-register-hl-link)

;;; Colour prompting & link helpers

(defun orgwise--read-color (&optional prompt default)
  "Prompt for a highlight colour or Colour Role with PROMPT and DEFAULT."
  (orgwise-read-color prompt default))

(defun orgwise--hl-link-at-point (&optional pos)
  "Return the `hl:' link plist at POS (default point), or nil.
Matches when POS is anywhere inside the link or its trailing
inline note.  Links inside skippable Org blocks are ignored."
  (let ((pt (or pos (point)))
        (in-org (derived-mode-p 'org-mode))
        found)
    (save-excursion
      (save-match-data
        (goto-char (point-min))
        (while (and (not found) (re-search-forward orgwise-link-re nil t))
          (let ((cand (orgwise--link-at-match)))
            (cond
             ((null cand)
              (goto-char (1+ (match-beginning 0))))
             ((and (<= (plist-get cand :beg) pt)
                   (<= pt (plist-get cand :note-end)))
              (unless (and in-org
                           (save-excursion
                             (goto-char (plist-get cand :beg))
                             (orgwise--in-skippable-block-p)))
                (setq found cand))))))))
    found))

(defun orgwise--escape-highlight-body (text)
  "Return TEXT safe inside an `hl:' link description, preserving newlines."
  (let ((s (replace-regexp-in-string "\\]\\]" "]" (or text ""))))
    (setq s (replace-regexp-in-string "\\]+\\'" "" s))
    s))

(defun orgwise--replace-color (found color)
  "Replace the colour of highlight plist FOUND in current buffer with COLOR."
  (let ((col (orgwise-resolve-color color)))
    (save-excursion
      (goto-char (plist-get found :beg))
      (unless (looking-at "\\[\\[hl:\\([^]\n]*\\)\\]\\[")
        (user-error "Could not locate highlight colour at point"))
      (replace-match col t t nil 1))))

(defun orgwise--region-overlaps-highlight-p (beg end)
  "Return non-nil when region BEG..END overlaps any `hl:' highlight.
Overlap includes the highlight link and its trailing `[fn:: ...]'
inline note.  Links inside skippable Org blocks are ignored."
  (let ((in-org (derived-mode-p 'org-mode))
        (lo (min beg end))
        (hi (max beg end))
        overlap)
    (save-excursion
      (save-match-data
        (goto-char (point-min))
        (while (and (not overlap) (re-search-forward orgwise-link-re nil t))
          (let ((cand (orgwise--link-at-match)))
            (cond
             ((null cand)
              (goto-char (1+ (match-beginning 0))))
             ((and (< lo (plist-get cand :note-end))
                   (> hi (plist-get cand :beg)))
              (unless (and in-org
                           (save-excursion
                             (goto-char (plist-get cand :beg))
                             (orgwise--in-skippable-block-p)))
                (setq overlap cand))))))))
    overlap))

;;; Native Org authoring commands

;;;###autoload
(defun orgwise-highlight-region (beg end &optional color)
  "Wrap the region from BEG to END in Org `hl:' highlight links.
COLOR may be a canonical colour name or Colour Role; when called
interactively, prompt for it.  Regions spanning blank lines are
split so no highlight crosses a paragraph boundary.  Signals a
`user-error' without modifying the buffer if BEG..END overlaps an
existing highlight or its inline note."
  (interactive
   (progn
     (unless (use-region-p)
       (user-error "Select a region to highlight"))
     (list (region-beginning) (region-end) (orgwise--read-color))))
  (when (= beg end)
    (user-error "Region is empty"))
  (when (orgwise--region-overlaps-highlight-p beg end)
    (user-error "Region overlaps an existing highlight"))
  (let* ((col (orgwise-resolve-color (or color orgwise-default-color)))
         (raw (buffer-substring-no-properties beg end))
         (parts nil)
         (pos 0))
    (while (string-match "\n[ \t]*\n+" raw pos)
      (push (substring raw pos (match-beginning 0)) parts)
      (push (cons 'sep (match-string 0 raw)) parts)
      (setq pos (match-end 0)))
    (push (substring raw pos) parts)
    (let ((rendered
           (mapconcat
            (lambda (part)
              (if (and (consp part) (eq (car part) 'sep))
                  (cdr part)
                (if (string-match "\\`\\([ \t\n]*\\)\\(\\(?:.\\|\n\\)*?\\)\\([ \t\n]*\\)\\'" part)
                    (let ((lead (match-string 1 part))
                          (body (match-string 2 part))
                          (trail (match-string 3 part)))
                      (if (string-empty-p body)
                          part
                        (concat lead
                                "[[hl:" col "]["
                                (orgwise--escape-highlight-body body)
                                "]]"
                                trail)))
                  part)))
            (nreverse parts)
            "")))
      (delete-region beg end)
      (goto-char beg)
      (insert rendered))))

;;;###autoload
(defun orgwise-recolor-highlight (color)
  "Change the colour of the `hl:' highlight at point to COLOR."
  (interactive (list (orgwise--read-color "New highlight colour: ")))
  (let ((found (orgwise--hl-link-at-point)))
    (unless found
      (user-error "No highlight at point"))
    (orgwise--replace-color found color)))

;;;###autoload
(defun orgwise-set-color (id color)
  "Set the colour of highlight ID to COLOR and update its Org source.
Rejects Missing highlights until they are re-linked.  Return the
updated public highlight plist."
  (let ((col (orgwise-resolve-color color)))
    (orgwise--update-highlight-in-file
     id
     "Cannot recolour a Missing highlight; re-link it first"
     (lambda (found) (orgwise--replace-color found col))
     (lambda (copy)
       (setq copy (plist-put copy :color col))
       (plist-put copy :color-raw col)))))

;;;###autoload
(defun orgwise-unhighlight (&optional remove-note)
  "Unwrap the `hl:' highlight at point back to plain text.
With prefix argument REMOVE-NOTE, also delete its trailing inline
`[fn:: ...]' note."
  (interactive "P")
  (let ((found (orgwise--hl-link-at-point)))
    (unless found
      (user-error "No highlight at point"))
    (let ((beg (plist-get found :beg))
          (end (if remove-note
                   (plist-get found :note-end)
                 (plist-get found :end)))
          (text (plist-get found :text)))
      (delete-region beg end)
      (goto-char beg)
      (insert text))))

;;; Popup note editor

(defvar-local orgwise-note-edit--commit-fn nil
  "Function called with the validated note string on commit.")

(defvar-local orgwise-note-edit--after-save-fn nil
  "Optional zero-arg callback invoked after saving a note.")

(defvar-local orgwise-note-edit--window-config nil
  "Window configuration saved before opening the popup note editor.")

(defvar orgwise-note-edit-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'orgwise-note-edit-commit)
    (define-key map (kbd "C-c C-k") #'orgwise-note-edit-cancel)
    map)
  "Keymap for `orgwise-note-edit-mode'.")

(define-derived-mode orgwise-note-edit-mode text-mode "Orgwise-Note"
  "Major mode for editing an Orgwise highlight's inline note.
Press \\[orgwise-note-edit-commit] to validate and save, or
\\[orgwise-note-edit-cancel] to cancel."
  (setq-local header-line-format
              "Orgwise Note — C-c C-c to save, C-c C-k to cancel (no blank lines or unbalanced brackets)"))

(orgwise--install-evil-state-keys
 'orgwise-note-edit-mode 'insert orgwise-note-edit-mode-map
 "ZZ" #'orgwise-note-edit-commit
 "ZQ" #'orgwise-note-edit-cancel)

(defun orgwise-note-edit--close ()
  "Close the popup note editor buffer and restore window configuration."
  (let ((buf (current-buffer))
        (wcfg orgwise-note-edit--window-config))
    (when (buffer-live-p buf)
      (kill-buffer buf))
    (when (window-configuration-p wcfg)
      (set-window-configuration wcfg))))

(defun orgwise-note-edit-commit ()
  "Validate and save the note in the popup editor buffer."
  (interactive)
  (unless (derived-mode-p 'orgwise-note-edit-mode)
    (user-error "Not in an Orgwise note edit buffer"))
  (let ((clean (orgwise-validate-note (buffer-string)))
        (commit-fn orgwise-note-edit--commit-fn)
        (after-fn orgwise-note-edit--after-save-fn))
    (unless (functionp commit-fn)
      (user-error "No commit target configured for this note buffer"))
    (funcall commit-fn clean)
    (orgwise-note-edit--close)
    (when (functionp after-fn)
      (funcall after-fn))))

(defun orgwise-note-edit-cancel ()
  "Cancel editing and discard changes in the popup note editor."
  (interactive)
  (unless (derived-mode-p 'orgwise-note-edit-mode)
    (user-error "Not in an Orgwise note edit buffer"))
  (orgwise-note-edit--close)
  (message "Orgwise: note edit cancelled"))

(defun orgwise--open-note-editor (initial-note commit-fn &optional after-save-fn)
  "Open the popup note editor pre-filled with INITIAL-NOTE.
COMMIT-FN is called with the validated note string (or nil) on
commit.  AFTER-SAVE-FN, if non-nil, is called after closing
the editor.  Return the popup buffer."
  (let ((wcfg (current-window-configuration))
        (buf (get-buffer-create "*orgwise-note*")))
    (with-current-buffer buf
      (erase-buffer)
      (orgwise-note-edit-mode)
      (when (stringp initial-note)
        (insert initial-note))
      (setq orgwise-note-edit--commit-fn commit-fn
            orgwise-note-edit--after-save-fn after-save-fn
            orgwise-note-edit--window-config wcfg))
    (pop-to-buffer buf)
    (goto-char (point-max))
    (orgwise--enter-evil-insert-state)
    buf))

;;;###autoload
(defun orgwise-annotate-highlight ()
  "Open the popup note editor for the `hl:' highlight at point.
Return the popup edit buffer."
  (interactive)
  (let ((found (orgwise--hl-link-at-point))
        (source-buf (current-buffer))
        (pt (point)))
    (unless found
      (user-error "No highlight at point"))
    (orgwise--open-note-editor
     (plist-get found :note)
     (lambda (clean)
       (unless (buffer-live-p source-buf)
         (user-error "Source buffer is no longer live"))
       (with-current-buffer source-buf
         (save-excursion
           (let ((current (orgwise--hl-link-at-point pt)))
             (unless current
               (user-error "Highlight is no longer at original position"))
             (orgwise--replace-note current clean))))))))

;;;###autoload
(defun orgwise-edit-note (&optional id on-save)
  "Open the popup note editor for highlight ID, or at point in an Org buffer.
When ID is non-nil, edit that highlight in the Orgwise index and
its Org source file, rejecting Missing highlights.  ON-SAVE is an
optional zero-arg callback run after saving.  Return the popup
edit buffer."
  (interactive)
  (if id
      (progn
        (orgwise--ensure)
        (let ((hl (gethash id orgwise--highlights)))
          (unless hl (user-error "Unknown highlight: %s" id))
          (when (plist-get hl :missing)
            (user-error "Cannot edit note of a Missing highlight; re-link it first"))
          (orgwise--open-note-editor
           (plist-get hl :note)
           (lambda (clean)
             (orgwise-set-note id clean))
           on-save)))
    (if (orgwise--hl-link-at-point)
        (orgwise-annotate-highlight)
      (user-error "No highlight at point"))))

(provide 'orgwise-author)

;; Local Variables:
;; package-lint-main-file: "orgwise.el"
;; End:

;;; orgwise-author.el ends here
