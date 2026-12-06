;;; orgwise-review.el --- SM-2 review for Orgwise highlights -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Octavio Sardi

;; Author: Octavio Sardi
;; URL: https://github.com/OctavioSardi/orgwise.el
;; SPDX-License-Identifier: MIT

;; This file is part of Orgwise.  See orgwise.el for the license.

;;; Commentary:

;; A four-grade SM-2 scheduler and the review buffer.  Grades are
;; `again', `hard', `good' and `easy'.  The ease update is Wozniak's
;; SM-2 formula; intervals are documented in DESIGN.md.  Review state
;; stays in the Orgwise store.
;;
;; The review keymap is installed for vanilla Emacs and, when Evil is
;; loaded, for Evil's normal state.  `g' grades Good in this buffer.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'orgwise-index)

(defvar orgwise-review-limit)
(defvar orgwise-review-new-limit)
(defvar orgwise-sm2-hard-factor)
(defvar orgwise-sm2-easy-bonus)
(defvar orgwise-max-interval)
(defvar orgwise-agenda-block-limit)
(defvar orgwise--highlights)
(defvar orgwise--reviews)
(defvar orgwise--reviewed-days)
(defvar orgwise--hotd)
(defvar orgwise--last-event-id)

(defconst orgwise-sm2-default-ease 2.5
  "Ease factor of a highlight that has never been reviewed.")

(defconst orgwise-sm2-min-ease 1.3
  "Lowest ease factor SM-2 will keep.")

(defconst orgwise-sm2-grades
  '((again . 1) (hard . 3) (good . 4) (easy . 5))
  "Alist of grade symbols to the SM-2 quality q.")

(defun orgwise--ease-cents (ease)
  "Return EASE, an SM-2 EF float, as an integer number of hundredths."
  (if (null ease)
      250
    (round (* ease 100.0))))

(defun orgwise--scale-interval (interval factor)
  "Return INTERVAL days times FACTOR, rounded, and at least 1.
FACTOR is a float such as 1.2.  The multiplication is done in
thousandths so binary floats do not drift the result."
  (max 1 (round (* interval (round (* factor 1000))) 1000)))

(defun orgwise--sm2-ease (ease q)
  "Return the new EF, in hundredths, after quality Q.
EASE is the current EF as a float.  The result is at least 130."
  (let* ((cents (orgwise--ease-cents ease))
         (dq (- 5 q))
         (delta (- 10 (* dq (+ 8 (* dq 2))))))
    (max 130 (+ cents delta))))

(defun orgwise-sm2-apply (card grade today &optional multiplier)
  "Return the review plist after grading CARD with GRADE on TODAY.
CARD is a plist with :ease, :interval, :repetitions and :lapses.
:ease is the SM-2 EF as a float (2.5 for a new card), not a
hundredth.  GRADE is `again', `hard', `good' or `easy'.  TODAY is
YYYY-MM-DD.  Optional MULTIPLIER scales the resulting interval,
with a minimum of 1 day, before capping at `orgwise-max-interval'.
Other keys on CARD (:muted, :tags, :hotd-count, :last-hotd) are
copied through.

The ease update is SM-2.  Intervals: `again' resets to 1 day;
the first successful review is 1 day; the second is 6 days, or 3
when GRADE is `hard'; later reviews multiply by the new ease, or
by `orgwise-sm2-hard-factor' when GRADE is `hard'.  `easy' then
multiplies by `orgwise-sm2-easy-bonus'."
  (let ((q (cdr (assq grade orgwise-sm2-grades))))
    (unless q (user-error "Unknown grade: %s" grade))
    (let* ((ease-cents (orgwise--sm2-ease (plist-get card :ease) q))
           (reps (or (plist-get card :repetitions) 0))
           (interval (or (plist-get card :interval) 0))
           (lapses (or (plist-get card :lapses) 0)))
      (if (< q 3)
          (setq reps 0
                interval 1
                lapses (1+ lapses))
        (setq interval
              (cond
               ((<= reps 0) 1)
               ((= reps 1) (if (eq grade 'hard) 3 6))
               ((eq grade 'hard)
                (orgwise--scale-interval interval orgwise-sm2-hard-factor))
               (t (max 1 (round (* interval ease-cents) 100)))))
        (when (eq grade 'easy)
          (setq interval (orgwise--scale-interval interval orgwise-sm2-easy-bonus)))
        (setq reps (1+ reps)))
      (when (and (numberp multiplier) (> multiplier 0) (/= multiplier 1.0))
        (setq interval (orgwise--scale-interval interval multiplier)))
      (when (and (boundp 'orgwise-max-interval)
                 (integerp orgwise-max-interval)
                 (> orgwise-max-interval 0))
        (setq interval (min interval orgwise-max-interval)))
      (list :ease (/ ease-cents 100.0)
            :interval interval
            :repetitions reps
            :due (orgwise-date-add today interval)
            :last-review today
            :lapses lapses
            :muted (plist-get card :muted)
            :tags (plist-get card :tags)
            :hotd-count (or (plist-get card :hotd-count) 0)
            :last-hotd (plist-get card :last-hotd)))))

(declare-function orgwise-color-display-label "orgwise-parse" (color))
(declare-function orgwise-act "orgwise-actions" ())
(declare-function orgwise-set-color "orgwise-author" (id color))

(defun orgwise--format-interval (days)
  "Format interval DAYS concisely, such as \"6d\", \"2mo\", or \"1y\"."
  (cond
   ((< days 30) (format "%dd" days))
   ((< days 365) (format "%dmo" (max 1 (round days 30.0))))
   (t (format "%dy" (max 1 (round days 365.0))))))

(defun orgwise-preview-interval (hl grade &optional today)
  "Preview the next interval and due date for HL under GRADE on TODAY.
HL may be a highlight plist or a highlight id string.  TODAY
defaults to the current date.  Does not mutate review state.
Returns a plist `(:interval N :due DATE :multiplier M :excluded BOOL)'."
  (orgwise--ensure)
  (let* ((plist (if (stringp hl) (orgwise--public hl) hl))
         (id (plist-get plist :id))
         (today (or today (orgwise-today)))
         (card (or (and id (gethash id orgwise--reviews))
                   (list :ease (or (plist-get plist :ease) orgwise-sm2-default-ease)
                         :interval (or (plist-get plist :interval) 0)
                         :repetitions (or (plist-get plist :repetitions) 0)
                         :lapses (or (plist-get plist :lapses) 0))))
         (tuning (orgwise-highlight-tuning plist))
         (mult (plist-get tuning :multiplier))
         (next (orgwise-sm2-apply card grade today mult)))
    (list :interval (plist-get next :interval)
          :due (plist-get next :due)
          :multiplier mult
          :excluded (plist-get tuning :excluded))))

