;;; orgwise-import.el --- Import Kindle and KOReader highlights -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Octavio Sardi

;; Author: Octavio Sardi
;; URL: https://github.com/OctavioSardi/orgwise.el
;; SPDX-License-Identifier: MIT

;; This file is part of Orgwise.  See orgwise.el for the license.

;;; Commentary:

;; Importers write the same `[[hl:COLOR][text]]' links org-reader and
;; Org Web Clipper use, one Org file per book, under
;; `orgwise-import-directory'.  Re-importing deduplicates on the
;; normalised highlight text and fills a note that was empty.
;;
;; Kindle: My Clippings.txt.  Metadata lines are recognised in
;; English, Spanish, German, French, Portuguese and Italian.
;; Bookmarks are skipped.  A note at the same location as a highlight
;; becomes that highlight's `[fn:: ...]'.  A note with no highlight
;; becomes its own highlight.
;;
;; KOReader: `metadata*.lua' sidecars (a Lua subset, not a full Lua
;; interpreter), JSON exports, and Markdown exports whose highlights
;; are blockquotes.  See DESIGN.md for the edge cases.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'orgwise-index)

(defvar orgwise-import-directory)
(defvar orgwise-import-style)
(defvar orgwise-kindle-color)
(defvar orgwise-kindle-note-color)
(defvar orgwise-directories)
(defvar orgwise-files)

(defun orgwise-import-target ()
  "Return the absolute directory importers write into."
  (expand-file-name
   (or orgwise-import-directory
       (if (and (boundp 'org-directory)
                (stringp org-directory)
                (not (string-empty-p org-directory)))
           (expand-file-name "orgwise-imports" org-directory)
         (expand-file-name "~/org/orgwise-imports")))))

(defun orgwise-import--normalize (string)
  "Return STRING without a BOM and with Unix newlines."
  (let ((s (or string "")))
    (when (string-prefix-p "\uFEFF" s)
      (setq s (substring s 1)))
    (setq s (replace-regexp-in-string "\r\n" "\n" s t t))
    (setq s (replace-regexp-in-string "\r" "\n" s t t))
    s))

(defun orgwise-import--slug (text)
  "Return a filesystem slug for TEXT, at most 60 characters."
  (let ((s (downcase (or text ""))))
    (setq s (replace-regexp-in-string "[^[:alnum:]]+" "-" s))
    (setq s (replace-regexp-in-string "\\`-+" "" s))
    (setq s (replace-regexp-in-string "-+\\'" "" s))
    (when (string-empty-p s) (setq s "import"))
    (substring s 0 (min 60 (length s)))))

(defun orgwise-import--oneline (text)
  "Return TEXT as a single trimmed line, or nil when it is empty."
  (when (and (stringp text) (not (string-empty-p (string-trim text))))
    (string-trim (replace-regexp-in-string "[ \t\n\r]+" " " text))))

(defun orgwise-import--filename (title author)
  "Return the Org file for TITLE and AUTHOR inside the import directory."
  (let* ((base (orgwise-import--slug title))
         (who (and author (orgwise-import--slug author)))
         (name (if (and who (not (string-empty-p who)) (not (string= who "import")))
                   (format "%s--%s.org" base who)
                 (format "%s.org" base))))
    (expand-file-name name (orgwise-import-target))))

(defun orgwise-import--header (book)
  "Return the Org header for BOOK, a plist with :title :author :source :tag."
  (let ((title (or (orgwise-import--oneline (plist-get book :title)) "Imported highlights"))
        (author (orgwise-import--oneline (plist-get book :author)))
        (source (or (orgwise-import--oneline (plist-get book :source)) "import"))
        (tag (or (plist-get book :tag) ":reader:")))
    (concat (format "#+title: %s\n" title)
            (format "#+filetags: %s\n" tag)
            (if author (format "#+author: %s\n" author) "")
            (format "#+source: %s\n\n" source)
            (format "* %s\n" (replace-regexp-in-string "[*]" "" title))
            ":PROPERTIES:\n"
            (if author (format ":AUTHOR: %s\n" author) "")
            (format ":SOURCE: %s\n" source)
            ":END:\n\n")))

(defun orgwise-import--prop (name value)
  "Return an Org property line for NAME and VALUE, or an empty string."
  (let ((text (orgwise-import--oneline value)))
    (if text (format ":%s: %s\n" name text) "")))

