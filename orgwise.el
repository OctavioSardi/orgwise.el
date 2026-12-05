;;; orgwise.el --- Review Org highlights with spaced repetition -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Octavio Sardi

;; Author: Octavio Sardi
;; Maintainer: Octavio Sardi
;; URL: https://github.com/OctavioSardi/orgwise.el
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (org "9.6"))
;; Keywords: outlines, wp
;; SPDX-License-Identifier: MIT

;; This file is not part of GNU Emacs.

;;; Commentary:

;; Orgwise is a Readwise-like highlights service that lives in Emacs.
;; It indexes inline highlights written by Org Web Clipper and
;; org-reader, of the form:
;;
;;   [[hl:green][extensible, customizable]][fn:: core idea]
;;
;; and reviews them with a documented SM-2 scheduler.  Articles, links
;; and general captures stay in `org-capture' and the browser clipper;
;; this package only deals with highlights.
;;
;; Quick start:
;;
;;   (require 'orgwise)
;;   M-x orgwise-index
;;   M-x orgwise-review
;;
;; The store lives in `orgwise-directory' (by default
;; org-directory/.orgwise, otherwise user-emacs-directory/orgwise/).
;; Review state is not written into your Org files unless
;; `orgwise-inject-ids' is non-nil.
;;
;; See README.md and DESIGN.md for the format contract, importers and
;; the public API (`orgwise-highlights', `orgwise-random',
;; `orgwise-due', `orgwise-hotd').

;;; Code:

(defgroup orgwise nil
  "Index and review Org hl: highlights."
  :group 'outlines
  :prefix "orgwise-"
  :link '(url-link "https://github.com/OctavioSardi/orgwise.el"))

(defconst orgwise-version "0.1.0"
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

(require 'orgwise-parse)
(require 'orgwise-index)
(require 'orgwise-author)
(require 'orgwise-review)
(require 'orgwise-browse)
(require 'orgwise-missing)
(require 'orgwise-import)

(provide 'orgwise)
;;; orgwise.el ends here