(defun orgwise--record-review-day (today)
  "Count one review on TODAY in `orgwise--reviewed-days'."
  (let ((cell (assoc today orgwise--reviewed-days)))
    (if cell
        (setcdr cell (1+ (cdr cell)))
      (push (cons today 1) orgwise--reviewed-days))))

(defun orgwise--reviewed-on-p (date)
  "Return non-nil when DATE has at least one recorded review."
  (let ((cell (assoc date orgwise--reviewed-days)))
    (and cell (> (cdr cell) 0))))

(defun orgwise-review-streak (&optional today)
  "Return consecutive review days ending on TODAY.
TODAY defaults to the current date.  When TODAY itself has no
review, the streak is counted back from yesterday, so a morning
before the first review does not wipe it."
  (let* ((today (or today (orgwise-today)))
         (start (if (orgwise--reviewed-on-p today)
                    today
                  (orgwise-date-add today -1)))
         (n 0)
         (date start))
    (while (orgwise--reviewed-on-p date)
      (setq n (1+ n)
            date (orgwise-date-add date -1)))
    n))

;;;###autoload
(defun orgwise-grade (id grade &optional today)
  "Record GRADE for highlight ID and return its public plist.
GRADE is `again', `hard', `good' or `easy'.  TODAY defaults to
the current date, YYYY-MM-DD.  Signals when ID is unknown."
  (orgwise--ensure)
  (unless (gethash id orgwise--highlights)
    (user-error "Unknown highlight: %s" id))
  (let ((today (or today (orgwise-today))))
    (orgwise-journal-append 'grade :hid id :grade grade :date today)
    (orgwise--public id)))

(defun orgwise--set-muted (id muted)
  "Set the muted flag of highlight ID to MUTED and return the plist."
  (orgwise--ensure)
  (unless (gethash id orgwise--highlights)
    (user-error "Unknown highlight: %s" id))
  (orgwise-journal-append (if muted 'mute 'unmute) :hid id)
  (orgwise--public id))

;;;###autoload
(defun orgwise-mute (id)
  "Mute highlight ID so review skips it.  The Org file is unchanged."
  (orgwise--set-muted id t))

;;;###autoload
(defun orgwise-unmute (id)
  "Clear the mute flag on highlight ID."
  (orgwise--set-muted id nil))

(defun orgwise--validate-review-tag (tag)
  "Validate Review Tag TAG, signalling a `user-error' if invalid.
TAG must be a non-empty string of letters, digits, hyphens,
underscores, @, # or % (no whitespace or colons).  Return TAG."
  (unless (and (stringp tag) (string-match-p "\\`[[:alnum:]_@#%-]+\\'" tag))
    (user-error "Invalid Review Tag: %s" tag))
  tag)

