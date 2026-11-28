;;; checkdoc.el --- Fail the build when checkdoc reports anything -*- lexical-binding: t; -*-

(require 'checkdoc)

(setq checkdoc-autofix-flag 'never)
(setq checkdoc-verb-check-experimental-flag nil)
(setq sentence-end-double-space nil)
(setq checkdoc-diagnostic-buffer "*Orgwise Checkdoc*")

(defvar orgwise-checkdoc-fail nil)

(dolist (file command-line-args-left)
  (with-current-buffer (find-file-noselect file)
    (with-current-buffer (get-buffer-create checkdoc-diagnostic-buffer)
      (let ((inhibit-read-only t))
        (erase-buffer)))
    (checkdoc-current-buffer t)
    (with-current-buffer checkdoc-diagnostic-buffer
      (let ((text (buffer-string)))
        (unless (or (string-match-p "\\`[ \t\n]*\\'" text)
                    (not (string-match-p "\\.el:[0-9]+:" text)))
          (princ (format "checkdoc %s:\n%s\n" file text))
          (setq orgwise-checkdoc-fail t))))))

(setq command-line-args-left nil)
(when orgwise-checkdoc-fail
  (kill-emacs 1))
