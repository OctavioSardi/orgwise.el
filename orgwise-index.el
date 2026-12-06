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
(defvar orgwise-sync-before-open)
(defvar orgwise-auto-index)
(defvar orgwise-save-notes)
(defvar orgwise-version)
(defvar orgwise-tuning-multipliers)
(defvar orgwise-tuning-clamp)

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

(defvar orgwise--tuning (make-hash-table :test #'equal)
  "Hash table of (SCOPE . TARGET) to frequency tuning level.")

(defvar orgwise--promotions (make-hash-table :test #'equal)
  "Hash table of highlight id to list of promoted note references.")

(defvar orgwise--pruned (make-hash-table :test #'equal)
  "Hash table of pruned highlight ids to t.")

(defvar orgwise--relinks (make-hash-table :test #'equal)
  "Hash table of relinked old highlight id to new highlight id.")

(defvar orgwise--aliases (make-hash-table :test #'equal)
  "Hash table of rematched content hash to canonical highlight id.")

(defvar orgwise--host-seqs (make-hash-table :test #'equal)
  "Hash table of host id to highest sequence number seen.")

(defvar orgwise--loaded-journal-fingerprint nil
  "Fingerprint of `events/*.eld' files actually loaded or replayed in memory.")

(defvar orgwise--in-journal-sync nil
  "Non-nil while replaying or rebuilding journals to prevent re-entrant sync.")

(defvar orgwise--inhibit-auto-index nil
  "Non-nil to suppress `orgwise--after-save' during internal file edits.")

(defvar orgwise--loaded nil
  "Non-nil once the store has been read or found missing.")

(declare-function orgwise-sm2-apply "orgwise-review" (card grade today &optional multiplier))

(defconst orgwise--store-version 1
  "Version of the legacy v1 on-disk store.")

(defconst orgwise--cache-version 2
  "Version of the local rebuildable cache written by this package.")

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

(defvar orgwise-host-id nil
  "Optional host identifier override for journal filenames and events.
When nil, defaults to a sanitized result of function `system-name'.")

(defvar orgwise-now-function nil
  "Optional zero-argument function returning the current time.
Used by tests for deterministic timestamps and dates.  When nil,
`current-time' is used.")

(defun orgwise--host-id ()
  "Return the sanitized host identifier for this machine."
  (let* ((raw (or (and (stringp orgwise-host-id)
                       (not (string-empty-p orgwise-host-id))
                       orgwise-host-id)
                  (and (fboundp 'system-name) (system-name))
                  "local"))
         (clean (replace-regexp-in-string "[^A-Za-z0-9._-]+" "-" raw)))
    (if (string-empty-p clean) "local" clean)))

(defun orgwise--now ()
  "Return the current time, honoring `orgwise-now-function'."
  (if (functionp orgwise-now-function)
      (funcall orgwise-now-function)
    (current-time)))

(defun orgwise--timestamp ()
  "Return the current UTC timestamp as ISO-8601 with milliseconds."
  (format-time-string "%Y-%m-%dT%H:%M:%S.%3NZ" (orgwise--now) t))

(defun orgwise-store-file ()
  "Return the absolute path of the legacy v1 store file."
  (expand-file-name "store.eld" (orgwise-store-directory)))

(defun orgwise-events-directory ()
  "Return the absolute directory that holds per-host journal files."
  (expand-file-name "events" (orgwise-store-directory)))

(defun orgwise-host-journal-file (&optional host)
  "Return the absolute path of the journal file for HOST.
HOST defaults to the current machine's sanitized host identifier."
  (expand-file-name (format "%s.eld" (or host (orgwise--host-id)))
                    (orgwise-events-directory)))

(defun orgwise-cache-file (&optional host)
  "Return the absolute path of the local rebuildable cache for HOST.
HOST defaults to the current machine's sanitized host identifier."
  (expand-file-name (format "cache-%s.eld" (or host (orgwise--host-id)))
                    (orgwise-store-directory)))

(defun orgwise-today ()
  "Return today's date as YYYY-MM-DD in the local timezone."
  (format-time-string "%Y-%m-%d" (orgwise--now)))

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

(defun orgwise--reset-projected-state ()
  "Drop projected curation state derived from the event journal."
  (setq orgwise--reviews (make-hash-table :test #'equal)
        orgwise--reviewed-days nil
        orgwise--hotd nil
        orgwise--tuning (make-hash-table :test #'equal)
        orgwise--promotions (make-hash-table :test #'equal)
        orgwise--pruned (make-hash-table :test #'equal)
        orgwise--relinks (make-hash-table :test #'equal)
        orgwise--aliases (make-hash-table :test #'equal)))

(defun orgwise--reset-state ()
  "Drop the in-memory store.  Used by tests and after a bad read."
  (setq orgwise--highlights (make-hash-table :test #'equal)
        orgwise--files (make-hash-table :test #'equal)
        orgwise--host-seqs (make-hash-table :test #'equal)
        orgwise--loaded-journal-fingerprint nil
        orgwise--loaded nil)
  (orgwise--reset-projected-state))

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

(defun orgwise--relative-file-key (file)
  "Return a portable source key for FILE relative to scanned directories.
Falls back to the filename only when FILE is outside all scanned
directories."
  (when (and (stringp file) (not (string-empty-p file)))
    (let ((true-file (file-truename file))
          rel)
      (dolist (dir (orgwise--scan-directories))
        (when (and (not rel) (file-directory-p dir))
          (let ((true-dir (file-name-as-directory (file-truename dir))))
            (when (string-prefix-p true-dir true-file)
              (setq rel (file-relative-name true-file true-dir))))))
      (if rel
          (concat "rel:" rel)
        (concat "file:" (file-name-nondirectory file))))))

(defun orgwise-source-key (hl &optional file)
  "Return the portable source key for highlight plist HL in FILE.
Resolved in order: canonical URL or scheme key, enclosing Org
:ID: property, path relative to the matching scanned directory
root, or filename when outside scanned directories."
  (let ((url (plist-get hl :source-url))
        (oid (plist-get hl :source-id))
        (f (or file (plist-get hl :file))))
    (cond
     ((and (stringp url) (not (string-empty-p (string-trim url))))
      (string-trim url))
     ((and (stringp oid) (not (string-empty-p (string-trim oid))))
      (concat "org-id:" (string-trim oid)))
     (f (orgwise--relative-file-key f))
     (t (or (plist-get hl :source-title) "")))))

(defun orgwise--identity-source (hl file)
  "Return the portable source string that identifies HL in FILE."
  (orgwise-source-key hl file))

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
        :source-id (plist-get hl :source-id)
        :source-key (or (plist-get hl :source-key)
                        (orgwise-source-key hl file))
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

(defun orgwise--first-seen (id &optional fallback)
  "Return the :first-seen date for highlight ID, or FALLBACK / today."
  (or (let ((hl (and id (gethash id orgwise--highlights))))
        (and hl (plist-get hl :first-seen)))
      fallback
      (orgwise-today)))

(defun orgwise--update-highlight (id hl file)
  "Store parsed HL as ID located in FILE.
Return non-nil when a visible field changed."
  (let* ((old (gethash id orgwise--highlights))
         (seen (or (and old (plist-get old :first-seen)) (orgwise-today)))
         (rec (orgwise--record id hl file seen))
         (changed (orgwise--highlight-changed-p old rec file)))
    (puthash id rec orgwise--highlights)
    (unless (gethash id orgwise--reviews)
      (puthash id (orgwise--new-review seen) orgwise--reviews))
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

(defun orgwise--follow-id-chain (start step-fn)
  "Follow a chain of ids from START using STEP-FN with cycle detection.
STEP-FN takes the current id and returns the next id, or nil to stop."
  (let ((cur start)
        (seen (make-hash-table :test #'equal))
        next)
    (while (and (not (gethash cur seen))
                (setq next (funcall step-fn cur)))
      (puthash cur t seen)
      (setq cur next))
    cur))

(defun orgwise--resolve-alias (hash)
  "Return the canonical highlight id for aliased content HASH, or nil.
Follows transitive alias chains with cycle detection."
  (when (and hash (gethash hash orgwise--aliases))
    (orgwise--follow-id-chain
     hash (lambda (cur) (gethash cur orgwise--aliases)))))

(defun orgwise--resolve-hid (id)
  "Resolve highlight ID through active aliases and relink chains.
Guards against cycles and returns ID unchanged when unmapped."
  (when id
    (orgwise--follow-id-chain
     id (lambda (cur)
          (or (gethash cur orgwise--aliases)
              (gethash cur orgwise--relinks))))))

(defun orgwise--earliest-date (a b)
  "Return the earlier of YYYY-MM-DD dates A and B, ignoring nils."
  (cond ((null a) b)
        ((null b) a)
        ((string-lessp a b) a)
        (t b)))

(defun orgwise--later-date (a b)
  "Return the later of YYYY-MM-DD dates A and B, ignoring nils."
  (cond ((null a) b)
        ((null b) a)
        ((string-lessp a b) b)
        (t a)))

(defun orgwise--merge-review-schedules (old-schedule new-schedule)
  "Merge review Schedule plists OLD-SCHEDULE and NEW-SCHEDULE.
Preserves the more recently reviewed schedule."
  (cond
   ((null old-schedule) (and new-schedule (copy-sequence new-schedule)))
   ((null new-schedule) (copy-sequence old-schedule))
   (t
    (let* ((old-last (plist-get old-schedule :last-review))
           (new-last (plist-get new-schedule :last-review))
           (prefer-new
            (and new-last
                 (or (null old-last)
                     (string-lessp old-last new-last)
                     (and (equal old-last new-last)
                          (> (or (plist-get new-schedule :repetitions) 0)
                             (or (plist-get old-schedule :repetitions) 0))))))
           (merged (copy-sequence (if prefer-new new-schedule old-schedule))))
      (unless (or old-last new-last)
        (setq merged (plist-put merged :due
                                (orgwise--earliest-date (plist-get old-schedule :due)
                                                        (plist-get new-schedule :due)))))
      (setq merged (plist-put merged :tags
                              (orgwise--uniq
                               (append (plist-get old-schedule :tags)
                                       (plist-get new-schedule :tags)))))
      (setq merged (plist-put merged :muted
                              (or (plist-get old-schedule :muted)
                                  (plist-get new-schedule :muted))))
      (setq merged (plist-put merged :hotd-count
                              (+ (or (plist-get old-schedule :hotd-count) 0)
                                 (or (plist-get new-schedule :hotd-count) 0))))
      (setq merged (plist-put merged :last-hotd
                              (orgwise--later-date (plist-get old-schedule :last-hotd)
                                                   (plist-get new-schedule :last-hotd))))
      merged))))

(defun orgwise--reconcile-aliased-highlights ()
  "Rekey any cached highlights stored under an aliased content hash."
  (dolist (hash (hash-table-keys orgwise--aliases))
    (let ((canonical (orgwise--resolve-alias hash)))
      (when (and canonical (not (equal hash canonical)))
        (let ((src (gethash hash orgwise--highlights)))
          (when src
            (let* ((dst (gethash canonical orgwise--highlights))
                   (seen (orgwise--earliest-date (plist-get src :first-seen)
                                                 (and dst (plist-get dst :first-seen))))
                   (winner (if (or (null dst) (not (plist-get src :missing)))
                               (copy-sequence src)
                             (copy-sequence dst))))
              (remhash hash orgwise--highlights)
              (setq winner (plist-put winner :id canonical))
              (when seen
                (setq winner (plist-put winner :first-seen seen)))
              (puthash canonical winner orgwise--highlights))))))))

(defun orgwise--record-alias (id hash)
  "Persist an identity alias mapping HASH to canonical ID when new."
  (when (and (stringp id) (stringp hash)
             (not (equal id hash))
             (not (equal (orgwise--resolve-alias hash) id)))
    (orgwise--journal-append-raw 'alias (list :hid id :hash hash) t)))

(defun orgwise--find-by-content (hash used)
  "Return an unused highlight id whose content hash is HASH, or nil.
USED is a hash table of ids already paired in this file."
  (let (found)
    (maphash (lambda (id hl)
               (when (and (not found)
                          (not (gethash id used))
                          (not (gethash id orgwise--pruned))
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
        ((take (hl id &optional record-alias)
           (let ((existed (and (gethash id orgwise--highlights) t)))
             (puthash id t used)
             (puthash hl t taken)
             (plist-put hl :id id)
             (let ((changed (orgwise--update-highlight id hl file)))
               (when record-alias
                 (orgwise--record-alias id (plist-get hl :content-hash)))
               (cond ((not existed) (setq new (1+ new)))
                     (changed (setq updated (1+ updated))))))))
      (dolist (hl parsed)
        (let ((pref (plist-get hl :preferred-id)))
          (when (and pref (not (gethash pref used)) (not (gethash hl taken)))
            (take hl pref t))))
      (dolist (hl parsed)
        (unless (gethash hl taken)
          (let ((id (orgwise--resolve-alias (plist-get hl :content-hash))))
            (when (and id
                       (not (gethash id used))
                       (not (gethash id orgwise--pruned)))
              (take hl id)))))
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
                (take hl id t))))))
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
            (take (nth 1 pair) (nth 2 pair) t))))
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
            (let ((attrs (file-attributes file)))
              (puthash file (list :file file
                                  :hash hash
                                  :mtime (and attrs (float-time (file-attribute-modification-time attrs)))
                                  :size (and attrs (file-attribute-size attrs))
                                  :injected (and orgwise-inject-ids t))
                       orgwise--files))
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

(defun orgwise--watched-file-p (file)
  "Return the truename of FILE when it belongs to Orgwise's watched set.
A watched file is a readable Org file that is not excluded by
`orgwise-exclude-regexps' and either lives under one of
`orgwise-directories' (or `org-directory') or is listed in
`orgwise-files'."
  (when (and (stringp file)
             (file-regular-p file)
             (file-readable-p file)
             (string-match-p "\\.org\\'" file)
             (not (orgwise--excluded-file-p file)))
    (let ((true (file-truename file)))
      (when (or (cl-some
                 (lambda (dir)
                   (and (file-directory-p dir)
                        (string-prefix-p
                         (file-name-as-directory (file-truename dir))
                         true)))
                 (orgwise--scan-directories))
                (cl-some
                 (lambda (extra)
                   (and (stringp extra)
                        (file-exists-p extra)
                        (equal (file-truename extra) true)))
                 orgwise-files))
        true))))

;;;###autoload
(defun orgwise-index-file (file &optional full)
  "Incrementally index a single watched Org FILE.
When FILE is not in Orgwise's watched set, do nothing and return
nil.  With non-nil FULL, reparse even when the text hash matches.
Return the per-file stats plist."
  (orgwise--ensure)
  (when-let ((true (orgwise--watched-file-p file)))
    (let ((stats (orgwise--index-file true full)))
      (unless (plist-get stats :unchanged)
        (orgwise--save))
      stats)))

(defun orgwise--after-save ()
  "Incrementally re-index the saved buffer when it is a watched Org file."
  (when (and buffer-file-name (not orgwise--inhibit-auto-index))
    (condition-case err
        (orgwise-index-file buffer-file-name)
      (error
       (message "Orgwise: auto-index skipped %s (%s)"
                buffer-file-name (error-message-string err))))))

;;;###autoload
(define-minor-mode orgwise-auto-index-mode
  "Automatically re-index watched Org files when they are saved."
  :global t
  :group 'orgwise
  (if orgwise-auto-index-mode
      (add-hook 'after-save-hook #'orgwise--after-save)
    (remove-hook 'after-save-hook #'orgwise--after-save)))

(when orgwise-auto-index
  (orgwise-auto-index-mode 1))

(defun orgwise--file-stat-fresh-p (file)
  "Return non-nil when FILE's mtime and size match the cached metadata."
  (let ((cached (gethash file orgwise--files)))
    (when (and cached
               (plist-get cached :mtime)
               (plist-get cached :size)
               (or (not orgwise-inject-ids)
                   (plist-get cached :injected)))
      (when-let ((attrs (file-attributes file)))
        (and (equal (float-time (file-attribute-modification-time attrs))
                    (plist-get cached :mtime))
             (equal (file-attribute-size attrs)
                    (plist-get cached :size)))))))

;;;###autoload
(defun orgwise-sync-freshness ()
  "Sweep watched Org files by mtime and size, re-indexing only changes.
Also detects newly arrived or updated per-host journal files and
replays them automatically.  Files whose modification time and byte
size match cached metadata are skipped without reading or hashing.
Highlights from removed files are marked missing.  Return a plist
with counts :files, :highlights, :new, :updated, :missing and
:parsed."
  (interactive)
  (orgwise--ensure)
  (let* ((journal-changed
          (not (equal (orgwise--journal-fingerprint)
                      orgwise--loaded-journal-fingerprint)))
         (files (orgwise--collect-files))
         (before-file-count (hash-table-count orgwise--files))
         (new 0)
         (updated 0)
         (missing 0)
         (parsed 0))
    (when journal-changed
      (orgwise--preload-aliases))
    (let ((orgwise--in-journal-sync (or orgwise--in-journal-sync journal-changed)))
      (dolist (file files)
        (unless (orgwise--file-stat-fresh-p file)
          (condition-case err
              (let ((stats (orgwise--index-file file nil)))
                (setq new (+ new (or (plist-get stats :new) 0))
                      updated (+ updated (or (plist-get stats :updated) 0))
                      missing (+ missing (or (plist-get stats :missing) 0)))
                (unless (plist-get stats :unchanged)
                  (setq parsed (1+ parsed))))
            (error
             (message "Orgwise: skipped %s (%s)" file (error-message-string err)))))))
    (let ((dropped-missing (orgwise--drop-absent-files files)))
      (setq missing (+ missing dropped-missing))
      (when (or journal-changed
                (not (equal (orgwise--journal-fingerprint)
                            orgwise--loaded-journal-fingerprint)))
        (let ((orgwise--in-journal-sync t))
          (orgwise--replay-journal))
        (setq journal-changed t))
      (when (or journal-changed
                (> parsed 0)
                (> missing 0)
                (/= (hash-table-count orgwise--files) before-file-count))
        (orgwise--save)))
    (list :files (length files)
          :highlights (orgwise--active-count)
          :new new
          :updated updated
          :missing missing
          :parsed parsed)))

(defun orgwise--maybe-sync-before-open ()
  "Sync journals and, when `orgwise-sync-before-open' is non-nil, Org files."
  (if (and (boundp 'orgwise-sync-before-open) orgwise-sync-before-open)
      (orgwise-sync-freshness)
    (orgwise--ensure)
    (orgwise--sync-journal)))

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
      (let* ((rv (or (gethash id orgwise--reviews)
                     (orgwise--new-review (plist-get hl :first-seen))))
             (file-tags (plist-get hl :file-tags))
             (heading-tags (plist-get hl :heading-tags))
             (review-tags (plist-get rv :tags))
             (tags (orgwise--uniq (append file-tags heading-tags review-tags)))
             (color (plist-get hl :color))
             (skey (or (plist-get hl :source-key)
                       (orgwise-source-key hl (plist-get hl :file))))
             (tuning (orgwise--highlight-tuning-raw
                      (list :source-key skey :color color :tags tags))))
        (list :id id
              :text (plist-get hl :text)
              :color color
              :color-role (orgwise-color-role-label color)
              :note (plist-get hl :note)
              :source-title (plist-get hl :source-title)
              :source-url (plist-get hl :source-url)
              :source-key skey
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
              :tags tags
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
              :hotd-count (or (plist-get rv :hotd-count) 0)
              :tuning tuning
              :promoted-to (copy-sequence (gethash id orgwise--promotions)))))))

(defun orgwise--all-public (&optional include-missing include-pruned)
  "Return public plists of every highlight.
Missing highlights are omitted unless INCLUDE-MISSING is non-nil.
Pruned and relinked highlights are omitted unless INCLUDE-PRUNED
is non-nil."
  (let (out)
    (maphash (lambda (id hl)
               (when (and (or include-pruned (not (gethash id orgwise--pruned)))
                          (or include-missing (not (plist-get hl :missing))))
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
        (include-missing (plist-get filters :include-missing))
        (include-pruned (plist-get filters :include-pruned)))
    (cl-remove-if-not
     (lambda (hl)
       (and (or include-muted (not (plist-get hl :muted)))
            (or include-missing (not (plist-get hl :missing)))
            (orgwise--filter-p hl filters)))
     (orgwise--all-public include-missing include-pruned))))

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
               (and due
                    (not (string-lessp date due))
                    (not (orgwise-tuning-excluded-p hl)))))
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

(defun orgwise--consult-preview-state (alist)
  "Return a Consult `:state' preview function for highlight ALIST.
ALIST maps completion candidate strings to highlight ids."
  (let ((orig-win (selected-window))
        (orig-buf (current-buffer))
        (orig-pt (point))
        (temp-bufs nil))
    (lambda (action cand)
      (pcase action
        ('setup
         (setq orig-win (selected-window)
               orig-buf (current-buffer)
               orig-pt (point)
               temp-bufs nil))
        ('preview
         (when (stringp cand)
           (let* ((id (cdr (assoc (substring-no-properties cand) alist)))
                  (hl (and id (orgwise--public id)))
                  (file (and hl (plist-get hl :file))))
             (when (and file (file-exists-p file))
               (let* ((existing (find-buffer-visiting file))
                      (buf (or existing (find-file-noselect file t))))
                 (unless existing
                   (cl-pushnew buf temp-bufs :test #'eq))
                 (when (window-live-p orig-win)
                   (set-window-buffer orig-win buf))
                 (with-current-buffer buf
                   (orgwise--goto-highlight hl)
                   (when (window-live-p orig-win)
                     (set-window-point orig-win (point)))))))))
        ((or 'exit 'return)
         (when (and (window-live-p orig-win) (buffer-live-p orig-buf))
           (set-window-buffer orig-win orig-buf)
           (set-window-point orig-win orig-pt))
         (dolist (buf temp-bufs)
           (when (buffer-live-p buf)
             (kill-buffer buf)))
         (setq temp-bufs nil))))))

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
                              :sort nil
                              :state (orgwise--consult-preview-state alist))
             (completing-read (or prompt "Highlight: ") alist nil t))))
      (cdr (assoc (substring-no-properties choice) alist)))))

;;;###autoload
(defun orgwise-search ()
  "Jump to a highlight chosen with completion.
Uses Consult when `consult--read' is available, otherwise
`completing-read'."
  (interactive)
  (orgwise--maybe-sync-before-open)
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
  (let ((found (orgwise--locate-highlight hl))
        (pos (plist-get hl :position))
        (text (plist-get hl :text)))
    (if found
        (goto-char (plist-get found :beg))
      (goto-char (point-min))
      (unless (orgwise--search-highlight text)
        (when (integerp pos)
          (goto-char (min (max pos (point-min)) (point-max))))
        (unless (and text (looking-at (regexp-quote (substring text 0 (min 20 (length text))))))
          (when (plist-get hl :line)
            (goto-char (point-min))
            (forward-line (1- (plist-get hl :line))))))))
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
NOTE nil or empty removes the note.  Validates NOTE via
`orgwise-validate-note'."
  (let ((note-text (orgwise-validate-note note))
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
        (when (file-exists-p file)
          (insert-file-contents file))
        (let ((before (buffer-string)))
          (funcall fn)
          (unless (equal before (buffer-string))
            (let ((coding-system-for-write 'utf-8-unix))
              (write-region (point-min) (point-max) file nil 'silent))))))))

(defun orgwise--update-highlight-in-file (id missing-msg edit-fn update-fn)
  "Update highlight ID in its Org source file and refresh the cache.
MISSING-MSG is signalled when highlight ID is currently Missing.
EDIT-FN is called with the located link plist inside the source buffer.
UPDATE-FN is called with a copy of the stored highlight plist and must
return the updated plist.  Returns the updated public highlight plist."
  (orgwise--ensure)
  (let ((hl (gethash id orgwise--highlights)))
    (unless hl (user-error "Unknown highlight: %s" id))
    (when (plist-get hl :missing)
      (user-error "%s" missing-msg))
    (let ((file (plist-get hl :file)))
      (unless (and file (file-exists-p file))
        (user-error "Source file is missing: %s" file))
      (let ((visiting (find-buffer-visiting file))
            (orgwise--inhibit-auto-index t))
        (orgwise--edit-file
         file
         (lambda ()
           (let ((found (orgwise--locate-highlight hl)))
             (unless found
               (user-error "Could not find the highlight text in %s" file))
             (funcall edit-fn found))))
        (if (and visiting (not orgwise-save-notes))
            (progn
              (puthash id (funcall update-fn (copy-sequence hl)) orgwise--highlights)
              (let ((cached (gethash file orgwise--files)))
                (when cached
                  (setq cached (plist-put cached :hash nil))
                  (puthash file cached orgwise--files))))
          (orgwise--index-file file t)))
      (orgwise--save)
      (orgwise--public id))))

;;;###autoload
(defun orgwise-set-note (id note)
  "Set the note of highlight ID to NOTE and update the Org source.
NOTE nil or an empty string removes an existing note.  Return the
updated public plist.  The highlight id does not change."
  (let ((clean (orgwise-validate-note note)))
    (orgwise--update-highlight-in-file
     id
     "Cannot edit note of a Missing highlight; re-link it first"
     (lambda (found) (orgwise--replace-note found clean))
     (lambda (copy) (plist-put copy :note clean)))))

(defun orgwise--journal-file-fingerprint (file)
  "Return the fingerprint tuple (BASENAME SIZE MTIME) for journal FILE."
  (let ((attrs (file-attributes file)))
    (list (file-name-nondirectory file)
          (and attrs (file-attribute-size attrs))
          (and attrs (float-time (file-attribute-modification-time attrs))))))

(defun orgwise--journal-fingerprint (&optional files)
  "Return a deterministic fingerprint of journal FILES in `events/'.
When FILES is nil, uses `orgwise--journal-files'."
  (mapcar #'orgwise--journal-file-fingerprint
          (or files (orgwise--journal-files))))

(defun orgwise--record-journal-file-fingerprint (file)
  "Update only FILE's entry in `orgwise--loaded-journal-fingerprint'."
  (let* ((entry (orgwise--journal-file-fingerprint file))
         (name (car entry))
         (rest (cl-remove name orgwise--loaded-journal-fingerprint
                          :key #'car :test #'equal)))
    (setq orgwise--loaded-journal-fingerprint
          (sort (cons entry rest)
                (lambda (a b) (string-lessp (car a) (car b)))))))

(defun orgwise--hash-to-alist (table)
  "Return hash TABLE as an alist."
  (let (out)
    (maphash (lambda (k v) (push (cons k v) out)) table)
    out))

(defun orgwise--state-alist ()
  "Return the in-memory store and local cache as a readable plist."
  (let (highlights reviews files)
    (maphash (lambda (_id hl) (push hl highlights)) orgwise--highlights)
    (maphash (lambda (id rv) (push (plist-put (copy-sequence rv) :id id) reviews))
             orgwise--reviews)
    (maphash (lambda (_file info) (push info files)) orgwise--files)
    (list :version orgwise--cache-version
          :package orgwise-version
          :saved (orgwise--timestamp)
          :journal-fingerprint orgwise--loaded-journal-fingerprint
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
          :hotd orgwise--hotd
          :tuning (orgwise--hash-to-alist orgwise--tuning)
          :promotions (orgwise--hash-to-alist orgwise--promotions)
          :pruned (hash-table-keys orgwise--pruned)
          :relinks (orgwise--hash-to-alist orgwise--relinks)
          :aliases (orgwise--hash-to-alist orgwise--aliases))))

(defun orgwise--save ()
  "Write the local rebuildable cache to disk atomically."
  (let* ((dir (orgwise-store-directory))
         (file (orgwise-cache-file))
         (tmp (concat file ".tmp"))
         (print-length nil)
         (print-level nil)
         (print-circle nil)
         (coding-system-for-write 'utf-8-unix))
    (make-directory dir t)
    (with-temp-file tmp
      (insert ";;; Orgwise local cache.  Safe to delete; rebuilt from Org files and events/.\n")
      (pp (orgwise--state-alist) (current-buffer)))
    (rename-file tmp file t)))

(defun orgwise--install-state (data)
  "Replace the in-memory store with DATA, a plist read from disk."
  (orgwise--reset-state)
  (setq orgwise--reviewed-days (plist-get data :reviewed-days)
        orgwise--hotd (plist-get data :hotd)
        orgwise--loaded-journal-fingerprint (plist-get data :journal-fingerprint))
  (dolist (info (plist-get data :files))
    (when (plist-get info :file)
      (puthash (plist-get info :file) info orgwise--files)))
  (dolist (hl (plist-get data :highlights))
    (when (plist-get hl :id)
      (puthash (plist-get hl :id) hl orgwise--highlights)))
  (dolist (rv (plist-get data :reviews))
    (when (plist-get rv :id)
      (puthash (plist-get rv :id) rv orgwise--reviews)))
  (dolist (cell (plist-get data :tuning))
    (puthash (car cell) (cdr cell) orgwise--tuning))
  (dolist (cell (plist-get data :promotions))
    (puthash (car cell) (cdr cell) orgwise--promotions))
  (dolist (id (plist-get data :pruned))
    (puthash id t orgwise--pruned))
  (dolist (cell (plist-get data :relinks))
    (puthash (car cell) (cdr cell) orgwise--relinks))
  (dolist (cell (plist-get data :aliases))
    (puthash (car cell) (cdr cell) orgwise--aliases))
  (setq orgwise--loaded t))

(defun orgwise--migrate-v1-store ()
  "Migrate a v0.1.0 `store.eld' into the per-host event journal and cache.
Returns non-nil when migration was performed."
  (let ((v1-file (orgwise-store-file))
        (events-dir (orgwise-events-directory)))
    (when (and (file-readable-p v1-file)
               (not (file-directory-p events-dir)))
      (condition-case err
          (let ((data (with-temp-buffer
                        (insert-file-contents v1-file)
                        (goto-char (point-min))
                        (read (current-buffer)))))
            (if (and (listp data) (eq (plist-get data :version) orgwise--store-version))
                (progn
                  (orgwise--install-state data)
                  (orgwise-journal-append
                   'baseline
                   :reviews (plist-get data :reviews)
                   :reviewed-days (plist-get data :reviewed-days)
                   :hotd (plist-get data :hotd))
                  (rename-file v1-file (concat v1-file ".v1.bak") t)
                  t)
              (orgwise--quarantine v1-file "unsupported")
              (message "Orgwise: %s has an unsupported store version; starting empty" v1-file)
              nil))
        (error
         (orgwise--quarantine v1-file "bad")
         (message "Orgwise: could not read %s (%s); starting empty"
                  v1-file (error-message-string err))
         nil)))))

(defun orgwise--load ()
  "Read the local cache and replay any new Journal Events.
Migrates a legacy v0.1.0 `store.eld' automatically when no
`events/' directory exists yet.  A corrupt cache file is renamed
aside and rebuilt from events."
  (unless (orgwise--migrate-v1-store)
    (let ((cache (orgwise-cache-file))
          (loaded-cache nil))
      (when (file-readable-p cache)
        (condition-case err
            (let ((data (with-temp-buffer
                          (insert-file-contents cache)
                          (goto-char (point-min))
                          (read (current-buffer)))))
              (if (and (listp data) (eq (plist-get data :version) orgwise--cache-version))
                  (progn
                    (orgwise--install-state data)
                    (setq loaded-cache data))
                (orgwise--quarantine cache "unsupported")
                (message "Orgwise: %s has an unsupported cache version; rebuilding" cache)))
          (error
           (orgwise--quarantine cache "bad")
           (message "Orgwise: could not read %s (%s); rebuilding"
                    cache (error-message-string err)))))
      (let ((fp (orgwise--journal-fingerprint)))
        (cond
         ((and loaded-cache (equal (plist-get loaded-cache :journal-fingerprint) fp))
          nil)
         (fp
          (unless loaded-cache
            ;; Pre-load identity alias events before reconciling Org files so
            ;; edited highlights resolve immediately to their canonical IDs,
            ;; and rebuild highlights before replaying grade events so
            ;; Frequency Tuning multipliers resolve accurately.
            (let ((orgwise--in-journal-sync t))
              (orgwise--preload-aliases)
              (setq orgwise--loaded t)
              (dolist (file (orgwise--collect-files))
                (condition-case err
                    (orgwise--index-file file t)
                  (error
                   (message "Orgwise: skipped %s (%s)"
                            file (error-message-string err)))))))
          (orgwise--replay-journal)
          (orgwise--save)))))))

(defun orgwise--quarantine (file reason)
  "Rename FILE to a sidecar ending in REASON so it is not loaded again."
  (let ((dest (concat file "." reason)))
    (ignore-errors (rename-file file dest t))))

;;; Event-sourced per-host journal

(defun orgwise--journal-files ()
  "Return sorted absolute paths of all per-host journal files."
  (let ((dir (orgwise-events-directory)))
    (when (file-directory-p dir)
      (sort
       (cl-remove-if-not
        (lambda (f)
          (let ((name (file-name-nondirectory f)))
            (and (file-regular-p f)
                 (file-readable-p f)
                 (string-suffix-p ".eld" name)
                 (not (string-prefix-p "." name))
                 (not (string-prefix-p "#" name))
                 (not (string-suffix-p "~" name)))))
        (directory-files dir t))
       #'string-lessp))))

(defun orgwise--read-journal-file (file)
  "Read all event sexps from journal FILE, returning a list of plists."
  (let (events)
    (when (file-readable-p file)
      (with-temp-buffer
        (insert-file-contents file)
        (goto-char (point-min))
        (condition-case nil
            (while t
              (let ((ev (read (current-buffer))))
                (when (listp ev)
                  (push ev events))))
          (end-of-file nil))))
    (nreverse events)))

(defun orgwise--event-less-p (a b)
  "Return non-nil when event A sorts before event B.
Ordering is deterministic by (timestamp, host, seq)."
  (let ((ta (or (plist-get a :ts) ""))
        (tb (or (plist-get b :ts) "")))
    (if (not (string= ta tb))
        (string-lessp ta tb)
      (let ((ha (or (plist-get a :host) ""))
            (hb (or (plist-get b :host) "")))
        (if (not (string= ha hb))
            (string-lessp ha hb)
          (< (or (plist-get a :seq) 0)
             (or (plist-get b :seq) 0)))))))

(defun orgwise--read-all-events (&optional files)
  "Read and sort all Journal Events across host FILES.
When FILES is nil, uses `orgwise--journal-files'."
  (let (all)
    (clrhash orgwise--host-seqs)
    (dolist (file (or files (orgwise--journal-files)))
      (dolist (ev (orgwise--read-journal-file file))
        (let ((host (plist-get ev :host))
              (seq (plist-get ev :seq)))
          (when (and (stringp host) (integerp seq))
            (puthash host (max seq (gethash host orgwise--host-seqs 0))
                     orgwise--host-seqs)))
        (push ev all)))
    (sort all #'orgwise--event-less-p)))

(defun orgwise--resolve-undone-ids (events)
  "Return a hash table of event ids cancelled by active undo events in EVENTS."
  (let ((undone (make-hash-table :test #'equal)))
    (dolist (ev (reverse events))
      (when (and (eq (plist-get ev :type) 'undo)
                 (not (gethash (plist-get ev :id) undone)))
        (let ((target (plist-get ev :target)))
          (when target
            (puthash target t undone)))))
    undone))

(defun orgwise--bump-review-day (date)
  "Increment the review count for DATE in `orgwise--reviewed-days'."
  (let ((cell (assoc date orgwise--reviewed-days)))
    (if cell
        (setcdr cell (1+ (cdr cell)))
      (push (cons date 1) orgwise--reviewed-days))))

(defun orgwise--apply-event (event)
  "Apply one active journal EVENT to in-memory projected state."
  (let ((type (plist-get event :type)))
    (pcase type
      ('baseline
       (setq orgwise--reviewed-days
             (mapcar (lambda (c) (cons (car c) (cdr c)))
                     (plist-get event :reviewed-days))
             orgwise--hotd (copy-sequence (plist-get event :hotd)))
       (dolist (rv (plist-get event :reviews))
         (let ((id (orgwise--resolve-hid (plist-get rv :id))))
           (when id
             (puthash id (copy-sequence rv) orgwise--reviews)))))
      ('grade
       (let* ((id (orgwise--resolve-hid (plist-get event :hid)))
              (grade (plist-get event :grade))
              (date (plist-get event :date))
              (card (or (gethash id orgwise--reviews)
                        (orgwise--new-review date)))
              (pub (and id (orgwise--public id)))
              (mult (and pub (plist-get (orgwise--highlight-tuning-raw pub) :multiplier))))
         (unless (fboundp 'orgwise-sm2-apply)
           (require 'orgwise-review))
         (puthash id (orgwise-sm2-apply card grade date mult) orgwise--reviews)
         (orgwise--bump-review-day date)))
      ('mute
       (let* ((id (orgwise--resolve-hid (plist-get event :hid)))
              (card (copy-sequence
                     (or (gethash id orgwise--reviews)
                         (orgwise--new-review (orgwise--first-seen id))))))
         (setq card (plist-put card :muted t))
         (puthash id card orgwise--reviews)))
      ('unmute
       (let* ((id (orgwise--resolve-hid (plist-get event :hid)))
              (card (copy-sequence
                     (or (gethash id orgwise--reviews)
                         (orgwise--new-review (orgwise--first-seen id))))))
         (setq card (plist-put card :muted nil))
         (puthash id card orgwise--reviews)))
      ('tag-add
       (let* ((id (orgwise--resolve-hid (plist-get event :hid)))
              (tag (plist-get event :tag))
              (card (copy-sequence
                     (or (gethash id orgwise--reviews)
                         (orgwise--new-review (orgwise--first-seen id)))))
              (tags (orgwise--uniq (append (plist-get card :tags) (list tag)))))
         (setq card (plist-put card :tags tags))
         (puthash id card orgwise--reviews)))
      ('tag-remove
       (let* ((id (orgwise--resolve-hid (plist-get event :hid)))
              (tag (plist-get event :tag))
              (card (copy-sequence
                     (or (gethash id orgwise--reviews)
                         (orgwise--new-review (orgwise--first-seen id)))))
              (tags (cl-remove tag (plist-get card :tags) :test #'equal)))
         (setq card (plist-put card :tags tags))
         (puthash id card orgwise--reviews)))
      ('tune
       (let ((key (cons (plist-get event :scope) (plist-get event :target)))
             (level (plist-get event :level)))
         (if (or (null level) (eq level 'normal))
             (remhash key orgwise--tuning)
           (puthash key level orgwise--tuning))))
      ('hotd-pick
       (let* ((date (plist-get event :date))
              (id (orgwise--resolve-hid (plist-get event :hid)))
              (card (copy-sequence
                     (or (gethash id orgwise--reviews)
                         (orgwise--new-review (orgwise--first-seen id date))))))
         (setq orgwise--hotd (list :date date :id id))
         (setq card (plist-put card :hotd-count
                               (1+ (or (plist-get card :hotd-count) 0))))
         (setq card (plist-put card :last-hotd date))
         (puthash id card orgwise--reviews)))
      ('promote
       (let* ((id (orgwise--resolve-hid (plist-get event :hid)))
              (target (plist-get event :target))
              (existing (gethash id orgwise--promotions)))
         (when target
           (puthash id (orgwise--uniq (append existing (list target)))
                    orgwise--promotions))))
      ('relink
       (let* ((from (orgwise--resolve-hid (plist-get event :from)))
              (to (orgwise--resolve-hid (plist-get event :to)))
              (old-schedule (and from (gethash from orgwise--reviews)))
              (new-schedule (and to (gethash to orgwise--reviews)))
              (old-promos (and from (gethash from orgwise--promotions)))
              (new-promos (and to (gethash to orgwise--promotions))))
         (when (and from to (not (equal from to)))
           (let ((merged (orgwise--merge-review-schedules old-schedule new-schedule)))
             (when merged
               (puthash to merged orgwise--reviews)))
           (when (or old-promos new-promos)
             (puthash to (orgwise--uniq (append old-promos new-promos))
                      orgwise--promotions))
           (when (equal (plist-get orgwise--hotd :id) from)
             (setq orgwise--hotd (plist-put (copy-sequence orgwise--hotd) :id to)))
           (puthash from t orgwise--pruned)
           (puthash from to orgwise--relinks))))
      ('alias
       (let ((hid (plist-get event :hid))
             (hash (plist-get event :hash)))
         (when (and (stringp hid) (stringp hash) (not (equal hid hash)))
           (puthash hash hid orgwise--aliases)
           (orgwise--reconcile-aliased-highlights))))
      ('prune
       (let ((id (plist-get event :hid)))
         (when id
           (puthash id t orgwise--pruned))))
      ('undo nil))))

(defun orgwise--load-active-aliases (events undone)
  "Populate `orgwise--aliases' from active `alias' events in EVENTS.
UNDONE is a hash table of undone event ids to skip."
  (dolist (ev events)
    (when (and (eq (plist-get ev :type) 'alias)
               (not (gethash (plist-get ev :id) undone)))
      (let ((hid (plist-get ev :hid))
            (hash (plist-get ev :hash)))
        (when (and (stringp hid) (stringp hash) (not (equal hid hash)))
          (puthash hash hid orgwise--aliases))))))

(defun orgwise--preload-aliases ()
  "Populate `orgwise--aliases' from active alias events in `events/'."
  (let* ((events (orgwise--read-all-events))
         (undone (orgwise--resolve-undone-ids events)))
    (clrhash orgwise--aliases)
    (orgwise--load-active-aliases events undone)))

(defun orgwise--replay-journal ()
  "Replay all per-host Journal Events into in-memory projected state."
  (let* ((files (orgwise--journal-files))
         (fp (orgwise--journal-fingerprint files))
         (events (orgwise--read-all-events files))
         (undone (orgwise--resolve-undone-ids events)))
    (orgwise--reset-projected-state)
    (orgwise--load-active-aliases events undone)
    (orgwise--reconcile-aliased-highlights)
    (dolist (ev events)
      (unless (or (gethash (plist-get ev :id) undone)
                  (eq (plist-get ev :type) 'alias))
        (orgwise--apply-event ev)))
    (maphash (lambda (id hl)
               (unless (or (gethash id orgwise--reviews)
                           (gethash id orgwise--pruned))
                 (puthash id (orgwise--new-review
                              (or (plist-get hl :first-seen) (orgwise-today)))
                          orgwise--reviews)))
             orgwise--highlights)
    (setq orgwise--loaded-journal-fingerprint fp)))

(defun orgwise--sync-journal (&optional no-save)
  "Replay per-host journals when `events/' changed since the last replay.
Saves the local cache after a replay unless NO-SAVE is non-nil.
Return non-nil when a replay was performed."
  (orgwise--ensure)
  (unless orgwise--in-journal-sync
    (let ((fp (orgwise--journal-fingerprint)))
      (unless (equal fp orgwise--loaded-journal-fingerprint)
        (let ((orgwise--in-journal-sync t))
          (orgwise--replay-journal)
          (unless no-save
            (orgwise--save)))
        t))))

(defun orgwise--next-seq (host)
  "Return the next sequence number for HOST."
  (let ((cur (gethash host orgwise--host-seqs)))
    (unless cur
      (let ((max-seq 0))
        (dolist (ev (orgwise--read-journal-file (orgwise-host-journal-file host)))
          (let ((s (plist-get ev :seq)))
            (when (and (integerp s) (> s max-seq))
              (setq max-seq s))))
        (setq cur max-seq)))
    (let ((next (1+ cur)))
      (puthash host next orgwise--host-seqs)
      next)))

(defvar orgwise--last-event-id nil
  "Id of the most recently appended Journal Event.")

(defun orgwise--journal-append-raw (type payload &optional no-save)
  "Append a Journal Event of TYPE with PAYLOAD plist to this host's log.
Replays any newly arrived remote journals first so remote events are
never skipped or poisoned in the cache fingerprint.  Updates projected
state and saves the local cache unless NO-SAVE is non-nil.  Return the
event plist."
  (unless orgwise--in-journal-sync
    (orgwise--sync-journal t))
  (let* ((host (orgwise--host-id))
         (seq (orgwise--next-seq host))
         (event (append (list :id (format "%s:%d" host seq)
                              :type type
                              :ts (orgwise--timestamp)
                              :host host
                              :seq seq)
                        payload))
         (dir (orgwise-events-directory))
         (file (orgwise-host-journal-file host))
         (print-length nil)
         (print-level nil)
         (print-circle nil)
         (coding-system-for-write 'utf-8-unix))
    (make-directory dir t)
    (write-region (concat (prin1-to-string event) "\n") nil file t 'silent)
    (setq orgwise--last-event-id (plist-get event :id))
    (if (eq type 'undo)
        (orgwise--replay-journal)
      (orgwise--apply-event event)
      (orgwise--record-journal-file-fingerprint file))
    (unless no-save
      (orgwise--save))
    event))

(defun orgwise-journal-append (type &rest payload)
  "Append an immutable Journal Event of TYPE with PAYLOAD to this host's log.
Updates projected state and saves the local cache.  Return the event plist."
  (orgwise--journal-append-raw type payload nil))

(defun orgwise-undo (event-id)
  "Append a compensating undo Journal Event for EVENT-ID and replay state."
  (orgwise--ensure)
  (orgwise-journal-append 'undo :target event-id))

(defun orgwise--normalize-tuning-target (scope target)
  "Validate and normalize TARGET for Frequency Tuning SCOPE.
SCOPE must be `source', `tag' or `color'."
  (unless (memq scope '(source tag color))
    (user-error "Unknown tuning scope: %s" scope))
  (unless (and (stringp target) (not (string-empty-p (string-trim target))))
    (user-error "Tuning target must be a non-empty string: %S" target))
  (let ((trimmed (string-trim target)))
    (if (eq scope 'color)
        (orgwise-resolve-color trimmed)
      trimmed)))

(defun orgwise--tuning-level-multiplier (level)
  "Return the numeric multiplier for tuning LEVEL, or nil for exclusion."
  (let ((table (if (boundp 'orgwise-tuning-multipliers)
                   orgwise-tuning-multipliers
                 '((more . 0.5) (normal . 1.0) (less . 2.0) (never . nil)))))
    (if (or (null level) (eq level 'normal))
        1.0
      (let ((cell (assq level table)))
        (if cell
            (and (numberp (cdr cell)) (float (cdr cell)))
          1.0)))))

(defun orgwise--clamp-multiplier (mult)
  "Clamp numeric multiplier MULT to `orgwise-tuning-clamp'."
  (let* ((bounds (if (and (boundp 'orgwise-tuning-clamp)
                          (consp orgwise-tuning-clamp))
                     orgwise-tuning-clamp
                   '(0.25 . 4.0)))
         (lo (float (car bounds)))
         (hi (float (cdr bounds))))
    (min hi (max lo (float mult)))))

;;;###autoload
(defun orgwise-tune (scope target level)
  "Set Frequency Tuning for SCOPE and TARGET to LEVEL.
SCOPE is `source', `tag' or `color'.  LEVEL is `more', `normal',
`less', `never' or nil (reset to `normal').  Persists a path-free
`tune' Journal Event and returns the event plist."
  (orgwise--ensure)
  (let ((norm (orgwise--normalize-tuning-target scope target))
        (lvl (or level 'normal)))
    (unless (memq lvl '(more normal less never))
      (user-error "Unknown tuning level: %s" lvl))
    (orgwise-journal-append 'tune :scope scope :target norm :level lvl)))

(defun orgwise-tuning-level (scope target)
  "Return the Frequency Tuning level for SCOPE and TARGET.
Returns `normal' when no override is stored."
  (orgwise--ensure)
  (let ((norm (orgwise--normalize-tuning-target scope target)))
    (or (gethash (cons scope norm) orgwise--tuning) 'normal)))

(defun orgwise--highlight-tuning-raw (hl)
  "Compute the effective Frequency Tuning plist for highlight plist HL.
Returns `(:excluded BOOL :multiplier FLOAT-OR-NIL)'."
  (let* ((skey (or (plist-get hl :source-key)
                   (orgwise-source-key hl (plist-get hl :file))))
         (color (orgwise-resolve-color (plist-get hl :color)))
         (tags (plist-get hl :tags))
         (levels (list (gethash (cons 'source skey) orgwise--tuning)
                       (gethash (cons 'color color) orgwise--tuning)))
         (excluded nil)
         (mult (orgwise-color-role-multiplier color)))
    (dolist (tag tags)
      (push (gethash (cons 'tag tag) orgwise--tuning) levels))
    (dolist (lvl levels)
      (when (and lvl (not (eq lvl 'normal)))
        (let ((m (orgwise--tuning-level-multiplier lvl)))
          (if (null m)
              (setq excluded t)
            (setq mult (* mult m))))))
    (if excluded
        (list :excluded t :multiplier nil)
      (list :excluded nil :multiplier (orgwise--clamp-multiplier mult)))))

(defun orgwise-highlight-tuning (hl)
  "Return the effective Frequency Tuning plist for HL.
HL may be a highlight plist or a highlight id string."
  (orgwise--ensure)
  (let ((plist (if (stringp hl) (orgwise--public hl) hl)))
    (when plist
      (orgwise--highlight-tuning-raw plist))))

(defun orgwise-tuning-excluded-p (hl)
  "Return non-nil when HL is excluded from review by a `never' tuning rule."
  (and (plist-get (orgwise-highlight-tuning hl) :excluded) t))

(defun orgwise-effective-multiplier (hl)
  "Return the clamped Frequency Tuning multiplier for HL, or nil if excluded."
  (plist-get (orgwise-highlight-tuning hl) :multiplier))

(provide 'orgwise-index)

;; Local Variables:
;; package-lint-main-file: "orgwise.el"
;; End:

;;; orgwise-index.el ends here