;;;###autoload
(defun orgwise-add-tag (id tag)
  "Add TAG to the review tags of highlight ID.
TAG must be a valid Review Tag: letters, digits, hyphens,
underscore, @, # or %.  The Org file is unchanged.  Return the
public plist."
  (orgwise--ensure)
  (unless (gethash id orgwise--highlights)
    (user-error "Unknown highlight: %s" id))
  (orgwise--validate-review-tag tag)
  (orgwise-journal-append 'tag-add :hid id :tag tag)
  (orgwise--public id))

;;;###autoload
(defun orgwise-remove-tag (id tag)
  "Remove TAG from the review tags of highlight ID.
The Org file is unchanged.  Return the public plist."
  (orgwise--ensure)
  (unless (gethash id orgwise--highlights)
    (user-error "Unknown highlight: %s" id))
  (orgwise--validate-review-tag tag)
  (orgwise-journal-append 'tag-remove :hid id :tag tag)
  (orgwise--public id))

(defun orgwise-all-tags ()
  "Return a sorted list of all unique Org and review tags across highlights."
  (orgwise--ensure)
  (let (tags)
    (dolist (hl (orgwise-highlights :include-muted t :include-missing t))
      (dolist (tag (plist-get hl :tags))
        (push tag tags)))
    (sort (delete-dups tags) #'string-lessp)))

(defun orgwise-set-review-tags (id new-tags)
  "Set the review tags of highlight ID to NEW-TAGS.
Computes the diff against current review tags, appends `tag-add'
and `tag-remove' Journal Events, and returns the list of appended
event ids.  The Org file is never mutated."
  (orgwise--ensure)
  (unless (gethash id orgwise--highlights)
    (user-error "Unknown highlight: %s" id))
  (let* ((cleaned (delete-dups
                   (cl-remove-if #'string-empty-p
                                 (mapcar #'string-trim new-tags))))
         (hl (orgwise--public id))
         (current (plist-get hl :review-tags))
         (to-add (cl-remove-if (lambda (tag) (member tag current)) cleaned))
         (to-remove (cl-remove-if (lambda (tag) (member tag cleaned)) current))
         (event-ids nil))
    (dolist (tag cleaned)
      (orgwise--validate-review-tag tag))
    (dolist (tag to-add)
      (push (plist-get (orgwise-journal-append 'tag-add :hid id :tag tag) :id)
            event-ids))
    (dolist (tag to-remove)
      (push (plist-get (orgwise-journal-append 'tag-remove :hid id :tag tag) :id)
            event-ids))
    (nreverse event-ids)))

;;;###autoload
(defun orgwise-edit-tags (id &optional prompt)
  "Edit review tags for highlight ID with completion over all vault tags.
Optional PROMPT overrides the minibuffer prompt.  Inherited Org
file and heading tags are displayed as read-only and never mutated.
Return the list of appended Journal Event ids."
  (orgwise--ensure)
  (let* ((hl (orgwise--public id))
         (org-tags (delete-dups (append (plist-get hl :file-tags)
                                        (plist-get hl :heading-tags))))
         (review-tags (plist-get hl :review-tags))
         (candidates (orgwise-all-tags))
         (full-prompt
          (or prompt
              (if org-tags
                  (format "Review tags (Org read-only: %s): "
                          (string-join org-tags ", "))
                "Review tags: ")))
         (chosen (completing-read-multiple
                  full-prompt candidates nil nil
                  (string-join review-tags ","))))
    (orgwise-set-review-tags id chosen)))

(defun orgwise-review--matches-scope-p (hl scope)
  "Return non-nil when highlight plist HL matches SCOPE plist."
  (let ((sk (plist-get scope :source-key))
        (src (plist-get scope :source))
        (color (plist-get scope :color))
        (tag (plist-get scope :tag)))
    (and (or (null sk) (equal (plist-get hl :source-key) sk))
         (or (null src)
             (let ((case-fold-search t))
               (or (and (plist-get hl :source-title)
                        (string-match-p (regexp-quote src)
                                        (plist-get hl :source-title)))
                   (and (plist-get hl :source-url)
                        (string-match-p (regexp-quote src)
                                        (plist-get hl :source-url)))
                   (and (plist-get hl :file)
                        (string-match-p (regexp-quote src)
                                        (plist-get hl :file))))))
         (or (null color)
             (equal (plist-get hl :color) (orgwise-resolve-color color)))
         (or (null tag)
             (member tag (plist-get hl :tags))))))

(defun orgwise-review--format-scope (scope)
  "Return a concise display string for SCOPE plist, or nil when unscoped."
  (when scope
    (let (parts)
      (when-let ((src (or (plist-get scope :source)
                          (plist-get scope :source-key))))
        (push (format "source: %s" src) parts))
      (when-let ((color (plist-get scope :color)))
        (push (format "colour: %s" (orgwise-color-display-label color)) parts))
      (when-let ((tag (plist-get scope :tag)))
        (push (format "tag: %s" tag) parts))
      (when-let ((ids (plist-get scope :ids)))
        (push (format "selected: %d" (length ids)) parts))
      (when parts
        (format "[%s]" (string-join (nreverse parts) ", "))))))

(defun orgwise-review-queue (&optional today scope)
  "Return the ids to review on TODAY, in session order.
Due reviews come first, oldest due date first, then new cards.
The lengths obey `orgwise-review-limit' and
`orgwise-review-new-limit'.  Muted and missing highlights are
omitted.  Optional SCOPE is a plist supporting `:source-key',
`:source', `:color', `:tag', `:ids', and `:limit'."
  (orgwise--ensure)
  (let* ((today (or today (orgwise-today)))
         (limit (max 0 (or (plist-get scope :limit) orgwise-review-limit)))
         (new-limit (max 0 orgwise-review-new-limit))
         (explicit-ids (plist-get scope :ids)))
    (if explicit-ids
        (let ((ids (cl-remove-if-not #'orgwise--available-p explicit-ids)))
          (if (plist-get scope :limit)
              (seq-take ids limit)
            ids))
      (let* ((due (if scope
                      (cl-remove-if-not
                       (lambda (hl) (orgwise-review--matches-scope-p hl scope))
                       (orgwise-due today))
                    (orgwise-due today)))
             (reviews (cl-remove-if (lambda (hl) (null (plist-get hl :last-review))) due))
             (news (sort (cl-remove-if (lambda (hl) (plist-get hl :last-review)) due)
                         (lambda (a b)
                           (string-lessp (or (plist-get a :first-seen) "")
                                         (or (plist-get b :first-seen) "")))))
             (taken-reviews (seq-take reviews limit))
             (room (max 0 (- limit (length taken-reviews))))
             (taken-new (seq-take news (min room new-limit))))
        (mapcar (lambda (hl) (plist-get hl :id))
                (append taken-reviews taken-new))))))

(defvar-local orgwise-review--queue nil
  "Ids still to show in this review session.")

(defvar-local orgwise-review--id nil
  "Id of the highlight currently shown.")

(defvar-local orgwise-review--done 0
  "Number of highlights graded in this session.")

(defvar-local orgwise-review--undo-stack nil
  "Stack of undoable actions taken in this review session.")

(defvar-local orgwise-review--expanded-context nil
  "When non-nil, show live multi-paragraph context for the current highlight.")

(defvar-local orgwise-review--scope nil
  "Active scope plist for this review session, or nil when unscoped.")

(defvar orgwise-review-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd "g") #'orgwise-review-good)
    (define-key map (kbd "SPC") #'orgwise-review-good)
    (define-key map (kbd "h") #'orgwise-review-hard)
    (define-key map (kbd "e") #'orgwise-review-easy)
    (define-key map (kbd "d") #'orgwise-review-discard)
    (define-key map (kbd "m") #'orgwise-review-discard)
    (define-key map (kbd "s") #'orgwise-review-skip)
    (define-key map (kbd "u") #'orgwise-review-undo)
    (define-key map (kbd "x") #'orgwise-review-toggle-context)
    (define-key map (kbd "TAB") #'orgwise-review-toggle-context)
    (define-key map (kbd "o") #'orgwise-review-open)
    (define-key map (kbd "n") #'orgwise-review-edit-note)
    (define-key map (kbd "c") #'orgwise-review-recolor)
    (define-key map (kbd "t") #'orgwise-review-tag)
    (define-key map (kbd "a") #'orgwise-act)
    (define-key map (kbd ".") #'orgwise-act)
    (define-key map (kbd "v") #'orgwise-review-toggle-view)
    (define-key map (kbd "q") #'quit-window)
    (define-key map (kbd "?") #'describe-mode)
    map)
  "Keymap for `orgwise-review-mode'.
The same keys are bound in Evil's normal state when Evil is loaded.")

(declare-function evil-set-initial-state "evil" (mode state))
(declare-function evil-define-key* "evil" (state keymap key def &rest bindings))
(declare-function evil-normal-state "evil" (&optional arg))

(defun orgwise--install-evil-keys (mode keymap &rest bindings)
  "Register Evil normal-state BINDINGS for MODE in KEYMAP.
BINDINGS is an alternating list of KEY and DEF passed to
`evil-define-key*'.  Does nothing when Evil is not loaded, and
also hooks `evil-mode-hook' so bindings are installed if Evil
loads later."
  (let ((install
         (lambda ()
           (when (fboundp 'evil-set-initial-state)
             (evil-set-initial-state mode 'normal))
           (when (and bindings (fboundp 'evil-define-key*))
             (apply #'evil-define-key* 'normal keymap bindings)))))
    (add-hook 'evil-mode-hook install)
    (funcall install)))

(defun orgwise--enter-evil-normal-state ()
  "Switch the current buffer to Evil normal state when Evil is loaded."
  (when (fboundp 'evil-normal-state)
    (evil-normal-state)))

;; Evil may load before or after this library.  `orgwise--install-evil-keys'
;; registers on `evil-mode-hook' for the later case and runs immediately
;; for the earlier one.  The review keymap itself already has the same
;; keys for vanilla Emacs.
(orgwise--install-evil-keys
 'orgwise-review-mode orgwise-review-mode-map
 "g" #'orgwise-review-good
 " " #'orgwise-review-good
 "h" #'orgwise-review-hard
 "e" #'orgwise-review-easy
 "d" #'orgwise-review-discard
 "m" #'orgwise-review-discard
 "s" #'orgwise-review-skip
 "u" #'orgwise-review-undo
 "x" #'orgwise-review-toggle-context
 (kbd "TAB") #'orgwise-review-toggle-context
 "o" #'orgwise-review-open
 "n" #'orgwise-review-edit-note
 "c" #'orgwise-review-recolor
 "t" #'orgwise-review-tag
 "a" #'orgwise-act
 "." #'orgwise-act
 "v" #'orgwise-review-toggle-view
 "q" #'quit-window
 "?" #'describe-mode)

(define-derived-mode orgwise-review-mode special-mode "Orgwise-Review"
  "Review one Orgwise highlight at a time.

Keys:
\\<orgwise-review-mode-map>
\\[orgwise-review-good] keep, \\[orgwise-review-hard] sooner,
\\[orgwise-review-easy] less, \\[orgwise-review-discard] mute,
\\[orgwise-review-skip] skip, \\[orgwise-review-undo] undo,
\\[orgwise-review-toggle-context] toggle live context,
\\[orgwise-review-edit-note] edit note, \\[orgwise-review-recolor] recolour,
\\[orgwise-review-tag] edit review tags, \\[orgwise-act] synthesis actions,
\\[orgwise-review-open] open source, \\[quit-window] quit.

When Evil is loaded the buffer starts in normal state and those
keys are bound there too, so `g' keeps the highlight rather than
running Evil's goto prefix."
  :group 'orgwise
  (setq-local revert-buffer-function #'orgwise-review--refresh)
  (orgwise--enter-evil-normal-state))

;; `define-derived-mode' installs its own sparse keymap if ours was
;; created first; re-parent and rebind in case it replaced the map.
(unless (eq (keymap-parent orgwise-review-mode-map) special-mode-map)
  (set-keymap-parent orgwise-review-mode-map special-mode-map))

(defun orgwise-review--current ()
  "Return the id on screen, or signal when the session is empty."
  (unless (and orgwise-review--id
               (gethash orgwise-review--id orgwise--highlights))
    (user-error "No highlight to review"))
  orgwise-review--id)

(defun orgwise-live-context (hl &optional paragraphs)
  "Read surrounding PARAGRAPHS live from HL's source Org file.
HL may be a highlight plist or highlight id string.  PARAGRAPHS
defaults to 2 paragraphs before and after the highlight's paragraph.
Return nil if the source file is unavailable."
  (orgwise--ensure)
  (let* ((plist (if (stringp hl) (orgwise--public hl) hl))
         (file (plist-get plist :file))
         (pos (or (plist-get plist :position) 1))
         (n (max 1 (or paragraphs 2))))
    (when (and file (file-readable-p file))
      (with-temp-buffer
        (insert-file-contents file)
        (goto-char (min (point-max) (max (point-min) pos)))
        (let ((beg (save-excursion
                     (backward-paragraph (1+ n))
                     (skip-chars-forward " \t\n")
                     (point)))
              (end (save-excursion
                     (forward-paragraph (1+ n))
                     (skip-chars-backward " \t\n")
                     (point))))
          (when (< beg end)
            (orgwise--strip-markup
             (buffer-substring-no-properties beg end))))))))

(defun orgwise-review-toggle-context ()
  "Toggle live multi-paragraph context for the highlight on screen."
  (interactive)
  (orgwise-review--current)
  (setq orgwise-review--expanded-context (not orgwise-review--expanded-context))
  (orgwise-review--show))

(defun orgwise-review--insert (hl)
  "Insert the review view of public plist HL."
  (let* ((color (or (plist-get hl :color) "yellow"))
         (color-label (orgwise-color-display-label color))
         (left (length orgwise-review--queue))
         (keep-iv (orgwise--format-interval
                   (plist-get (orgwise-preview-interval hl 'good) :interval)))
         (sooner-iv (orgwise--format-interval
                     (plist-get (orgwise-preview-interval hl 'hard) :interval)))
         (less-iv (orgwise--format-interval
                   (plist-get (orgwise-preview-interval hl 'easy) :interval)))
         (promoted (plist-get hl :promoted-to))
         (scope-str (orgwise-review--format-scope orgwise-review--scope)))
    (insert (propertize "Orgwise review" 'face 'orgwise-title)
            (if scope-str
                (propertize (concat " " scope-str) 'face 'orgwise-meta)
              "")
            (propertize
             (format "   reviewed %d   %d left in this session   streak %d\n"
                     orgwise-review--done left (orgwise-review-streak))
             'face 'orgwise-meta))
    (insert "\n")
    (insert (propertize (format " %s " color-label)
                        'face (orgwise-color-face color))
            "\n\n")
    (insert (propertize (or (plist-get hl :text) "")
                        'face (orgwise-color-face color))
            "\n\n")
    (when (plist-get hl :note)
      (insert (propertize "Note  " 'face 'orgwise-meta)
              (propertize (plist-get hl :note) 'face 'orgwise-note)
              "\n\n"))
    (let ((ctx (if orgwise-review--expanded-context
                   (or (orgwise-live-context hl) (plist-get hl :context))
                 (plist-get hl :context))))
      (when ctx
        (insert (propertize (if orgwise-review--expanded-context
                                "Context (expanded)\n"
                              "Context\n")
                            'face 'orgwise-meta)
                ctx "\n\n")))
    (insert (propertize "Source  " 'face 'orgwise-meta)
            (or (plist-get hl :source-title) "(no title)") "\n")
    (when (plist-get hl :source-url)
      (insert (propertize "URL     " 'face 'orgwise-meta)
              (plist-get hl :source-url) "\n"))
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
    (insert (propertize "Due     " 'face 'orgwise-meta)
            (or (plist-get hl :due) "")
            (if (and (plist-get hl :interval) (> (plist-get hl :interval) 0))
                (propertize
                 (format "    cadence %s\n"
                         (orgwise--format-interval (plist-get hl :interval)))
                 'face 'orgwise-meta)
              "\n"))
    (insert "\n")
    (insert (propertize
             (format "[g/SPC] Keep (%s)  [h] Sooner (%s)  [e] Less (%s)  [d/m] Mute  [s] Skip  [u] Undo\n"
                     keep-iv sooner-iv less-iv)
             'face 'orgwise-meta)
            (propertize
             "[x/TAB] Context  [v] Digest  [n] Note  [c] Colour  [t] Tags  [./a] Act  [o] Open  [q] Quit  [?] Help\n"
             'face 'orgwise-meta))))

(defun orgwise-review--show ()
  "Render the current queue head, or the end of the session."
  (let ((inhibit-read-only t))
    (erase-buffer)
    (if (null orgwise-review--queue)
        (progn
          (setq orgwise-review--id nil)
          (insert (propertize "Review complete" 'face 'orgwise-title) "\n\n")
          (insert (format "Graded %d.  %s\n"
                          orgwise-review--done
                          (orgwise-agenda-summary)))
          (insert (propertize "\nPress q to close.\n" 'face 'orgwise-meta)))
      (setq orgwise-review--id (car orgwise-review--queue))
      (orgwise-review--insert (orgwise--public orgwise-review--id)))
    (goto-char (point-min))))

(defun orgwise-review--refresh (&rest _ignore)
  "Rebuild the review view from the store."
  (orgwise-review--show))

(defun orgwise-review--advance ()
  "Drop the card on screen and show the next one."
  (setq orgwise-review--queue (cdr orgwise-review--queue)
        orgwise-review--expanded-context nil)
  (orgwise-review--show))

(defun orgwise-review--push-undo (action hid event-ids &optional advanced done-delta)
  "Push an undo entry for ACTION on highlight HID onto the session stack.
EVENT-IDS is a list of journal event ids to reverse.  When ADVANCED is
non-nil, undoing restores HID to the front of the queue.  DONE-DELTA
is the amount to subtract from `orgwise-review--done'."
  (push (list :action action
              :hid hid
              :event-ids event-ids
              :advanced advanced
              :done-delta (or done-delta 0))
        orgwise-review--undo-stack))

(defun orgwise-review-undo ()
  "Undo the most recent action in this review session.
Reverses journaled mutations via `orgwise-undo' and restores skipped
or advanced highlights back onto the screen."
  (interactive)
  (unless orgwise-review--undo-stack
    (user-error "Nothing to undo in this session"))
  (let* ((entry (pop orgwise-review--undo-stack))
         (eids (plist-get entry :event-ids))
         (hid (plist-get entry :hid))
         (delta (or (plist-get entry :done-delta) 0)))
    (dolist (eid (reverse eids))
      (orgwise-undo eid))
    (when (and (plist-get entry :advanced) hid)
      (push hid orgwise-review--queue))
    (setq orgwise-review--done (max 0 (- orgwise-review--done delta)))
    (orgwise-review--show)
    (message "Orgwise: undone %s" (plist-get entry :action))))

(defun orgwise-review--grade (grade)
  "Apply GRADE to the highlight on screen and advance."
  (let ((id (orgwise-review--current)))
    (orgwise-grade id grade)
    (orgwise-review--push-undo 'grade id (list orgwise--last-event-id) t 1)
    (setq orgwise-review--done (1+ orgwise-review--done))
    (orgwise-review--advance)))

(defun orgwise-review-keep ()
  "Keep the current highlight on its normal resurfacing cadence."
  (interactive)
  (orgwise-review--grade 'good))

(defun orgwise-review-sooner ()
  "Resurface the current highlight sooner."
  (interactive)
  (orgwise-review--grade 'hard))

(defun orgwise-review-less ()
  "Resurface the current highlight less frequently."
  (interactive)
  (orgwise-review--grade 'easy))

(defun orgwise-review-again ()
  "Compatibility command to grade the current highlight Again."
  (interactive)
  (orgwise-review--grade 'again))

(defalias 'orgwise-review-good #'orgwise-review-keep)
(defalias 'orgwise-review-hard #'orgwise-review-sooner)
(defalias 'orgwise-review-easy #'orgwise-review-less)

(defun orgwise-review-recolor (&optional color)
  "Recolour the highlight on screen to COLOR in its Org source file."
  (interactive)
  (let* ((id (orgwise-review--current))
         (chosen (or color
                     (orgwise-read-color "Colour or role: "))))
    (orgwise-set-color id chosen)
    (orgwise-review--show)))

(defun orgwise-review-skip ()
  "Leave the current highlight ungraded and show the next one.
Skipped cards are not repeated in this session."
  (interactive)
  (let ((id (orgwise-review--current)))
    (orgwise-review--push-undo 'skip id nil t 0)
    (orgwise-review--advance)))

(defun orgwise-review-open ()
  "Visit the Org source of the highlight on screen."
  (interactive)
  (orgwise-open (orgwise-review--current)))

(declare-function orgwise-edit-note "orgwise-author" (&optional id on-save))

(defun orgwise-review-edit-note ()
  "Edit the note of the highlight on screen using the popup note editor."
  (interactive)
  (let ((id (orgwise-review--current))
        (buf (current-buffer)))
    (orgwise-edit-note
     id
     (lambda ()
       (when (buffer-live-p buf)
         (with-current-buffer buf
           (orgwise-review--show)))))))

(defun orgwise-review-mute ()
  "Mute the highlight on screen and move on.
The Org text stays.  Use `orgwise-unmute' or the browse buffer to
bring it back."
  (interactive)
  (let ((id (orgwise-review--current)))
    (orgwise-mute id)
    (orgwise-review--push-undo 'mute id (list orgwise--last-event-id) t 0)
    (orgwise-review--advance)))

(defalias 'orgwise-review-discard #'orgwise-review-mute)

(defun orgwise-review-tag ()
  "Edit review tags on the highlight on screen."
  (interactive)
  (let* ((id (orgwise-review--current))
         (eids (orgwise-edit-tags id)))
    (when eids
      (orgwise-review--push-undo 'tag id eids nil 0))
    (orgwise-review--show)))

(defun orgwise-review--read-scope ()
  "Prompt the user for a review scope plist."
  (orgwise--ensure)
  (let ((kind (completing-read "Scope review by: "
                               '("source" "color" "tag") nil t)))
    (pcase kind
      ("source"
       (let* ((sources (delete-dups
                        (delq nil
                              (mapcar (lambda (hl) (plist-get hl :source-title))
                                      (orgwise-highlights)))))
              (choice (completing-read "Source: " sources nil nil)))
         (unless (string-empty-p choice)
           (list :source choice))))
      ("color"
       (let ((choice (orgwise-read-color "Colour or role: ")))
         (list :color choice)))
      ("tag"
       (let* ((tags (delete-dups
                     (apply #'append
                            (mapcar (lambda (hl) (plist-get hl :tags))
                                    (orgwise-highlights)))))
              (choice (completing-read "Tag: " tags nil t)))
         (list :tag choice))))))

(defvar orgwise-review-style)
(declare-function orgwise-digest "orgwise-digest" (&optional scope))
(declare-function orgwise-digest--open-session "orgwise-digest" (ids &optional scope))

(defun orgwise-review--open-session (queue &optional scope)
  "Open `*orgwise-review*' for ordered highlight QUEUE and optional SCOPE."
  (let ((buf (get-buffer-create "*orgwise-review*")))
    (with-current-buffer buf
      (orgwise-review-mode)
      (setq orgwise-review--queue (copy-sequence queue)
            orgwise-review--done 0
            orgwise-review--id nil
            orgwise-review--undo-stack nil
            orgwise-review--expanded-context nil
            orgwise-review--scope scope)
      (orgwise-review--show))
    (pop-to-buffer buf)))

(defun orgwise-review-toggle-view ()
  "Switch the remaining review queue to the scrollable Daily Digest view.
Caps the handed-off batch to `orgwise-digest-limit' unless the session
scope explicitly specifies `:limit' or `:ids'."
  (interactive)
  (let* ((scope orgwise-review--scope)
         (explicit (and scope
                        (or (plist-member scope :limit)
                            (plist-member scope :ids))))
         (remaining (copy-sequence orgwise-review--queue)))
    (when (and (not explicit)
               (integerp orgwise-digest-limit)
               (> orgwise-digest-limit 0))
      (setq remaining (seq-take remaining orgwise-digest-limit)))
    (if (null remaining)
        (message "Orgwise: no highlights remaining in this session")
      (require 'orgwise-digest)
      (orgwise-digest--open-session remaining scope))))

;;;###autoload
(defun orgwise-review (&optional scope)
  "Review due highlights, respecting `orgwise-review-style'.
When `orgwise-review-style' is `digest', open `orgwise-digest'
instead of Single-Card Review.  The session length follows
`orgwise-review-limit' and `orgwise-review-new-limit'.  Optional
SCOPE is a plist filtering the session (`:source-key', `:source',
`:color', `:tag', `:ids', `:limit').  With a prefix argument,
prompt for a scope.  Nothing is changed when the queue is empty."
  (interactive (list (when current-prefix-arg (orgwise-review--read-scope))))
  (if (and (boundp 'orgwise-review-style)
           (eq orgwise-review-style 'digest))
      (progn
        (require 'orgwise-digest)
        (orgwise-digest scope))
    (orgwise--maybe-sync-before-open)
    (let ((queue (orgwise-review-queue nil scope)))
      (if (null queue)
          (message "Orgwise: nothing due")
        (orgwise-review--open-session queue scope)))))

;;;###autoload
(defun orgwise-review-scoped ()
  "Prompt for a scope and start a scoped Orgwise review session."
  (interactive)
  (orgwise-review (orgwise-review--read-scope)))

;;;###autoload
(defun orgwise-due-count (&optional date)
  "Return how many highlights are due on or before DATE."
  (length (orgwise-due date)))

;;;###autoload
(defun orgwise-agenda-summary (&optional date)
  "Return a one-line summary of highlights due on or before DATE.
DATE defaults to today.  Overdue means due strictly before DATE."
  (let* ((date (or date (orgwise-today)))
         (due (orgwise-due date))
         (over (cl-count-if
                (lambda (hl) (string-lessp (plist-get hl :due) date))
                due)))
    (format "Orgwise: %d due (%d overdue)" (length due) over)))

;;;###autoload
(defun orgwise-agenda-insert-summary ()
  "Insert `orgwise-agenda-summary' at the top of the agenda buffer.
Add this function to `org-agenda-finalize-hook'."
  (when (derived-mode-p 'org-agenda-mode)
    (save-excursion
      (goto-char (point-min))
      (let ((inhibit-read-only t))
        (insert (orgwise-agenda-summary) "\n")))))

;;;###autoload
(defun orgwise-agenda-insert-block ()
  "Insert a short list of due highlights at the top of the agenda.
Add this function to `org-agenda-finalize-hook'.  At most
`orgwise-agenda-block-limit' lines are inserted."
  (when (derived-mode-p 'org-agenda-mode)
    (let* ((due (seq-take (orgwise-due) (max 0 orgwise-agenda-block-limit)))
           (inhibit-read-only t))
      (save-excursion
        (goto-char (point-min))
        (insert (propertize "Orgwise due\n" 'face 'orgwise-title))
        (if (null due)
            (insert "  nothing due\n")
          (dolist (hl due)
            (insert (format "  %s  %s — %s\n"
                            (or (plist-get hl :due) "")
                            (orgwise-truncate (or (plist-get hl :text) "") 64)
                            (or (plist-get hl :source-title) "")))))
        (insert "\n")))))

(defun orgwise-hotd-rank (id date impressions)
  "Return the sort key of ID on DATE with IMPRESSIONS.
Lower ranks win.  DATE is YYYY-MM-DD.  The key is the first eight
hex digits of sha256 of DATE and ID, times one plus IMPRESSIONS,
so a less-seen highlight tends to win."
  (* (1+ (max 0 (or impressions 0)))
     (string-to-number
      (substring (secure-hash 'sha256 (concat date "\n" id)) 0 8)
      16)))

(defun orgwise-pick-hotd (candidates date &optional impressions)
  "Return the id from CANDIDATES chosen for DATE.
CANDIDATES is a list of id strings.  IMPRESSIONS maps each id to
a count.  The choice minimises `orgwise-hotd-rank'.  Equal
ranks break toward the id that sorts first.  Return nil when
CANDIDATES is empty."
  (when candidates
    (car (seq-reduce
          (lambda (best id)
            (let ((rank (orgwise-hotd-rank
                         id date
                         (cdr (assoc id impressions)))))
              (if (or (null best)
                      (< rank (cdr best))
                      (and (= rank (cdr best))
                           (string-lessp id (car best))))
                  (cons id rank)
                best)))
          candidates
          nil))))

(defun orgwise--available-p (id)
  "Return non-nil when ID is present and not muted or missing."
  (let ((hl (gethash id orgwise--highlights))
        (rv (gethash id orgwise--reviews)))
    (and hl
         (not (plist-get hl :missing))
         (not (and rv (plist-get rv :muted))))))

(defun orgwise--hotd-eligible-p (id)
  "Return non-nil when ID is eligible for Highlight of the Day.
Excludes missing, muted, pruned, and `never'-tuned highlights."
  (and (orgwise--available-p id)
       (not (gethash id orgwise--pruned))
       (not (orgwise-tuning-excluded-p id))))

(defun orgwise--hotd-candidates ()
  "Return ids eligible for the highlight of the day."
  (let (ids)
    (maphash (lambda (id _hl)
               (when (orgwise--hotd-eligible-p id)
                 (push id ids)))
             orgwise--highlights)
    ids))

(defun orgwise--impression-alist ()
  "Return an alist of (ID . hotd-count)."
  (let (out)
    (maphash (lambda (id rv)
               (push (cons id (or (plist-get rv :hotd-count) 0)) out))
             orgwise--reviews)
    out))

(defun orgwise--remember-hotd (date id)
  "Stick ID as the highlight for DATE and count one impression."
  (setq orgwise--hotd (list :date date :id id))
  (let ((rv (copy-sequence
             (or (gethash id orgwise--reviews) (orgwise--new-review date)))))
    (setq rv (plist-put rv :hotd-count (1+ (or (plist-get rv :hotd-count) 0))))
    (setq rv (plist-put rv :last-hotd date))
    (puthash id rv orgwise--reviews)))

;;;###autoload
(defun orgwise-hotd (&optional date)
  "Return the highlight of the day for DATE as a plist, or nil.
DATE defaults to today, YYYY-MM-DD.  The pick is deterministic
from the ids and how often each has been the highlight of the
day, and it sticks for that DATE until the highlight disappears
or is muted.  The impression count increases once, the first time
DATE is chosen."
  (orgwise--ensure)
  (let* ((date (or date (orgwise-today)))
         (sticky (and (equal date (plist-get orgwise--hotd :date))
                      (plist-get orgwise--hotd :id)))
         (id (if (and sticky (orgwise--hotd-eligible-p sticky))
                 sticky
               (orgwise-pick-hotd (orgwise--hotd-candidates)
                                  date
                                  (orgwise--impression-alist)))))
    (when id
      (unless (and sticky (equal id sticky) (orgwise--hotd-eligible-p sticky))
        (orgwise-journal-append 'hotd-pick :date date :hid id))
      (orgwise--public id))))

(defun orgwise--format-hotd (hl)
  "Return a multi-line string for the public highlight HL."
  (concat (or (plist-get hl :text) "")
          "\n\n— "
          (or (plist-get hl :source-title) "Highlight")
          (if (plist-get hl :note)
              (concat "\n\n" (plist-get hl :note))
            "")
          "\n"))

;;;###autoload
(defun orgwise-hotd-string (&optional date)
  "Return the highlight of DATE as a single display line, or nil.
DATE defaults to today.  Other tools and a dashboard widget can
call this without building a buffer."
  (when-let* ((hl (orgwise-hotd date)))
    (format "%s — %s"
            (orgwise-truncate (or (plist-get hl :text) "") 80)
            (or (plist-get hl :source-title) "Highlight"))))

;;;###autoload
(defun orgwise-highlight-of-the-day ()
  "Show the highlight of the day."
  (interactive)
  (let ((hl (orgwise-hotd)))
    (unless hl (user-error "No highlights indexed"))
    (with-help-window "*orgwise-highlight*"
      (princ (orgwise--format-hotd hl)))))

;;;###autoload
(defun orgwise-doom-dashboard-widget ()
  "Insert the highlight of the day.
Add this function to Doom's `+doom-dashboard-functions'."
  (when-let* ((text (orgwise-hotd-string)))
    (insert (propertize "Orgwise  " 'face 'orgwise-title) text "\n")))

(provide 'orgwise-review)

;; Local Variables:
;; package-lint-main-file: "orgwise.el"
;; End:

;;; orgwise-review.el ends here
