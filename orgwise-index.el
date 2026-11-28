;;; orgwise-index.el --- Index hl: highlights and store review identity -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Octavio Sardi

;; Author: Octavio Sardi
;; URL: https://github.com/OctavioSardi/orgwise.el
;; SPDX-License-Identifier: MIT

;; This file is part of Orgwise.  See orgwise.el for the license.

;;; Commentary:

;; Scan Org files for highlights, give each a stable id, and keep the
;; index plus enough bookkeeping for review in an external store.
;; Re-indexing a file is skipped when its text hash has not changed.
;; Edited highlights are paired back to their old id by exact hash,
;; then by normalised text, then by `orgwise-similar-enough-p'.

;;; Code:

(require 'cl-lib)
(require 'pp)
(require 'subr-x)
(require 'orgwise-parse)

(defvar orgwise-directory)
(defvar orgwise-directories)
(defvar orgwise-files)
(defvar orgwise-exclude-regexps)
(defvar orgwise-inject-ids)
(defvar orgwise-version)

(defvar orgwise--highlights (make-hash-table :test #'equal)
  "Hash table of highlight id to plist.")

(defvar orgwise--reviews (make-hash-table :test #'equal)
  "Hash table of highlight id to review plist.")

(defvar orgwise--files (make-hash-table :test #'equal)
  "Hash table of absolute file name to a cache plist.")

(defvar orgwise--reviewed-days nil
  "Alist of (YYYY-MM-DD . count) for days that recorded a review.")

(defvar orgwise--hotd nil
  "Plist (:date DATE :id ID) for the sticky highlight of the day.")

(defvar orgwise--loaded nil
  "Non-nil once the store has been read or found missing.")

(defconst orgwise--store-version 1
  "Version of the on-disk store written by this package.")

(defun orgwise-store-directory ()
  "Return the absolute directory that holds the Orgwise store."
  (expand-file-name
   (or orgwise-directory
       (let ((orgdir (and (boundp 'org-directory)
                          (stringp org-directory)
                          (file-name-directory
                           (file-name-as-directory
                            (expand-file-name org-directory))))))
         (if (and orgdir (file-directory-p orgdir))
             (expand-file-name ".orgwise" org-directory)
           (expand-file-name "orgwise" user-emacs-directory))))))

(defun orgwise-store-file ()
  "Return the absolute path of the store file."
  (expand-file-name "store.eld" (orgwise-store-directory)))

(defun orgwise-today ()
  "Return today's date as YYYY-MM-DD in the local timezone."
  (format-time-string "%Y-%m-%d"))

(defun orgwise-date-add (date days)
  "Return DATE shifted by DAYS calendar days.
DATE is YYYY-MM-DD.  DAYS is an integer and may be negative or zero.
Noon is used so a daylight-saving shift cannot change the date."
  (save-match-data
    (unless (and (stringp date)
                 (string-match "\\`\\([0-9]+\\)-\\([0-9]+\\)-\\([0-9]+\\)\\'" date))
      (error "Not a date: %S" date))
    (let ((y (string-to-number (match-string 1 date)))
          (m (string-to-number (match-string 2 date)))
          (d (string-to-number (match-string 3 date))))
      (format-time-string "%Y-%m-%d"
                          (encode-time 0 0 12 (+ d days) m y)))))

