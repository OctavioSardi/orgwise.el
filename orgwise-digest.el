;;; orgwise-digest.el --- Scrollable Daily Digest for Orgwise -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Octavio Sardi

;; SPDX-License-Identifier: MIT

;; This file is not part of GNU Emacs.

;;; Commentary:

;; Scrollable Daily Digest view over Orgwise's unified Schedule.
;; Renders a calm daily batch of due Highlights together on one page
;; with explicit per-Highlight Resurfacing Feedback, a "Keep all
;; remaining" command, session Undo, live multi-paragraph context, and
;; seamless live toggling with Single-Card Review.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'orgwise-review)

(defvar orgwise-digest-limit)
(defvar orgwise-review-style)
(defvar orgwise-colors)
(defvar orgwise--highlights)
(defvar orgwise--last-event-id)
(defvar orgwise-highlight-at-point-function)

(declare-function orgwise-act "orgwise-actions" ())
(declare-function orgwise-edit-note "orgwise-author" (&optional id on-save))
(declare-function orgwise-set-color "orgwise-author" (id color))

(defvar-local orgwise-digest--ids nil
  "Ordered list of highlight ids in this digest session.")

(defvar-local orgwise-digest--states nil
  "Hash table mapping highlight id to status plist in this digest session.
Each value is a plist `(:status STATUS :label LABEL)', where STATUS
is `unacted', `kept', `sooner', `less', `muted', or `skipped'.")

(defvar-local orgwise-digest--expanded nil
  "Hash table mapping highlight id to non-nil when context is expanded.")

(defvar-local orgwise-digest--undo-stack nil
  "Stack of undoable actions taken in this digest session.")

(defvar-local orgwise-digest--scope nil
  "Active scope plist for this digest session, or nil when unscoped.")

(defvar orgwise-digest-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd "g") #'orgwise-digest-keep)
    (define-key map (kbd "SPC") #'orgwise-digest-keep)
    (define-key map (kbd "h") #'orgwise-digest-sooner)
    (define-key map (kbd "e") #'orgwise-digest-less)
    (define-key map (kbd "d") #'orgwise-digest-mute)
    (define-key map (kbd "m") #'orgwise-digest-mute)
    (define-key map (kbd "s") #'orgwise-digest-skip)
    (define-key map (kbd "K") #'orgwise-digest-keep-remaining)
    (define-key map (kbd "u") #'orgwise-digest-undo)
    (define-key map (kbd "v") #'orgwise-digest-toggle-view)
    (define-key map (kbd "x") #'orgwise-digest-toggle-context)
    (define-key map (kbd "TAB") #'orgwise-digest-toggle-context)
    (define-key map (kbd "n") #'orgwise-digest-edit-note)
    (define-key map (kbd "c") #'orgwise-digest-recolor)
    (define-key map (kbd "t") #'orgwise-digest-tag)
    (define-key map (kbd "o") #'orgwise-digest-open)
    (define-key map (kbd "RET") #'orgwise-digest-open)
    (define-key map (kbd "a") #'orgwise-act)
    (define-key map (kbd ".") #'orgwise-act)
    (define-key map (kbd "]") #'orgwise-digest-next-highlight)
    (define-key map (kbd "[") #'orgwise-digest-prev-highlight)
    (define-key map (kbd "M-n") #'orgwise-digest-next-highlight)
    (define-key map (kbd "M-p") #'orgwise-digest-prev-highlight)
    (define-key map (kbd "q") #'quit-window)
    (define-key map (kbd "?") #'describe-mode)
    map)
  "Keymap for `orgwise-digest-mode'.
The same keys are bound in Evil's normal state when Evil is loaded.")

(orgwise--install-evil-keys
 'orgwise-digest-mode orgwise-digest-mode-map
 "g" #'orgwise-digest-keep
 " " #'orgwise-digest-keep
 "h" #'orgwise-digest-sooner
 "e" #'orgwise-digest-less
 "d" #'orgwise-digest-mute
 "m" #'orgwise-digest-mute
 "s" #'orgwise-digest-skip
 "K" #'orgwise-digest-keep-remaining
 "u" #'orgwise-digest-undo
 "v" #'orgwise-digest-toggle-view
 "x" #'orgwise-digest-toggle-context
 (kbd "TAB") #'orgwise-digest-toggle-context
 "n" #'orgwise-digest-edit-note
 "c" #'orgwise-digest-recolor
 "t" #'orgwise-digest-tag
 "o" #'orgwise-digest-open
 (kbd "RET") #'orgwise-digest-open
 "a" #'orgwise-act
 "." #'orgwise-act
 "]" #'orgwise-digest-next-highlight
 "[" #'orgwise-digest-prev-highlight
 (kbd "C-n") #'orgwise-digest-next-highlight
 (kbd "C-p") #'orgwise-digest-prev-highlight
 (kbd "M-n") #'orgwise-digest-next-highlight
 (kbd "M-p") #'orgwise-digest-prev-highlight
 "q" #'quit-window
 "?" #'describe-mode)

(defun orgwise-digest--highlight-at-point ()
  "Return the public highlight plist for the digest card at point, or nil."
  (when-let ((id (or (get-text-property (point) 'orgwise-digest-id)
                     (and (> (point) (point-min))
                          (get-text-property (1- (point)) 'orgwise-digest-id)))))
    (orgwise--public id)))

(define-derived-mode orgwise-digest-mode special-mode "Orgwise-Digest"
  "Scrollable Daily Digest of due Orgwise highlights.

Every highlight starts unacted; scrolling or closing never silently
grades or advances any unacted highlight's Schedule."
  :group 'orgwise
  (setq-local revert-buffer-function #'orgwise-digest--refresh)
  (setq-local orgwise-refresh-view-function #'orgwise-digest--render)
  (setq-local orgwise-highlight-at-point-function
              #'orgwise-digest--highlight-at-point)
  (orgwise--enter-evil-normal-state))

(unless (eq (keymap-parent orgwise-digest-mode-map) special-mode-map)
  (set-keymap-parent orgwise-digest-mode-map special-mode-map))

(defun orgwise-digest--highlight-state (id)
  "Return the state plist for highlight ID in the current digest."
  (or (and orgwise-digest--states (gethash id orgwise-digest--states))
      '(:status unacted :label nil)))

(defun orgwise-digest--unacted-ids ()
  "Return the ordered list of unacted highlight ids in this digest."
  (cl-remove-if-not
   (lambda (id)
     (eq (plist-get (orgwise-digest--highlight-state id) :status) 'unacted))
   orgwise-digest--ids))

(defun orgwise-digest--insert-highlight (hl index total)
  "Insert digest card for public plist HL at 1-based INDEX of TOTAL."
  (let* ((id (plist-get hl :id))
         (color (or (plist-get hl :color) "yellow"))
         (color-label (orgwise-color-display-label color))
         (state (orgwise-digest--highlight-state id))
         (status (plist-get state :status))
         (badge (plist-get state :label))
         (expanded (and orgwise-digest--expanded
                        (gethash id orgwise-digest--expanded)))
         (keep-iv (orgwise--format-interval
                   (plist-get (orgwise-preview-interval hl 'good) :interval)))
         (sooner-iv (orgwise--format-interval
                     (plist-get (orgwise-preview-interval hl 'hard) :interval)))
         (less-iv (orgwise--format-interval
                   (plist-get (orgwise-preview-interval hl 'easy) :interval)))
         (promoted (plist-get hl :promoted-to))
         (beg (point)))
    (insert (propertize (format "%d/%d  " index total) 'face 'orgwise-meta)
            (propertize (format " %s " color-label)
                        'face (orgwise-color-face color)))
    (when badge
      (insert "  " (propertize badge 'face 'orgwise-title)))
    (insert "\n\n")
    (insert (propertize (or (plist-get hl :text) "")
                        'face (if (eq status 'unacted)
                                  (orgwise-color-face color)
                                'orgwise-meta))
            "\n\n")
    (when (plist-get hl :note)
      (insert (propertize "Note  " 'face 'orgwise-meta)
              (propertize (plist-get hl :note) 'face 'orgwise-note)
              "\n\n"))
    (let ((ctx (if expanded
                   (or (orgwise-live-context hl) (plist-get hl :context))
                 (plist-get hl :context))))
      (when ctx
        (insert (propertize (if expanded
                                "Context (expanded)\n"
                              "Context\n")
                            'face 'orgwise-meta)
                ctx "\n\n")))
    (insert (propertize "Source  " 'face 'orgwise-meta)
            (or (plist-get hl :source-title) "(no title)") "\n")
    (when (plist-get hl :author)
      (insert (propertize "Author  " 'face 'orgwise-meta)
              (plist-get hl :author) "\n"))
    (when (plist-get hl :heading)
      (insert (propertize "Heading " 'face 'orgwise-meta)
              (string-join (plist-get hl :heading) " / ") "\n"))
    (let ((org-tags (delete-dups (append (plist-get hl :file-tags)
                                         (plist-get hl :heading-tags))))
          (review-tags (plist-get hl :review-tags)))
      (when org-tags
        (insert (propertize "Org tags " 'face 'orgwise-meta)
                (string-join org-tags ", ")
                (propertize " (read-only)\n" 'face 'orgwise-meta)))
      (when review-tags
        (insert (propertize "Tags     " 'face 'orgwise-meta)
                (string-join review-tags ", ") "\n")))
    (when promoted
      (insert (propertize "Promoted → " 'face 'orgwise-meta)
              (string-join promoted ", ") "\n"))
    (insert (propertize
             (format "[g/SPC] Keep (%s)  [h] Sooner (%s)  [e] Less (%s)  [d/m] Mute  [s] Skip\n"
                     keep-iv sooner-iv less-iv)
             'face 'orgwise-meta))
    (insert (propertize (make-string 72 ?─) 'face 'orgwise-meta) "\n\n")
    (add-text-properties beg (point) (list 'orgwise-digest-id id))))

(defun orgwise-digest--render (&optional target-id)
  "Render all cards in the current digest buffer.
When TARGET-ID is non-nil, place point on that card's start."
  (let ((inhibit-read-only t)
        (prev-id (or target-id (get-text-property (point) 'orgwise-digest-id)))
        (total (length orgwise-digest--ids))
        (unacted (length (orgwise-digest--unacted-ids)))
        (scope-str (orgwise-review--format-scope orgwise-digest--scope))
        (target-pos nil))
    (erase-buffer)
    (insert (propertize "Orgwise Daily Digest" 'face 'orgwise-title)
            (if scope-str
                (propertize (concat " " scope-str) 'face 'orgwise-meta)
              "")
            (propertize
             (format "   %d/%d acted   %d remaining   streak %d\n"
                     (- total unacted) total unacted (orgwise-review-streak))
             'face 'orgwise-meta))
    (insert (propertize
             "[K] Keep all remaining  [v] Single-Card view  [u] Undo  [x/TAB] Context  [n] Note  [c] Colour  [t] Tags  [./a] Act  [o] Open  [q] Quit\n\n"
             'face 'orgwise-meta))
    (if (null orgwise-digest--ids)
        (insert (propertize "Nothing due in this digest.\n" 'face 'orgwise-meta))
      (let ((idx 0))
        (dolist (id orgwise-digest--ids)
          (setq idx (1+ idx))
          (when (equal id prev-id)
            (setq target-pos (point)))
          (when-let ((hl (orgwise--public id)))
            (orgwise-digest--insert-highlight hl idx total)))))
    (goto-char (or target-pos
                   (next-single-property-change (point-min) 'orgwise-digest-id)
                   (point-min)))))

(defun orgwise-digest--id-at-point ()
  "Return the highlight id of the card at point, or signal an error."
  (or (get-text-property (point) 'orgwise-digest-id)
      (and (> (point) (point-min))
           (get-text-property (1- (point)) 'orgwise-digest-id))
      (user-error "No highlight card at point")))

(defun orgwise-digest--next-unacted-after (id)
  "Return the next unacted highlight id after ID, or ID if none."
  (let* ((tail (cdr (member id orgwise-digest--ids)))
         (after (cl-find-if
                 (lambda (cand)
                   (eq (plist-get (orgwise-digest--highlight-state cand) :status)
                       'unacted))
                 tail))
         (any (or after (car (orgwise-digest--unacted-ids)))))
    (or any id)))

(defun orgwise-digest-next-highlight ()
  "Move point to the next highlight card in the digest."
  (interactive)
  (let* ((cur (get-text-property (point) 'orgwise-digest-id))
         (pos (if cur
                  (let ((end (next-single-property-change
                              (point) 'orgwise-digest-id)))
                    (while (and end
                                (not (get-text-property end 'orgwise-digest-id)))
                      (setq end (next-single-property-change
                                 end 'orgwise-digest-id)))
                    end)
                (next-single-property-change (point) 'orgwise-digest-id))))
    (if pos
        (goto-char pos)
      (message "Orgwise: last card"))))

(defun orgwise-digest-prev-highlight ()
  "Move point to the previous highlight card in the digest."
  (interactive)
  (let* ((pt (point))
         (cur (get-text-property pt 'orgwise-digest-id))
         (start
          (cond
           (cur
            (if (and (> pt (point-min))
                     (equal (get-text-property (1- pt) 'orgwise-digest-id) cur))
                (or (previous-single-property-change pt 'orgwise-digest-id)
                    (point-min))
              pt))
           ((and (> pt (point-min))
                 (get-text-property (1- pt) 'orgwise-digest-id))
            (or (previous-single-property-change pt 'orgwise-digest-id)
                (point-min)))
           (t pt)))
         (pos start))
    (while (and (> pos (point-min))
                (not (get-text-property (1- pos) 'orgwise-digest-id)))
      (setq pos (or (previous-single-property-change pos 'orgwise-digest-id)
                    (point-min))))
    (if (and (> pos (point-min))
             (get-text-property (1- pos) 'orgwise-digest-id))
        (goto-char (or (previous-single-property-change pos 'orgwise-digest-id)
                       (point-min)))
      (message "Orgwise: first highlight"))))

(defalias 'orgwise-digest-next-card #'orgwise-digest-next-highlight)
(defalias 'orgwise-digest-prev-card #'orgwise-digest-prev-highlight)

(defun orgwise-digest--push-undo (action prev-states event-ids target-id)
  "Push an undo entry onto `orgwise-digest--undo-stack'.
ACTION is a descriptive symbol, PREV-STATES is an alist of
`(ID . STATE-PLIST)' to restore, EVENT-IDS is a list of journal
event ids to reverse, and TARGET-ID is the card to focus on undo."
  (push (list :action action
              :prev-states prev-states
              :event-ids event-ids
              :target-id target-id)
        orgwise-digest--undo-stack))

(defun orgwise-digest--grade (grade status verb)
  "Apply GRADE to the highlight at point with STATUS and VERB."
  (let* ((id (orgwise-digest--id-at-point))
         (prev (copy-sequence (orgwise-digest--highlight-state id)))
         (hl (orgwise--public id))
         (iv (orgwise--format-interval
              (plist-get (orgwise-preview-interval hl grade) :interval)))
         (badge (format "[%s → %s]" verb iv)))
    (orgwise-grade id grade)
    (puthash id (list :status status :label badge) orgwise-digest--states)
    (orgwise-digest--push-undo status (list (cons id prev))
                               (list orgwise--last-event-id) id)
    (orgwise-digest--render (orgwise-digest--next-unacted-after id))))

(defun orgwise-digest-keep ()
  "Apply Keep (`good') feedback to the highlight at point."
  (interactive)
  (orgwise-digest--grade 'good 'kept "Kept"))

(defun orgwise-digest-sooner ()
  "Apply Sooner (`hard') feedback to the highlight at point."
  (interactive)
  (orgwise-digest--grade 'hard 'sooner "Sooner"))

(defun orgwise-digest-less ()
  "Apply Less (`easy') feedback to the highlight at point."
  (interactive)
  (orgwise-digest--grade 'easy 'less "Less"))

(defun orgwise-digest-mute ()
  "Mute the highlight at point in the digest."
  (interactive)
  (let* ((id (orgwise-digest--id-at-point))
         (prev (copy-sequence (orgwise-digest--highlight-state id))))
    (orgwise-mute id)
    (puthash id (list :status 'muted :label "[Muted]") orgwise-digest--states)
    (orgwise-digest--push-undo 'mute (list (cons id prev))
                               (list orgwise--last-event-id) id)
    (orgwise-digest--render (orgwise-digest--next-unacted-after id))))

(defun orgwise-digest-skip ()
  "Skip the highlight at point without changing its Schedule."
  (interactive)
  (let* ((id (orgwise-digest--id-at-point))
         (prev (copy-sequence (orgwise-digest--highlight-state id))))
    (puthash id (list :status 'skipped :label "[Skipped]") orgwise-digest--states)
    (orgwise-digest--push-undo 'skip (list (cons id prev)) nil id)
    (orgwise-digest--render (orgwise-digest--next-unacted-after id))))

(defun orgwise-digest-keep-remaining ()
  "Apply Keep (`good') to all currently unacted highlights in the digest."
  (interactive)
  (let ((remaining (orgwise-digest--unacted-ids)))
    (if (null remaining)
        (message "Orgwise: no unacted highlights remaining")
      (let ((prev-states nil)
            (event-ids nil)
            (first-id (car remaining)))
        (dolist (id remaining)
          (let* ((prev (copy-sequence (orgwise-digest--highlight-state id)))
                 (hl (orgwise--public id))
                 (iv (orgwise--format-interval
                      (plist-get (orgwise-preview-interval hl 'good) :interval)))
                 (badge (format "[Kept → %s]" iv)))
            (push (cons id prev) prev-states)
            (orgwise-grade id 'good)
            (push orgwise--last-event-id event-ids)
            (puthash id (list :status 'kept :label badge)
                     orgwise-digest--states)))
        (orgwise-digest--push-undo 'keep-remaining
                                   (nreverse prev-states)
                                   (nreverse event-ids)
                                   first-id)
        (orgwise-digest--render first-id)
        (message "Orgwise: kept %d remaining highlight%s"
                 (length remaining)
                 (if (= (length remaining) 1) "" "s"))))))

(defun orgwise-digest-undo ()
  "Undo the most recent action in this digest session."
  (interactive)
  (unless orgwise-digest--undo-stack
    (user-error "Nothing to undo in this digest session"))
  (let* ((entry (pop orgwise-digest--undo-stack))
         (eids (plist-get entry :event-ids))
         (prev-states (plist-get entry :prev-states))
         (target-id (plist-get entry :target-id)))
    (dolist (eid (reverse eids))
      (when eid
        (orgwise-undo eid)))
    (dolist (pair prev-states)
      (puthash (car pair) (cdr pair) orgwise-digest--states))
    (orgwise-digest--render target-id)
    (message "Orgwise: undone %s" (plist-get entry :action))))

(defun orgwise-digest-toggle-context ()
  "Toggle live multi-paragraph context for the digest card at point."
  (interactive)
  (let ((id (orgwise-digest--id-at-point)))
    (puthash id (not (gethash id orgwise-digest--expanded))
             orgwise-digest--expanded)
    (orgwise-digest--render id)))

(defun orgwise-digest-open ()
  "Visit the Org source of the digest card at point."
  (interactive)
  (orgwise-open (orgwise-digest--id-at-point)))

(defun orgwise-digest-edit-note ()
  "Edit the note of the digest card at point using the popup note editor."
  (interactive)
  (let ((id (orgwise-digest--id-at-point))
        (buf (current-buffer)))
    (orgwise-edit-note
     id
     (lambda ()
       (when (buffer-live-p buf)
         (with-current-buffer buf
           (orgwise-digest--render id)))))))

(defun orgwise-digest-recolor (&optional color)
  "Recolour the digest card at point to COLOR in its Org source file."
  (interactive)
  (let* ((id (orgwise-digest--id-at-point))
         (chosen (or color
                     (orgwise-read-color "Colour or role: "))))
    (orgwise-set-color id chosen)
    (orgwise-digest--render id)))

(defun orgwise-digest-tag ()
  "Edit review tags on the digest card at point."
  (interactive)
  (let* ((id (orgwise-digest--id-at-point))
         (eids (orgwise-edit-tags id)))
    (when eids
      (orgwise-digest--push-undo 'tag nil eids id))
    (orgwise-digest--render id)))

(defun orgwise-digest-toggle-view ()
  "Switch the remaining unacted highlights to Single-Card Review."
  (interactive)
  (let ((remaining (orgwise-digest--unacted-ids))
        (scope orgwise-digest--scope))
    (if (null remaining)
        (message "Orgwise: no unacted highlights remaining")
      (orgwise-review--open-session remaining scope))))

(defun orgwise-digest--refresh (&rest _ignore)
  "Sync journals and rebuild the digest buffer from the store."
  (orgwise--maybe-sync-before-open)
  (orgwise-digest--render))

(defun orgwise-digest--open-session (ids &optional scope)
  "Open `*orgwise-digest*' for ordered highlight IDS and optional SCOPE."
  (let ((buf (get-buffer-create "*orgwise-digest*")))
    (with-current-buffer buf
      (orgwise-digest-mode)
      (setq orgwise-digest--ids (copy-sequence ids)
            orgwise-digest--states (make-hash-table :test 'equal)
            orgwise-digest--expanded (make-hash-table :test 'equal)
            orgwise-digest--undo-stack nil
            orgwise-digest--scope scope)
      (dolist (id orgwise-digest--ids)
        (puthash id (list :status 'unacted :label nil) orgwise-digest--states))
      (orgwise-digest--render (car orgwise-digest--ids)))
    (pop-to-buffer buf)))

;;;###autoload
(defun orgwise-digest (&optional scope)
  "Open the scrollable Daily Digest of due highlights.
The batch size defaults to `orgwise-digest-limit' unless SCOPE
provides an explicit `:limit'.  Optional SCOPE is a plist
supporting `:source-key', `:source', `:color', `:tag', `:ids',
and `:limit'.  With a prefix argument, prompt for a scope."
  (interactive (list (when current-prefix-arg (orgwise-review--read-scope))))
  (orgwise--maybe-sync-before-open)
  (let* ((merged-scope
          (if (and scope (plist-member scope :limit))
              scope
            (append (copy-sequence scope) (list :limit orgwise-digest-limit))))
         (ids (orgwise-review-queue nil merged-scope)))
    (if (null ids)
        (message "Orgwise: nothing due")
      (orgwise-digest--open-session ids scope))))

;;;###autoload
(defun orgwise-digest-scoped ()
  "Prompt for a scope and open a scoped Daily Digest session."
  (interactive)
  (let ((scope (orgwise-review--read-scope)))
    (orgwise-digest scope)))

(provide 'orgwise-digest)

;; Local Variables:
;; package-lint-main-file: "orgwise.el"
;; End:

;;; orgwise-digest.el ends here
