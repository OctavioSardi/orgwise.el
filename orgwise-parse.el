;;; orgwise-parse.el --- Parse inline Org hl: highlights -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Octavio Sardi

;; Author: Octavio Sardi
;; URL: https://github.com/OctavioSardi/orgwise.el
;; SPDX-License-Identifier: MIT

;; This file is part of Orgwise.  See orgwise.el for the license.

;;; Commentary:

;; Parse the highlight contract shared with Org Web Clipper and
;; org-reader: an inline link `[[hl:COLOR][text]]' optionally followed
;; immediately by an inline footnote `[fn:: note]'.
;;
;; Source metadata is read from the enclosing entry and file:
;; inherited URL and ROAM_REFS properties, the SOURCE property,
;; `#+source', `#+title', `#+filetags' and heading tags.  See DESIGN.md.

;;; Code:

(require 'cl-lib)
(require 'org)
(require 'subr-x)
(require 'orgwise-core)

(defconst orgwise-colors
  '("yellow" "orange" "green" "aqua" "blue" "purple" "red")
  "Canonical highlight colours, including the legacy colour red.")

(defconst orgwise-default-color "yellow"
  "Colour used when a highlight does not name one.")

(defconst orgwise-link-re
  "\\[\\[hl:\\([^]\n]*\\)\\]\\[\\(\\(?:.\\|\n\\)*?\\)\\]\\]"
  "Regexp matching an inline highlight link.
Group 1 is the colour or label.  Group 2 is the highlighted text.
The same shape as `org-reader--link-re'.")

(defconst orgwise-note-re
  "\\[fn::[ \t]*\\(\\(?:[^][]\\|\\[[^][]*\\]\\)*?\\)[ \t]*\\]"
  "Regexp matching a highlight note immediately after an hl: link.
Group 1 is the note text.  Matches org-reader's note regexp.
Horizontal whitespace before the footnote is accepted as well.")

(defun orgwise--color-role-match (name)
  "Return the canonical colour whose Colour Role label matches NAME, or nil."
  (when (and name (boundp 'orgwise-color-roles) orgwise-color-roles)
    (car (cl-find-if
          (lambda (cell)
            (let* ((val (cdr cell))
                   (label (if (stringp val) val (plist-get val :label))))
              (and (stringp label)
                   (string= name (downcase (string-trim label))))))
          orgwise-color-roles))))

(defun orgwise-resolve-color (name)
  "Return the canonical colour for NAME.
NAME may be a colour, an alias from `orgwise-color-aliases', a
label from `orgwise-color-roles', or a label from
`org-clipper-color-labels' when that variable is bound.  Unknown
non-empty names are returned downcased, so a custom label is not
destroyed.  Nil and empty names become `orgwise-default-color'."
  (let* ((n (and (stringp name) (downcase (string-trim name))))
         (clipper (orgwise--clipper-label n))
         (role-color (orgwise--color-role-match n)))
    (cond
     ((or (null n) (string-empty-p n)) orgwise-default-color)
     ((member n orgwise-colors) n)
     (clipper clipper)
     ((and (boundp 'orgwise-color-aliases)
           (cdr (assoc n orgwise-color-aliases))))
     (role-color role-color)
     (t n))))

(defun orgwise--clipper-label (name)
  "Return the colour whose clipper label is NAME, or nil.
Labels come from `org-clipper-color-labels' when Org Web Clipper
is loaded.  The symbol is resolved by name so this file does not
depend on that package."
  (let* ((sym (intern "org-clipper-color-labels"))
         (labels (and name (boundp sym) (symbol-value sym))))
    (when labels
      (car (cl-find-if
            (lambda (cell)
              (and (consp cell)
                   (stringp (cdr cell))
                   (string= name (downcase (cdr cell)))))
            labels)))))

(defun orgwise-color-face (color)
  "Return the face used to display COLOR."
  (let ((name (intern (format "orgwise-hl-%s" (or color orgwise-default-color)))))
    (if (facep name) name 'orgwise-hl-yellow)))

(defun orgwise-color-role (color)
  "Return the normalized Colour Role plist for COLOR.
The returned plist has keys :color, :label and :multiplier."
  (let* ((canon (orgwise-resolve-color color))
         (entry (and (boundp 'orgwise-color-roles)
                     (cdr (assoc canon orgwise-color-roles))))
         (label (cond
                 ((and (stringp entry) (not (string-empty-p entry))) entry)
                 ((and (listp entry) (stringp (plist-get entry :label))
                       (not (string-empty-p (plist-get entry :label))))
                  (plist-get entry :label))
                 (t (capitalize canon))))
         (mult (if (and (listp entry) (numberp (plist-get entry :multiplier)))
                   (float (plist-get entry :multiplier))
                 1.0)))
    (list :color canon :label label :multiplier mult)))

(defun orgwise-color-role-label (color)
  "Return the semantic Colour Role label for COLOR."
  (plist-get (orgwise-color-role color) :label))

(defun orgwise-color-role-multiplier (color)
  "Return the default Frequency Tuning multiplier for COLOR."
  (plist-get (orgwise-color-role color) :multiplier))

(defun orgwise-color-display-label (color)
  "Return a display string combining canonical COLOR and its Colour Role."
  (let* ((role (orgwise-color-role color))
         (canon (plist-get role :color))
         (label (plist-get role :label)))
    (if (or (null label)
            (string-empty-p label)
            (string= (downcase label) canon))
        canon
      (format "%s (%s)" canon label))))

(defun orgwise--color-candidates ()
  "Return completion candidates of canonical colours and Colour Roles."
  (let (candidates)
    (dolist (col orgwise-colors)
      (push (orgwise-color-display-label col) candidates)
      (push col candidates)
      (let ((label (orgwise-color-role-label col)))
        (when (and (stringp label) (not (string-empty-p label)))
          (push label candidates))))
    (when (boundp 'orgwise-color-roles)
      (dolist (cell (symbol-value 'orgwise-color-roles))
        (when (consp cell)
          (let ((label (orgwise-color-role-label (car cell))))
            (when (and (stringp label) (not (string-empty-p label)))
              (push label candidates))))))
    (when (boundp 'orgwise-color-aliases)
      (dolist (cell (symbol-value 'orgwise-color-aliases))
        (when (and (consp cell) (stringp (car cell)))
          (push (car cell) candidates))))
    (delete-dups (nreverse candidates))))

(defun orgwise-read-color (&optional prompt default)
  "Prompt for a highlight colour or Colour Role with PROMPT and DEFAULT.
Accepts canonical colour names, Colour Role labels, display strings
such as \"yellow (Passage)\", and colour aliases, returning the
canonical colour string via `orgwise-resolve-color'."
  (let* ((def (or default orgwise-default-color))
         (choice (completing-read
                  (or prompt (format "Highlight colour (%s): "
                                     (orgwise-color-display-label def)))
                  (orgwise--color-candidates)
                  nil nil nil nil def))
         (cleaned (if (string-match "\\`\\([^(\n]+?\\)\\s-*([^)]*)\\'" choice)
                      (match-string 1 choice)
                    choice)))
    (orgwise-resolve-color cleaned)))

(defun orgwise-normalize-text (text)
  "Return TEXT folded for identity and fuzzy comparison.
Downcase, drop Org emphasis characters, and collapse whitespace."
  (let ((s (or text "")))
    (setq s (replace-regexp-in-string "[*_/=~+]" "" s))
    (setq s (replace-regexp-in-string "[ \t\n\r]+" " " s))
    (downcase (string-trim s))))

(defun orgwise-truncate (text n)
  "Return TEXT as one line of at most N characters."
  (let ((s (replace-regexp-in-string "[ \t\n\r]+" " " (or text ""))))
    (setq s (string-trim s))
    (if (<= (length s) n) s
      (concat (substring s 0 (max 0 (- n 3))) "..."))))

(defun orgwise--markdown-blockquote (text)
  "Return TEXT formatted as a Markdown blockquote with `> ' on every line."
  (mapconcat (lambda (line) (concat "> " line))
             (split-string (or text "") "\n")
             "\n"))

(defun orgwise-format-highlight (color text &optional note)
  "Return an Org hl: link for COLOR, TEXT and optional NOTE.
TEXT that would break the link (`]]' or a trailing `]') is adjusted.
Return nil when TEXT is empty."
  (let* ((body (orgwise--link-text text))
         (col (orgwise-resolve-color (or color orgwise-default-color)))
         (n (orgwise--note-text note)))
    (when body
      (concat "[[hl:" col "][" body "]]"
              (if n (concat "[fn:: " n "]") "")))))

(defun orgwise--link-text (text)
  "Return TEXT safe to place in an hl: link description."
  (let ((s (replace-regexp-in-string "[ \t\n\r]+" " " (string-trim (or text "")))))
    (setq s (replace-regexp-in-string "\\]\\]" "]" s))
    (setq s (replace-regexp-in-string "\\]+\\'" "" s))
    (setq s (string-trim s))
    (unless (string-empty-p s) s)))

(defun orgwise--note-text (note)
  "Return NOTE safe to place in an inline `[fn::]' footnote."
  (when (and (stringp note) (not (string-empty-p (string-trim note))))
    (let ((s (replace-regexp-in-string "[ \t\n\r]+" " " (string-trim note))))
      (setq s (replace-regexp-in-string "[][]" "" s))
      (setq s (string-trim s))
      (unless (string-empty-p s) s))))

(defun orgwise-validate-note (note)
  "Validate NOTE for an inline `[fn:: ...]' footnote and return trimmed text.
Return nil when NOTE is nil or whitespace-only.  Preserves single
line breaks and balanced single-level `[...]' pairs.  Signals a
`user-error' if NOTE contains blank lines, nested `[[' or `]]'
sequences, nested brackets, or unbalanced `[' or `]' brackets."
  (when (stringp note)
    (let ((trimmed (string-trim note)))
      (unless (string-empty-p trimmed)
        (when (string-match-p "\n[ \t]*\n" trimmed)
          (user-error "Note cannot contain blank lines"))
        (when (string-match-p "\\[\\[\\|\\]\\]" trimmed)
          (user-error "Note cannot contain nested `[[' or `]]' brackets"))
        (let ((depth 0))
          (dotimes (i (length trimmed))
            (let ((ch (aref trimmed i)))
              (cond
               ((eq ch ?\[)
                (setq depth (1+ depth))
                (when (> depth 1)
                  (user-error "Note cannot contain nested brackets")))
               ((eq ch ?\])
                (setq depth (1- depth))
                (when (< depth 0)
                  (user-error "Note contains unbalanced brackets"))))))
          (unless (= depth 0)
            (user-error "Note contains unbalanced brackets")))
        trimmed))))

(defun orgwise--prepare-org-buffer ()
  "Turn on Org in the current buffer without user mode hooks.
Indexing must not run `org-mode-hook': a user hook may assume a
real visit (org-roam, custom ids, file-local prompts)."
  (let ((org-mode-hook nil)
        (outline-mode-hook nil)
        (text-mode-hook nil)
        (after-change-major-mode-hook nil)
        (change-major-mode-after-body-hook nil)
        (org-inhibit-startup t)
        (org-startup-folded nil)
        (org-element-use-cache nil)
        (org-agenda-files nil)
        (org-confirm-babel-evaluate nil))
    (delay-mode-hooks (org-mode))))

(defun orgwise--file-meta ()
  "Return a plist of file-level title, source, author and tags."
  (let* ((kw (org-collect-keywords '("TITLE" "SOURCE" "AUTHOR")))
         (pick (lambda (key)
                 (car (cdr (assoc key kw))))))
    (list :title (funcall pick "TITLE")
          :source (funcall pick "SOURCE")
          :author (funcall pick "AUTHOR")
          :file-tags (mapcar #'substring-no-properties
                             (copy-sequence (or org-file-tags '()))))))

(defun orgwise--urlish (value)
  "Return VALUE if it is a URL or a `scheme:' source key, else nil.
A source key is `kindle:...' or `koreader:...'.  Plain words are
not treated as URLs."
  (let ((v (and (stringp value) (string-trim value))))
    (when (and v (not (string-empty-p v))
               (string-match-p "\\`[a-z][-a-z0-9+.]*:" v))
      v)))

(defun orgwise-clean-heading (heading)
  "Return HEADING without links."
  (let ((s (substring-no-properties (or heading ""))))
    (setq s (replace-regexp-in-string
             "\\[\\[\\([^][]+\\)\\]\\[\\([^][]+\\)\\]\\]" "\\2" s))
    (setq s (replace-regexp-in-string "\\[\\[\\([^][]+\\)\\]\\]" "\\1" s))
    (string-trim s)))

(defun orgwise--current-heading ()
  "Return the cleaned heading at point, or nil before the first heading."
  (unless (org-before-first-heading-p)
    (save-excursion
      (org-back-to-heading t)
      (orgwise-clean-heading (org-get-heading t t t t)))))

(defun orgwise--heading-defining (property)
  "Return the cleaned heading that locally defines PROPERTY, or nil.
Walk from the current heading toward the top.  File-level
properties are not headings and yield nil."
  (unless (org-before-first-heading-p)
    (save-excursion
      (org-back-to-heading t)
      (let (found done)
        (while (not done)
          (if (org-entry-get nil property)
              (setq found (orgwise--current-heading)
                    done t)
            (unless (org-up-heading-safe)
              (setq done t))))
        found))))

(defun orgwise--heading-link ()
  "Return the first http link on the current heading line, or nil."
  (unless (org-before-first-heading-p)
    (save-excursion
      (org-back-to-heading t)
      (let ((end (line-end-position)))
        (when (re-search-forward
               "\\[\\[\\(https?://[^][]+\\)\\]\\(?:\\[\\([^][]+\\)\\]\\)?\\]"
               end t)
          (match-string-no-properties 1))))))

(defun orgwise--outline ()
  "Return the outline path at point, including the current heading."
  (unless (org-before-first-heading-p)
    (mapcar #'orgwise-clean-heading (org-get-outline-path t))))

(defun orgwise--heading-tags ()
  "Return inherited heading tags at point, excluding file tags."
  (if (org-before-first-heading-p)
      nil
    (let ((org-file-tags nil))
      (mapcar #'substring-no-properties (org-get-tags)))))

(defun orgwise--heading-pos ()
  "Return the start of the heading containing point, or `point-min'."
  (if (org-before-first-heading-p)
      (point-min)
    (save-excursion (org-back-to-heading t) (point))))

(defun orgwise--hids-at (pos)
  "Return the ORGWISE_HIDS property at POS as a list of ids, or nil.
POS is a heading start, or `point-min' for the preamble.  The
property is not inherited: a heading only claims its own ids."
  (save-excursion
    (goto-char pos)
    (let ((raw (if (org-before-first-heading-p)
                   (org-entry-get (point-min) "ORGWISE_HIDS")
                 (org-entry-get nil "ORGWISE_HIDS"))))
      (when (and (stringp raw) (not (string-empty-p (string-trim raw))))
        (split-string (string-trim raw))))))

(defun orgwise--source-at-point (file-meta)
  "Return (:title :url :id :author :site) for the entry at point.
FILE-META is the plist from `orgwise--file-meta'."
  (let* ((url (orgwise--urlish (org-entry-get nil "URL" t)))
         (roam (orgwise--urlish (org-entry-get nil "ROAM_REFS" t)))
         (src-prop (org-entry-get nil "SOURCE" t))
         (src-kw (plist-get file-meta :source))
         (source-url (or url
                         roam
                         (orgwise--urlish src-kw)
                         (orgwise--urlish src-prop)
                         (orgwise--urlish (orgwise--heading-link))))
         (raw-id (org-entry-get nil "ID" t))
         (source-id (and (stringp raw-id)
                         (not (string-empty-p (string-trim raw-id)))
                         (string-trim raw-id)))
         (author (or (org-entry-get nil "AUTHOR" t)
                     (plist-get file-meta :author)))
         (site (org-entry-get nil "SITE" t))
         (title (or (orgwise--heading-defining "URL")
                    (and roam (orgwise--heading-defining "ROAM_REFS"))
                    (plist-get file-meta :title)
                    (orgwise--current-heading))))
    (list :title title :url source-url :id source-id :author author :site site)))

(defun orgwise--strip-markup (text)
  "Return TEXT with inline highlight links and notes stripped.
Reduces `[[hl:COLOR][text]]' to `text' and removes `[fn:: ...]' inline
notes while preserving paragraph breaks."
  (let ((s (replace-regexp-in-string orgwise-link-re "\\2" (or text "") t)))
    (setq s (replace-regexp-in-string (concat "[ \t]*" orgwise-note-re) "" s t))
    (string-trim s)))

(defun orgwise--plain-snippet (text)
  "Return TEXT with hl: links reduced to their description."
  (let ((s (orgwise--strip-markup text)))
    (setq s (replace-regexp-in-string "[ \t]*\n[ \t]*" " " s))
    (setq s (replace-regexp-in-string "[ \t]+" " " s))
    (string-trim s)))

(defun orgwise--context-at (beg end)
  "Return a short plain-text context around the region BEG END."
  (save-excursion
    (let ((start (save-excursion
                   (goto-char beg)
                   (beginning-of-line)
                   (forward-line -1)
                   (point)))
          (finish (save-excursion
                    (goto-char end)
                    (end-of-line)
                    (unless (eobp) (forward-line 1))
                    (end-of-line)
                    (point)))
          (limit (if (and (boundp 'orgwise-context-chars)
                          (integerp orgwise-context-chars))
                     orgwise-context-chars
                   280)))
      (orgwise-truncate
       (orgwise--plain-snippet
        (buffer-substring-no-properties start finish))
       limit))))

(defun orgwise--in-skippable-block-p ()
  "Return non-nil when point is inside a block that cannot hold highlights."
  (save-match-data
    (or (org-in-src-block-p)
        (and (fboundp 'org-in-block-p)
             (org-in-block-p '("src" "example" "export" "comment"))))))

(defun orgwise--link-at-match ()
  "Build a highlight plist from the last `orgwise-link-re' match.
Return nil when the description crosses a blank line."
  (let* ((beg (match-beginning 0))
         (end (match-end 0))
         (raw (match-string-no-properties 1))
         (text (match-string-no-properties 2))
         note nbeg nend)
    (unless (string-match-p "\n[ \t]*\n" text)
      (save-excursion
        (goto-char end)
        (when (looking-at (concat "[ \t]*" orgwise-note-re))
          (setq note (string-trim (match-string-no-properties 1))
                nbeg (match-beginning 0)
                nend (match-end 0))
          (when (string-empty-p note) (setq note nil))))
      (list :beg beg
            :end end
            :note-beg nbeg
            :note-end (or nend end)
            :color-raw (and raw (string-trim raw))
            :color (orgwise-resolve-color raw)
            :text text
            :note note
            :preferred-id nil
            :id nil))))

(defun orgwise--assign-preferred-ids (highlights)
  "Set :preferred-id on HIGHLIGHTS from ORGWISE_HIDS when it lines up.
The property is used only when it contains one unique id per
highlight in that heading, in buffer order."
  (dolist (group (orgwise--group-by-heading highlights))
    (let* ((hls (cdr group))
           (ids (orgwise--hids-at (car group))))
      (when (and ids
                 (= (length ids) (length hls))
                 (= (length ids) (length (delete-dups (copy-sequence ids)))))
        (let ((rest ids))
          (dolist (hl hls)
            (plist-put hl :preferred-id (car rest))
            (setq rest (cdr rest)))))))
  highlights)

(defun orgwise--group-by-heading (highlights)
  "Group HIGHLIGHTS by :heading-pos, preserving order.
Return a list of (POS . HLIST)."
  (let (groups)
    (dolist (hl highlights)
      (let* ((pos (plist-get hl :heading-pos))
             (cell (assoc pos groups)))
        (if cell
            (setcdr cell (append (cdr cell) (list hl)))
          (push (list pos hl) groups))))
    (nreverse (mapcar (lambda (cell) (cons (car cell) (cdr cell))) groups))))

(defun orgwise-parse-buffer ()
  "Parse hl: highlights in the current Org buffer.
Return a list of plists in buffer order.  Source blocks are
skipped.  Archived subtrees are skipped when
`orgwise-skip-archived' is non-nil.  Each plist includes :text,
:color, :note, :beg, :end, :source-title, :source-url, :author,
:heading, :heading-tags, :file-tags, :context and :line."
  (save-excursion
    (save-match-data
      (goto-char (point-min))
      (let ((meta (orgwise--file-meta))
            (skip-archived (and (boundp 'orgwise-skip-archived)
                                orgwise-skip-archived))
            found)
        (while (re-search-forward orgwise-link-re nil t)
          (let ((hl (orgwise--link-at-match)))
            (cond
             ((null hl)
              (goto-char (1+ (match-beginning 0))))
             ((or (orgwise--in-skippable-block-p)
                  (and skip-archived
                       (ignore-errors (org-in-archived-heading-p))))
              nil)
             (t
              (save-excursion
                (goto-char (plist-get hl :beg))
                (let ((source (orgwise--source-at-point meta)))
                  (setq hl (nconc
                            hl
                            (list :heading-pos (orgwise--heading-pos)
                                  :heading (orgwise--outline)
                                  :heading-tags (orgwise--heading-tags)
                                  :file-tags (plist-get meta :file-tags)
                                  :source-title (plist-get source :title)
                                  :source-url (plist-get source :url)
                                  :source-id (plist-get source :id)
                                  :author (plist-get source :author)
                                  :site (plist-get source :site)
                                  :line (line-number-at-pos (plist-get hl :beg))
                                  :context (orgwise--context-at
                                            (plist-get hl :beg)
                                            (plist-get hl :end)))))))
              (push hl found)))))
        (orgwise--assign-preferred-ids (nreverse found))))))

(defun orgwise-parse-string (string)
  "Parse STRING as an Org buffer and return its highlight plists."
  (with-temp-buffer
    (insert (or string ""))
    (orgwise--prepare-org-buffer)
    (orgwise-parse-buffer)))

(defun orgwise--levenshtein (a b)
  "Return the Levenshtein distance between strings A and B."
  (let ((la (length a))
        (lb (length b)))
    (cond ((zerop la) lb)
          ((zerop lb) la)
          (t
           (when (> la lb)
             (setq la (prog1 lb (setq lb la))
                   a (prog1 b (setq b a))))
           (let ((prev (vconcat (number-sequence 0 lb)))
                 (curr (make-vector (1+ lb) 0)))
             (dotimes (i la)
               (aset curr 0 (1+ i))
               (dotimes (j lb)
                 (let ((cost (if (eq (aref a i) (aref b j)) 0 1)))
                   (aset curr (1+ j)
                         (min (1+ (aref curr j))
                              (1+ (aref prev (1+ j)))
                              (+ cost (aref prev j))))))
               (setq prev curr
                     curr (make-vector (1+ lb) 0)))
             (aref prev lb))))))

(defun orgwise-similarity (a b)
  "Return a similarity ratio from 0.0 to 1.0 for A and B.
Comparison uses `orgwise-normalize-text'."
  (let* ((na (orgwise-normalize-text a))
         (nb (orgwise-normalize-text b))
         (den (max (length na) (length nb))))
    (if (zerop den)
        1.0
      (- 1.0 (/ (float (orgwise--levenshtein na nb)) den)))))

(defun orgwise-similar-enough-p (a b &optional threshold)
  "Return non-nil when A and B are the same highlight within THRESHOLD.
THRESHOLD defaults to `orgwise-rematch-threshold'.  Identical
normalised text matches.  A one-character edit matches when both
strings have at least 8 characters."
  (let* ((na (orgwise-normalize-text a))
         (nb (orgwise-normalize-text b))
         (dist (orgwise--levenshtein na nb))
         (den (max (length na) (length nb) 1))
         (limit (or threshold
                    (and (boundp 'orgwise-rematch-threshold)
                         orgwise-rematch-threshold)
                    0.82)))
    (or (equal na nb)
        (and (>= (min (length na) (length nb)) 8) (<= dist 1))
        (>= (- 1.0 (/ (float dist) den)) limit))))

(provide 'orgwise-parse)

;; Local Variables:
;; package-lint-main-file: "orgwise.el"
;; End:

;;; orgwise-parse.el ends here