(defun orgwise--reset-state ()
  "Drop the in-memory store.  Used by tests and after a bad read."
  (setq orgwise--highlights (make-hash-table :test #'equal)
        orgwise--reviews (make-hash-table :test #'equal)
        orgwise--files (make-hash-table :test #'equal)
        orgwise--reviewed-days nil
        orgwise--hotd nil
        orgwise--loaded nil))

(defun orgwise--ensure ()
  "Load the store if this process has not loaded it yet."
  (unless orgwise--loaded
    (orgwise--load)
    (setq orgwise--loaded t)))

(defun orgwise--new-review (today)
  "Return a fresh review plist due on TODAY."
  (list :ease 2.5
        :interval 0
        :repetitions 0
        :due (or today (orgwise-today))
        :last-review nil
        :lapses 0
        :muted nil
        :tags nil
        :hotd-count 0
        :last-hotd nil))

(defun orgwise--ease-float (ease)
  "Return EASE as an SM-2 EF float.  Nil becomes 2.5."
  (cond ((null ease) 2.5)
        ((integerp ease) (/ ease 100.0))
        (t ease)))

(defun orgwise--uniq (items)
  "Return ITEMS without duplicates, preserving order.  Nils are dropped."
  (let (seen out)
    (dolist (item items)
      (when (and item (not (member item seen)))
        (push item seen)
        (push item out)))
    (nreverse out)))

(defun orgwise-content-hash (text source &optional occurrence)
  "Return a 16-character id for TEXT from SOURCE.
SOURCE is a URL, a title, or a file name.  OCCURRENCE, when
positive, distinguishes an identical highlight later in the file."
  (substring
   (secure-hash 'sha256
                (concat (orgwise-normalize-text text) "\n"
                        (or source "")
                        (if (and occurrence (> occurrence 0))
                            (format "\n#%d" occurrence)
                          "")))
   0 16))

(defun orgwise--identity-source (hl file)
  "Return the source string that identifies HL in FILE."
  (or (plist-get hl :source-url)
      (plist-get hl :source-title)
      file
      ""))

(defun orgwise--scan-directories ()
  "Return the absolute directories to scan, each with a trailing slash."
  (let ((dirs (or orgwise-directories
                  (and (boundp 'org-directory)
                       (stringp org-directory)
                       (not (string-empty-p org-directory))
                       (file-directory-p (expand-file-name org-directory))
                       (list org-directory)))))
    (mapcar (lambda (dir)
              (file-name-as-directory (expand-file-name dir)))
            (or dirs '()))))

(defun orgwise--excluded-file-p (file)
  "Return non-nil when FILE should not be indexed."
  (let ((name (file-name-nondirectory file)))
    (or (string-match-p "\\`\\." name)
        (string-match-p "\\`#" name)
        (string-match-p "~\\'" name)
        (string-match-p "\\.org\\.org\\'" name)
        (and (boundp 'orgwise-exclude-regexps)
             (cl-some (lambda (re) (string-match-p re file))
                      orgwise-exclude-regexps)))))

(defun orgwise--collect-files ()
  "Return absolute Org files in the current scan, each a truename."
  (let ((seen (make-hash-table :test #'equal))
        out)
    (dolist (dir (orgwise--scan-directories))
      (when (file-directory-p dir)
        (dolist (file (directory-files-recursively dir "\\.org\\'"))
          (let ((true (orgwise--accept-file file seen)))
            (when true (push true out))))))
    (dolist (file orgwise-files)
      (when (and (stringp file) (file-readable-p file))
        (let ((true (orgwise--accept-file file seen)))
          (when true (push true out)))))
    (sort (nreverse out) #'string-lessp)))

(defun orgwise--accept-file (file seen)
  "Return the truename of FILE if it should be indexed, else nil.
SEEN is a hash table of truenames already collected."
  (when (and (file-regular-p file)
             (file-readable-p file)
             (string-match-p "\\.org\\'" file)
             (not (orgwise--excluded-file-p file)))
    (let ((true (file-truename file)))
      (unless (gethash true seen)
        (puthash true t seen)
        true))))

(defun orgwise--ids-for-file (file)
  "Return highlight ids whose :file is FILE, in first-seen order."
  (let (ids)
    (maphash (lambda (id hl)
               (when (equal (plist-get hl :file) file)
                 (push (cons (or (plist-get hl :pos) 0) id) ids)))
             orgwise--highlights)
    (mapcar #'cdr (sort ids (lambda (a b) (< (car a) (car b)))))))

(defun orgwise--record (id hl file first-seen)
  "Return the stored highlight plist for ID, parsed HL and FILE.
FIRST-SEEN is the YYYY-MM-DD date the highlight was first indexed."
  (list :id id
        :text (plist-get hl :text)
        :color (plist-get hl :color)
        :color-raw (plist-get hl :color-raw)
        :note (plist-get hl :note)
        :source-title (plist-get hl :source-title)
        :source-url (plist-get hl :source-url)
        :author (plist-get hl :author)
        :site (plist-get hl :site)
        :file file
        :heading (plist-get hl :heading)
        :pos (plist-get hl :beg)
        :line (plist-get hl :line)
        :heading-tags (plist-get hl :heading-tags)
        :file-tags (plist-get hl :file-tags)
        :context (plist-get hl :context)
        :first-seen first-seen
        :missing nil
        :content-hash (plist-get hl :content-hash)
        :occurrence (plist-get hl :occurrence)))

(defun orgwise--highlight-changed-p (old rec file)
  "Return non-nil when REC differs from OLD in a visible field.
FILE is the file REC was read from."
  (or (null old)
      (plist-get old :missing)
      (not (equal (plist-get old :text) (plist-get rec :text)))
      (not (equal (plist-get old :note) (plist-get rec :note)))
      (not (equal (plist-get old :color) (plist-get rec :color)))
      (not (equal (plist-get old :pos) (plist-get rec :pos)))
      (not (equal (plist-get old :file) file))
      (not (equal (plist-get old :source-title) (plist-get rec :source-title)))
      (not (equal (plist-get old :heading) (plist-get rec :heading)))
      (not (equal (plist-get old :heading-tags) (plist-get rec :heading-tags)))
      (not (equal (plist-get old :file-tags) (plist-get rec :file-tags)))))

(defun orgwise--update-highlight (id hl file)
  "Store parsed HL as ID located in FILE.
Return non-nil when a visible field changed."
  (let* ((old (gethash id orgwise--highlights))
         (seen (and old (plist-get old :first-seen)))
         (rec (orgwise--record id hl file (or seen (orgwise-today))))
         (changed (orgwise--highlight-changed-p old rec file)))
    (puthash id rec orgwise--highlights)
    (unless (gethash id orgwise--reviews)
      (puthash id (orgwise--new-review (orgwise-today)) orgwise--reviews))
    changed))

(defun orgwise--mark-missing (id)
  "Mark highlight ID missing.  Return non-nil when that changed state."
  (let ((hl (gethash id orgwise--highlights)))
    (when (and hl (not (plist-get hl :missing)))
      (let ((copy (copy-sequence hl)))
        (setq copy (plist-put copy :missing t))
        (puthash id copy orgwise--highlights))
      t)))

(defun orgwise--stamp-occurrences (file parsed)
  "Add :occurrence, :identity-source and :content-hash to PARSED.
FILE is the absolute path those highlights were read from."
  (let ((counts (make-hash-table :test #'equal))
        out)
    (dolist (hl parsed)
      (let* ((source (orgwise--identity-source hl file))
             (key (cons (orgwise-normalize-text (plist-get hl :text)) source))
             (n (gethash key counts 0)))
        (setq hl (plist-put hl :occurrence n))
        (setq hl (plist-put hl :identity-source source))
        (setq hl (plist-put hl :content-hash
                            (orgwise-content-hash
                             (plist-get hl :text) source n)))
        (puthash key (1+ n) counts)
        (push hl out)))
    (nreverse out)))

(defun orgwise--find-by-content (hash used)
  "Return an unused highlight id whose content hash is HASH, or nil.
USED is a hash table of ids already paired in this file."
  (let (found)
    (maphash (lambda (id hl)
               (when (and (not found)
                          (not (gethash id used))
                          (or (equal (plist-get hl :content-hash) hash)
                              (equal id hash)))
                 (setq found id)))
             orgwise--highlights)
    found))

(defun orgwise--fresh-id (hl)
  "Return a new id for HL that is not already in the store."
  (let* ((occ (or (plist-get hl :occurrence) 0))
         (source (plist-get hl :identity-source))
         (n 0)
         (id (orgwise-content-hash (plist-get hl :text) source occ)))
    (while (gethash id orgwise--highlights)
      (setq n (1+ n)
            id (orgwise-content-hash (plist-get hl :text) source (+ occ n))))
    id))

(defun orgwise--reconcile (file parsed)
  "Merge PARSED highlights into the store as the contents of FILE.
Return a plist (:new N :updated N :missing N).  PARSED items gain
an :id.  See DESIGN.md for the pairing order."
  (setq parsed (orgwise--stamp-occurrences file parsed))
  (let ((before (orgwise--ids-for-file file))
        (used (make-hash-table :test #'equal))
        (taken (make-hash-table :test #'eq))
        (new 0)
        (updated 0)
        (missing 0))
    (cl-labels
        ((take (hl id)
           (let ((existed (and (gethash id orgwise--highlights) t)))
             (puthash id t used)
             (puthash hl t taken)
             (plist-put hl :id id)
             (let ((changed (orgwise--update-highlight id hl file)))
               (cond ((not existed) (setq new (1+ new)))
                     (changed (setq updated (1+ updated))))))))
      (dolist (hl parsed)
        (let ((pref (plist-get hl :preferred-id)))
          (when (and pref (not (gethash pref used)) (not (gethash hl taken)))
            (take hl pref))))
      (dolist (hl parsed)
        (unless (gethash hl taken)
          (let ((id (orgwise--find-by-content (plist-get hl :content-hash) used)))
            (when id (take hl id)))))
      (let ((pool (cl-remove-if (lambda (id) (gethash id used)) before)))
        (dolist (hl parsed)
          (unless (gethash hl taken)
            (let* ((norm (orgwise-normalize-text (plist-get hl :text)))
                   (id (cl-find-if
                        (lambda (oid)
                          (equal norm
                                 (orgwise-normalize-text
                                  (plist-get (gethash oid orgwise--highlights)
                                             :text))))
                        pool)))
              (when id
                (setq pool (delq id pool))
                (take hl id))))))
      (let ((left-hl (cl-remove-if (lambda (hl) (gethash hl taken)) parsed))
            (left-id (cl-remove-if (lambda (id) (gethash id used)) before))
            pairs)
        (dolist (hl left-hl)
          (dolist (id left-id)
            (let ((old (gethash id orgwise--highlights)))
              (when (and old
                         (orgwise-similar-enough-p
                          (plist-get hl :text) (plist-get old :text)))
                (push (list (orgwise-similarity (plist-get hl :text)
                                                (plist-get old :text))
                            hl id)
                      pairs)))))
        (setq pairs (sort pairs (lambda (a b) (> (car a) (car b)))))
        (dolist (pair pairs)
          (unless (or (gethash (nth 1 pair) taken)
                      (gethash (nth 2 pair) used))
            (take (nth 1 pair) (nth 2 pair)))))
      (dolist (hl parsed)
        (unless (gethash hl taken)
          (take hl (orgwise--fresh-id hl))))
      (dolist (id before)
        (unless (gethash id used)
          (let ((hl (gethash id orgwise--highlights)))
            (when (and hl (equal (plist-get hl :file) file))
              (when (orgwise--mark-missing id)
                (setq missing (1+ missing))))))))
    (list :new new :updated updated :missing missing :parsed parsed)))

(defun orgwise--inject-ids (parsed)
  "Write ORGWISE_HIDS for PARSED into the current Org buffer.
Return non-nil when the buffer text changed."
  (let ((before (buffer-string)))
    (dolist (group (orgwise--group-by-heading parsed))
      (let* ((pos (car group))
             (hls (cdr group))
             (ids (mapconcat (lambda (hl) (or (plist-get hl :id) "")) hls " "))
             (current (mapconcat #'identity (or (orgwise--hids-at pos) '()) " ")))
        (unless (equal (string-trim current) (string-trim ids))
          (save-excursion
            (goto-char pos)
            (org-entry-put nil "ORGWISE_HIDS" ids)))))
    (not (equal before (buffer-string)))))

(defun orgwise--refresh-positions (parsed again)
  "Copy positions from a reparse AGAIN onto the stored ids in PARSED."
  (when (= (length again) (length parsed))
    (while (and parsed again)
      (let* ((old (car parsed))
             (new (car again))
             (id (plist-get old :id))
             (rec (gethash id orgwise--highlights)))
        (when rec
          (setq rec (plist-put rec :pos (plist-get new :beg)))
          (setq rec (plist-put rec :line (plist-get new :line)))
          (setq rec (plist-put rec :context (plist-get new :context)))
          (puthash id rec orgwise--highlights)))
      (setq parsed (cdr parsed)
            again (cdr again)))))

(defun orgwise--file-fresh-p (file hash)
  "Return non-nil when FILE's cached text hash equals HASH."
  (let ((cached (gethash file orgwise--files)))
    (and cached
         (equal hash (plist-get cached :hash))
         (or (not orgwise-inject-ids)
             (plist-get cached :injected)))))

(defun orgwise--index-file (file full)
  "Index FILE.  FULL non-nil reparses even when the text hash matches.
Return a plist (:new :updated :missing :unchanged)."
  (with-temp-buffer
    (insert-file-contents file)
    (let ((hash (secure-hash 'sha256 (current-buffer))))
      (if (and (not full) (orgwise--file-fresh-p file hash))
          (list :new 0 :updated 0 :missing 0 :unchanged t)
        (let ((original (buffer-string)))
          (orgwise--prepare-org-buffer)
          (let* ((parsed (orgwise-parse-buffer))
                 (stats (orgwise--reconcile file parsed))
                 (parsed (plist-get stats :parsed)))
            (when orgwise-inject-ids
              (when (orgwise--inject-ids parsed)
                (orgwise--refresh-positions parsed (orgwise-parse-buffer)))
              (unless (equal original (buffer-string))
                (let ((coding-system-for-write 'utf-8-unix))
                  (write-region (point-min) (point-max) file nil 'silent))
                (setq hash (secure-hash 'sha256 (current-buffer)))))
            (puthash file (list :file file
                                :hash hash
                                :injected (and orgwise-inject-ids t))
                     orgwise--files)
            stats))))))

(defun orgwise--drop-absent-files (present)
  "Mark highlights missing when their file is not in PRESENT.
Return the number of highlights newly marked missing."
  (let ((seen (make-hash-table :test #'equal))
        (missing 0))
    (dolist (file present) (puthash file t seen))
    (dolist (file (hash-table-keys orgwise--files))
      (unless (gethash file seen)
        (dolist (id (orgwise--ids-for-file file))
          (when (orgwise--mark-missing id)
            (setq missing (1+ missing))))
        (remhash file orgwise--files)))
    missing))

;;;###autoload
(defun orgwise-index (&optional full)
  "Index highlights under `orgwise-directories'.
With a non-nil FULL (the interactive prefix argument), reparse
every file instead of skipping files whose text has not changed.
Return a plist with counts :files, :highlights, :new, :updated
and :missing."
  (interactive "P")
  (orgwise--ensure)
  (let* ((files (orgwise--collect-files))
         (new 0)
         (updated 0)
         (missing 0)
         (parsed 0))
    (dolist (file files)
      (condition-case err
          (let ((stats (orgwise--index-file file full)))
            (setq new (+ new (or (plist-get stats :new) 0))
                  updated (+ updated (or (plist-get stats :updated) 0))
                  missing (+ missing (or (plist-get stats :missing) 0)))
            (unless (plist-get stats :unchanged)
              (setq parsed (1+ parsed))))
        (error
         (message "Orgwise: skipped %s (%s)" file (error-message-string err)))))
    (setq missing (+ missing (orgwise--drop-absent-files files)))
    (orgwise--save)
    (let ((result (list :files (length files)
                        :highlights (orgwise--active-count)
                        :new new
                        :updated updated
                        :missing missing
                        :parsed parsed)))
      (when (called-interactively-p 'interactive)
        (message "Orgwise: %d highlights in %d files (%d new, %d updated)"
                 (plist-get result :highlights)
                 (plist-get result :files)
                 new updated))
      result)))

(defun orgwise--active-count ()
  "Return the number of highlights that are not missing."
  (let ((n 0))
    (maphash (lambda (_id hl)
               (unless (plist-get hl :missing)
                 (setq n (1+ n))))
             orgwise--highlights)
    n))

(defun orgwise--public (id)
  "Return the public plist for highlight ID, or nil."
  (let ((hl (gethash id orgwise--highlights)))
    (when hl
      (let* ((rv (or (gethash id orgwise--reviews) (orgwise--new-review nil)))
             (file-tags (plist-get hl :file-tags))
             (heading-tags (plist-get hl :heading-tags))
             (review-tags (plist-get rv :tags)))
        (list :id id
              :text (plist-get hl :text)
              :color (plist-get hl :color)
              :note (plist-get hl :note)
              :source-title (plist-get hl :source-title)
              :source-url (plist-get hl :source-url)
              :author (plist-get hl :author)
              :site (plist-get hl :site)
              :file (plist-get hl :file)
              :heading (plist-get hl :heading)
              :position (plist-get hl :pos)
              :line (plist-get hl :line)
              :context (plist-get hl :context)
              :file-tags (copy-sequence file-tags)
              :heading-tags (copy-sequence heading-tags)
              :review-tags (copy-sequence review-tags)
              :tags (orgwise--uniq (append file-tags heading-tags review-tags))
              :first-seen (plist-get hl :first-seen)
              :content-hash (plist-get hl :content-hash)
              :missing (and (plist-get hl :missing) t)
              :due (plist-get rv :due)
              :interval (or (plist-get rv :interval) 0)
              :repetitions (or (plist-get rv :repetitions) 0)
              :ease (orgwise--ease-float (plist-get rv :ease))
              :lapses (or (plist-get rv :lapses) 0)
              :last-review (plist-get rv :last-review)
              :muted (and (plist-get rv :muted) t)
              :hotd-count (or (plist-get rv :hotd-count) 0))))))

(defun orgwise--all-public (&optional include-missing)
  "Return public plists of every highlight.
Missing highlights are omitted unless INCLUDE-MISSING is non-nil."
  (let (out)
    (maphash (lambda (id hl)
               (when (or include-missing (not (plist-get hl :missing)))
                 (push (orgwise--public id) out)))
             orgwise--highlights)
    (sort out
          (lambda (a b)
            (let ((fa (or (plist-get a :file) ""))
                  (fb (or (plist-get b :file) "")))
              (or (string-lessp fa fb)
                  (and (string= fa fb)
                       (< (or (plist-get a :position) 0)
                          (or (plist-get b :position) 0)))))))))

(defun orgwise--filter-p (highlight filters)
  "Return non-nil when HIGHLIGHT matches the plist FILTERS."
  (let ((color (plist-get filters :color))
        (tag (plist-get filters :tag))
        (source (plist-get filters :source))
        (text (plist-get filters :text))
        (case-fold-search t))
    (and (or (not color)
             (string= (plist-get highlight :color)
                      (orgwise-resolve-color color)))
         (or (not tag)
             (cl-some (lambda (item)
                        (string-match-p (regexp-quote tag) item))
                      (plist-get highlight :tags)))
         (or (not source)
             (string-match-p
              (regexp-quote source)
              (concat (or (plist-get highlight :source-title) "")
                      "\n"
                      (or (plist-get highlight :source-url) ""))))
         (or (not text)
             (string-match-p (regexp-quote text)
                             (or (plist-get highlight :text) ""))))))

;;;###autoload
(defun orgwise-highlights (&rest filters)
  "Return indexed highlights as a list of plists.
FILTERS is a plist: :color, :tag, :source, :text, :include-muted
and :include-missing.  :COLOR is a colour or alias.  :TAG matches
file tags, heading tags or review tags.  :SOURCE matches the title
or URL.  :TEXT matches the highlight text.  Muted and missing
highlights are omitted unless the corresponding flag is non-nil.

Each plist has :id, :text, :color, :note, :source-title,
:source-url, :author, :file, :heading, :position, :file-tags,
:heading-tags, :tags, :first-seen, :due, :interval, :repetitions,
:ease, :lapses, :last-review and :muted.  :ease is the SM-2 EF
as a float.  This does not rescan; call `orgwise-index' to refresh."
  (orgwise--ensure)
  (let ((include-muted (plist-get filters :include-muted))
        (include-missing (plist-get filters :include-missing)))
    (cl-remove-if-not
     (lambda (hl)
       (and (or include-muted (not (plist-get hl :muted)))
            (or include-missing (not (plist-get hl :missing)))
            (orgwise--filter-p hl filters)))
     (orgwise--all-public include-missing))))

;;;###autoload
(defun orgwise-random ()
  "Return a random active highlight plist, or nil when there are none.
Muted and missing highlights are not chosen."
  (let ((hls (orgwise-highlights)))
    (and hls (nth (random (length hls)) hls))))

;;;###autoload
(defun orgwise-due (&optional date)
  "Return highlights due on or before DATE, most overdue first.
DATE defaults to today, YYYY-MM-DD.  Muted and missing highlights
are omitted.  The daily limits of `orgwise-review' are not applied;
this returns the whole due set."
  (orgwise--ensure)
  (let ((date (or date (orgwise-today))))
    (sort (cl-remove-if-not
           (lambda (hl)
             (let ((due (plist-get hl :due)))
               (and due (not (string-lessp date due)))))
           (orgwise-highlights))
          (lambda (a b)
            (or (string-lessp (plist-get a :due) (plist-get b :due))
                (and (string= (plist-get a :due) (plist-get b :due))
                     (string-lessp (plist-get a :id) (plist-get b :id))))))))

(defun orgwise--candidate (highlight)
  "Return a unique completion label for HIGHLIGHT."
  (format "%-6s  %s  [%s] <%s>"
          (or (plist-get highlight :color) "")
          (orgwise-truncate (or (plist-get highlight :text) "") 64)
          (orgwise-truncate (or (plist-get highlight :source-title) "") 28)
          (plist-get highlight :id)))

(declare-function consult--read "consult" (candidates &rest options))

(defun orgwise--read-id (&optional prompt)
  "Read a highlight id with completion.  PROMPT defaults to \"Highlight: \"."
  (orgwise--ensure)
  (let* ((hls (orgwise-highlights :include-muted t))
         (alist (mapcar (lambda (hl)
                          (cons (orgwise--candidate hl) (plist-get hl :id)))
                        hls)))
    (unless alist (user-error "No highlights indexed"))
    (let ((choice
           (if (fboundp 'consult--read)
               (consult--read (mapcar #'car alist)
                              :prompt (or prompt "Highlight: ")
                              :require-match t
                              :sort nil)
             (completing-read (or prompt "Highlight: ") alist nil t))))
      (cdr (assoc (substring-no-properties choice) alist)))))

;;;###autoload
(defun orgwise-search ()
  "Jump to a highlight chosen with completion.
Uses Consult when `consult--read' is available, otherwise
`completing-read'."
  (interactive)
  (orgwise-open (orgwise--read-id)))

(defun orgwise--search-highlight (text)
  "Search forward for an hl: link whose description is TEXT.
Leave point at the start of the link and return non-nil on success."
  (when (and (stringp text) (not (string-empty-p text)))
    (when (re-search-forward
           (concat "\\[\\[hl:[^]\n]*\\]\\[" (regexp-quote text) "\\]\\]")
           nil t)
      (goto-char (match-beginning 0))
      t)))

(defun orgwise--goto-highlight (hl)
  "Move point in the current buffer to the highlight plist HL."
  (widen)
  (let ((pos (plist-get hl :position))
        (text (plist-get hl :text)))
    (goto-char (point-min))
    (unless (orgwise--search-highlight text)
      (when (integerp pos)
        (goto-char (min (max pos (point-min)) (point-max))))
      (unless (and text (looking-at (regexp-quote (substring text 0 (min 20 (length text))))))
        (when (plist-get hl :line)
          (goto-char (point-min))
          (forward-line (1- (plist-get hl :line)))))))
  (when (derived-mode-p 'org-mode)
    (ignore-errors (org-reveal))))

;;;###autoload
(defun orgwise-open (id)
  "Visit the Org source of highlight ID."
  (interactive (list (orgwise--read-id "Open highlight: ")))
  (orgwise--ensure)
  (let ((hl (orgwise--public id)))
    (unless hl (user-error "Unknown highlight: %s" id))
    (let ((file (plist-get hl :file)))
      (unless (and file (file-exists-p file))
        (user-error "Source file is missing: %s" file))
      (find-file file)
      (orgwise--goto-highlight hl))))

(defun orgwise--locate-highlight (hl)
  "Move to HL in the current buffer and return a fresh link plist.
HL is a stored highlight plist.  Return nil when the text is gone."
  (let ((text (plist-get hl :text))
        (pos (or (plist-get hl :pos) (plist-get hl :position) 1))
        best
        (best-dist most-positive-fixnum))
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward orgwise-link-re nil t)
        (let ((found (orgwise--link-at-match)))
          (when (and found (equal (plist-get found :text) text))
            (let ((dist (abs (- (plist-get found :beg) pos))))
              (when (< dist best-dist)
                (setq best found
                      best-dist dist)))))))
    best))

(defun orgwise--replace-note (found note)
  "Set the note of link plist FOUND in the current buffer to NOTE.
NOTE nil or empty removes the note."
  (let ((note-text (orgwise--note-text note))
        (nbeg (plist-get found :note-beg))
        (nend (plist-get found :note-end)))
    (if note-text
        (if nbeg
            (progn
              (goto-char nbeg)
              (delete-region nbeg nend)
              (insert "[fn:: " note-text "]"))
          (goto-char (plist-get found :end))
          (insert "[fn:: " note-text "]"))
      (when nbeg
        (delete-region nbeg nend)))))

(defun orgwise--edit-file (file fn)
  "Call FN in a writable buffer of FILE and save when the text changes.
A buffer already visiting FILE is edited in place and saved when
`orgwise-save-notes' is non-nil."
  (defvar orgwise-save-notes)
  (let ((visiting (find-buffer-visiting file)))
    (if visiting
        (with-current-buffer visiting
          (save-excursion
            (save-restriction
              (widen)
              (let ((before (buffer-string)))
                (funcall fn)
                (when (and orgwise-save-notes
                           (not (equal before (buffer-string))))
                  (save-buffer))))))
      (with-temp-buffer
        (insert-file-contents file)
        (let ((before (buffer-string)))
          (funcall fn)
          (unless (equal before (buffer-string))
            (let ((coding-system-for-write 'utf-8-unix))
              (write-region (point-min) (point-max) file nil 'silent))))))))

;;;###autoload
(defun orgwise-set-note (id note)
  "Set the note of highlight ID to NOTE and update the Org source.
NOTE nil or an empty string removes an existing note.  Return the
updated public plist.  The highlight id does not change."
  (orgwise--ensure)
  (let ((hl (gethash id orgwise--highlights)))
    (unless hl (user-error "Unknown highlight: %s" id))
    (when (plist-get hl :missing)
      (user-error "Highlight is missing from its file"))
    (let ((file (plist-get hl :file)))
      (unless (and file (file-exists-p file))
        (user-error "Source file is missing: %s" file))
      (orgwise--edit-file
       file
       (lambda ()
         (let ((found (orgwise--locate-highlight hl)))
           (unless found
             (user-error "Could not find the highlight text in %s" file))
           (orgwise--replace-note found note))))
      (let ((clean (orgwise--note-text note))
            (copy (copy-sequence hl)))
        (setq copy (plist-put copy :note clean))
        (puthash id copy orgwise--highlights))
      (let ((cached (gethash file orgwise--files)))
        (when cached
          (setq cached (plist-put cached :hash nil))
          (puthash file cached orgwise--files)))
      (orgwise--save)
      (orgwise--public id))))

(defun orgwise--state-alist ()
  "Return the in-memory store as a readable alist-like plist."
  (let (highlights reviews files)
    (maphash (lambda (_id hl) (push hl highlights)) orgwise--highlights)
    (maphash (lambda (id rv) (push (plist-put (copy-sequence rv) :id id) reviews))
             orgwise--reviews)
    (maphash (lambda (_file info) (push info files)) orgwise--files)
    (list :version orgwise--store-version
          :package orgwise-version
          :saved (format-time-string "%Y-%m-%dT%H:%M:%S")
          :files (sort files (lambda (a b)
                               (string-lessp (plist-get a :file)
                                             (plist-get b :file))))
          :highlights (sort highlights (lambda (a b)
                                         (string-lessp (plist-get a :id)
                                                       (plist-get b :id))))
          :reviews (sort reviews (lambda (a b)
                                   (string-lessp (plist-get a :id)
                                                 (plist-get b :id))))
          :reviewed-days orgwise--reviewed-days
          :hotd orgwise--hotd)))

(defun orgwise--save ()
  "Write the in-memory store to disk atomically."
  (let* ((dir (orgwise-store-directory))
         (file (orgwise-store-file))
         (tmp (concat file ".tmp"))
         (print-length nil)
         (print-level nil)
         (print-circle nil)
         (coding-system-for-write 'utf-8-unix))
    (make-directory dir t)
    (with-temp-file tmp
      (insert ";;; Orgwise store.  Rewrite this file only through Orgwise.\n")
      (pp (orgwise--state-alist) (current-buffer)))
    (rename-file tmp file t)))

(defun orgwise--install-state (data)
  "Replace the in-memory store with DATA, a plist read from disk."
  (orgwise--reset-state)
  (setq orgwise--reviewed-days (plist-get data :reviewed-days)
        orgwise--hotd (plist-get data :hotd))
  (dolist (info (plist-get data :files))
    (when (plist-get info :file)
      (puthash (plist-get info :file) info orgwise--files)))
  (dolist (hl (plist-get data :highlights))
    (when (plist-get hl :id)
      (puthash (plist-get hl :id) hl orgwise--highlights)))
  (dolist (rv (plist-get data :reviews))
    (when (plist-get rv :id)
      (puthash (plist-get rv :id) rv orgwise--reviews)))
  (setq orgwise--loaded t))

(defun orgwise--load ()
  "Read the store if it exists.  A corrupt file is renamed aside."
  (let ((file (orgwise-store-file)))
    (when (file-readable-p file)
      (condition-case err
          (let ((data (with-temp-buffer
                        (insert-file-contents file)
                        (goto-char (point-min))
                        (read (current-buffer)))))
            (if (and (listp data) (eq (plist-get data :version) orgwise--store-version))
                (orgwise--install-state data)
              (orgwise--quarantine file "unsupported")
              (message "Orgwise: %s has an unsupported store version; starting empty" file)))
        (error
         (orgwise--quarantine file "bad")
         (message "Orgwise: could not read %s (%s); starting empty"
                  file (error-message-string err)))))))

(defun orgwise--quarantine (file reason)
  "Rename FILE to a sidecar ending in REASON so it is not loaded again."
  (let ((dest (concat file "." reason)))
    (ignore-errors (rename-file file dest t))))

(provide 'orgwise-index)

;; Local Variables:
;; package-lint-main-file: "orgwise.el"
;; End:

;;; orgwise-index.el ends here
