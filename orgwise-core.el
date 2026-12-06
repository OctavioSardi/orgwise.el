;;; orgwise-core.el --- Core configuration, options and faces for Orgwise -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Octavio Sardi

;; Author: Octavio Sardi
;; URL: https://github.com/OctavioSardi/orgwise.el
;; SPDX-License-Identifier: MIT

;; This file is part of Orgwise.  See orgwise.el for the license.

;;; Commentary:

;; Shared customization group, version constant, user options and
;; faces for Orgwise.  Every Orgwise submodule requires this file
;; transitively so autoloaded commands work without loading the
;; umbrella `orgwise' feature first.

;;; Code:

(defgroup orgwise nil
  "Index and review Org hl: highlights."
  :group 'outlines
  :prefix "orgwise-"
  :link '(url-link "https://github.com/OctavioSardi/orgwise.el"))

(defconst orgwise-version "0.2.1"
  "Installed version of Orgwise.")

(defcustom orgwise-directory nil
  "Directory of the Orgwise store, or nil for the default.
The default is `org-directory'/.orgwise when that directory's
parent exists, and `user-emacs-directory'/orgwise/ otherwise.
The store holds the index and review state.  It is not an Org
file and is never scanned for highlights."
  :type '(choice (const :tag "Automatic" nil) directory)
  :group 'orgwise)

(defcustom orgwise-directories nil
  "Directories scanned recursively for Org highlights.
nil means `org-directory' when that names an existing directory,
and no directories otherwise.  Add extra files with
`orgwise-files'."
  :type '(choice (const :tag "org-directory" nil) (repeat directory))
  :group 'orgwise)

(defcustom orgwise-files nil
  "Extra Org files to index, in addition to `orgwise-directories'."
  :type '(repeat file)
  :group 'orgwise)

