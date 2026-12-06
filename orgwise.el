;;; orgwise.el --- Review Org highlights with spaced repetition -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Octavio Sardi

;; Author: Octavio Sardi
;; Maintainer: Octavio Sardi
;; URL: https://github.com/OctavioSardi/orgwise.el
;; Version: 0.2.1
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

(require 'orgwise-core)
(require 'orgwise-parse)
(require 'orgwise-index)
(require 'orgwise-author)
(require 'orgwise-review)
(require 'orgwise-digest)
(require 'orgwise-browse)
(require 'orgwise-missing)
(require 'orgwise-actions)
(require 'orgwise-sources)
(require 'orgwise-import)

(provide 'orgwise)
;;; orgwise.el ends here