(defun orgwise-import--heading-block (item)
  "Return a subheading Org block for import ITEM."
  (let* ((text (or (plist-get item :text) ""))
         (heading (orgwise-truncate
                   (replace-regexp-in-string "[*]+" "" text)
                   72))
         (meta (concat
                (orgwise-import--prop "PAGE" (plist-get item :page))
                (orgwise-import--prop "LOCATION" (plist-get item :location))
                (orgwise-import--prop "CHAPTER" (plist-get item :chapter))
                (orgwise-import--prop "ADDED" (plist-get item :added)))))
    (concat "** " heading "\n"
            (if (string-empty-p meta)
                ""
              (concat ":PROPERTIES:\n" meta ":END:\n"))
            (orgwise-format-highlight (plist-get item :color)
                                      text
                                      (plist-get item :note))
            "\n\n")))

(defun orgwise-import--flow-block (item)
  "Return a flowing hl: link for import ITEM."
  (concat (orgwise-format-highlight (plist-get item :color)
                                    (plist-get item :text)
                                    (plist-get item :note))
          "\n\n"))

(defun orgwise-import--style (existed)
  "Return `heading' or `flow' for the current buffer.
EXISTED non-nil means the file was already on disk.  A file that
already has a second-level heading stays in heading style."
  (if (string-match-p "^\\*\\*+[ \t]" (buffer-string))
      'heading
    (if existed 'flow orgwise-import-style)))

(defun orgwise-import-write-book (book)
  "Write BOOK into the import directory and return a count plist.
BOOK is a plist :title :author :source :tag :items.  Each item is
a plist :text :note :color and optional :page :location :chapter
:added.  Existing highlights with the same normalised text are not
duplicated.  A new note is written when the existing one is empty."
  (let* ((file (orgwise-import--filename (plist-get book :title)
                                         (plist-get book :author)))
         (existed (and (file-exists-p file) (> (file-attribute-size
                                                (file-attributes file))
                                               0)))
         (added 0)
         (notes 0))
    (make-directory (file-name-directory file) t)
    (with-temp-buffer
      (when existed
        (insert-file-contents file))
      (orgwise--prepare-org-buffer)
      (let ((style (orgwise-import--style existed))
            (seen (make-hash-table :test #'equal))
            fills
            fresh)
        (unless existed
          (insert (orgwise-import--header book)))
        (dolist (hl (orgwise-parse-buffer))
          (puthash (orgwise-normalize-text (plist-get hl :text)) hl seen))
        (dolist (item (plist-get book :items))
          (let* ((text (orgwise--link-text (plist-get item :text)))
                 (norm (and text (orgwise-normalize-text text)))
                 (hit (and norm (gethash norm seen)))
                 (clean-note (orgwise--note-text (plist-get item :note))))
            (cond
             ((or (null text) (null norm)) nil)
             ((and (listp hit) (plist-get hit :beg)
                   clean-note
                   (not (plist-get hit :note)))
              (push (cons hit clean-note) fills)
              (plist-put hit :note clean-note))
             ((null hit)
              (setq item (plist-put item :text text))
              (push item fresh)
              (puthash norm t seen)))))
        (dolist (fill (sort fills
                            (lambda (a b)
                              (> (or (plist-get (car a) :beg) 0)
                                 (or (plist-get (car b) :beg) 0)))))
          (orgwise--replace-note (car fill) (cdr fill))
          (setq notes (1+ notes)))
        (goto-char (point-max))
        (unless (bolp) (insert "\n"))
        (dolist (item (nreverse fresh))
          (insert (if (eq style 'heading)
                      (orgwise-import--heading-block item)
                    (orgwise-import--flow-block item)))
          (setq added (1+ added)))
        (unless (and (= added 0) (= notes 0))
          (let ((coding-system-for-write 'utf-8-unix))
            (write-region (point-min) (point-max) file nil 'silent)))))
    (list :file file :added added :notes notes)))

(defun orgwise-import--group-books (items source-prefix tag)
  "Group ITEMS into books keyed by title and author.
SOURCE-PREFIX is prepended to the title to form :source, for
example \"kindle:\".  TAG is the #+filetags value."
  (let ((table (make-hash-table :test #'equal))
        order)
    (dolist (item items)
      (let* ((title (or (orgwise-import--oneline (plist-get item :title))
                        "Imported highlights"))
             (author (orgwise-import--oneline (plist-get item :author)))
             (key (cons title (or author "")))
             (book (gethash key table)))
        (unless book
          (setq book (list :title title
                           :author author
                           :source (concat source-prefix title)
                           :tag tag
                           :items nil))
          (puthash key book table)
          (push book order))
        (when (orgwise--link-text (plist-get item :text))
          (plist-put book :items (append (plist-get book :items) (list item))))))
    (nreverse order)))

(defun orgwise-import--write-books (books)
  "Write BOOKS and return a summary plist :added :notes :files :books."
  (let ((added 0)
        (notes 0)
        files)
    (dolist (book books)
      (when (plist-get book :items)
        (let ((result (orgwise-import-write-book book)))
          (setq added (+ added (plist-get result :added))
                notes (+ notes (plist-get result :notes)))
          (push (plist-get result :file) files))))
    (list :added added
          :notes notes
          :files (nreverse files)
          :books (length books))))

(defun orgwise-import--scanned-p (directory)
  "Return non-nil when DIRECTORY will be visited by `orgwise-index'."
  (let ((dir (file-name-as-directory (expand-file-name directory))))
    (or (cl-some (lambda (root)
                   (or (file-equal-p dir root)
                       (file-in-directory-p dir root)))
                 (orgwise--scan-directories))
        (cl-some (lambda (file)
                   (file-in-directory-p file dir))
                 (mapcar #'expand-file-name (or orgwise-files '()))))))

(defun orgwise-import--finish (summary)
  "Reindex when the import directory is scanned, and return SUMMARY."
  (if (orgwise-import--scanned-p (orgwise-import-target))
      (orgwise-index)
    (message "Orgwise: %s is outside the scan; add it to `orgwise-directories'"
             (orgwise-import-target)))
  summary)

;;;; Kindle

(defun orgwise-kindle--kind (meta)
  "Return the clipping kind of Kindle metadata line META.
The result is `bookmark', `note', `highlight' or `other'."
  (let ((text (downcase meta)))
    (cond
     ((string-match-p "bookmark\\|marcador\\|lesezeichen\\|signet\\|segnalibro" text)
      'bookmark)
     ((string-match-p "\\bnotes?\\b\\|\\bnota\\b\\|\\bnotiz\\b\\|anota" text)
      'note)
     ((string-match-p "highlight\\|subray\\|surlign\\|markierung\\|destaque\\|evidenzia\\|sublinh\\|sottoline" text)
      'highlight)
     (t 'other))))

(defun orgwise-kindle--page (meta)
  "Return the page number in META, or nil."
  (let ((text (downcase meta)))
    (when (string-match "\\(?:\\bpage\\b\\|página\\|pagina\\|seite\\|\\bpag\\.\\)[ \t]*\\([0-9]+\\)" text)
      (match-string 1 text))))

(defun orgwise-kindle--location (meta)
  "Return the start location in META, or nil."
  (let ((text (downcase meta)))
    (when (string-match "\\(?:location\\|\\bloc\\.?\\|posición\\|posicion\\|position\\|posição\\|posizione\\|emplacement\\)[ \t]*\\([0-9]+\\)" text)
      (match-string 1 text))))

(defun orgwise-kindle--added (meta)
  "Return the raw added-on clause of META, or nil."
  (let ((text (downcase meta)))
    (when (string-match "\\(?:added on\\|añadido el\\|hinzugefügt am\\|ajouté le\\|adicionado em\\|aggiunto il\\)[ \t]*\\(.+\\)\\'" text)
      (string-trim (substring meta (match-beginning 1))))))

(defun orgwise-kindle--title-line (line)
  "Split a Kindle title LINE into (TITLE . AUTHOR)."
  (save-match-data
    (if (string-match "\\`\\(.*[^ ]\\) (\\([^)]+\\))[ \t]*\\'" line)
        (cons (string-trim (match-string 1 line))
              (string-trim (match-string 2 line)))
      (cons (string-trim line) nil))))

(defun orgwise-kindle--chunks (string)
  "Split STRING into clipping chunks separated by lines of equals."
  (let ((lines (split-string (orgwise-import--normalize string) "\n"))
        chunks
        current)
    (dolist (line lines)
      (if (string-match-p "\\`=\\{10,\\}[ \t]*\\'" line)
          (progn
            (when current (push (nreverse current) chunks))
            (setq current nil))
        (push line current)))
    (when current (push (nreverse current) chunks))
    (nreverse chunks)))

(defun orgwise-kindle-parse (string)
  "Parse Kindle My Clippings text STRING into entry plists.
Each entry has :title :author :kind :page :location :added :text.
:kind is `highlight', `note', `bookmark' or `other'.  Bookmark
entries are kept so callers can count them; `orgwise-kindle-items'
drops them."
  (let (entries)
    (dolist (chunk (orgwise-kindle--chunks string))
      (let* ((lines (cl-remove-if (lambda (line) (string-match-p "\\`[ \t]*\\'" line))
                                  ;; keep internal blanks out of the title,
                                  ;; but the body may be rebuilt from the raw chunk
                                  chunk))
             (title-line (car lines)))
        (when (and title-line (not (string-empty-p (string-trim title-line))))
          (let* ((pair (orgwise-kindle--title-line title-line))
                 (meta (and (cadr lines)
                            (string-prefix-p "-" (string-trim-left (cadr lines)))
                            (string-trim (cadr lines))))
                 (body-lines (if meta (cddr lines) (cdr lines)))
                 (body (string-trim (string-join body-lines "\n"))))
            (push (list :title (car pair)
                        :author (cdr pair)
                        :kind (if meta (orgwise-kindle--kind meta) 'other)
                        :page (and meta (orgwise-kindle--page meta))
                        :location (and meta (orgwise-kindle--location meta))
                        :added (and meta (orgwise-kindle--added meta))
                        :text body)
                  entries)))))
    (nreverse entries)))

(defun orgwise-kindle--item (entry color)
  "Return an import item for ENTRY using COLOR."
  (list :text (string-trim (or (plist-get entry :text) ""))
        :note nil
        :color color
        :page (plist-get entry :page)
        :location (plist-get entry :location)
        :added (plist-get entry :added)
        :chapter nil
        :title (plist-get entry :title)
        :author (plist-get entry :author)))

(defun orgwise-kindle--loc-key (entry)
  "Return a location key for ENTRY, or nil when it has no location.
Page is not part of the key.  A note whose page disagrees with the
highlight's page is rejected by the caller."
  (when (plist-get entry :location)
    (list (plist-get entry :title)
          (or (plist-get entry :author) "")
          (plist-get entry :location))))

(defun orgwise-kindle-items (string)
  "Return import items and a skip count for Kindle text STRING.
The result is (:items LIST :skipped N).  Bookmarks and empty
bodies are skipped.  A note with the same title and location as a
highlight fills that highlight's note, unless both name a page and
the pages differ.  Other notes become highlights in
`orgwise-kindle-note-color'.  Duplicate highlight text in one book
is dropped."
  (let* ((entries (orgwise-kindle-parse string))
         (highlights '())
         (notes '())
         (skipped 0)
         (by-text (make-hash-table :test #'equal))
         (by-loc (make-hash-table :test #'equal)))
    (dolist (entry entries)
      (pcase (plist-get entry :kind)
        ('bookmark (setq skipped (1+ skipped)))
        ('note (if (string-empty-p (string-trim (or (plist-get entry :text) "")))
                   (setq skipped (1+ skipped))
                 (push entry notes)))
        (_ (if (string-empty-p (string-trim (or (plist-get entry :text) "")))
               (setq skipped (1+ skipped))
             (push entry highlights)))))
    (setq highlights (nreverse highlights)
          notes (nreverse notes))
    (let (items)
      (dolist (entry highlights)
        (let ((key (cons (plist-get entry :title)
                         (orgwise-normalize-text (plist-get entry :text)))))
          (if (gethash key by-text)
              (setq skipped (1+ skipped))
            (let ((item (orgwise-kindle--item entry orgwise-kindle-color)))
              (puthash key item by-text)
              (let ((loc (orgwise-kindle--loc-key entry)))
                (when (and loc (not (gethash loc by-loc)))
                  (puthash loc item by-loc)))
              (push item items)))))
      (dolist (entry notes)
        (let* ((loc (orgwise-kindle--loc-key entry))
               (hit (and loc (gethash loc by-loc))))
          (when (and hit
                     (plist-get entry :page)
                     (plist-get hit :page)
                     (not (equal (plist-get entry :page) (plist-get hit :page))))
            (setq hit nil))
          (if hit
              (unless (plist-get hit :note)
                (plist-put hit :note (string-trim (plist-get entry :text))))
            (let ((key (cons (plist-get entry :title)
                             (orgwise-normalize-text (plist-get entry :text)))))
              (if (gethash key by-text)
                  (setq skipped (1+ skipped))
                (let ((item (orgwise-kindle--item entry orgwise-kindle-note-color)))
                  (puthash key item by-text)
                  (push item items)))))))
      (list :items (nreverse items) :skipped skipped))))

;;;###autoload
(defun orgwise-import-kindle (file)
  "Import Kindle clippings from FILE into `orgwise-import-directory'.
FILE is a My Clippings.txt export.  Return a plist with :added,
:notes, :files, :books and :skipped.  Re-importing the same file
does not duplicate highlights."
  (interactive (list (read-file-name "My Clippings.txt: " nil nil t)))
  (unless (file-readable-p file)
    (user-error "Cannot read %s" file))
  (let* ((parsed (orgwise-kindle-items
                  (with-temp-buffer
                    (let ((coding-system-for-read 'utf-8))
                      (insert-file-contents file))
                    (buffer-string))))
         (books (orgwise-import--group-books
                 (plist-get parsed :items) "kindle:" ":reader:kindle:"))
         (summary (orgwise-import--write-books books)))
    (setq summary (plist-put summary :skipped (plist-get parsed :skipped)))
    (when (called-interactively-p 'interactive)
      (message "Orgwise: Kindle import added %d, updated %d notes, skipped %d"
               (plist-get summary :added)
               (plist-get summary :notes)
               (plist-get summary :skipped)))
    (orgwise-import--finish summary)))

;;;; KOReader Lua subset

(defun orgwise-lua-read (string)
  "Parse the KOReader Lua subset in STRING.
Tables become plists (:array LIST :map ALIST).  Map keys are
strings or integers.  true is t, false is :json-false, nil is nil.
The leading `return' keyword is accepted.  This is not a full Lua
interpreter: no functions, no concatenation, no variables."
  (with-temp-buffer
    (insert (orgwise-import--normalize string))
    (goto-char (point-min))
    (orgwise-lua--skip)
    (when (looking-at "return\\_>")
      (goto-char (match-end 0))
      (orgwise-lua--skip))
    (orgwise-lua--value)))

(defun orgwise-lua--skip ()
  "Skip whitespace and comments at point."
  (while (cond
          ((looking-at "[ \t\n\r]+")
           (goto-char (match-end 0))
           t)
          ((looking-at "--\\[\\(=*\\)\\[")
           (let ((eqs (match-string 1)))
             (goto-char (match-end 0))
             (unless (search-forward (concat "]" eqs "]") nil t)
               (error "Unclosed Lua long comment")))
           t)
          ((looking-at "--")
           (forward-line 1)
           t)
          (t nil))))

(defun orgwise-lua--value ()
  "Read one Lua value at point."
  (orgwise-lua--skip)
  (cond
   ((looking-at "true\\_>") (goto-char (match-end 0)) t)
   ((looking-at "false\\_>") (goto-char (match-end 0)) :json-false)
   ((looking-at "nil\\_>") (goto-char (match-end 0)) nil)
   ((looking-at "-?[0-9]+\\(?:\\.[0-9]+\\)?\\(?:[eE][+-]?[0-9]+\\)?")
    (let ((n (string-to-number (match-string 0))))
      (goto-char (match-end 0))
      n))
   ((eq (char-after) ?\") (orgwise-lua--string ?\"))
   ((eq (char-after) ?\') (orgwise-lua--string ?\'))
   ((looking-at "\\[\\(=*\\)\\[") (orgwise-lua--long-string))
   ((eq (char-after) ?\{) (orgwise-lua--table))
   (t (error "Lua syntax error at position %d" (point)))))

(defun orgwise-lua--string (delimiter)
  "Read a Lua string that opens and closes with DELIMITER."
  (forward-char 1)
  (let (chunks)
    (while (not (eq (char-after) delimiter))
      (when (eobp) (error "Unclosed Lua string"))
      (if (eq (char-after) ?\\)
          (progn
            (forward-char 1)
            (when (eobp) (error "Unclosed Lua string"))
            (push (char-to-string
                   (pcase (char-after)
                     (?n ?\n) (?t ?\t) (?r ?\r)
                     (?\\ ?\\) (?\" ?\") (?\' ?\')
                     (?a ?\a) (?b ?\b) (?f ?\f) (?v ?\v)
                     (c c)))
                  chunks)
            (forward-char 1))
        (push (char-to-string (char-after)) chunks)
        (forward-char 1)))
    (forward-char 1)
    (mapconcat #'identity (nreverse chunks) "")))

(defun orgwise-lua--long-string ()
  "Read a Lua long string [=[ ... ]=] at point."
  (unless (looking-at "\\[\\(=*\\)\\[")
    (error "Expected a Lua long string"))
  (let ((eqs (match-string 1))
        (start (match-end 0)))
    (goto-char start)
    (unless (search-forward (concat "]" eqs "]") nil t)
      (error "Unclosed Lua long string"))
    (buffer-substring-no-properties start (match-beginning 0))))

(defun orgwise-lua--table ()
  "Read a Lua table at point."
  (forward-char 1)
  (let (array map)
    (catch 'done
      (while t
        (orgwise-lua--skip)
        (cond
         ((eq (char-after) ?\})
          (forward-char 1)
          (throw 'done nil))
         ((eobp) (error "Unclosed Lua table"))
         (t
          (let (key value explicit)
            (cond
             ((looking-at "\\[\\(=*\\)\\[")
              (setq value (orgwise-lua--value)))
             ((eq (char-after) ?\[)
              (forward-char 1)
              (setq key (orgwise-lua--value)
                    explicit t)
              (orgwise-lua--skip)
              (unless (eq (char-after) ?\]) (error "Expected ] in Lua table"))
              (forward-char 1)
              (orgwise-lua--skip)
              (unless (eq (char-after) ?=) (error "Expected = in Lua table"))
              (forward-char 1)
              (setq value (orgwise-lua--value)))
             ((looking-at "\\([A-Za-z_][A-Za-z0-9_]*\\)[ \t\n\r]*=")
              (setq key (match-string 1)
                    explicit t)
              (goto-char (match-end 0))
              (setq value (orgwise-lua--value)))
             (t
              (setq value (orgwise-lua--value))))
            (if explicit
                (push (cons (orgwise-lua--key key) value) map)
              (push value array)))
          (orgwise-lua--skip)
          (when (memq (char-after) '(?, ?\;))
            (forward-char 1))))))
    (list :array (nreverse array) :map (nreverse map))))

(defun orgwise-lua--key (key)
  "Normalise a Lua table KEY to a string or integer."
  (cond ((stringp key) key)
        ((integerp key) key)
        ((numberp key) (truncate key))
        (t (format "%s" key))))

(defun orgwise-lua-get (table key)
  "Return KEY from TABLE produced by `orgwise-lua-read', or nil."
  (when (and (listp table) (plist-member table :map))
    (cdr (assoc key (plist-get table :map)))))

(defun orgwise-lua-values (table)
  "Return the entries of TABLE, either its array or its map values."
  (when (and (listp table) (or (plist-member table :array) (plist-member table :map)))
    (or (plist-get table :array)
        (mapcar #'cdr (plist-get table :map)))))

(defun orgwise-lua--stringish (value)
  "Return VALUE as a trimmed string, or nil."
  (cond
   ((stringp value)
    (let ((s (string-trim value)))
      (unless (string-empty-p s) s)))
   ((numberp value) (number-to-string value))
   ((eq value t) "true")
   (t nil)))

(defun orgwise-koreader-parse-lua (string &optional fallback-title)
  "Parse a KOReader metadata sidecar STRING into import items.
FALLBACK-TITLE is used when the sidecar has no document title."
  (let* ((data (orgwise-lua-read string))
         (props (orgwise-lua-get data "doc_props"))
         (title (or (orgwise-lua--stringish (orgwise-lua-get props "title"))
                    (orgwise-lua--stringish (orgwise-lua-get props "authors"))
                    fallback-title
                    "KOReader"))
         (author (orgwise-lua--stringish
                  (or (orgwise-lua-get props "authors")
                      (orgwise-lua-get props "author"))))
         (raw (append (orgwise-lua-values (orgwise-lua-get data "annotations"))
                      (orgwise-lua-values (orgwise-lua-get data "highlight"))
                      (orgwise-lua-values (orgwise-lua-get data "highlights"))))
         items)
    (dolist (entry raw)
      (let ((text (orgwise-lua--stringish (orgwise-lua-get entry "text"))))
        (when text
          (push (list :text text
                      :note (orgwise-lua--stringish (orgwise-lua-get entry "note"))
                      :color (or (orgwise-lua--stringish
                                  (or (orgwise-lua-get entry "color")
                                      (orgwise-lua-get entry "colour")))
                                 "yellow")
                      :chapter (orgwise-lua--stringish (orgwise-lua-get entry "chapter"))
                      :page (orgwise-lua--stringish
                             (or (orgwise-lua-get entry "page")
                                 (orgwise-lua-get entry "pageno")))
                      :location nil
                      :added (orgwise-lua--stringish
                              (or (orgwise-lua-get entry "datetime")
                                  (orgwise-lua-get entry "datetime_updated")))
                      :title title
                      :author author)
                items))))
    (nreverse items)))

(defun orgwise--json-object-p (value)
  "Return non-nil when VALUE is a JSON object as an alist."
  (and (consp value)
       (consp (car value))
       (stringp (caar value))))

(defun orgwise--json-field (object &rest keys)
  "Return the first of KEYS present in JSON object OBJECT."
  (let (found)
    (dolist (key keys)
      (unless found
        (let ((cell (assoc key object)))
          (when cell (setq found (cdr cell))))))
    found))

(defun orgwise-koreader--json-item (object fallback-title fallback-author)
  "Return an import item for JSON object OBJECT, or nil.
FALLBACK-TITLE and FALLBACK-AUTHOR fill in a missing book name."
  (let ((text (orgwise-import--oneline
               (orgwise--json-field object "text" "quote" "content"))))
    (when text
      (list :text text
            :note (orgwise-import--oneline
                   (orgwise--json-field object "note" "annotation" "comment"))
            :color (or (orgwise-import--oneline
                        (orgwise--json-field object "color" "colour"))
                       "yellow")
            :chapter (orgwise-import--oneline (orgwise--json-field object "chapter"))
            :page (orgwise-lua--stringish (orgwise--json-field object "page" "pageno"))
            :location nil
            :added (orgwise-lua--stringish
                    (orgwise--json-field object "datetime" "date" "time"))
            :title (or (orgwise-import--oneline
                        (orgwise--json-field object "title"))
                       fallback-title
                       "KOReader")
            :author (or (orgwise-import--oneline
                         (orgwise--json-field object "author" "authors"))
                        fallback-author)))))

(defun orgwise-koreader-parse-json (string &optional fallback-title)
  "Parse a KOReader-style JSON export STRING into import items.
STRING may be an array of objects or an object with a
highlights, annotations, entries or items array.  FALLBACK-TITLE
is used when an object does not name a book."
  (let ((data (let ((json-object-type 'alist)
                    (json-array-type 'list)
                    (json-key-type 'string)
                    (json-false nil)
                    (json-null nil))
                (json-read-from-string string))))
    (cond
     ((orgwise--json-object-p data)
      (let* ((title (or (orgwise-import--oneline
                         (orgwise--json-field data "title"))
                        fallback-title))
             (author (orgwise-import--oneline
                      (orgwise--json-field data "author" "authors")))
             (list (or (orgwise--json-field data "highlights" "annotations"
                                            "entries" "items")
                       (list data))))
        (delq nil (mapcar (lambda (obj)
                            (orgwise-koreader--json-item obj title author))
                          list))))
     ((and (listp data) (orgwise--json-object-p (car data)))
      (delq nil (mapcar (lambda (obj)
                          (orgwise-koreader--json-item obj fallback-title nil))
                        data)))
     (t (error "Unrecognized KOReader JSON")))))

(defun orgwise-koreader-parse-markdown (string &optional fallback-title)
  "Parse a Markdown highlight export STRING into import items.
The first heading is the title.  Later headings are chapters.
Consecutive `>' lines are one highlight.  A following `Note:'
line is its note.  FALLBACK-TITLE is used when there is no heading."
  (let ((title nil)
        (author nil)
        (chapter nil)
        (pending nil)
        (items nil)
        (lines (split-string (orgwise-import--normalize string) "\n")))
    (cl-labels
        ((flush (note)
           (when pending
             (let ((text (string-trim (string-join (nreverse pending) " "))))
               (unless (string-empty-p text)
                 (push (list :text text
                             :note (orgwise-import--oneline note)
                             :color "yellow"
                             :chapter chapter
                             :page nil
                             :location nil
                             :added nil
                             :title (or title fallback-title "KOReader")
                             :author author)
                       items)))
             (setq pending nil))))
      (dolist (line lines)
        (cond
         ((string-match "\\`#+[ \t]+\\(.+\\)[ \t]*\\'" line)
          (flush nil)
          (let ((heading (string-trim (match-string 1 line))))
            (if (null title)
                (setq title heading)
              (setq chapter heading))))
         ((string-match "\\`[Aa]uthor:[ \t]*\\(.+\\)[ \t]*\\'" line)
          (setq author (string-trim (match-string 1 line))))
         ((string-match "\\`>[ \t]?\\(.*\\)\\'" line)
          (push (match-string 1 line) pending))
         ((string-match "\\`[Nn]ote:[ \t]*\\(.*\\)[ \t]*\\'" line)
          (let ((note (match-string 1 line)))
            (if pending
                (flush note)
              (when (and items (null (plist-get (car items) :note)))
                (plist-put (car items) :note (orgwise-import--oneline note))))))
         ((string-match-p "\\`[ \t]*\\'" line)
          (flush nil))
         (t nil)))
      (flush nil))
    (nreverse items)))

(defun orgwise-koreader-parse-file (file)
  "Parse KOReader FILE into import items.
FILE may be a metadata Lua sidecar, a JSON export or a Markdown
export.  Signal when the file is not one of those."
  (let* ((name (file-name-nondirectory file))
         (ext (downcase (or (file-name-extension name) "")))
         (fallback (file-name-base name))
         (raw (with-temp-buffer
                (let ((coding-system-for-read 'utf-8))
                  (insert-file-contents file))
                (buffer-string))))
    (cond
     ((or (string= ext "lua") (string-match-p "\\`metadata" name))
      (orgwise-koreader-parse-lua raw fallback))
     ((string= ext "json")
      (orgwise-koreader-parse-json raw fallback))
     ((member ext '("md" "markdown"))
      (orgwise-koreader-parse-markdown raw fallback))
     ((string-prefix-p "{" (string-trim raw))
      (orgwise-koreader-parse-json raw fallback))
     ((string-match-p "return[ \t\n]*{" raw)
      (orgwise-koreader-parse-lua raw fallback))
     (t (error "Unsupported KOReader file: %s" file)))))

(defun orgwise-koreader--directory-files (directory)
  "Return KOReader sidecars and exports under DIRECTORY."
  (let (out)
    (dolist (file (directory-files-recursively directory "."))
      (let ((base (file-name-nondirectory file)))
        (when (and (file-regular-p file)
                   (or (string-match-p "\\`metadata.*\\.lua\\'" base)
                       (string-match-p "\\(?:highlight\\|annotation\\|clipping\\|export\\|koreader\\).*\\.\\(?:json\\|md\\|markdown\\|lua\\)\\'"
                                       (downcase base))))
          (push file out))))
    (nreverse out)))

;;;###autoload
(defun orgwise-import-koreader (path)
  "Import KOReader highlights from PATH.
PATH is a metadata Lua sidecar, a JSON export, a Markdown export,
or a directory scanned for those files.  Return a plist with
:added, :notes, :files and :books.  See DESIGN.md for the formats."
  (interactive
   (list (read-file-name "KOReader file or directory: " nil nil t)))
  (let* ((files (if (file-directory-p path)
                    (orgwise-koreader--directory-files path)
                  (list path)))
         items)
    (unless files
      (user-error "No KOReader highlights found in %s" path))
    (dolist (file files)
      (setq items (append items (orgwise-koreader-parse-file file))))
    (let ((summary
           (orgwise-import--write-books
            (orgwise-import--group-books items "koreader:" ":reader:koreader:"))))
      (when (called-interactively-p 'interactive)
        (message "Orgwise: KOReader import added %d highlights (%d notes)"
                 (plist-get summary :added)
                 (plist-get summary :notes)))
      (orgwise-import--finish summary))))

(provide 'orgwise-import)

;; Local Variables:
;; coding: utf-8
;; package-lint-main-file: "orgwise.el"
;; End:

;;; orgwise-import.el ends here