(defcustom orgwise-exclude-regexps
  '("/\\.git/" "/\\.orgwise/" "/\\.attach/")
  "Regexps matched against absolute paths.  Matches are not indexed.
Dotfiles, Emacs lock files and backup files are always skipped."
  :type '(repeat regexp)
  :group 'orgwise)

(defcustom orgwise-inject-ids nil
  "When non-nil, write stable highlight ids into Org property drawers.
Each heading that contains highlights gets an :ORGWISE_HIDS:
property, one id per highlight in buffer order.  Existing
properties are honoured on later indexes even if this option is
later turned off.  Leave this nil to keep Org files untouched.
See DESIGN.md for the reorder caveat."
  :type 'boolean
  :group 'orgwise)

(defcustom orgwise-rematch-threshold 0.82
  "Minimum similarity (0 to 1) used to recognise an edited highlight.
A one-character edit also matches when both strings have at least
8 characters.  See `orgwise-similar-enough-p'."
  :type 'float
  :group 'orgwise)

(defcustom orgwise-context-chars 280
  "Maximum characters of surrounding text stored with a highlight."
  :type 'integer
  :group 'orgwise)

(defcustom orgwise-skip-archived t
  "When non-nil, do not index highlights inside archived subtrees."
  :type 'boolean
  :group 'orgwise)

(defcustom orgwise-sync-before-open t
  "When non-nil, run a fast freshness sweep before opening Orgwise views.
Views such as `orgwise-review' and `orgwise-browse' check watched
files by modification time and size, re-parsing only files that
changed externally."
  :type 'boolean
  :group 'orgwise)

(defcustom orgwise-auto-index t
  "When non-nil, enable `orgwise-auto-index-mode' when Orgwise loads.
Set this to nil before loading Orgwise to opt out of automatic
save-time indexing.  `orgwise-auto-index-mode' can still be
toggled interactively at any time."
  :type 'boolean
  :group 'orgwise)

(defcustom orgwise-color-aliases
  '(("pink" . "purple")
    ("magenta" . "purple")
    ("cyan" . "aqua")
    ("teal" . "aqua")
    ("gray" . "aqua")
    ("grey" . "aqua")
    ("idea" . "green")
    ("question" . "purple")
    ("reference" . "blue")
    ("todo" . "orange"))
  "Alist mapping labels and legacy names to a canonical colour.
Colours are yellow, orange, green, aqua, blue, purple and red.
Labels from `org-clipper-color-labels' are also consulted when
Org Web Clipper is loaded.  Mirror your clipper labels here when
it is not."
  :type '(alist :key-type string :value-type string)
  :group 'orgwise)

(defcustom orgwise-color-roles
  '(("yellow" . (:label "Passage" :multiplier 1.0))
    ("orange" . (:label "Action" :multiplier 1.0))
    ("green"  . (:label "Idea" :multiplier 1.0))
    ("aqua"   . (:label "Context" :multiplier 1.0))
    ("blue"   . (:label "Reference" :multiplier 1.0))
    ("purple" . (:label "Question" :multiplier 1.0))
    ("red"    . (:label "Legacy" :multiplier 1.0)))
  "Alist mapping canonical highlight colours to semantic Colour Roles.
Each entry maps a canonical colour string to either a plist
`(:label STRING :multiplier NUMBER)' or a plain label STRING,
whose default multiplier is 1.0."
  :type '(alist :key-type string
                :value-type (choice (plist :key-type symbol :value-type sexp)
                                    string))
  :group 'orgwise)

(defcustom orgwise-tuning-multipliers
  '((more   . 0.5)
    (normal . 1.0)
    (less   . 2.0)
    (never  . nil))
  "Alist mapping Frequency Tuning levels to interval multipliers.
A nil multiplier (such as `never') excludes matching highlights
from review queues."
  :type '(alist :key-type symbol
                :value-type (choice (const :tag "Exclude" nil) number))
  :group 'orgwise)

(defcustom orgwise-tuning-clamp '(0.25 . 4.0)
  "Cons cell `(MIN . MAX)' clamping combined Frequency Tuning multipliers."
  :type '(cons number number)
  :group 'orgwise)

(defcustom orgwise-max-interval 365
  "Maximum resurfacing interval in days, or nil for uncapped."
  :type '(choice (const :tag "Uncapped" nil) integer)
  :group 'orgwise)

(defcustom orgwise-review-limit 20
  "Maximum number of cards offered by one `orgwise-review' session."
  :type 'integer
  :group 'orgwise)

(defcustom orgwise-review-new-limit 20
  "Maximum number of never-reviewed cards in one review session.
The session also stops at `orgwise-review-limit'."
  :type 'integer
  :group 'orgwise)

(defcustom orgwise-digest-limit 7
  "Maximum number of highlights shown in one `orgwise-digest' session."
  :type 'integer
  :group 'orgwise)

(defcustom orgwise-review-style 'card
  "Preferred view opened by `orgwise-review'.
When `card', open the Single-Card Review buffer (`*orgwise-review*').
When `digest', open the scrollable Daily Digest (`*orgwise-digest*')."
  :type '(choice (const :tag "Single-Card Review" card)
                 (const :tag "Daily Digest" digest))
  :group 'orgwise)

(defcustom orgwise-sm2-hard-factor 1.2
  "Interval multiplier for a `hard' grade after the second review."
  :type 'float
  :group 'orgwise)

(defcustom orgwise-sm2-easy-bonus 1.3
  "Extra interval multiplier applied after an `easy' grade."
  :type 'float
  :group 'orgwise)

(defcustom orgwise-import-directory nil
  "Directory where importers write Org files, or nil for the default.
The default is org-directory/orgwise-imports, which a recursive
scan of `org-directory' will pick up."
  :type '(choice (const :tag "org-directory/orgwise-imports" nil) directory)
  :group 'orgwise)

(defcustom orgwise-import-style 'flow
  "How importers lay out highlights in a new file.
`flow' writes `hl:' links one after another under the book
heading.  `heading' writes one subheading per highlight and keeps
page, location, chapter and added-on metadata.  Re-import appends
in the style the file already uses."
  :type '(choice (const flow) (const heading))
  :group 'orgwise)

(defcustom orgwise-kindle-color "yellow"
  "Colour used for highlights imported from Kindle."
  :type 'string
  :group 'orgwise)

(defcustom orgwise-kindle-note-color "blue"
  "Colour used for Kindle notes that are not attached to a highlight."
  :type 'string
  :group 'orgwise)

(defcustom orgwise-save-notes t
  "When non-nil, save a buffer that already visits the note's file.
`orgwise-set-note' uses this.  A file that is not being visited is
written directly."
  :type 'boolean
  :group 'orgwise)

(defcustom orgwise-agenda-block-limit 8
  "Maximum number of due highlights inserted by `orgwise-agenda-insert-block'."
  :type 'integer
  :group 'orgwise)

(defcustom orgwise-actions
  '(("p" "Promote to new note" orgwise-promote "Synthesize")
    ("a" "Promote (append to note)" orgwise-promote-append "Synthesize")
    ("t" "Capture / Create TODO" orgwise-capture-todo "Synthesize")
    ("c" "Copy quote + citation" orgwise-copy-citation "Synthesize")
    ("r" "Recolour highlight" orgwise-action-recolor "Edit")
    ("n" "Edit note" orgwise-action-edit-note "Edit")
    ("o" "Open source" orgwise-action-open "Navigate"))
  "Registry of Synthesis Actions shown in `orgwise-act'.
Each entry is a list of the form (KEY DESCRIPTION FUNCTION [GROUP]).
KEY is a transient key string, DESCRIPTION is the menu label,
FUNCTION is called with one argument (the highlight plist at point),
and optional GROUP names the column or section in the Transient menu."
  :type '(repeat (list (string :tag "Key")
                       (string :tag "Description")
                       (function :tag "Handler")
                       (choice (const :tag "Default group" nil)
                               (string :tag "Group"))))
  :group 'orgwise)

(defcustom orgwise-promote-backend 'auto
  "Backend used by `orgwise-promote' and `orgwise-promote-append'.
`auto' prefers `org-roam' when available, then `denote', and falls
back to `plain' Org files under `orgwise-promote-directory'."
  :type '(choice (const :tag "Auto-detect" auto)
                 (const :tag "Org-roam" org-roam)
                 (const :tag "Denote" denote)
                 (const :tag "Plain Org" plain))
  :group 'orgwise)

(defcustom orgwise-promote-directory nil
  "Directory where plain-Org promoted notes are created.
When nil, defaults to \"notes\" under `org-directory' when it exists,
otherwise under `orgwise-store-directory'."
  :type '(choice (const :tag "Default" nil) directory)
  :group 'orgwise)

(defcustom orgwise-promote-ensure-source-id t
  "When non-nil, ensure the source heading has an `:ID:' before promoting.
This produces rename-proof `id:' backlinks in promoted notes.
When nil, source headings are left untouched and `file:' or URL
backlinks are emitted instead."
  :type 'boolean
  :group 'orgwise)

(defcustom orgwise-promote-format-function nil
  "Optional function to format the body of a promoted note.
Called with (HL BACKLINK) and expected to return an Org string.
When nil, Orgwise uses its built-in quote, note, and backlink format."
  :type '(choice (const :tag "Built-in format" nil) function)
  :group 'orgwise)

(defcustom orgwise-todo-file nil
  "Fallback Org file used by `orgwise-capture-todo' without `org-capture'.
When nil, defaults to \"todo.org\" under `org-directory' when it exists,
otherwise under `orgwise-store-directory'."
  :type '(choice (const :tag "Default" nil) file)
  :group 'orgwise)

(defcustom orgwise-capture-template nil
  "Optional `org-capture' template key used by `orgwise-capture-todo'.
When non-nil and `org-capture' is available, `orgwise-capture-todo'
invokes `org-capture' with this template key."
  :type '(choice (const :tag "Plain Org fallback" nil) string)
  :group 'orgwise)

(defcustom orgwise-browse-preview t
  "When non-nil, open a live preview pane alongside `orgwise-browse'."
  :type 'boolean
  :group 'orgwise)

(defface orgwise-hl-yellow
  '((((class color) (min-colors 88) (background dark))
     :background "#d79921" :foreground "#282828")
    (((class color) (min-colors 88) (background light))
     :background "#fff3b0" :foreground "#3c3836")
    (t :inherit highlight))
  "Face for yellow highlights."
  :group 'orgwise)

(defface orgwise-hl-orange
  '((((class color) (min-colors 88) (background dark))
     :background "#d65d0e" :foreground "#282828")
    (((class color) (min-colors 88) (background light))
     :background "#ffe0c2" :foreground "#3c3836")
    (t :inherit highlight))
  "Face for orange highlights."
  :group 'orgwise)

(defface orgwise-hl-green
  '((((class color) (min-colors 88) (background dark))
     :background "#98971a" :foreground "#282828")
    (((class color) (min-colors 88) (background light))
     :background "#e6f0c2" :foreground "#3c3836")
    (t :inherit highlight))
  "Face for green highlights."
  :group 'orgwise)

(defface orgwise-hl-aqua
  '((((class color) (min-colors 88) (background dark))
     :background "#689d6a" :foreground "#282828")
    (((class color) (min-colors 88) (background light))
     :background "#d4ebe3" :foreground "#3c3836")
    (t :inherit highlight))
  "Face for aqua highlights."
  :group 'orgwise)

(defface orgwise-hl-blue
  '((((class color) (min-colors 88) (background dark))
     :background "#458588" :foreground "#fbf1c7")
    (((class color) (min-colors 88) (background light))
     :background "#d6e4f0" :foreground "#3c3836")
    (t :inherit highlight))
  "Face for blue highlights."
  :group 'orgwise)

(defface orgwise-hl-purple
  '((((class color) (min-colors 88) (background dark))
     :background "#b16286" :foreground "#fbf1c7")
    (((class color) (min-colors 88) (background light))
     :background "#f0d6ea" :foreground "#3c3836")
    (t :inherit highlight))
  "Face for purple highlights."
  :group 'orgwise)

(defface orgwise-hl-red
  '((((class color) (min-colors 88) (background dark))
     :background "#cc241d" :foreground "#fbf1c7")
    (((class color) (min-colors 88) (background light))
     :background "#f6d0cc" :foreground "#3c3836")
    (t :inherit highlight))
  "Face for legacy red highlights."
  :group 'orgwise)

(defface orgwise-title
  '((t :inherit bold))
  "Face for titles in Orgwise buffers."
  :group 'orgwise)

(defface orgwise-meta
  '((t :inherit shadow))
  "Face for secondary metadata in Orgwise buffers."
  :group 'orgwise)

(defface orgwise-note
  '((t :inherit italic))
  "Face for highlight notes."
  :group 'orgwise)

(defvar-local orgwise-refresh-view-function nil
  "Buffer-local function called to refresh an Orgwise view buffer.
Called with one optional argument ID, the highlight identifier to keep
focused when applicable.")

;;; Optional Evil integration

(defvar evil-snipe-disabled-modes)
(defvar evil-snipe-local-mode)
(defvar evil-snipe-override-local-mode)
(declare-function evil-set-initial-state "evil" (mode state))
(declare-function evil-define-key* "evil" (state keymap key def &rest bindings))
(declare-function evil-normal-state "evil" (&optional arg))
(declare-function evil-insert-state "evil" (&optional arg))
(declare-function evil-snipe-local-mode "evil-snipe" (&optional arg))
(declare-function evil-snipe-override-local-mode "evil-snipe" (&optional arg))

(defvar orgwise--evil-snipe-excluded-modes nil
  "Major modes to exclude from `evil-snipe-disabled-modes'.")

(defun orgwise--apply-evil-snipe-exclusions (&optional _file)
  "Register `orgwise--evil-snipe-excluded-modes' in `evil-snipe-disabled-modes'.
Once `evil-snipe-disabled-modes' is bound, removes itself from
`after-load-functions'."
  (when (boundp 'evil-snipe-disabled-modes)
    (dolist (mode orgwise--evil-snipe-excluded-modes)
      (add-to-list 'evil-snipe-disabled-modes mode))
    (remove-hook 'after-load-functions #'orgwise--apply-evil-snipe-exclusions)))

(defun orgwise--disable-evil-snipe (mode)
  "Exclude MODE from `evil-snipe-disabled-modes' now and after `evil-snipe' loads."
  (unless (memq mode orgwise--evil-snipe-excluded-modes)
    (push mode orgwise--evil-snipe-excluded-modes))
  (if (boundp 'evil-snipe-disabled-modes)
      (orgwise--apply-evil-snipe-exclusions)
    ;; Use self-removing `after-load-functions' rather than
    ;; `with-eval-after-load' to satisfy MELPA `package-lint'.
    (add-hook 'after-load-functions #'orgwise--apply-evil-snipe-exclusions))
  (add-hook 'evil-snipe-mode-hook #'orgwise--apply-evil-snipe-exclusions)
  (add-hook 'evil-snipe-override-mode-hook #'orgwise--apply-evil-snipe-exclusions))

(defun orgwise--install-evil-state-keys (mode initial-state keymap &rest bindings)
  "Register Evil INITIAL-STATE and normal-state BINDINGS for MODE in KEYMAP.
BINDINGS is an alternating list of KEY and DEF passed to
`evil-define-key*'.  Does nothing when Evil is not loaded, and
also hooks `evil-mode-hook' so bindings are installed if Evil
loads later."
  (let ((install
         (lambda ()
           (when (fboundp 'evil-set-initial-state)
             (evil-set-initial-state mode initial-state))
           (when (and bindings (fboundp 'evil-define-key*))
             (apply #'evil-define-key* 'normal keymap bindings)))))
    (add-hook 'evil-mode-hook install)
    (funcall install)))

(defun orgwise--install-evil-keys (mode keymap &rest bindings)
  "Register Evil normal-state BINDINGS and `evil-snipe' exclusion for MODE.
KEYMAP and BINDINGS are passed to `orgwise--install-evil-state-keys'
with `normal' as the initial state."
  (orgwise--disable-evil-snipe mode)
  (apply #'orgwise--install-evil-state-keys mode 'normal keymap bindings))

(defun orgwise--enter-evil-normal-state ()
  "Switch the current buffer to Evil normal state and suppress `evil-snipe'.
Turns off `evil-snipe-local-mode' and `evil-snipe-override-local-mode'
when active so Orgwise keybindings are never shadowed."
  (when (fboundp 'evil-normal-state)
    (evil-normal-state))
  (when (and (boundp 'evil-snipe-local-mode)
             evil-snipe-local-mode
             (fboundp 'evil-snipe-local-mode))
    (evil-snipe-local-mode -1))
  (when (and (boundp 'evil-snipe-override-local-mode)
             evil-snipe-override-local-mode
             (fboundp 'evil-snipe-override-local-mode))
    (evil-snipe-override-local-mode -1)))

(defun orgwise--enter-evil-insert-state ()
  "Switch the current buffer to Evil insert state when Evil is loaded."
  (when (fboundp 'evil-insert-state)
    (evil-insert-state)))

(provide 'orgwise-core)

;; Local Variables:
;; package-lint-main-file: "orgwise.el"
;; End:

;;; orgwise-core.el ends here
