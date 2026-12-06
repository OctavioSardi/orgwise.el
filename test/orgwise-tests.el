;;; orgwise-tests.el --- ERT tests for Orgwise -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'ert)
(require 'orgwise)

(defvar org-clipper-color-labels)

(defvar orgwise-test-root
  (expand-file-name
   ".."
   (file-name-directory (or load-file-name (buffer-file-name))))
  "Directory that contains the Orgwise sources.")

(defmacro orgwise-with-temp-home (&rest body)
  "Evaluate BODY with a temporary Org directory and store."
  (declare (indent 0) (debug t))
  `(let* ((root (make-temp-file "orgwise-test" t))
          (org-dir (expand-file-name "org" root))
          (orgwise-directory (expand-file-name "store" root))
          (orgwise-directories (list org-dir))
          (orgwise-files nil)
          (orgwise-inject-ids nil)
          (orgwise-skip-archived t)
          (orgwise-review-limit 20)
          (orgwise-review-new-limit 20)
          (orgwise-rematch-threshold 0.82)
          (orgwise-import-directory (expand-file-name "orgwise-imports" org-dir))
          (orgwise-import-style 'flow)
          (orgwise-kindle-color "yellow")
          (orgwise-kindle-note-color "blue")
          (orgwise-host-id "test-host")
          (orgwise-now-function nil)
          (org-directory org-dir)
          (was-auto-index orgwise-auto-index-mode))
     (make-directory org-dir t)
     (unwind-protect
         (progn
           (orgwise--reset-state)
           ,@body)
       (orgwise-auto-index-mode (if was-auto-index 1 -1))
       (orgwise--reset-state)
       (delete-directory root t))))

(defun orgwise-test-write (name contents)
  "Write CONTENTS to NAME under the temporary Org directory."
  (let ((file (expand-file-name name (car orgwise-directories))))
    (make-directory (file-name-directory file) t)
    (let ((coding-system-for-write 'utf-8-unix))
      (write-region contents nil file nil 'silent))
    file))

(defun orgwise-test-find (text)
  "Return the indexed highlight whose text is TEXT."
  (cl-find text (orgwise-highlights :include-muted t :include-missing t)
           :key (lambda (hl) (plist-get hl :text))
           :test #'equal))

(defun orgwise-test-fixture (name)
  "Return the path of test fixture NAME."
  (expand-file-name name (expand-file-name "test/fixtures" orgwise-test-root)))

(ert-deftest orgwise-parse-link-and-note ()
  (let ((hls (orgwise-parse-string
              "#+title: T\n\nSee [[hl:green][extensible editor]][fn:: core].\n")))
    (should (= (length hls) 1))
    (should (equal (plist-get (car hls) :text) "extensible editor"))
    (should (equal (plist-get (car hls) :color) "green"))
    (should (equal (plist-get (car hls) :note) "core"))
    (should (equal (plist-get (car hls) :source-title) "T"))))

(ert-deftest orgwise-parse-colours-aliases-and-legacy-red ()
  (let* ((hls (orgwise-parse-string
               (concat "[[hl:red][legacy]] "
                       "[[hl:idea][labelled]] "
                       "[[hl:PINK][pretty]] "
                       "[[hl:][blank colour]]\n")))
         (by (lambda (text)
               (cl-find text hls :key (lambda (hl) (plist-get hl :text))
                        :test #'equal))))
    (should (equal (plist-get (funcall by "legacy") :color) "red"))
    (should (equal (plist-get (funcall by "labelled") :color) "green"))
    (should (equal (plist-get (funcall by "pretty") :color) "purple"))
    (should (equal (plist-get (funcall by "blank colour") :color) "yellow"))))

(ert-deftest orgwise-parse-clipper-label-when-bound ()
  (let ((org-clipper-color-labels '(("aqua" . "sea"))))
    (let ((hls (orgwise-parse-string "[[hl:sea][water]]\n")))
      (should (equal (plist-get (car hls) :color) "aqua")))))

(ert-deftest orgwise-parse-multiline-and-rejects-blank-line ()
  (let ((hls (orgwise-parse-string
              "[[hl:blue][one\ntwo]]\n\n[[hl:blue][nope\n\nspan]]\n")))
    (should (= (length hls) 1))
    (should (equal (plist-get (car hls) :text) "one\ntwo"))))

(ert-deftest orgwise-parse-skips-src-and-archived ()
  (let ((orgwise-skip-archived t)
        (hls (orgwise-parse-string
              (concat "#+begin_src org\n[[hl:yellow][hidden]]\n#+end_src\n\n"
                      "* Real\n[[hl:green][visible]]\n\n"
                      "* Old :ARCHIVE:\n[[hl:red][archived]]\n"))))
    (should (= (length hls) 1))
    (should (equal (plist-get (car hls) :text) "visible"))))

(ert-deftest orgwise-parse-source-metadata ()
  (let* ((hls (orgwise-parse-string
               (concat ":PROPERTIES:\n:ROAM_REFS: https://example.com/essay\n:END:\n"
                       "#+title: Essay\n#+filetags: :reader:clip:\n"
                       "#+source: https://example.com/essay\n\n"
                       "* The article :reading:\n"
                       ":PROPERTIES:\n:URL: https://example.com/essay\n"
                       ":AUTHOR: Ada\n:SITE: example.com\n:END:\n\n"
                       "[[hl:green][from the article]]\n\n"
                       "** Nested\n[[hl:yellow][from the child]]\n\n"
                       "* Other\n:PROPERTIES:\n:URL: https://example.com/other\n:END:\n\n"
                       "[[hl:blue][elsewhere]]\n")))
         (article (cl-find "from the article" hls
                           :key (lambda (hl) (plist-get hl :text)) :test #'equal))
         (child (cl-find "from the child" hls
                         :key (lambda (hl) (plist-get hl :text)) :test #'equal))
         (other (cl-find "elsewhere" hls
                         :key (lambda (hl) (plist-get hl :text)) :test #'equal)))
    (should (equal (plist-get article :source-url) "https://example.com/essay"))
    (should (equal (plist-get article :source-title) "The article"))
    (should (equal (plist-get article :author) "Ada"))
    (should (equal (plist-get article :site) "example.com"))
    (should (member "reader" (plist-get article :file-tags)))
    (should (member "reading" (plist-get article :heading-tags)))
    (should (equal (plist-get child :source-url) "https://example.com/essay"))
    (should (equal (plist-get child :heading) '("The article" "Nested")))
    (should (equal (plist-get other :source-url) "https://example.com/other"))
    (should (equal (plist-get other :source-title) "Other"))))

(ert-deftest orgwise-format-highlight-escapes-link-breakers ()
  (should (equal (orgwise-format-highlight "green" "a]]b]" "n[ote]")
                 "[[hl:green][a]b]][fn:: note]"))
  (should (null (orgwise-format-highlight "green" "   "))))

(ert-deftest orgwise-similarity-and-distance ()
  (should (= (orgwise--levenshtein "kitten" "sitting") 3))
  (should (= (orgwise-similarity "same" "same") 1.0))
  (should (orgwise-similar-enough-p
           "GNU Emacs is an extensible display editor"
           "GNU Emacs is an extensible text editor"))
  (should-not (orgwise-similar-enough-p "a short note" "completely different words here")))

(ert-deftest orgwise-content-hash-is-stable ()
  (let ((a (orgwise-content-hash "Hello  World" "https://example.com" 0))
        (b (orgwise-content-hash "hello world" "https://example.com"))
        (c (orgwise-content-hash "hello world" "https://example.com" 1)))
    (should (equal a b))
    (should-not (equal a c))
    (should (= (length a) 16))))

(ert-deftest orgwise-date-add-calendar ()
  (should (equal (orgwise-date-add "2026-11-28" 0) "2026-11-28"))
  (should (equal (orgwise-date-add "2026-11-28" 6) "2026-12-04"))
  (should (equal (orgwise-date-add "2026-01-01" -1) "2025-12-31"))
  (should (equal (orgwise-date-add "2024-02-28" 1) "2024-02-29"))
  (should (equal (orgwise-date-add "2024-02-29" 1) "2024-03-01")))

(ert-deftest orgwise-sm2-good-hard-again-and-easy ()
  (let ((orgwise-sm2-hard-factor 1.2)
        (orgwise-sm2-easy-bonus 1.3)
        (card (orgwise--new-review "2026-01-01")))
    (setq card (orgwise-sm2-apply card 'good "2026-01-01"))
    (should (= (orgwise--ease-cents (plist-get card :ease)) 250))
    (should (= (plist-get card :repetitions) 1))
    (should (= (plist-get card :interval) 1))
    (should (equal (plist-get card :due) "2026-01-02"))
    (setq card (orgwise-sm2-apply card 'good "2026-01-02"))
    (should (= (plist-get card :repetitions) 2))
    (should (= (plist-get card :interval) 6))
    (should (equal (plist-get card :due) "2026-01-08"))
    (setq card (orgwise-sm2-apply card 'good "2026-01-08"))
    (should (= (plist-get card :interval) 15))
    (should (= (plist-get card :repetitions) 3))
    (setq card (orgwise-sm2-apply card 'again "2026-01-23"))
    (should (= (orgwise--ease-cents (plist-get card :ease)) 196))
    (should (= (plist-get card :repetitions) 0))
    (should (= (plist-get card :interval) 1))
    (should (= (plist-get card :lapses) 1))
    (let ((hard (orgwise--new-review "2026-01-01")))
      (setq hard (orgwise-sm2-apply hard 'hard "2026-01-01"))
      (should (= (orgwise--ease-cents (plist-get hard :ease)) 236))
      (should (= (plist-get hard :interval) 1))
      (setq hard (orgwise-sm2-apply hard 'hard "2026-01-02"))
      (should (= (orgwise--ease-cents (plist-get hard :ease)) 222))
      (should (= (plist-get hard :interval) 3))
      (setq hard (orgwise-sm2-apply hard 'hard "2026-01-05"))
      (should (= (orgwise--ease-cents (plist-get hard :ease)) 208))
      (should (= (plist-get hard :interval) 4)))
    (let ((easy (orgwise--new-review "2026-01-01")))
      (setq easy (orgwise-sm2-apply easy 'easy "2026-01-01"))
      (should (= (orgwise--ease-cents (plist-get easy :ease)) 260))
      (should (= (plist-get easy :interval) 1))
      (setq easy (orgwise-sm2-apply easy 'easy "2026-01-02"))
      (should (= (orgwise--ease-cents (plist-get easy :ease)) 270))
      (should (= (plist-get easy :interval) 8)))
    (let ((floor (list :ease 1.3 :interval 10 :repetitions 4 :lapses 0)))
      (setq floor (orgwise-sm2-apply floor 'again "2026-01-01"))
      (should (= (orgwise--ease-cents (plist-get floor :ease)) 130)))))

(ert-deftest orgwise-index-quickstart-sample ()
  (let ((orgwise-directory (make-temp-file "orgwise-qs" t))
        (orgwise-directories (list (expand-file-name "examples" orgwise-test-root)))
        (orgwise-files nil)
        (orgwise-inject-ids nil))
    (unwind-protect
        (progn
          (orgwise--reset-state)
          (let ((stats (orgwise-index t)))
            (should (>= (plist-get stats :highlights) 7)))
          (let ((hl (orgwise-test-find "extensible, customizable")))
            (should hl)
            (should (equal (plist-get hl :color) "green"))
            (should (equal (plist-get hl :note) "the core idea"))
            (should (equal (plist-get hl :source-url)
                           "https://www.gnu.org/software/emacs/"))
            (should (equal (plist-get hl :source-title) "GNU Emacs"))
            (should (member "reader" (plist-get hl :file-tags)))
            (should (member "emacs" (plist-get hl :tags)))
            (should (stringp (plist-get hl :first-seen))))
          (should (equal (plist-get (orgwise-test-find "labels resolve to colours") :color)
                         "green"))
          (should (equal (plist-get (orgwise-test-find "red still indexes") :color) "red"))
          (let ((other (orgwise-test-find "with its own URL")))
            (should (equal (plist-get other :source-url) "https://example.com/notes"))
            (should (equal (plist-get other :note) "not the Emacs page"))
            (should (equal (plist-get (orgwise-test-find "a working environment") :heading)
                           '("GNU Emacs" "Why it lasts")))))
      (orgwise--reset-state)
      (delete-directory orgwise-directory t))))

(ert-deftest orgwise-index-identity-move-edit-and-delete ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "notes.org"
     (concat "* Essay\n:PROPERTIES:\n:URL: https://example.com/e\n:END:\n\n"
             "GNU Emacs is an [[hl:green][extensible, customizable display editor]].\n\n"
             "Also [[hl:yellow][a second mark]].\n"))
    (orgwise-index t)
    (let* ((hl (orgwise-test-find "extensible, customizable display editor"))
           (id (plist-get hl :id))
           (seen (plist-get hl :first-seen)))
      (should id)
      (orgwise-test-write
       "notes.org"
       (concat "* Essay\n:PROPERTIES:\n:URL: https://example.com/e\n:END:\n\n"
               "Prelude.\n\n"
               "GNU Emacs is an [[hl:green][extensible, customizable text editor]].\n\n"
               "Also [[hl:yellow][a second mark]].\n"))
      (orgwise-index)
      (let ((again (orgwise-test-find "extensible, customizable text editor")))
        (should (equal (plist-get again :id) id))
        (should (equal (plist-get again :first-seen) seen))
        (should (> (plist-get again :position)
                   (plist-get hl :position))))
      (orgwise-test-write
       "notes.org"
       (concat "* Essay\n:PROPERTIES:\n:URL: https://example.com/e\n:END:\n\n"
               "Also [[hl:yellow][a second mark]].\n"))
      (orgwise-index)
      (let ((gone (cl-find id (orgwise-highlights :include-missing t)
                           :key (lambda (h) (plist-get h :id)) :test #'equal)))
        (should (plist-get gone :missing))
        (should-not (cl-find "extensible, customizable text editor"
                             (orgwise-highlights)
                             :key (lambda (h) (plist-get h :text))
                             :test #'equal))))))

(ert-deftest orgwise-index-duplicate-texts-get-distinct-ids ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "dup.org"
     "* T\n:PROPERTIES:\n:URL: https://example.com/d\n:END:\n\n[[hl:blue][same words]] and [[hl:blue][same words]]\n")
    (orgwise-index t)
    (let ((both (cl-remove-if-not
                 (lambda (hl) (equal (plist-get hl :text) "same words"))
                 (orgwise-highlights))))
      (should (= (length both) 2))
      (should-not (equal (plist-get (car both) :id) (plist-get (cadr both) :id))))))

(ert-deftest orgwise-index-skips-unchanged-files-and-exclusions ()
  (orgwise-with-temp-home
    (orgwise-test-write "keep.org" "* T\n[[hl:green][kept]]\n")
    (orgwise-test-write ".git/hidden.org" "* T\n[[hl:red][secret]]\n")
    (orgwise-test-write ".hidden.org" "* T\n[[hl:red][dot]]\n")
    (let ((first (orgwise-index t)))
      (should (= (plist-get first :highlights) 1))
      (should (orgwise-test-find "kept"))
      (should-not (orgwise-test-find "secret")))
    (let ((second (orgwise-index)))
      (should (= (plist-get second :parsed) 0))
      (should (= (plist-get second :highlights) 1)))))

(ert-deftest orgwise-inject-ids-survive-a-rewrite ()
  (orgwise-with-temp-home
    (let ((orgwise-inject-ids t))
      (orgwise-test-write "stamp.org" "* T\n:PROPERTIES:\n:URL: https://example.com/s\n:END:\n\n[[hl:aqua][original wording that is long enough]]\n")
      (orgwise-index t)
      (let ((id (plist-get (orgwise-test-find "original wording that is long enough") :id))
            (file (expand-file-name "stamp.org" (car orgwise-directories))))
        (should (string-match-p "ORGWISE_HIDS" (with-temp-buffer
                                                (insert-file-contents file)
                                                (buffer-string))))
        (orgwise-test-write
         "stamp.org"
         (with-temp-buffer
           (insert-file-contents file)
           (buffer-string)))
        ;; Rewrite the highlight text but keep the stamped property.
        (with-temp-file file
          (insert-file-contents file)
          (goto-char (point-min))
          (search-forward "original wording that is long enough")
          (replace-match "entirely different sentence now"))
        (orgwise-index)
        (let ((hl (orgwise-test-find "entirely different sentence now")))
          (should (equal (plist-get hl :id) id)))))))

(ert-deftest orgwise-set-note-edits-the-file ()
  (orgwise-with-temp-home
    (orgwise-test-write "n.org" "* T\n[[hl:green][marked text]]\n")
    (orgwise-index t)
    (let* ((id (plist-get (orgwise-test-find "marked text") :id))
           (hl (orgwise-set-note id "a note")))
      (should (equal (plist-get hl :note) "a note"))
      (should (equal (plist-get hl :id) id))
      (should (string-match-p "\\[fn:: a note\\]"
                              (with-temp-buffer
                                (insert-file-contents
                                 (expand-file-name "n.org" (car orgwise-directories)))
                                (buffer-string)))))
    (orgwise-index)
    (should (equal (plist-get (orgwise-test-find "marked text") :note) "a note"))))

(ert-deftest orgwise-review-queue-limits-and-streak ()
  (orgwise-with-temp-home
    (let ((orgwise-review-limit 2)
          (orgwise-review-new-limit 1)
          ids)
      (dotimes (i 4)
        (orgwise-test-write (format "r%d.org" i)
                            (format "* T\n[[hl:yellow][card %d]]\n" i)))
      (orgwise-index t)
      (setq ids (mapcar (lambda (hl) (plist-get hl :id)) (orgwise-highlights)))
      (orgwise-grade (car ids) 'good "2026-11-26")
      (orgwise-grade (cadr ids) 'good "2026-11-27")
      (let ((queue (orgwise-review-queue "2026-11-28")))
        (should (= (length queue) 2))
        (should (member (car ids) queue))
        (should (member (cadr ids) queue)))
      (should (= (orgwise-review-streak "2026-11-28") 2))
      (orgwise-grade (car ids) 'good "2026-11-28")
      (should (= (orgwise-review-streak "2026-11-28") 3))
      (should (= (orgwise-due-count "2026-11-28")
                 (length (orgwise-due "2026-11-28"))))
      (should (string-match-p "Orgwise: " (orgwise-agenda-summary "2026-11-28"))))))

(ert-deftest orgwise-mute-removes-from-due ()
  (orgwise-with-temp-home
    (orgwise-test-write "m.org" "* T\n[[hl:purple][mute me]]\n")
    (orgwise-index t)
    (let ((id (plist-get (orgwise-test-find "mute me") :id)))
      (should (orgwise-due))
      (orgwise-mute id)
      (should-not (orgwise-due))
      (orgwise-unmute id)
      (should (orgwise-due))
      (orgwise-add-tag id "review")
      (should (member "review" (plist-get (orgwise-test-find "mute me") :tags))))))

(ert-deftest orgwise-hotd-is-deterministic-and-sticky ()
  (let* ((ids '("alpha" "bravo" "charlie"))
         (date "2026-11-28")
         (first (orgwise-pick-hotd ids date nil))
         (winners (mapcar (lambda (n)
                            (orgwise-pick-hotd
                             ids
                             (format "2026-01-%02d" (1+ n))
                             nil))
                          (number-sequence 0 39))))
    (should (member first ids))
    (should (equal first (orgwise-pick-hotd ids date nil)))
    (should (> (length (delete-dups (copy-sequence winners))) 1))
    (should (= (* 11 (orgwise-hotd-rank first date 0))
               (orgwise-hotd-rank first date 10)))
    (let ((bumped (mapcar (lambda (id)
                            (cons id (if (equal id first) 100000000000 0)))
                          ids)))
      (should-not (equal first (orgwise-pick-hotd ids date bumped)))))
  (orgwise-with-temp-home
    (orgwise-test-write "h.org" "* T\n[[hl:green][first light]] [[hl:blue][second light]]\n")
    (orgwise-index t)
    (let* ((date "2026-11-28")
           (one (orgwise-hotd date))
           (count (plist-get one :hotd-count)))
      (orgwise-test-write "h2.org" "* T\n[[hl:orange][third light arrives later]]\n")
      (orgwise-index)
      (let ((two (orgwise-hotd date)))
        (should (equal (plist-get two :id) (plist-get one :id)))
        (should (= (plist-get two :hotd-count) count)))
      (should (stringp (orgwise-hotd-string date)))
      (should (equal (orgwise-hotd-string date) (orgwise-hotd-string date))))))

(ert-deftest orgwise-store-roundtrip ()
  (orgwise-with-temp-home
    (orgwise-test-write "s.org" "* T\n[[hl:green][persisted]]\n")
    (orgwise-index t)
    (let ((id (plist-get (orgwise-test-find "persisted") :id)))
      (orgwise-grade id 'good "2026-11-01")
      (orgwise--reset-state)
      (orgwise--ensure)
      (should (orgwise-test-find "persisted"))
      (should (equal (plist-get (orgwise-test-find "persisted") :last-review)
                     "2026-11-01")))))

(ert-deftest orgwise-export-json-contains-highlights ()
  (orgwise-with-temp-home
    (orgwise-test-write "j.org" "* T\n[[hl:green][export me]][fn:: noted]\n")
    (orgwise-index t)
    (let* ((dest (expand-file-name "out.json" orgwise-directory))
           (json-object-type 'alist)
           (json-array-type 'list)
           (json-key-type 'string)
           (json-false nil)
           (json-null nil))
      (orgwise-export-json dest)
      (let* ((data (json-read-file dest))
             (hls (cdr (assoc "highlights" data)))
             (one (car hls)))
        (should (equal (cdr (assoc "version" data)) orgwise-version))
        (should (equal (cdr (assoc "text" one)) "export me"))
        (should (equal (cdr (assoc "note" one)) "noted"))
        (should (equal (cdr (assoc "color" one)) "green"))))))

(ert-deftest orgwise-kindle-parser-languages-notes-and-bookmarks ()
  (let* ((raw (with-temp-buffer
                (let ((coding-system-for-read 'utf-8))
                  (insert-file-contents (orgwise-test-fixture "My Clippings.txt")))
                (buffer-string)))
         (parsed (orgwise-kindle-items raw))
         (items (plist-get parsed :items))
         (emacs (cl-find-if (lambda (item)
                              (string-match-p "extensible, customizable"
                                              (plist-get item :text)))
                            items))
         (rosa (cl-find-if (lambda (item)
                             (string-match-p "convulsión" (plist-get item :text)))
                           items))
         (margin (cl-find-if (lambda (item)
                               (string-match-p "margin note" (plist-get item :text)))
                             items))
         (kafka (cl-find-if (lambda (item)
                              (string-match-p "Josef K" (plist-get item :text)))
                            items))
         (nopage (cl-find-if (lambda (item)
                               (string-match-p "no page number" (plist-get item :text)))
                             items)))
    (should emacs)
    (should (equal (plist-get emacs :note) "This is the one-sentence definition."))
    (should (equal (plist-get emacs :author) "Stallman, Richard"))
    (should (equal (plist-get emacs :page) "12"))
    (should (equal (plist-get emacs :location) "245"))
    (should rosa)
    (should (equal (plist-get rosa :note) "Recordar junto al pasaje de la risa."))
    (should (= (length (cl-remove-if-not
                        (lambda (item) (string-match-p "convulsión" (plist-get item :text)))
                        items))
               1))
    (should margin)
    (should (equal (plist-get margin :color) "blue"))
    (should kafka)
    (should (equal (plist-get kafka :page) "3"))
    (should nopage)
    (should (null (plist-get nopage :page)))
    (should-not (cl-find-if (lambda (item) (string-match-p "Bookmark" (plist-get item :text)))
                            items))
    (should (> (plist-get parsed :skipped) 0))))

(ert-deftest orgwise-kindle-import-writes-and-dedups ()
  (orgwise-with-temp-home
    (let ((summary (orgwise-import-kindle (orgwise-test-fixture "My Clippings.txt"))))
      (should (> (plist-get summary :added) 0))
      (should (orgwise-test-find "La risa es la convulsión de la razón."))
      (let ((hl (cl-find-if
                 (lambda (item)
                   (string-match-p "extensible, customizable"
                                   (or (plist-get item :text) "")))
                 (orgwise-highlights))))
        (should hl)
        (should (equal (plist-get hl :note) "This is the one-sentence definition."))
        (should (member "reader" (plist-get hl :file-tags)))
        (should (member "kindle" (plist-get hl :file-tags)))
        (should (string-prefix-p "kindle:" (plist-get hl :source-url)))))
    (let ((again (orgwise-import-kindle (orgwise-test-fixture "My Clippings.txt"))))
      (should (= (plist-get again :added) 0)))))

(ert-deftest orgwise-koreader-lua-json-and-markdown ()
  (let ((lua (orgwise-koreader-parse-file (orgwise-test-fixture "metadata.epub.lua")))
        (json (orgwise-koreader-parse-file (orgwise-test-fixture "koreader.json")))
        (md (orgwise-koreader-parse-file (orgwise-test-fixture "koreader.md"))))
    (should (cl-find "The highlighted sentence." lua
                     :key (lambda (i) (plist-get i :text)) :test #'equal))
    (let ((noted (cl-find "The highlighted sentence." lua
                          :key (lambda (i) (plist-get i :text)) :test #'equal)))
      (should (equal (plist-get noted :note) "a koreader note"))
      (should (equal (plist-get noted :title) "Notes on the Engine"))
      (should (equal (plist-get noted :author) "Ada Lovelace"))
      (should (equal (plist-get noted :chapter) "Chapter I")))
    (should (cl-find "He said \"hello\" and left." lua
                     :key (lambda (i) (plist-get i :text)) :test #'equal))
    (should (cl-find "From the older highlight table." lua
                     :key (lambda (i) (plist-get i :text)) :test #'equal))
    (should-not (cl-find-if (lambda (i) (string-match-p "empty text" (plist-get i :text)))
                            lua))
    (should (cl-find "A JSON highlight." json
                     :key (lambda (i) (plist-get i :text)) :test #'equal))
    (let ((gray (cl-find "Second JSON highlight." json
                         :key (lambda (i) (plist-get i :text)) :test #'equal)))
      (should (equal (plist-get gray :color) "gray"))
      (should (equal (plist-get gray :title) "JSON Export")))
    (should (cl-find "A quoted highlight continued on the next line" md
                     :key (lambda (i) (plist-get i :text)) :test #'equal))
    (let ((quoted (cl-find "A quoted highlight continued on the next line" md
                           :key (lambda (i) (plist-get i :text)) :test #'equal)))
      (should (equal (plist-get quoted :note) "the markdown note"))
      (should (equal (plist-get quoted :title) "Markdown Export"))
      (should (equal (plist-get quoted :author) "Markdown Person")))
    (should (cl-find "Another quoted line" md
                     :key (lambda (i) (plist-get i :text)) :test #'equal))))

(ert-deftest orgwise-koreader-import-directory ()
  (orgwise-with-temp-home
    (let ((summary (orgwise-import-koreader
                    (expand-file-name "test/fixtures" orgwise-test-root))))
      (should (> (plist-get summary :added) 0))
      (should (orgwise-test-find "The highlighted sentence."))
      (should (orgwise-test-find "A JSON highlight."))
      (let ((hl (orgwise-test-find "The highlighted sentence.")))
        (should (member "koreader" (plist-get hl :file-tags)))
        (should (equal (plist-get hl :note) "a koreader note"))))
    (let ((orgwise-import-style 'heading)
          (summary (orgwise-import-koreader (orgwise-test-fixture "koreader.md"))))
      ;; The markdown book is new to heading style only when its file
      ;; does not already exist.  A second import of the same title
      ;; deduplicates.
      (should (= (plist-get summary :added) 0)))))

(ert-deftest orgwise-review-keymap-grades-good ()
  (should (eq (lookup-key orgwise-review-mode-map "g") #'orgwise-review-good))
  (should (eq (lookup-key orgwise-review-mode-map (kbd "SPC")) #'orgwise-review-good))
  (should (eq (lookup-key orgwise-review-mode-map "h") #'orgwise-review-hard))
  (should (eq (lookup-key orgwise-review-mode-map "e") #'orgwise-review-easy))
  (should (eq (lookup-key orgwise-review-mode-map "a") #'orgwise-act))
  (should (eq (lookup-key orgwise-review-mode-map ".") #'orgwise-act))
  (should (eq (lookup-key orgwise-browse-mode-map (kbd "RET")) #'orgwise-browse-open)))

(ert-deftest orgwise-host-id-and-clock-seam ()
  (orgwise-with-temp-home
    (let ((orgwise-host-id "laptop-1")
          (orgwise-now-function (lambda () (encode-time 30 15 10 5 6 2026 t))))
      (should (equal (orgwise-today) "2026-06-05"))
      (should (equal (orgwise--host-id) "laptop-1"))
      (should (string-suffix-p "events/laptop-1.eld" (orgwise-host-journal-file))))))

(ert-deftest orgwise-portable-source-keys-and-json ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "sub/url-and-id.org"
     (concat "* With URL\n:PROPERTIES:\n:ID: id-ignored\n:URL: https://example.com/a\n:END:\n\n"
             "[[hl:green][from url]]\n\n"
             "* With Org ID\n:PROPERTIES:\n:ID: 1234-abcd\n:END:\n\n"
             "[[hl:blue][from org id]]\n\n"
             "* Plain Heading\n[[hl:yellow][from rel path]]\n"))
    (let* ((outside-dir (make-temp-file "orgwise-outside" t))
           (outside-file (expand-file-name "outside.org" outside-dir))
           (orgwise-files (list outside-file))
           (json-file (expand-file-name "out.json" orgwise-directory)))
      (unwind-protect
          (progn
            (with-temp-file outside-file
              (insert "* Outside\n[[hl:aqua][from outside]]\n"))
            (orgwise-index t)
            (should (equal (plist-get (orgwise-test-find "from url") :source-key)
                           "https://example.com/a"))
            (should (equal (plist-get (orgwise-test-find "from org id") :source-key)
                           "org-id:1234-abcd"))
            (should (equal (plist-get (orgwise-test-find "from rel path") :source-key)
                           "rel:sub/url-and-id.org"))
            (should (equal (plist-get (orgwise-test-find "from outside") :source-key)
                           "file:outside.org"))
            (orgwise-export-json json-file)
            (let* ((parsed (json-read-file json-file))
                   (hls (append (alist-get 'highlights parsed) nil))
                   (rel-hl (cl-find "from rel path" hls
                                    :key (lambda (h) (alist-get 'text h))
                                    :test #'equal)))
              (should (equal (alist-get 'source_key rel-hl) "rel:sub/url-and-id.org"))))
        (delete-directory outside-dir t)))))

(ert-deftest orgwise-journal-appends-path-free-events ()
  (orgwise-with-temp-home
    (let ((orgwise-host-id "desk")
          (orgwise-now-function (lambda () (encode-time 0 0 12 10 5 2026 t))))
      (orgwise-test-write "notes.org" "* T\n[[hl:green][journalled passage]]\n")
      (orgwise-index t)
      (let* ((id (plist-get (orgwise-test-find "journalled passage") :id))
             (jfile (orgwise-host-journal-file "desk")))
        (orgwise-grade id 'good "2026-05-10")
        (orgwise-add-tag id "craft")
        (orgwise-mute id)
        (orgwise-unmute id)
        (orgwise-hotd "2026-05-10")
        (should (file-readable-p jfile))
        (let* ((raw (with-temp-buffer
                      (insert-file-contents jfile)
                      (buffer-string)))
               (lines (split-string raw "\n" t)))
          (should (= (length lines) 5))
          ;; Must never contain absolute vault or store paths.
          (should-not (string-match-p (regexp-quote (car orgwise-directories)) raw))
          (should-not (string-match-p (regexp-quote orgwise-directory) raw))
          (let ((events (mapcar #'read lines)))
            (should (equal (mapcar (lambda (e) (plist-get e :type)) events)
                           '(grade tag-add mute unmute hotd-pick)))
            (should (equal (mapcar (lambda (e) (plist-get e :seq)) events)
                           '(1 2 3 4 5)))
            (should (equal (plist-get (car events) :id) "desk:1"))
            (should (equal (plist-get (car events) :host) "desk"))))))))

(ert-deftest orgwise-multi-host-replay-merges-deterministically ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "shared.org"
     (concat "* Book\n:PROPERTIES:\n:ID: book-1\n:END:\n\n"
             "[[hl:green][first idea]]\n\n"
             "[[hl:blue][second idea]]\n"))
    (orgwise-index t)
    (let ((id1 (plist-get (orgwise-test-find "first idea") :id))
          (id2 (plist-get (orgwise-test-find "second idea") :id)))
      ;; Host alpha grades id1 on May 10 and mutes id2.
      (let ((orgwise-host-id "alpha")
            (orgwise-now-function (lambda () (encode-time 0 0 10 10 5 2026 t))))
        (orgwise-grade id1 'good "2026-05-10")
        (orgwise-mute id2))
      ;; Host beta grades id1 on May 11 and tags id2.
      (let ((orgwise-host-id "beta")
            (orgwise-now-function (lambda () (encode-time 0 0 10 11 5 2026 t))))
        (orgwise-grade id1 'good "2026-05-11")
        (orgwise-add-tag id2 "focus"))
      ;; Reset and replay from disk.
      (orgwise--reset-state)
      (orgwise--ensure)
      (orgwise--replay-journal)
      (let ((h1 (orgwise-test-find "first idea"))
            (h2 (orgwise-test-find "second idea")))
        (should (= (plist-get h1 :repetitions) 2))
        (should (= (plist-get h1 :interval) 6))
        (should (equal (plist-get h1 :due) "2026-05-17"))
        (should (plist-get h2 :muted))
        (should (member "focus" (plist-get h2 :review-tags)))))))

(ert-deftest orgwise-compensating-undo-reverses-without-rewriting ()
  (orgwise-with-temp-home
    (let ((orgwise-host-id "laptop")
          (orgwise-now-function (lambda () (encode-time 0 0 12 10 5 2026 t))))
      (orgwise-test-write "u.org" "* T\n[[hl:green][undoable idea]]\n")
      (orgwise-index t)
      (let* ((id (plist-get (orgwise-test-find "undoable idea") :id))
             (jfile (orgwise-host-journal-file "laptop"))
             (ev-grade (orgwise-journal-append 'grade :hid id :grade 'good :date "2026-05-10"))
             (ev-mute (orgwise-journal-append 'mute :hid id))
             (ev-tag (orgwise-journal-append 'tag-add :hid id :tag "temp"))
             (before-lines (length (split-string (with-temp-buffer
                                                   (insert-file-contents jfile)
                                                   (buffer-string))
                                                 "\n" t))))
        (should (= before-lines 3))
        (should (= (plist-get (orgwise-test-find "undoable idea") :repetitions) 1))
        (should (plist-get (orgwise-test-find "undoable idea") :muted))
        (should (member "temp" (plist-get (orgwise-test-find "undoable idea") :review-tags)))
        ;; Undo mute and tag, then grade.
        (orgwise-undo (plist-get ev-mute :id))
        (orgwise-undo (plist-get ev-tag :id))
        (orgwise-undo (plist-get ev-grade :id))
        (let ((after-lines (length (split-string (with-temp-buffer
                                                   (insert-file-contents jfile)
                                                   (buffer-string))
                                                 "\n" t)))
              (hl (orgwise-test-find "undoable idea")))
          ;; Journal only grew; never rewritten or truncated.
          (should (= after-lines 6))
          (should (= (plist-get hl :repetitions) 0))
          (should-not (plist-get hl :muted))
          (should-not (member "temp" (plist-get hl :review-tags))))))))

(ert-deftest orgwise-cache-delete-rebuilds-with-zero-history-loss ()
  (orgwise-with-temp-home
    (let ((orgwise-host-id "workstation")
          (orgwise-now-function (lambda () (encode-time 0 0 12 10 5 2026 t))))
      (orgwise-test-write "book.org" "* Chapter\n:PROPERTIES:\n:ID: ch-1\n:END:\n\n[[hl:green][durable memory]]\n")
      (orgwise-index t)
      (let* ((id (plist-get (orgwise-test-find "durable memory") :id))
             (cfile (orgwise-cache-file))
             (file-info (gethash (file-truename (expand-file-name "book.org" (car orgwise-directories)))
                                 orgwise--files)))
        ;; Cache stores mtime, size, and hash.
        (should (file-readable-p cfile))
        (should (plist-get file-info :hash))
        (should (plist-get file-info :mtime))
        (should (integerp (plist-get file-info :size)))
        ;; Perform durable mutations.
        (orgwise-grade id 'good "2026-05-10")
        (orgwise-add-tag id "deep")
        ;; Delete the local cache completely and reset memory.
        (delete-file cfile)
        (should-not (file-exists-p cfile))
        (orgwise--reset-state)
        ;; Rebuild from Org files + events/*.eld.
        (orgwise-index)
        (should (file-readable-p cfile))
        (let ((hl (orgwise-test-find "durable memory")))
          (should (equal (plist-get hl :id) id))
          (should (= (plist-get hl :repetitions) 1))
          (should (equal (plist-get hl :due) "2026-05-11"))
          (should (member "deep" (plist-get hl :review-tags)))
          (should (= (orgwise-review-streak "2026-05-10") 1)))))))

(ert-deftest orgwise-v1-store-migrates-losslessly ()
  (orgwise-with-temp-home
    (let* ((orgwise-host-id "mig-host")
           (orgwise-now-function (lambda () (encode-time 0 0 12 17 5 2026 t)))
           (file (orgwise-test-write "v1.org" "* V1\n[[hl:green][first]]\n[[hl:blue][second]]\n"))
           (v1-store (orgwise-store-file))
           (v1-data
            (list :version 1
                  :package "0.1.0"
                  :saved "2026-05-17T10:00:00"
                  :files (list (list :file file :hash "abc" :injected nil))
                  :highlights
                  (list (list :id "h1" :text "first" :color "green" :file file
                              :pos 10 :line 2 :first-seen "2026-05-01" :missing nil)
                        (list :id "h2" :text "second" :color "blue" :file file
                              :pos 30 :line 3 :first-seen "2026-05-01" :missing nil))
                  :reviews
                  (list (list :id "h1" :ease 2.6 :interval 15 :repetitions 3
                              :due "2026-06-01" :last-review "2026-05-17" :lapses 1
                              :muted nil :tags '("insight") :hotd-count 2
                              :last-hotd "2026-05-10")
                        (list :id "h2" :ease 2.5 :interval 0 :repetitions 0
                              :due "2026-05-01" :last-review nil :lapses 0
                              :muted t :tags nil :hotd-count 0 :last-hotd nil))
                  :reviewed-days '(("2026-05-17" . 2) ("2026-05-16" . 1))
                  :hotd '(:date "2026-05-17" :id "h1"))))
      (make-directory orgwise-directory t)
      (with-temp-file v1-store
        (pp v1-data (current-buffer)))
      ;; Trigger automatic migration on first load.
      (let* ((all (orgwise-highlights :include-muted t))
             (h1 (cl-find "h1" all :key (lambda (h) (plist-get h :id)) :test #'equal))
             (h2 (cl-find "h2" all :key (lambda (h) (plist-get h :id)) :test #'equal))
             (jfile (orgwise-host-journal-file "mig-host")))
        (should-not (file-exists-p v1-store))
        (should (file-readable-p (concat v1-store ".v1.bak")))
        (should (file-readable-p jfile))
        (should (= (plist-get h1 :repetitions) 3))
        (should (= (plist-get h1 :interval) 15))
        (should (= (plist-get h1 :lapses) 1))
        (should (equal (plist-get h1 :due) "2026-06-01"))
        (should (member "insight" (plist-get h1 :review-tags)))
        (should (= (plist-get h1 :hotd-count) 2))
        (should (plist-get h2 :muted))
        (should (= (orgwise-review-streak "2026-05-17") 2))
        (should (equal (plist-get (orgwise-hotd "2026-05-17") :id) "h1"))
        ;; Ensure journal has no absolute file paths.
        (let ((raw (with-temp-buffer (insert-file-contents jfile) (buffer-string))))
          (should-not (string-match-p (regexp-quote (car orgwise-directories)) raw)))))))

(ert-deftest orgwise-evil-byte-compiled-modes ()
  (let* ((tmp (make-temp-file "orgwise-elc-test" t))
         (emacs (expand-file-name invocation-name invocation-directory))
         (files '("orgwise.el" "orgwise-core.el" "orgwise-parse.el"
                  "orgwise-index.el" "orgwise-author.el" "orgwise-review.el"
                  "orgwise-digest.el" "orgwise-browse.el" "orgwise-missing.el"
                  "orgwise-actions.el" "orgwise-sources.el" "orgwise-import.el")))
    (unwind-protect
        (progn
          (dolist (f files)
            (copy-file (expand-file-name f orgwise-test-root)
                       (expand-file-name f tmp)))
          (let ((compile-status
                 (apply #'call-process emacs nil nil nil
                        "-Q" "--batch" "-L" tmp
                        "--eval" "(setq byte-compile-error-on-warn t)"
                        "-f" "batch-byte-compile"
                        (mapcar (lambda (f) (expand-file-name f tmp)) files))))
            (should (= compile-status 0)))
          (let* ((read-only-modes '(orgwise-review-mode
                                    orgwise-digest-mode
                                    orgwise-browse-mode
                                    orgwise-stats-mode
                                    orgwise-missing-mode
                                    orgwise-sources-mode
                                    orgwise-source-view-mode))
                 (snipe-stub (expand-file-name "evil-snipe.el" tmp)))
            (with-temp-file snipe-stub
              (insert "(defvar evil-snipe-disabled-modes nil)\n"
                      "(provide 'evil-snipe)\n"))
            (let* ((script
                    (prin1-to-string
                     `(progn
                        (defvar orgwise-test-evil-states nil)
                        (defvar orgwise-test-evil-keys nil)
                        (defvar orgwise-test-evil-normal-modes nil)
                        (defvar orgwise-test-evil-insert-calls nil)
                        (defvar orgwise-test-snipe-disabled nil)
                        (defvar orgwise-test-snipe-override-disabled nil)
                        (defvar-local evil-snipe-local-mode nil)
                        (defvar-local evil-snipe-override-local-mode nil)
                        (defmacro evil-define-key (&rest _args)
                          (error "evil-define-key macro must not be called"))
                        (defun evil-set-initial-state (mode state)
                          (push (cons mode state) orgwise-test-evil-states))
                        (defun evil-define-key* (state keymap &rest bindings)
                          (push (list state keymap bindings) orgwise-test-evil-keys))
                        (defun evil-snipe-local-mode (&optional arg)
                          (setq evil-snipe-local-mode (and arg (> arg 0)))
                          (when (eql arg -1)
                            (push major-mode orgwise-test-snipe-disabled)))
                        (defun evil-snipe-override-local-mode (&optional arg)
                          (setq evil-snipe-override-local-mode (and arg (> arg 0)))
                          (when (eql arg -1)
                            (push major-mode orgwise-test-snipe-override-disabled)))
                        (defun evil-normal-state (&optional _arg)
                          (push major-mode orgwise-test-evil-normal-modes)
                          (setq evil-snipe-local-mode t
                                evil-snipe-override-local-mode t))
                        (defun evil-insert-state (&optional _arg)
                          (push (list major-mode (point) (point-max) (buffer-string))
                                orgwise-test-evil-insert-calls))
                        (require 'evil-snipe)
                        (require 'orgwise)
                        (when (memq #'orgwise--apply-evil-snipe-exclusions after-load-functions)
                          (error "after-load-functions should not be hooked when evil-snipe is pre-loaded"))
                        (dolist (mode ',read-only-modes)
                          (unless (memq mode evil-snipe-disabled-modes)
                            (error "Mode %S missing from pre-loaded evil-snipe-disabled-modes: %S"
                                   mode evil-snipe-disabled-modes)))
                        (dolist (mode ',read-only-modes)
                          (with-temp-buffer
                            (funcall mode)
                            (when evil-snipe-local-mode
                              (error "evil-snipe-local-mode still active in %S" mode))
                            (when evil-snipe-override-local-mode
                              (error "evil-snipe-override-local-mode still active in %S" mode))))
                        (dolist (mode ',read-only-modes)
                          (unless (memq mode orgwise-test-snipe-disabled)
                            (error "evil-snipe-local-mode not turned off for %S" mode))
                          (unless (memq mode orgwise-test-snipe-override-disabled)
                            (error "evil-snipe-override-local-mode not turned off for %S" mode)))
                        (let ((review-entry
                               (cl-find orgwise-review-mode-map orgwise-test-evil-keys
                                        :key #'cadr :test #'eq))
                              (digest-entry
                               (cl-find orgwise-digest-mode-map orgwise-test-evil-keys
                                        :key #'cadr :test #'eq))
                              (browse-entry
                               (cl-find orgwise-browse-mode-map orgwise-test-evil-keys
                                        :key #'cadr :test #'eq))
                              (stats-entry
                               (cl-find orgwise-stats-mode-map orgwise-test-evil-keys
                                        :key #'cadr :test #'eq))
                              (missing-entry
                               (cl-find orgwise-missing-mode-map orgwise-test-evil-keys
                                        :key #'cadr :test #'eq))
                              (sources-entry
                               (cl-find orgwise-sources-mode-map orgwise-test-evil-keys
                                        :key #'cadr :test #'eq))
                              (source-view-entry
                               (cl-find orgwise-source-view-mode-map orgwise-test-evil-keys
                                        :key #'cadr :test #'eq))
                              (note-entry
                               (cl-find orgwise-note-edit-mode-map orgwise-test-evil-keys
                                        :key #'cadr :test #'eq)))
                          (unless (and (eq (alist-get 'orgwise-review-mode orgwise-test-evil-states) 'normal)
                                       (eq (alist-get 'orgwise-digest-mode orgwise-test-evil-states) 'normal)
                                       (eq (alist-get 'orgwise-browse-mode orgwise-test-evil-states) 'normal)
                                       (eq (alist-get 'orgwise-stats-mode orgwise-test-evil-states) 'normal)
                                       (eq (alist-get 'orgwise-missing-mode orgwise-test-evil-states) 'normal)
                                       (eq (alist-get 'orgwise-sources-mode orgwise-test-evil-states) 'normal)
                                       (eq (alist-get 'orgwise-source-view-mode orgwise-test-evil-states) 'normal)
                                       (eq (alist-get 'orgwise-note-edit-mode orgwise-test-evil-states) 'insert))
                            (error "Missing evil-set-initial-state: %S" orgwise-test-evil-states))
                          (when (memq 'orgwise-note-edit-mode evil-snipe-disabled-modes)
                            (error "orgwise-note-edit-mode must not be in evil-snipe-disabled-modes"))
                          (unless (and review-entry digest-entry browse-entry stats-entry missing-entry
                                       sources-entry source-view-entry note-entry)
                            (error "Missing evil-define-key* entries: review=%S digest=%S browse=%S stats=%S missing=%S sources=%S source-view=%S note=%S"
                                   (and review-entry t) (and digest-entry t) (and browse-entry t) (and stats-entry t)
                                   (and missing-entry t) (and sources-entry t) (and source-view-entry t) (and note-entry t)))
                          (let ((note-bindings (nth 2 note-entry)))
                            (unless (and (eq (car note-entry) 'normal)
                                         (eq (plist-get note-bindings "ZZ" #'equal) #'orgwise-note-edit-commit)
                                         (eq (plist-get note-bindings "ZQ" #'equal) #'orgwise-note-edit-cancel))
                              (error "Unexpected note-edit Evil bindings: %S" note-entry)))
                          (unless (and (eq (lookup-key orgwise-note-edit-mode-map (kbd "C-c C-c"))
                                           #'orgwise-note-edit-commit)
                                       (eq (lookup-key orgwise-note-edit-mode-map (kbd "C-c C-k"))
                                           #'orgwise-note-edit-cancel))
                            (error "Missing vanilla C-c C-c / C-c C-k bindings in orgwise-note-edit-mode-map"))
                          (unless (and (memq 'orgwise-review-mode orgwise-test-evil-normal-modes)
                                       (memq 'orgwise-digest-mode orgwise-test-evil-normal-modes)
                                       (memq 'orgwise-browse-mode orgwise-test-evil-normal-modes)
                                       (memq 'orgwise-stats-mode orgwise-test-evil-normal-modes)
                                       (memq 'orgwise-missing-mode orgwise-test-evil-normal-modes)
                                       (memq 'orgwise-sources-mode orgwise-test-evil-normal-modes)
                                       (memq 'orgwise-source-view-mode orgwise-test-evil-normal-modes))
                            (error "Missing evil-normal-state calls: %S" orgwise-test-evil-normal-modes)))
                        (with-temp-buffer
                          (org-mode)
                          (insert "[[hl:yellow][Quoted text]][fn:: Existing note]")
                          (goto-char 5)
                          (let ((note-buf (orgwise-annotate-highlight)))
                            (unwind-protect
                                (let ((call (car orgwise-test-evil-insert-calls)))
                                  (unless (and call
                                               (eq (nth 0 call) 'orgwise-note-edit-mode)
                                               (= (nth 1 call) (nth 2 call))
                                               (= (nth 1 call) (1+ (length "Existing note")))
                                               (equal (nth 3 call) "Existing note"))
                                    (error "Unexpected evil-insert-state call on note editor open: %S"
                                           orgwise-test-evil-insert-calls)))
                              (when (buffer-live-p note-buf)
                                (with-current-buffer note-buf
                                  (orgwise-note-edit-cancel)))))))))
                   (after-load-script
                    (prin1-to-string
                     `(progn
                        (require 'orgwise)
                        (require 'evil-snipe)
                        (when (memq #'orgwise--apply-evil-snipe-exclusions after-load-functions)
                          (error "after-load-functions should self-remove after evil-snipe loads"))
                        (dolist (mode ',read-only-modes)
                          (unless (memq mode evil-snipe-disabled-modes)
                            (error "Mode %S missing after late evil-snipe load: %S"
                                   mode evil-snipe-disabled-modes))))))
                   (output-buf (generate-new-buffer " *orgwise-elc-test*"))
                   (status nil))
              (unwind-protect
                  (progn
                    (setq status (call-process emacs nil output-buf nil
                                               "-Q" "--batch" "-L" tmp
                                               "--eval" script))
                    (unless (= status 0)
                      (ert-fail (format "Byte-compiled Evil subprocess failed (%d):\n%s"
                                        status
                                        (with-current-buffer output-buf (buffer-string)))))
                    (with-current-buffer output-buf (erase-buffer))
                    (setq status (call-process emacs nil output-buf nil
                                               "-Q" "--batch" "-L" tmp
                                               "--eval" after-load-script))
                    (unless (= status 0)
                      (ert-fail (format "Byte-compiled late evil-snipe subprocess failed (%d):\n%s"
                                        status
                                        (with-current-buffer output-buf (buffer-string))))))
                (kill-buffer output-buf)))))
      (delete-directory tmp t))))

(ert-deftest orgwise-fallback-hl-link-registration ()
  "Register fallback `hl:' link only when not already registered."
  ;; When `hl' is absent, `orgwise-register-hl-link' registers it.
  (let ((org-link-parameters (cl-remove "hl" org-link-parameters
                                        :key #'car :test #'equal)))
    (should-not (assoc "hl" org-link-parameters))
    (should (orgwise-register-hl-link))
    (let ((entry (assoc "hl" org-link-parameters)))
      (should entry)
      (should (plist-get (cdr entry) :face))
      (should (plist-get (cdr entry) :export))
      (should (plist-get (cdr entry) :follow))
      (should (eq (funcall (plist-get (cdr entry) :face) "green")
                  'orgwise-hl-green))
      (should (equal (funcall (plist-get (cdr entry) :export)
                              "green" "hello" 'html)
                     "<mark class=\"orgwise-hl orgwise-hl-green\">hello</mark>"))
      (should (equal (funcall (plist-get (cdr entry) :export)
                              "green" "hello" 'ascii)
                     "hello"))))
  ;; When `hl' is already registered (e.g. by org-reader), do not overwrite it.
  (let* ((sentinel-face (lambda (_path) 'bold))
         (org-link-parameters
          (cons (list "hl" :face sentinel-face)
                (cl-remove "hl" org-link-parameters
                           :key #'car :test #'equal))))
    (should-not (orgwise-register-hl-link))
    (should (eq (plist-get (cdr (assoc "hl" org-link-parameters)) :face)
                sentinel-face))))

(ert-deftest orgwise-author-highlight-region-splits-paragraphs ()
  "Highlighting a multi-paragraph region splits cleanly across blank lines."
  (with-temp-buffer
    (org-mode)
    (insert "First paragraph line one\nline two.\n\nSecond paragraph.\n\nThird.")
    (orgwise-highlight-region (point-min) (point-max) "idea")
    (should (equal (buffer-string)
                   (concat "[[hl:green][First paragraph line one\nline two.]]\n\n"
                           "[[hl:green][Second paragraph.]]\n\n"
                           "[[hl:green][Third.]]")))
    ;; Verify the parser reads all three highlights cleanly.
    (let ((parsed (orgwise-parse-string (buffer-string))))
      (should (= (length parsed) 3))
      (should (equal (mapcar (lambda (h) (plist-get h :color)) parsed)
                     '("green" "green" "green"))))))

(ert-deftest orgwise-author-recolor-and-unhighlight ()
  "Recolouring updates colour in place; unhighlighting unwraps link and optional note."
  (with-temp-buffer
    (org-mode)
    (insert "Before [[hl:yellow][keep this]][fn:: a note] after.")
    (goto-char (point-min))
    (search-forward "keep")
    (orgwise-recolor-highlight "reference")
    (should (equal (buffer-string)
                   "Before [[hl:blue][keep this]][fn:: a note] after."))
    ;; Unhighlight without prefix arg preserves the note.
    (goto-char (point-min))
    (search-forward "keep")
    (orgwise-unhighlight nil)
    (should (equal (buffer-string)
                   "Before keep this[fn:: a note] after.")))
  ;; With prefix arg, unhighlight also removes the trailing inline note.
  (with-temp-buffer
    (org-mode)
    (insert "Before [[hl:green][drop note too]][fn:: gone] after.")
    (goto-char (point-min))
    (search-forward "drop")
    (orgwise-unhighlight t)
    (should (equal (buffer-string)
                   "Before drop note too after."))))

(ert-deftest orgwise-set-color-updates-file-and-rejects-missing ()
  "`orgwise-set-color' updates the Org file and rejects Missing highlights."
  (orgwise-with-temp-home
    (let ((file (orgwise-test-write
                 "notes.org"
                 "#+title: Notes\n\n[[hl:yellow][recolour me]]\n")))
      (orgwise-index)
      (let* ((hl (orgwise-test-find "recolour me"))
             (id (plist-get hl :id))
             (updated (orgwise-set-color id "purple")))
        (should (equal (plist-get updated :color) "purple"))
        (with-temp-buffer
          (insert-file-contents file)
          (should (string-match-p "\\[\\[hl:purple\\]\\[recolour me\\]\\]"
                                  (buffer-string))))
        ;; Delete the highlight from the file so it becomes Missing.
        (orgwise-test-write "notes.org" "#+title: Notes\n\nNo highlights.\n")
        (orgwise-index)
        (should (plist-get (car (orgwise-highlights :include-missing t)) :missing))
        (should-error (orgwise-set-color id "green") :type 'user-error)))))

(ert-deftest orgwise-popup-note-validation-and-roundtrip ()
  "Popup note editor preserves single newlines and rejects invalid syntax."
  (orgwise-with-temp-home
    (let ((file (orgwise-test-write
                 "notes.org"
                 "#+title: Notes\n\n[[hl:yellow][annotate me]]\n")))
      (orgwise-index)
      (let* ((hl (orgwise-test-find "annotate me"))
             (id (plist-get hl :id)))
        ;; Invalid notes are rejected with user-error, not silently stripped.
        (should-error (orgwise-set-note id "line 1\n\nline 2") :type 'user-error)
        (should-error (orgwise-set-note id "unbalanced [bracket") :type 'user-error)
        (should-error (orgwise-set-note id "unbalanced bracket]") :type 'user-error)
        (should-error (orgwise-set-note id "nested [[link]] here") :type 'user-error)
        ;; Valid multiline note with balanced single-level brackets round-trips.
        (let ((updated (orgwise-set-note id "line one [1]\nline two")))
          (should (equal (plist-get updated :note) "line one [1]\nline two")))
        (orgwise--reset-state)
        (orgwise-index t)
        (should (equal (plist-get (orgwise-test-find "annotate me") :note)
                       "line one [1]\nline two"))
        ;; Popup editor via `orgwise-edit-note' commits on C-c C-c and cancels on C-c C-k.
        (let* ((refreshed nil)
               (buf (orgwise-edit-note id (lambda () (setq refreshed t)))))
          (should (buffer-live-p buf))
          (with-current-buffer buf
            (should (derived-mode-p 'orgwise-note-edit-mode))
            (should (equal (buffer-string) "line one [1]\nline two"))
            ;; Attempting to commit a blank line errors and keeps buffer open.
            (erase-buffer)
            (insert "bad\n\nnote")
            (should-error (orgwise-note-edit-commit) :type 'user-error)
            (should (buffer-live-p buf))
            ;; Fix and commit.
            (erase-buffer)
            (insert "edited line 1\nedited line 2")
            (orgwise-note-edit-commit))
          (should-not (buffer-live-p buf))
          (should refreshed)
          (should (equal (plist-get (orgwise-test-find "annotate me") :note)
                         "edited line 1\nedited line 2")))
        ;; Cancel leaves note unchanged.
        (let ((buf (orgwise-edit-note id)))
          (with-current-buffer buf
            (erase-buffer)
            (insert "discarded")
            (orgwise-note-edit-cancel))
          (should-not (buffer-live-p buf))
          (should (equal (plist-get (orgwise-test-find "annotate me") :note)
                         "edited line 1\nedited line 2")))
        ;; Reject editing a note on a Missing highlight.
        (orgwise-test-write "notes.org" "#+title: Notes\n\nGone.\n")
        (orgwise-index)
        (should-error (orgwise-set-note id "new note") :type 'user-error)
        (should-error (orgwise-edit-note id) :type 'user-error)
        (ignore file)))))

(ert-deftest orgwise-annotate-highlight-in-org-buffer ()
  "`orgwise-annotate-highlight' opens popup editor and writes back to Org buffer."
  (with-temp-buffer
    (org-mode)
    (insert "Text [[hl:green][highlighted]][fn:: old note] end.")
    (goto-char (point-min))
    (search-forward "highlighted")
    (let ((edit-buf (orgwise-annotate-highlight)))
      (should (buffer-live-p edit-buf))
      (with-current-buffer edit-buf
        (should (equal (buffer-string) "old note"))
        (erase-buffer)
        (insert "new line 1\nnew line 2")
        (orgwise-note-edit-commit))
      (should-not (buffer-live-p edit-buf)))
    (should (equal (buffer-string)
                   "Text [[hl:green][highlighted]][fn:: new line 1\nnew line 2] end."))))

(ert-deftest orgwise-color-roles-customization-and-stats ()
  (orgwise-with-temp-home
    (should (equal (orgwise-color-role-label "yellow") "Passage"))
    (should (equal (orgwise-color-role-label "green") "Idea"))
    (should (= (orgwise-color-role-multiplier "green") 1.0))
    (should (equal (orgwise-color-display-label "green") "green (Idea)"))
    (let ((orgwise-color-roles
           '(("green" . (:label "Insight" :multiplier 0.5))
             ("blue" . "Citation"))))
      (should (equal (orgwise-color-role-label "green") "Insight"))
      (should (= (orgwise-color-role-multiplier "green") 0.5))
      (should (equal (orgwise-color-role-label "blue") "Citation"))
      (should (= (orgwise-color-role-multiplier "blue") 1.0))
      (should (equal (orgwise-resolve-color "Insight") "green"))
      (orgwise-test-write "roles.org"
                          "#+title: Roles\n\n[[hl:green][A key insight.]]\n")
      (orgwise-index)
      (should (= (length (orgwise-highlights :color "Insight")) 1))
      (save-window-excursion
        (orgwise-stats)
        (with-current-buffer "*orgwise-stats*"
          (should (string-match-p "green (Insight)" (buffer-string))))))))

(ert-deftest orgwise-frequency-tuning-precedence-exclusion-and-replay ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "tuned.org"
     (concat "#+title: Tuned Book\n"
             "#+filetags: :deep:focus:\n"
             ":PROPERTIES:\n:URL: https://example.com/tuned\n:END:\n\n"
             "[[hl:green][First tuned passage.]]\n"
             "[[hl:blue][Second tuned passage.]]\n"))
    (orgwise-index)
    (let* ((hl-green (orgwise-test-find "First tuned passage."))
           (hl-blue (orgwise-test-find "Second tuned passage."))
           (skey (plist-get hl-green :source-key)))
      ;; Default neutral multiplier is 1.0 and not excluded.
      (should (= (orgwise-effective-multiplier hl-green) 1.0))
      (should-not (orgwise-tuning-excluded-p hl-green))
      (should (= (length (orgwise-due "2099-01-01")) 2))

      ;; Multiplicative combination across source, tag, and color.
      (orgwise-tune 'source skey 'more)      ; 0.5
      (orgwise-tune 'tag "deep" 'less)       ; 2.0
      (orgwise-tune 'color "green" 'more)    ; 0.5
      (should (eq (orgwise-tuning-level 'source skey) 'more))
      (should (eq (orgwise-tuning-level 'tag "deep") 'less))
      (should (eq (orgwise-tuning-level 'color "Idea") 'more))
      ;; 0.5 * 2.0 * 0.5 = 0.5 for green; 0.5 * 2.0 = 1.0 for blue.
      (should (= (orgwise-effective-multiplier hl-green) 0.5))
      (should (= (orgwise-effective-multiplier hl-blue) 1.0))

      ;; Clamping to orgwise-tuning-clamp (0.25 . 4.0).
      (orgwise-tune 'tag "focus" 'more)      ; 0.5 -> 0.5 * 2.0 * 0.5 * 0.5 = 0.25
      (let ((orgwise-color-roles '(("green" . (:label "Idea" :multiplier 0.5)))))
        ;; 0.25 * 0.5 = 0.125, clamped to 0.25.
        (should (= (orgwise-effective-multiplier hl-green) 0.25)))

      ;; `never' on any matching scope overrides numeric multipliers and excludes from due.
      (let ((never-ev (orgwise-tune 'color "green" 'never)))
        (should (orgwise-tuning-excluded-p hl-green))
        (should (null (orgwise-effective-multiplier hl-green)))
        (should-not (orgwise-tuning-excluded-p hl-blue))
        (should (= (length (orgwise-due "2099-01-01")) 1))
        (should (equal (plist-get (car (orgwise-due "2099-01-01")) :id)
                       (plist-get hl-blue :id)))

        ;; Journal replay preserves tuning across cache rebuild.
        (delete-file (orgwise-cache-file))
        (orgwise--reset-state)
        (orgwise-index)
        (should (eq (orgwise-tuning-level 'color "green") 'never))
        (should (orgwise-tuning-excluded-p (orgwise-test-find "First tuned passage.")))

        ;; Compensating undo restores previous tuning.
        (orgwise-undo (plist-get never-ev :id))
        (should (eq (orgwise-tuning-level 'color "green") 'more))
        (should-not (orgwise-tuning-excluded-p (orgwise-test-find "First tuned passage.")))
        (should (= (length (orgwise-due "2099-01-01")) 2))))))

(ert-deftest orgwise-tuning-scales-intervals-caps-max-and-previews ()
  (orgwise-with-temp-home
    (orgwise-test-write "cap.org" "#+title: Cap\n\n[[hl:green][Long-lived idea.]]\n")
    (orgwise-index)
    (let* ((hl (orgwise-test-find "Long-lived idea."))
           (id (plist-get hl :id)))
      ;; Tune green to `less' (2.0x): 2nd good review normally 6d -> 12d.
      (orgwise-tune 'color "green" 'less)
      ;; 1st good: 1d * 2.0 = 2d.
      (let ((preview1 (orgwise-preview-interval hl 'good "2026-04-01")))
        (should (= (plist-get preview1 :interval) 2))
        (should (equal (plist-get preview1 :due) "2026-04-03"))
        (should (= (plist-get preview1 :multiplier) 2.0))
        (should-not (plist-get preview1 :excluded)))
      (let ((after1 (orgwise-grade id 'good "2026-04-01")))
        (should (= (plist-get after1 :interval) 2))
        (should (equal (plist-get after1 :due) "2026-04-03")))
      ;; 2nd good: base 6d * 2.0 = 12d.
      (let ((after2 (orgwise-grade id 'good "2026-04-03")))
        (should (= (plist-get after2 :interval) 12))
        (should (equal (plist-get after2 :due) "2026-04-15")))

      ;; orgwise-max-interval caps large intervals.
      (let ((card '(:ease 2.5 :interval 200 :repetitions 5 :lapses 0)))
        (let ((orgwise-max-interval 365))
          (should (= (plist-get (orgwise-sm2-apply card 'good "2026-04-01" 1.0) :interval)
                     365)))
        ;; nil means uncapped: 200 * 2.5 = 500.
        (let ((orgwise-max-interval nil))
          (should (= (plist-get (orgwise-sm2-apply card 'good "2026-04-01" 1.0) :interval)
                     500)))))))

(ert-deftest orgwise-public-plist-and-json-include-color-role-and-tuning ()
  (orgwise-with-temp-home
    (orgwise-test-write "export.org" "#+title: Export\n\n[[hl:purple][Why does this work?]]\n")
    (orgwise-index)
    (orgwise-tune 'color "purple" 'more)
    (let* ((hl (orgwise-test-find "Why does this work?"))
           (tuning (plist-get hl :tuning))
           (json-file (expand-file-name "out.json" orgwise-directory)))
      (should (equal (plist-get hl :color) "purple"))
      (should (equal (plist-get hl :color-role) "Question"))
      (should (equal (plist-get tuning :excluded) nil))
      (should (= (plist-get tuning :multiplier) 0.5))
      (orgwise-export-json json-file)
      (let* ((parsed (with-temp-buffer
                       (insert-file-contents json-file)
                       (json-parse-buffer :object-type 'alist :array-type 'list)))
             (item (car (alist-get 'highlights parsed)))
             (json-tuning (alist-get 'tuning item)))
        (should (equal (alist-get 'color item) "purple"))
        (should (equal (alist-get 'color_role item) "Question"))
        (should (eq (alist-get 'excluded json-tuning) :false))
        (should (= (alist-get 'multiplier json-tuning) 0.5))))))

;;; Missing highlights triage (Re-link & Prune)

(ert-deftest orgwise-prune-excludes-from-views-and-stats ()
  (orgwise-with-temp-home
    (let* ((file (orgwise-test-write
                  "notes.org"
                  (concat "#+title: Notes\n\n"
                          "* Ch 1\n"
                          "[[hl:yellow][Keep this active highlight.]]\n"
                          "[[hl:blue][Remove this highlight soon.]]\n")))
           (_ (orgwise-index))
           (missing-id (plist-get (orgwise-test-find "Remove this highlight soon.") :id)))
      ;; Remove the second highlight so it becomes missing.
      (let ((updated (concat "#+title: Notes\n\n* Ch 1\n"
                             "[[hl:yellow][Keep this active highlight.]]\n")))
        (with-temp-file file (insert updated))
        (orgwise-index)
        (should (cl-find missing-id (orgwise-highlights :include-missing t)
                         :key (lambda (hl) (plist-get hl :id)) :test #'equal))
        ;; Prune the missing highlight.
        (orgwise-prune missing-id)
        ;; Org file must remain untouched.
        (should (equal (with-temp-buffer (insert-file-contents file) (buffer-string))
                       updated))
        ;; Excluded from default and :include-missing queries.
        (should-not (cl-find missing-id (orgwise-highlights :include-missing t :include-muted t)
                             :key (lambda (hl) (plist-get hl :id)) :test #'equal))
        ;; Still queryable when :include-pruned t is explicitly requested.
        (should (cl-find missing-id
                         (orgwise-highlights :include-missing t :include-muted t :include-pruned t)
                         :key (lambda (hl) (plist-get hl :id)) :test #'equal))
        ;; Excluded from orgwise-stats missing count.
        (save-window-excursion
          (orgwise-stats)
          (with-current-buffer "*orgwise-stats*"
            (should (string-match-p "1 active, 0 muted, 0 missing" (buffer-string)))))
        ;; Persists across reset/reload via journal.
        (orgwise--reset-state)
        (should-not (cl-find missing-id (orgwise-highlights :include-missing t :include-muted t)
                             :key (lambda (hl) (plist-get hl :id)) :test #'equal))
        (let ((journal (with-temp-buffer
                         (insert-file-contents (orgwise-host-journal-file))
                         (buffer-string))))
          (should (string-match-p ":type prune" journal))
          (should-not (string-match-p (regexp-quote file) journal)))))))

(ert-deftest orgwise-relink-transfers-history-and-replays-across-hosts ()
  (orgwise-with-temp-home
    (let* ((orgwise-host-id "host-a")
           (file (orgwise-test-write
                  "book.org"
                  (concat "#+title: Deep Work\n\n"
                          "* Ch 1\n"
                          "[[hl:yellow][Original passage about deliberate practice.]]\n")))
           (_ (orgwise-index))
           (old-id (plist-get (orgwise-test-find "Original passage about deliberate practice.") :id)))
      ;; Build full history on old-id.
      (orgwise-grade old-id 'good "2026-04-01")
      (orgwise-add-tag old-id "deep")
      (orgwise-mute old-id)
      (orgwise-journal-append 'promote :hid old-id :target "notes/evergreen.org")
      ;; Rewrite the highlight beyond fuzzy rematch threshold.
      (let ((updated (concat "#+title: Deep Work\n\n* Ch 1\n"
                             "[[hl:yellow][Completely rewritten sentence on focus.]]\n")))
        (with-temp-file file (insert updated))
        (orgwise-index)
        (let ((new-id (plist-get (orgwise-test-find "Completely rewritten sentence on focus.") :id)))
          (should-not (equal old-id new-id))
          (orgwise-add-tag new-id "fresh")
          (orgwise-journal-append 'promote :hid new-id :target "notes/second.org")
          ;; Re-link from a second host.
          (let ((orgwise-host-id "host-b"))
            (orgwise-relink old-id new-id)
            (let ((journal (with-temp-buffer
                             (insert-file-contents (orgwise-host-journal-file "host-b"))
                             (buffer-string))))
              (should (string-match-p ":type relink" journal))
              (should-not (string-match-p (regexp-quote file) journal))))
          ;; Org file untouched.
          (should (equal (with-temp-buffer (insert-file-contents file) (buffer-string))
                         updated))
          ;; Verify on host-b immediately and after cross-host replay on host-a.
          (dolist (host '("host-b" "host-a"))
            (let ((orgwise-host-id host))
              (orgwise--reset-state)
              (let ((all (orgwise-highlights :include-missing t :include-muted t)))
                (should-not (cl-find old-id all :key (lambda (h) (plist-get h :id)) :test #'equal))
                (let ((target (cl-find new-id all :key (lambda (h) (plist-get h :id)) :test #'equal)))
                  (should target)
                  (should (= (plist-get target :interval) 1))
                  (should (= (plist-get target :repetitions) 1))
                  (should (equal (plist-get target :due) "2026-04-02"))
                  (should (equal (plist-get target :last-review) "2026-04-01"))
                  (should (plist-get target :muted))
                  (should (member "deep" (plist-get target :review-tags)))
                  (should (member "fresh" (plist-get target :review-tags)))
                  (should (member "notes/evergreen.org" (plist-get target :promoted-to)))
                  (should (member "notes/second.org" (plist-get target :promoted-to))))))))))))

(ert-deftest orgwise-relink-candidates-rank-same-file-and-similarity ()
  (orgwise-with-temp-home
    (let* ((book (orgwise-test-write
                  "book.org"
                  (concat "#+title: Book\n\n* Ch 1\n"
                          "[[hl:yellow][Deliberate practice builds deep skill over time.]]\n"
                          "[[hl:yellow][Unrelated note about cooking pasta.]]\n"
                          "[[hl:yellow][Deliberate practice creates lasting skill.]]\n")))
           (_other (orgwise-test-write
                    "other.org"
                    (concat "#+title: Other\n\n* Ch 1\n"
                            "[[hl:yellow][Deliberate practice builds deep skill quickly.]]\n"
                            "[[hl:yellow][Completely different topic about astronomy.]]\n")))
           (_ (orgwise-index))
           (missing-id (plist-get (orgwise-test-find "Deliberate practice builds deep skill over time.") :id)))
      ;; Remove the first highlight from book.org so it becomes missing.
      (with-temp-file book
        (insert (concat "#+title: Book\n\n* Ch 1\n"
                        "[[hl:yellow][Unrelated note about cooking pasta.]]\n"
                        "[[hl:yellow][Deliberate practice creates lasting skill.]]\n")))
      (orgwise-index)
      (let* ((missing-hl (cl-find missing-id (orgwise-highlights :include-missing t)
                                  :key (lambda (h) (plist-get h :id)) :test #'equal))
             (cands (orgwise-relink-candidates missing-hl))
             (texts (mapcar (lambda (h) (plist-get h :text)) cands)))
        (should (plist-get missing-hl :missing))
        (should (equal texts
                       '("Deliberate practice creates lasting skill."
                         "Unrelated note about cooking pasta."
                         "Deliberate practice builds deep skill quickly."
                         "Completely different topic about astronomy.")))))))

(ert-deftest orgwise-missing-buffer-renders-and-actions-work ()
  (orgwise-with-temp-home
    (let* ((file (orgwise-test-write
                  "book.org"
                  (concat "#+title: My Book\n\n"
                          "* Chapter One\n"
                          "[[hl:yellow][Vanished passage text.]][fn:: My margin note]\n"
                          "[[hl:green][Remaining active passage.]]\n")))
           (_ (orgwise-index))
           (missing-id (plist-get (orgwise-test-find "Vanished passage text.") :id)))
      (orgwise-grade missing-id 'good "2026-04-01")
      ;; Remove the first highlight so it becomes missing.
      (with-temp-file file
        (insert (concat "#+title: My Book\n\n* Chapter One\n"
                        "[[hl:green][Remaining active passage.]]\n")))
      (orgwise-index)
      (save-window-excursion
        (orgwise-missing)
        (with-current-buffer "*orgwise-missing*"
          (should (derived-mode-p 'orgwise-missing-mode))
          (let ((content (buffer-string)))
            (should (string-match-p "Vanished passage text\\." content))
            (should (string-match-p "My margin note" content))
            (should (string-match-p "My Book" content))
            (should (string-match-p "book\\.org" content))
            (should (string-match-p "Chapter One" content))
            (should (string-match-p "2026-04-02" content)))
          ;; Position on the missing highlight and prune it.
          (goto-char (point-min))
          (search-forward "Vanished passage text.")
          (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
            (orgwise-missing-prune-at-point))
          (should (string-match-p "No missing highlights" (buffer-string))))))))

(ert-deftest orgwise-auto-index-mode-indexes-only-saved-file ()
  (orgwise-with-temp-home
    (let* ((file-a (orgwise-test-write "a.org" "#+title: A\n\n[[hl:yellow][alpha one]]\n"))
           (file-b (orgwise-test-write "b.org" "#+title: B\n\n[[hl:green][beta one]]\n"))
           (extra-dir (expand-file-name "extra" root))
           (extra-file (expand-file-name "extra.org" extra-dir))
           (outside-file (expand-file-name "outside.org" extra-dir))
           (excluded-file (orgwise-test-write ".git/ignored.org" "#+title: Ignored\n\n[[hl:blue][secret]]\n"))
           (orgwise-files (list extra-file))
           (hook-ran nil))
      (make-directory extra-dir t)
      (let ((coding-system-for-write 'utf-8-unix))
        (write-region "#+title: Extra\n\n[[hl:aqua][extra one]]\n" nil extra-file nil 'silent)
        (write-region "#+title: Outside\n\n[[hl:red][outside one]]\n" nil outside-file nil 'silent))
      (orgwise-index)
      (should (orgwise-test-find "alpha one"))
      (should (orgwise-test-find "beta one"))
      (should (orgwise-test-find "extra one"))
      (should-not (orgwise-test-find "outside one"))
      (should-not (orgwise-test-find "secret"))
      ;; Modify file-b externally on disk so we can verify saving file-a
      ;; does NOT scan or reparse untouched file-b.
      (let ((coding-system-for-write 'utf-8-unix))
        (write-region "#+title: B\n\n[[hl:green][beta one]]\n[[hl:blue][beta external]]\n"
                      nil file-b nil 'silent))
      (orgwise-auto-index-mode 1)
      (unwind-protect
          (progn
            ;; Save file-a via a real buffer: should index alpha two, not run org-mode-hook, not scan file-b.
            (let ((buf (find-file-noselect file-a)))
              (unwind-protect
                  (with-current-buffer buf
                    (goto-char (point-max))
                    (insert "[[hl:purple][alpha two]]\n")
                    (let ((org-mode-hook (list (lambda () (setq hook-ran t)))))
                      (save-buffer)))
                (kill-buffer buf)))
            (should-not hook-ran)
            (should (orgwise-test-find "alpha two"))
            (should-not (orgwise-test-find "beta external"))
            ;; Save extra-file (in orgwise-files): should be indexed.
            (let ((buf (find-file-noselect extra-file)))
              (unwind-protect
                  (with-current-buffer buf
                    (goto-char (point-max))
                    (insert "[[hl:orange][extra two]]\n")
                    (save-buffer))
                (kill-buffer buf)))
            (should (orgwise-test-find "extra two"))
            ;; Save outside-file and excluded-file: should NOT be indexed.
            (dolist (f (list outside-file excluded-file))
              (let ((buf (find-file-noselect f)))
                (unwind-protect
                    (with-current-buffer buf
                      (goto-char (point-max))
                      (insert "[[hl:yellow][never indexed]]\n")
                      (save-buffer))
                  (kill-buffer buf))))
            (should-not (orgwise-test-find "never indexed")))
        (orgwise-auto-index-mode -1)))))

(ert-deftest orgwise-sync-freshness-detects-external-create-edit-delete ()
  (orgwise-with-temp-home
    (let ((file-a (orgwise-test-write "a.org" "#+title: A\n\n[[hl:yellow][alpha one]]\n"))
          (file-b (orgwise-test-write "b.org" "#+title: B\n\n[[hl:green][beta one]]\n")))
      (orgwise-test-write "unchanged.org" "#+title: U\n\n[[hl:aqua][steady one]]\n")
      (orgwise-index)
      ;; Externally edit a.org, create c.org, delete b.org.
      (let ((coding-system-for-write 'utf-8-unix))
        (write-region "#+title: A\n\n[[hl:yellow][alpha one]]\n[[hl:blue][alpha edited]]\n"
                      nil file-a nil 'silent))
      (orgwise-test-write "c.org" "#+title: C\n\n[[hl:purple][gamma new]]\n")
      (delete-file file-b)
      (let ((stats (orgwise-sync-freshness)))
        (should (= (plist-get stats :parsed) 2))
        (should (= (plist-get stats :new) 2))
        (should (= (plist-get stats :missing) 1)))
      (should (orgwise-test-find "alpha edited"))
      (should (orgwise-test-find "gamma new"))
      (should (orgwise-test-find "steady one"))
      (should (plist-get (orgwise-test-find "beta one") :missing))
      ;; Second sweep with no changes parses nothing.
      (let ((stats2 (orgwise-sync-freshness)))
        (should (= (plist-get stats2 :parsed) 0))
        (should (= (plist-get stats2 :new) 0))
        (should (= (plist-get stats2 :updated) 0))
        (should (= (plist-get stats2 :missing) 0))))))

(ert-deftest orgwise-sync-before-open-honored-by-review-and-browse ()
  (orgwise-with-temp-home
    (orgwise-test-write "a.org" "#+title: A\n\n[[hl:yellow][initial card]]\n")
    (orgwise-index)
    ;; External file for browse.
    (orgwise-test-write "b.org" "#+title: B\n\n[[hl:green][external for browse]]\n")
    (let ((orgwise-sync-before-open nil))
      (orgwise-browse)
      (when-let ((buf (get-buffer "*orgwise-browse*")))
        (kill-buffer buf)))
    (should-not (orgwise-test-find "external for browse"))
    (let ((orgwise-sync-before-open t))
      (orgwise-browse)
      (unwind-protect
          (with-current-buffer "*orgwise-browse*"
            (should (string-match-p "external for browse" (buffer-string))))
        (when-let ((buf (get-buffer "*orgwise-browse*")))
          (kill-buffer buf))))
    (should (orgwise-test-find "external for browse"))
    ;; External file for review.
    (orgwise-test-write "c.org" "#+title: C\n\n[[hl:purple][external for review]]\n")
    (let ((orgwise-sync-before-open nil))
      (orgwise-review)
      (when-let ((buf (get-buffer "*orgwise-review*")))
        (kill-buffer buf)))
    (should-not (orgwise-test-find "external for review"))
    (let ((orgwise-sync-before-open t))
      (orgwise-review)
      (when-let ((buf (get-buffer "*orgwise-review*")))
        (kill-buffer buf)))
    (should (orgwise-test-find "external for review"))))

(ert-deftest orgwise-highlight-at-point-test ()
  "Resolve highlights uniformly across Org, Review, Browse, Missing, and hooks."
  (orgwise-with-temp-home
    (let ((file (orgwise-test-write
                 "notes.org"
                 (concat "#+title: Synthesis Book\n"
                         "#+author: Ada Lovelace\n\n"
                         "* Chapter 1\n"
                         "[[hl:yellow][indexed passage]][fn:: a note]\n"))))
      (orgwise-index)
      (let ((indexed (orgwise-test-find "indexed passage")))
        (should indexed)
        ;; 1. Live Org buffer (indexed highlight).
        (with-current-buffer (find-file-noselect file)
          (unwind-protect
              (progn
                (goto-char (point-min))
                (search-forward "indexed passage")
                (let ((hl (orgwise-highlight-at-point)))
                  (should hl)
                  (should (equal (plist-get hl :id) (plist-get indexed :id)))
                  (should (equal (plist-get hl :text) "indexed passage"))
                  (should (equal (plist-get hl :note) "a note"))))
            (kill-buffer (current-buffer))))
        ;; 2. Live Org buffer (unindexed highlight synthesized on the fly).
        (let ((unindexed-file (orgwise-test-write
                               "draft.org"
                               "#+title: Draft\n\n[[hl:green][fresh passage]]\n")))
          (with-current-buffer (find-file-noselect unindexed-file)
            (unwind-protect
                (progn
                  (goto-char (point-min))
                  (search-forward "fresh passage")
                  (let ((hl (orgwise-highlight-at-point)))
                    (should hl)
                    (should (equal (plist-get hl :text) "fresh passage"))
                    (should (equal (plist-get hl :color) "green"))
                    (should (equal (plist-get hl :source-title) "Draft"))))
              (kill-buffer (current-buffer)))))
        ;; 3. Review mode.
        (orgwise-review)
        (unwind-protect
            (with-current-buffer "*orgwise-review*"
              (let ((hl (orgwise-highlight-at-point)))
                (should hl)
                (should (equal (plist-get hl :id) (plist-get indexed :id)))))
          (when-let ((buf (get-buffer "*orgwise-review*")))
            (kill-buffer buf)))
        ;; 4. Browse mode.
        (orgwise-browse)
        (unwind-protect
            (with-current-buffer "*orgwise-browse*"
              (goto-char (point-min))
              (search-forward "indexed passage")
              (let ((hl (orgwise-highlight-at-point)))
                (should hl)
                (should (equal (plist-get hl :id) (plist-get indexed :id)))))
          (when-let ((buf (get-buffer "*orgwise-browse*")))
            (kill-buffer buf)))
        ;; 5. Missing mode.
        (orgwise-test-write "notes.org" "#+title: Synthesis Book\n\n* Chapter 1\n")
        (orgwise-index)
        (orgwise-missing)
        (unwind-protect
            (with-current-buffer "*orgwise-missing*"
              (goto-char (point-min))
              (search-forward "indexed passage")
              (let ((hl (orgwise-highlight-at-point)))
                (should hl)
                (should (equal (plist-get hl :id) (plist-get indexed :id)))
                (should (plist-get hl :missing))))
          (when-let ((buf (get-buffer "*orgwise-missing*")))
            (kill-buffer buf)))
        ;; 6. Extensible buffer-local & hook dispatch.
        (with-temp-buffer
          (setq-local orgwise-highlight-at-point-function
                      (lambda () '(:id "custom-1" :text "custom hl")))
          (should (equal (plist-get (orgwise-highlight-at-point) :id)
                         "custom-1")))
        (with-temp-buffer
          (let ((orgwise-highlight-at-point-functions
                 (cons (lambda () '(:id "hook-1" :text "hook hl"))
                       orgwise-highlight-at-point-functions)))
            (should (equal (plist-get (orgwise-highlight-at-point) :id)
                           "hook-1"))))))))

(ert-deftest orgwise-actions-registry-and-transient-test ()
  "Register custom Synthesis Actions and drive them via Transient and runner."
  (orgwise-with-temp-home
    (orgwise-test-write "a.org" "#+title: Source A\n\n[[hl:yellow][actionable idea]]\n")
    (orgwise-index)
    (let* ((hl (orgwise-test-find "actionable idea"))
           (captured nil)
           (custom-fn (lambda (item)
                        (setq captured (plist-get item :text))
                        :anki-ok))
           (orgwise-actions
            (append orgwise-actions
                    (list (list "k" "Send to Anki" custom-fn "Custom")))))
      ;; Transient prefix is defined.
      (should (fboundp 'orgwise-act))
      (should (get 'orgwise-act 'transient--prefix))
      ;; Dynamic suffix generation includes built-in and custom actions.
      (let ((suffixes (orgwise--action-transient-specs)))
        (should (cl-some (lambda (spec)
                           (and (equal (car spec) "k")
                                (equal (cadr spec) "Send to Anki")))
                         suffixes))
        (should (cl-some (lambda (spec)
                           (equal (car spec) "p"))
                         suffixes)))
      ;; Programmatic runner by key and by function.
      (should (eq (orgwise-run-action "k" hl) :anki-ok))
      (should (equal captured "actionable idea"))
      (setq captured nil)
      (should (eq (orgwise-run-action custom-fn hl) :anki-ok))
      (should (equal captured "actionable idea")))))

(ert-deftest orgwise-copy-citation-formats-test ()
  "Format and copy highlight quotes with citations in org, markdown, and plain."
  (orgwise-with-temp-home
    (orgwise-test-write
     "essay.org"
     (concat "#+title: Deep Work\n"
             "#+author: Cal Newport\n"
             "#+source: https://example.com/deep-work\n\n"
             "[[hl:yellow][Clarity about what matters]][fn:: key takeaway]\n"))
    (orgwise-index)
    (let ((hl (orgwise-test-find "Clarity about what matters"))
          (kill-ring nil))
      ;; Org format.
      (let ((org-str (orgwise-copy-citation hl 'org)))
        (should (string-match-p "#\\+begin_quote" org-str))
        (should (string-match-p "Clarity about what matters" org-str))
        (should (string-match-p "Cal Newport" org-str))
        (should (string-match-p "https://example.com/deep-work" org-str))
        (should (equal (car kill-ring) org-str)))
      ;; Markdown format.
      (let ((md-str (orgwise-copy-citation hl 'markdown)))
        (should (string-match-p "^> Clarity about what matters" md-str))
        (should (string-match-p "\\[Deep Work\\](https://example.com/deep-work)" md-str))
        (should (equal (car kill-ring) md-str)))
      ;; Plain text format.
      (let ((plain-str (orgwise-copy-citation hl 'plain)))
        (should (string-match-p "\"Clarity about what matters\"" plain-str))
        (should (string-match-p "Cal Newport" plain-str))
        (should (string-match-p "Deep Work" plain-str))
        (should (equal (car kill-ring) plain-str))))))

(ert-deftest orgwise-capture-todo-test ()
  "Create TODOs via plain Org fallback and stubbed org-capture."
  (orgwise-with-temp-home
    (orgwise-test-write
     "book.org"
     "#+title: Systems Thinking\n\n* Chapter 2\n[[hl:orange][Build feedback loops]]\n")
    (orgwise-index)
    (let* ((hl (orgwise-test-find "Build feedback loops"))
           (todo-file (expand-file-name "tasks.org" org-directory))
           (orgwise-todo-file todo-file)
           (orgwise-capture-template nil))
      ;; Plain Org fallback appends a TODO heading.
      (let ((result (orgwise-capture-todo hl)))
        (should (equal result todo-file))
        (should (file-exists-p todo-file))
        (let ((body (with-temp-buffer
                      (insert-file-contents todo-file)
                      (buffer-string))))
          (should (string-match-p "^\\* TODO Build feedback loops" body))
          (should (string-match-p "Systems Thinking" body))))
      ;; When orgwise-capture-template is set and org-capture is bound, delegate.
      (let ((orgwise-capture-template "t")
            (called nil))
        (cl-letf (((symbol-function 'org-capture)
                   (lambda (&optional _goto keys)
                     (setq called keys)
                     :captured)))
          (should (eq (orgwise-capture-todo hl) :captured))
          (should (equal called "t")))))))

(ert-deftest orgwise-promote-plain-new-and-append-test ()
  "Promote highlights to new and existing plain Org notes with ID backlinks."
  (orgwise-with-temp-home
    (let* ((src-file (orgwise-test-write
                      "reading.org"
                      (concat "#+title: Atomic Notes\n"
                              "#+author: S. Ahrens\n\n"
                              "* Slip-box\n"
                              "[[hl:green][Write one idea per note]][fn:: core rule]\n")))
           (notes-dir (expand-file-name "permanent" org-directory))
           (orgwise-promote-backend 'plain)
           (orgwise-promote-directory notes-dir)
           (orgwise-promote-ensure-source-id t))
      (orgwise-index)
      (let* ((hl (orgwise-test-find "Write one idea per note"))
             (id (plist-get hl :id))
             (note-file (orgwise-promote hl "Evergreen Idea")))
        (should (file-exists-p note-file))
        ;; Source heading now has an :ID: property.
        (let ((src-content (with-temp-buffer
                             (insert-file-contents src-file)
                             (buffer-string))))
          (should (string-match-p ":ID:[ \t]+\\S-+" src-content)))
        ;; Promoted note contains quote, note, and id: backlink.
        (let ((note-content (with-temp-buffer
                              (insert-file-contents note-file)
                              (buffer-string))))
          (should (string-match-p "Write one idea per note" note-content))
          (should (string-match-p "core rule" note-content))
          (should (string-match-p "\\[\\[id:" note-content)))
        ;; Highlight stays active (unmuted) and records :promoted-to.
        (let ((updated (orgwise-test-find "Write one idea per note")))
          (should-not (plist-get updated :muted))
          (should (plist-get updated :promoted-to))
          (should (= 1 (length (plist-get updated :promoted-to)))))
        ;; Journal event is path-free (does not leak machine-local temp root).
        (let* ((jfile (orgwise-host-journal-file))
               (jtext (with-temp-buffer
                        (insert-file-contents jfile)
                        (buffer-string))))
          (should (string-match-p ":type promote" jtext))
          (should-not (string-match-p (regexp-quote notes-dir) jtext)))
        ;; Append into an existing note.
        (let ((existing (expand-file-name "moc.org" notes-dir)))
          (with-temp-file existing
            (insert "#+title: Map of Content\n\n* Ideas\n"))
          (orgwise-promote-append hl existing)
          (let ((moc-content (with-temp-buffer
                               (insert-file-contents existing)
                               (buffer-string))))
            (should (string-match-p "Write one idea per note" moc-content))))
        ;; Replay from disk preserves both promotions and JSON exports promoted_to.
        (orgwise--reset-state)
        (let* ((replayed (orgwise-test-find "Write one idea per note"))
               (json-file (expand-file-name "out.json" orgwise-directory)))
          (should (equal (plist-get replayed :id) id))
          (should (= 2 (length (plist-get replayed :promoted-to))))
          (orgwise-export-json json-file)
          (let* ((data (json-read-file json-file))
                 (items (cdr (assoc 'highlights data)))
                 (entry (aref items 0))
                 (promos (cdr (assoc 'promoted_to entry))))
            (should (= 2 (length promos)))))))))

(ert-deftest orgwise-promote-no-source-id-test ()
  "When orgwise-promote-ensure-source-id is nil, leave source untouched."
  (orgwise-with-temp-home
    (let* ((initial (concat "#+title: Untouched Source\n"
                            "#+source: https://example.com/untouched\n\n"
                            "* Section\n"
                            "[[hl:yellow][Do not mutate my heading]]\n"))
           (src-file (orgwise-test-write "untouched.org" initial))
           (notes-dir (expand-file-name "permanent" org-directory))
           (orgwise-promote-backend 'plain)
           (orgwise-promote-directory notes-dir)
           (orgwise-promote-ensure-source-id nil))
      (orgwise-index)
      (let* ((hl (orgwise-test-find "Do not mutate my heading"))
             (note-file (orgwise-promote hl "Clean Backlink")))
        (should (file-exists-p note-file))
        ;; Source file is byte-for-byte unchanged (no :ID: drawer injected).
        (should (equal initial
                       (with-temp-buffer
                         (insert-file-contents src-file)
                         (buffer-string))))
        ;; Promoted note uses URL or file: backlink instead of id:.
        (let ((note-content (with-temp-buffer
                              (insert-file-contents note-file)
                              (buffer-string))))
          (should-not (string-match-p "\\[\\[id:" note-content))
          (should (string-match-p "https://example.com/untouched" note-content)))))))

(ert-deftest orgwise-promote-backend-detection-test ()
  "Auto-detect org-roam, denote, and plain backends with stubbed packages."
  (orgwise-with-temp-home
    (orgwise-test-write "s.org" "#+title: S\n\n[[hl:blue][Backend test]]\n")
    (orgwise-index)
    (let ((hl (orgwise-test-find "Backend test"))
          (orgwise-promote-backend 'auto)
          (orgwise-promote-ensure-source-id nil))
      ;; Default (neither org-roam nor denote loaded).
      (cl-letf (((symbol-function 'org-roam-capture-) nil)
                ((symbol-function 'denote) nil))
        (fmakunbound 'org-roam-capture-)
        (fmakunbound 'denote)
        (should (eq (orgwise-detect-promote-backend) 'plain)))
      ;; Stubbed org-roam.
      (let ((roam-called nil))
        (cl-letf (((symbol-function 'org-roam-capture-)
                   (lambda (&rest args)
                     (setq roam-called args)
                     "roam:node-123")))
          (should (eq (orgwise-detect-promote-backend) 'org-roam))
          (orgwise-promote hl "Roam Note")
          (should roam-called)
          (should (member "roam:Roam Note"
                          (plist-get (orgwise-test-find "Backend test")
                                     :promoted-to)))))
      ;; Stubbed denote (when org-roam is absent).
      (let ((denote-called nil))
        (cl-letf (((symbol-function 'denote)
                   (lambda (title &rest _args)
                     (setq denote-called title)
                     (let ((f (expand-file-name "20261205T000000--denote-note.org"
                                                org-directory)))
                       (with-temp-file f (insert (format "#+title: %s\n" title)))
                       f))))
          (should (eq (orgwise-detect-promote-backend) 'denote))
          (orgwise-promote hl "Denote Note")
          (should (equal denote-called "Denote Note"))
          (should (member "denote:Denote Note"
                          (plist-get (orgwise-test-find "Backend test")
                                     :promoted-to))))))))

(ert-deftest orgwise-sources-list-groups-by-source-key ()
  (orgwise-with-temp-home
    (let ((orgwise-now-function (lambda () (encode-time 0 0 12 5 12 2026 t))))
      (orgwise-test-write
       "readings.org"
       (concat
        "#+title: Shared Readings\n\n"
        "* First Article\n"
        ":PROPERTIES:\n"
        ":URL: https://example.com/first\n"
        ":AUTHOR: Alice\n"
        ":SITE: Example\n"
        ":END:\n"
        "Paragraph one [[hl:yellow][First passage]]\n"
        "Paragraph two [[hl:green][Second passage]][fn:: Key insight]\n\n"
        "* Second Article\n"
        ":PROPERTIES:\n"
        ":URL: https://example.com/second\n"
        ":AUTHOR: Bob\n"
        ":END:\n"
        "Only [[hl:blue][Other passage]]\n"))
      (orgwise-index)
      (let* ((sources (orgwise-sources-list "2026-12-05"))
             (s1 (cl-find "https://example.com/first" sources
                          :key (lambda (s) (plist-get s :source-key))
                          :test #'equal))
             (s2 (cl-find "https://example.com/second" sources
                          :key (lambda (s) (plist-get s :source-key))
                          :test #'equal)))
        (should (= (length sources) 2))
        (should s1)
        (should s2)
        (should (equal (plist-get s1 :title) "First Article"))
        (should (equal (plist-get s1 :author) "Alice"))
        (should (equal (plist-get s1 :site) "Example"))
        (should (equal (plist-get s1 :source-url) "https://example.com/first"))
        (should (= (plist-get s1 :count) 2))
        (should (= (plist-get s1 :due) 2))
        (should (eq (plist-get s1 :tuning) 'normal))
        (should (equal (mapcar (lambda (h) (plist-get h :text))
                               (plist-get s1 :highlights))
                       '("First passage" "Second passage")))
        (should (equal (plist-get s2 :title) "Second Article"))
        (should (= (plist-get s2 :count) 1))))))

(ert-deftest orgwise-sources-buffer-and-tuning-persistence ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "readings.org"
     (concat
      "* Alpha Book\n"
      ":PROPERTIES:\n"
      ":URL: https://example.com/alpha\n"
      ":AUTHOR: Ada\n"
      ":END:\n"
      "[[hl:yellow][Alpha one]]\n"
      "[[hl:green][Alpha two]]\n\n"
      "* Beta Essay\n"
      ":PROPERTIES:\n"
      ":URL: https://example.com/beta\n"
      ":SITE: Substack\n"
      ":END:\n"
      "[[hl:blue][Beta one]]\n"))
    (orgwise-index)
    (let ((buf (orgwise-sources)))
      (unwind-protect
          (with-current-buffer buf
            (should (derived-mode-p 'orgwise-sources-mode))
            (should (string-match-p "Alpha Book" (buffer-string)))
            (should (string-match-p "Ada" (buffer-string)))
            (should (string-match-p "Beta Essay" (buffer-string)))
            (should (string-match-p "Substack" (buffer-string)))
            ;; Tune Alpha Book to 'more and verify buffer & persistence.
            (goto-char (point-min))
            (search-forward "Alpha Book")
            (beginning-of-line)
            (orgwise-sources-tune 'more)
            (should (eq (orgwise-tuning-level 'source "https://example.com/alpha") 'more))
            (should (string-match-p "more" (buffer-string))))
        (when (buffer-live-p buf) (kill-buffer buf))))
    ;; Reset and reload from journal to confirm persistence.
    (orgwise--reset-state)
    (let ((s (cl-find "https://example.com/alpha" (orgwise-sources-list)
                      :key (lambda (x) (plist-get x :source-key))
                      :test #'equal)))
      (should (eq (plist-get s :tuning) 'more)))))

(ert-deftest orgwise-source-view-reading-order-and-at-point ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "book.org"
     (concat
      "#+title: Deep Work\n"
      "#+author: Cal Newport\n"
      "#+filetags: :focus:\n\n"
      "* Chapter 1\n"
      ":PROPERTIES:\n"
      ":URL: https://example.com/deep-work\n"
      ":SITE: Book\n"
      ":END:\n"
      "First [[hl:green][Deep work is valuable]][fn:: Core thesis]\n"
      "Second [[hl:orange][Schedule every minute]]\n"))
    (orgwise-index)
    (let ((h1 (orgwise-test-find "Deep work is valuable")))
      (orgwise-promote h1 "Deep Work Thesis"))
    (let ((buf (orgwise-source-view "https://example.com/deep-work")))
      (unwind-protect
          (with-current-buffer buf
            (should (derived-mode-p 'orgwise-source-view-mode))
            (let ((content (buffer-string)))
              (should (string-match-p "Deep Work" content))
              (should (string-match-p "Cal Newport" content))
              (should (string-match-p "https://example.com/deep-work" content))
              (should (string-match-p "green (Idea)" content))
              (should (string-match-p "Core thesis" content))
              (should (string-match-p "plain:" content))
              (should (string-match-p "focus" content))
              ;; Reading order: first highlight precedes second highlight.
              (should (< (string-match "Deep work is valuable" content)
                         (string-match "Schedule every minute" content))))
            ;; orgwise-highlight-at-point resolves highlight at point.
            (goto-char (point-min))
            (search-forward "Deep work is valuable")
            (let ((at-pt (orgwise-highlight-at-point)))
              (should at-pt)
              (should (equal (plist-get at-pt :text) "Deep work is valuable")))
            ;; Next highlight moves to the second highlight.
            (orgwise-source-view-next)
            (let ((at-pt2 (orgwise-highlight-at-point)))
              (should at-pt2)
              (should (equal (plist-get at-pt2 :text) "Schedule every minute")))
            ;; Source tuning from reading view updates tuning.
            (orgwise-source-view-tune 'less)
            (should (eq (orgwise-tuning-level 'source "https://example.com/deep-work")
                        'less))
            (should (string-match-p "less" (buffer-string))))
        (when (buffer-live-p buf) (kill-buffer buf))))))

(ert-deftest orgwise-source-export-org-and-markdown ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "essay.org"
     (concat
      "* Craft of Code\n"
      ":PROPERTIES:\n"
      ":URL: https://example.com/craft\n"
      ":AUTHOR: Grace\n"
      ":SITE: Journal\n"
      ":END:\n"
      "[[hl:green][Simplicity scales]][fn:: Keep interfaces deep]\n"
      "[[hl:yellow][Read before writing]]\n"))
    (orgwise-index)
    (let* ((key "https://example.com/craft")
           (org-str (orgwise-format-source-summary key 'org))
           (md-str (orgwise-format-source-summary key 'markdown)))
      ;; Org summary contains title, metadata, highlights in order, and note.
      (should (string-match-p "#\\+title: Craft of Code" org-str))
      (should (string-match-p "Grace" org-str))
      (should (string-match-p "https://example.com/craft" org-str))
      (should (string-match-p "Simplicity scales" org-str))
      (should (string-match-p "Keep interfaces deep" org-str))
      (should (< (string-match "Simplicity scales" org-str)
                 (string-match "Read before writing" org-str)))
      ;; Markdown summary contains heading, metadata, highlights in order, and note.
      (should (string-match-p "^# Craft of Code" md-str))
      (should (string-match-p "Grace" md-str))
      (should (string-match-p "https://example.com/craft" md-str))
      (should (string-match-p "> Simplicity scales" md-str))
      (should (string-match-p "Keep interfaces deep" md-str))
      (should (< (string-match "Simplicity scales" md-str)
                 (string-match "Read before writing" md-str)))
      ;; File export writes exact formatted summary.
      (let ((org-out (expand-file-name "summary.org" orgwise-directory))
            (md-out (expand-file-name "summary.md" orgwise-directory)))
        (orgwise-export-source key 'org org-out)
        (orgwise-export-source key 'markdown md-out)
        (should (equal (with-temp-buffer
                         (insert-file-contents org-out)
                         (buffer-string))
                       org-str))
        (should (equal (with-temp-buffer
                         (insert-file-contents md-out)
                         (buffer-string))
                       md-str)))
      ;; Buffer export returns a live buffer with the summary.
      (let ((buf (orgwise-export-source key 'markdown)))
        (unwind-protect
            (with-current-buffer buf
              (should (equal (buffer-string) md-str)))
          (when (buffer-live-p buf) (kill-buffer buf)))))))

(ert-deftest orgwise-review-resurfacing-feedback-and-previews ()
  (orgwise-with-temp-home
    (let ((orgwise-now-function (lambda () (encode-time 0 0 12 20 6 2026 t))))
      (orgwise-test-write
       "resurface.org"
       (concat "#+title: Resurfacing Book\n\n"
               "* Notes\n"
               "[[hl:green][First idea to keep.]]\n"
               "[[hl:blue][Second idea to see sooner.]]\n"
               "[[hl:yellow][Third idea to see less.]]\n"))
      (orgwise-index)
      (let* ((hl1 (orgwise-test-find "First idea to keep."))
             (id1 (plist-get hl1 :id)))
        ;; Give hl1 a prior review so Keep/Sooner/Less previews differ and reflect tuning.
        (orgwise-grade id1 'good "2026-06-01")
        (orgwise-grade id1 'good "2026-06-02")
        ;; Tune green to 'less (2.0x multiplier) so previews incorporate Frequency Tuning.
        (orgwise-tune 'color "green" 'less)
        (unwind-protect
            (progn
              (orgwise-review)
              (with-current-buffer "*orgwise-review*"
                (let ((text (buffer-string)))
                  ;; Resurfacing Feedback labels present; Anki jargon absent.
                  (should (string-match-p "Keep" text))
                  (should (string-match-p "Sooner" text))
                  (should (string-match-p "Less" text))
                  (should (string-match-p "Mute" text))
                  (should (string-match-p "Skip" text))
                  (should-not (string-match-p "\\bAgain\\b\\|\\bHard\\b\\|\\bGood\\b\\|\\bEasy\\b" text))
                  (should-not (string-match-p "\\bEF\\b\\|\\breps\\b\\|\\blapses\\b" text))
                  ;; Colour Role label shown.
                  (should (string-match-p "Idea" text))
                  ;; Next-due interval previews reflect tuning (hl1 interval=6, good*2.5=15, *2.0=30 -> 1mo).
                  (should (string-match-p "Keep (1mo)" text)))
                ;; Press Keep (good) on hl1, Sooner (hard) on hl2, Less (easy) on hl3.
                (orgwise-review-good)
                (should (= (plist-get (orgwise-test-find "First idea to keep.") :interval) 30))
                (orgwise-review-hard)
                (should (= (plist-get (orgwise-test-find "Second idea to see sooner.") :repetitions) 1))
                (orgwise-review-easy)
                (should (= (plist-get (orgwise-test-find "Third idea to see less.") :repetitions) 1))))
          (when-let ((buf (get-buffer "*orgwise-review*")))
            (kill-buffer buf)))))))

(ert-deftest orgwise-review-session-undo-roundtrip ()
  (orgwise-with-temp-home
    (let ((orgwise-now-function (lambda () (encode-time 0 0 12 20 6 2026 t))))
      (orgwise-test-write
       "undo.org"
       (concat "#+title: Undo Book\n\n"
               "* Notes\n"
               "[[hl:yellow][Card one.]]\n"
               "[[hl:yellow][Card two.]]\n"))
      (orgwise-index)
      (unwind-protect
          (progn
            (orgwise-review)
            (with-current-buffer "*orgwise-review*"
              (let ((first-id orgwise-review--id))
                ;; 1. Keep (grade good) -> advances, then Undo restores card and appends undo event.
                (orgwise-review-good)
                (should-not (equal orgwise-review--id first-id))
                (should (= (plist-get (orgwise--public first-id) :repetitions) 1))
                (orgwise-review-undo)
                (should (equal orgwise-review--id first-id))
                (should (= (plist-get (orgwise--public first-id) :repetitions) 0))
                (should (= orgwise-review--done 0))
                ;; 2. Mute -> advances, then Undo unmutes and restores card.
                (orgwise-review-discard)
                (should (plist-get (orgwise--public first-id) :muted))
                (orgwise-review-undo)
                (should (equal orgwise-review--id first-id))
                (should-not (plist-get (orgwise--public first-id) :muted))
                ;; 3. Skip -> advances without journal event, Undo restores card.
                (orgwise-review-skip)
                (should-not (equal orgwise-review--id first-id))
                (orgwise-review-undo)
                (should (equal orgwise-review--id first-id))
                ;; Verify compensating undo events were persisted in journal.
                (let ((events (orgwise--read-all-events)))
                  (should (>= (cl-count-if (lambda (e) (eq (plist-get e :type) 'undo))
                                           events)
                              2))))))
        (when-let ((buf (get-buffer "*orgwise-review*")))
          (kill-buffer buf))))))

(ert-deftest orgwise-review-live-context-toggle ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "context.org"
     (concat "#+title: Deep Essay\n\n"
             "* Chapter One\n\n"
             "Preceding paragraph alpha with unique setup text.\n\n"
             "Here is [[hl:yellow][the core sentence]] in the middle.\n\n"
             "Following paragraph omega with unique conclusion text.\n"))
    (orgwise-index)
    (let* ((hl (orgwise-test-find "the core sentence"))
           (live (orgwise-live-context hl 1)))
      (should (string-match-p "Preceding paragraph alpha" live))
      (should (string-match-p "Following paragraph omega" live))
      (unwind-protect
          (progn
            (orgwise-review)
            (with-current-buffer "*orgwise-review*"
              (should-not (string-match-p "Context (expanded)" (buffer-string)))
              (orgwise-review-toggle-context)
              (let ((expanded (buffer-string)))
                (should (string-match-p "Context (expanded)" expanded))
                (should (string-match-p "Preceding paragraph alpha" expanded))
                (should (string-match-p "Following paragraph omega" expanded)))
              (orgwise-review-toggle-context)
              (should-not (string-match-p "Context (expanded)" (buffer-string)))))
        (when-let ((buf (get-buffer "*orgwise-review*")))
          (kill-buffer buf))))))

(ert-deftest orgwise-review-scoped-sessions ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "book-a.org"
     (concat "#+title: Book Alpha\n"
             "#+filetags: :alpha:\n\n"
             "* Ch1\n"
             "[[hl:green][Alpha green idea.]]\n"
             "[[hl:yellow][Alpha yellow passage.]]\n"))
    (orgwise-test-write
     "book-b.org"
     (concat "#+title: Book Beta\n"
             "#+filetags: :beta:\n\n"
             "* Ch1\n"
             "[[hl:green][Beta green idea.]]\n"))
    (orgwise-index)
    (let* ((hl-ag (orgwise-test-find "Alpha green idea."))
           (hl-ay (orgwise-test-find "Alpha yellow passage."))
           (hl-bg (orgwise-test-find "Beta green idea."))
           (sk-a (plist-get hl-ag :source-key)))
      ;; Filter by :source-key
      (should (= (length (orgwise-review-queue nil (list :source-key sk-a))) 2))
      ;; Filter by :color
      (should (= (length (orgwise-review-queue nil (list :color "green"))) 2))
      ;; Filter by :tag
      (should (equal (orgwise-review-queue nil (list :tag "beta"))
                     (list (plist-get hl-bg :id))))
      ;; Filter by :ids and :limit
      (should (equal (orgwise-review-queue
                      nil (list :ids (list (plist-get hl-bg :id)
                                           (plist-get hl-ay :id))
                                :limit 1))
                     (list (plist-get hl-bg :id))))
      ;; Opening scoped review shows scope in header and queues only matching cards.
      (unwind-protect
          (progn
            (orgwise-review (list :color "green" :tag "alpha"))
            (with-current-buffer "*orgwise-review*"
              (should (equal orgwise-review--queue (list (plist-get hl-ag :id))))
              (let ((text (buffer-string)))
                (should (string-match-p "Alpha green idea" text))
                (should (string-match-p "green" text))
                (should (string-match-p "alpha" text)))))
        (when-let ((buf (get-buffer "*orgwise-review*")))
          (kill-buffer buf))))))

(ert-deftest orgwise-review-tag-editing-and-undo ()
  (orgwise-with-temp-home
    (let ((file (orgwise-test-write
                 "tagged.org"
                 (concat "#+title: Tagged Book\n"
                         "#+filetags: :vault_tag:\n\n"
                         "* Chapter :chap_tag:\n"
                         "[[hl:yellow][A tagged highlight.]]\n"))))
      (orgwise-index)
      (let* ((hl (orgwise-test-find "A tagged highlight."))
             (id (plist-get hl :id))
             (orig-contents (with-temp-buffer
                              (insert-file-contents file)
                              (buffer-string))))
        ;; orgwise-all-tags includes vault Org tags.
        (should (member "vault_tag" (orgwise-all-tags)))
        (should (member "chap_tag" (orgwise-all-tags)))
        ;; orgwise-set-review-tags computes add/remove diff and returns event IDs.
        (let ((eids1 (orgwise-set-review-tags id '("focus" "evergreen"))))
          (should (= (length eids1) 2))
          (should (equal (sort (copy-sequence (plist-get (orgwise--public id) :review-tags))
                               #'string-lessp)
                         '("evergreen" "focus")))
          ;; Replace "focus" with "project" -> 1 add + 1 remove = 2 events.
          (let ((eids2 (orgwise-set-review-tags id '("evergreen" "project"))))
            (should (= (length eids2) 2))
            (should (equal (sort (copy-sequence (plist-get (orgwise--public id) :review-tags))
                                 #'string-lessp)
                           '("evergreen" "project")))))
        ;; Org file was never mutated.
        (should (equal (with-temp-buffer
                         (insert-file-contents file)
                         (buffer-string))
                       orig-contents))
        ;; In *orgwise-review*, `t' uses orgwise-edit-tags, displays read-only Org tags,
        ;; and Undo reverses the whole tag diff.
        (unwind-protect
            (progn
              (orgwise-review)
              (with-current-buffer "*orgwise-review*"
                (let ((text (buffer-string)))
                  (should (string-match-p "Org tags" text))
                  (should (string-match-p "vault_tag" text)))
                (cl-letf (((symbol-function 'completing-read-multiple)
                           (lambda (prompt &rest _args)
                             (should (string-match-p "vault_tag" prompt))
                             '("evergreen" "newtag"))))
                  (orgwise-review-tag))
                (should (member "newtag" (plist-get (orgwise--public id) :review-tags)))
                (should-not (member "project" (plist-get (orgwise--public id) :review-tags)))
                ;; Undo reverses both the add and remove in one press.
                (orgwise-review-undo)
                (should-not (member "newtag" (plist-get (orgwise--public id) :review-tags)))
                (should (member "project" (plist-get (orgwise--public id) :review-tags)))))
          (when-let ((buf (get-buffer "*orgwise-review*")))
            (kill-buffer buf)))))))

(ert-deftest orgwise-review-promotion-and-recolor-integration ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "synth.org"
     (concat "#+title: Synthesis Book\n\n"
             "* Notes\n"
             "[[hl:yellow][Highlight to promote and recolour.]]\n"))
    (orgwise-index)
    (let* ((hl (orgwise-test-find "Highlight to promote and recolour."))
           (orgwise-promote-backend 'plain)
           (orgwise-promote-ensure-source-id nil))
      (orgwise-promote hl "Permanent Idea")
      (unwind-protect
          (progn
            (orgwise-review)
            (with-current-buffer "*orgwise-review*"
              (should (string-match-p "Promoted → plain:" (buffer-string)))
              (orgwise-review-recolor "green")
              (should (equal (plist-get (orgwise-test-find
                                         "Highlight to promote and recolour.")
                                        :color)
                             "green"))
              (should (string-match-p "Idea" (buffer-string)))))
        (when-let ((buf (get-buffer "*orgwise-review*")))
          (kill-buffer buf))))))

(ert-deftest orgwise-browse-live-preview-pane-and-toggle ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "preview.org"
     (concat "#+title: Deep Systems\n"
             "#+author: Ada Lovelace\n"
             "#+filetags: :systems:\n\n"
             "* Architecture :design:\n"
             ":PROPERTIES:\n:URL: https://example.com/deep\n:END:\n"
             "[[hl:green][First highlight with a very long passage for preview testing.]][fn:: Key insight]\n\n"
             "[[hl:orange][Second highlight about actionable steps.]]\n"))
    (orgwise-index)
    (let* ((hl1 (orgwise-test-find "First highlight with a very long passage for preview testing."))
           (hl2 (orgwise-test-find "Second highlight about actionable steps."))
           (id1 (plist-get hl1 :id))
           (orgwise-promote-backend 'plain)
           (orgwise-promote-ensure-source-id nil))
      (orgwise-add-tag id1 "curated")
      (orgwise-promote hl1 "Deep Note")
      (should (boundp 'orgwise-browse-preview))
      (should orgwise-browse-preview)
      (unwind-protect
          (progn
            (orgwise-browse)
            (with-current-buffer "*orgwise-browse*"
              ;; Move to row for id1 explicitly to be sort-order independent.
              (goto-char (point-min))
              (while (and (not (eobp))
                          (not (equal (tabulated-list-get-id) id1)))
                (forward-line 1))
              (run-hooks 'post-command-hook)
              (let ((pbuf (get-buffer "*orgwise-browse-preview*")))
                (should (buffer-live-p pbuf))
                (let ((txt (with-current-buffer pbuf (buffer-string))))
                  (should (string-match-p "First highlight with a very long passage" txt))
                  (should (string-match-p "Key insight" txt))
                  (should (string-match-p "green (Idea)" txt))
                  (should (string-match-p "Source: Architecture" txt))
                  (should (string-match-p "Ada Lovelace" txt))
                  (should (string-match-p "https://example.com/deep" txt))
                  (should (string-match-p "plain:" txt))
                  (should (string-match-p "Org tags:.*systems" txt))
                  (should (string-match-p "Review tags:.*curated" txt))
                  (should (string-match-p "Schedule:" txt))))
              ;; Move to hl2 and verify preview updates.
              (goto-char (point-min))
              (while (and (not (eobp))
                          (not (equal (tabulated-list-get-id) (plist-get hl2 :id))))
                (forward-line 1))
              (run-hooks 'post-command-hook)
              (let ((txt (with-current-buffer "*orgwise-browse-preview*"
                           (buffer-string))))
                (should (string-match-p "Second highlight about actionable steps" txt))
                (should (string-match-p "orange (Action)" txt)))
              ;; Toggle preview off and back on.
              (orgwise-browse-toggle-preview)
              (should-not (get-buffer-window "*orgwise-browse-preview*"))
              (orgwise-browse-toggle-preview)
              (should (buffer-live-p (get-buffer "*orgwise-browse-preview*")))))
        (when-let ((buf (get-buffer "*orgwise-browse*")))
          (kill-buffer buf))
        (when-let ((pbuf (get-buffer "*orgwise-browse-preview*")))
          (kill-buffer pbuf))))))

(ert-deftest orgwise-browse-marking-and-bulk-actions ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "bulk.org"
     (concat "#+title: Bulk Book\n\n"
             "* Chapter 1\n"
             "[[hl:yellow][Bulk highlight one.]][fn:: Note one]\n\n"
             "[[hl:green][Bulk highlight two.]]\n\n"
             "[[hl:blue][Bulk highlight three.]]\n"))
    (orgwise-index)
    (let* ((hl1 (orgwise-test-find "Bulk highlight one."))
           (hl2 (orgwise-test-find "Bulk highlight two."))
           (hl3 (orgwise-test-find "Bulk highlight three."))
           (id1 (plist-get hl1 :id))
           (id2 (plist-get hl2 :id))
           (id3 (plist-get hl3 :id))
           (orgwise-browse-preview nil))
      (unwind-protect
          (progn
            (orgwise-browse)
            (with-current-buffer "*orgwise-browse*"
              ;; Mark all, then unmark all.
              (orgwise-browse-mark-all)
              (should (= (hash-table-count orgwise-browse--marked) 3))
              (orgwise-browse-unmark-all)
              (should (= (hash-table-count orgwise-browse--marked) 0))
              ;; Mark id1 and id2 specifically.
              (dolist (target (list id1 id2))
                (goto-char (point-min))
                (while (and (not (eobp))
                            (not (equal (tabulated-list-get-id) target)))
                  (forward-line 1))
                (orgwise-browse-mark))
              (should (= (hash-table-count orgwise-browse--marked) 2))
              (should (gethash id1 orgwise-browse--marked))
              (should (gethash id2 orgwise-browse--marked))
              (should-not (gethash id3 orgwise-browse--marked))
              ;; Bulk add & remove Review Tags.
              (orgwise-browse-bulk-add-tag "batch")
              (should (member "batch" (plist-get (orgwise--public id1) :review-tags)))
              (should (member "batch" (plist-get (orgwise--public id2) :review-tags)))
              (should-not (member "batch" (plist-get (orgwise--public id3) :review-tags)))
              (orgwise-browse-bulk-remove-tag "batch")
              (should-not (member "batch" (plist-get (orgwise--public id1) :review-tags)))
              (should-not (member "batch" (plist-get (orgwise--public id2) :review-tags)))
              ;; Bulk export (Org, Markdown, JSON).
              (let ((org-out (expand-file-name "bulk.org-export" (orgwise-store-directory)))
                    (md-out (expand-file-name "bulk.md-export" (orgwise-store-directory)))
                    (json-out (expand-file-name "bulk.json-export" (orgwise-store-directory))))
                (orgwise-browse-bulk-export 'org org-out)
                (orgwise-browse-bulk-export 'markdown md-out)
                (orgwise-browse-bulk-export 'json json-out)
                (let ((org-txt (with-temp-buffer (insert-file-contents org-out) (buffer-string)))
                      (md-txt (with-temp-buffer (insert-file-contents md-out) (buffer-string)))
                      (json-data (json-read-file json-out)))
                  (should (string-match-p "Bulk highlight one" org-txt))
                  (should (string-match-p "Bulk highlight two" org-txt))
                  (should-not (string-match-p "Bulk highlight three" org-txt))
                  (should (string-match-p "Bulk highlight one" md-txt))
                  (should (string-match-p "Bulk highlight two" md-txt))
                  (should (= (length (alist-get 'highlights json-data)) 2))))
              ;; Bulk launch scoped review.
              (orgwise-browse-review-marked)
              (with-current-buffer "*orgwise-review*"
                (let ((ids (plist-get orgwise-review--scope :ids)))
                  (should (= (length ids) 2))
                  (should (member id1 ids))
                  (should (member id2 ids))))
              ;; Bulk launch scoped digest (stubbing orgwise-digest when bound).
              (with-current-buffer "*orgwise-browse*"
                (let (digest-scope)
                  (cl-letf (((symbol-function 'orgwise-digest)
                             (lambda (&optional scope) (setq digest-scope scope))))
                    (orgwise-browse-digest-marked))
                  (should (= (length (plist-get digest-scope :ids)) 2)))
                ;; Bulk mute & bulk unmute.
                (orgwise-browse-bulk-mute)
                (should (plist-get (orgwise--public id1) :muted))
                (should (plist-get (orgwise--public id2) :muted))
                (should-not (plist-get (orgwise--public id3) :muted))
                (orgwise-browse-toggle-muted)
                (dolist (target (list id1 id2))
                  (goto-char (point-min))
                  (while (and (not (eobp))
                              (not (equal (tabulated-list-get-id) target)))
                    (forward-line 1))
                  (orgwise-browse-mark))
                (orgwise-browse-bulk-unmute)
                (should-not (plist-get (orgwise--public id1) :muted))
                (should-not (plist-get (orgwise--public id2) :muted)))))
        (dolist (name '("*orgwise-browse*" "*orgwise-browse-preview*" "*orgwise-review*"))
          (when-let ((buf (get-buffer name)))
            (kill-buffer buf)))))))

(ert-deftest orgwise-browse-single-row-actions-and-at-point ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "single.org"
     (concat "#+title: Single Row\n\n"
             "* Notes\n"
             "[[hl:yellow][Single row highlight text.]]\n"))
    (orgwise-index)
    (let ((orgwise-browse-preview nil))
      (unwind-protect
          (progn
            (orgwise-browse)
            (with-current-buffer "*orgwise-browse*"
              (goto-char (point-min))
              ;; Verify keymap bindings.
              (should (eq (lookup-key orgwise-browse-mode-map (kbd "t")) #'orgwise-browse-tag))
              (should (eq (lookup-key orgwise-browse-mode-map (kbd "n")) #'orgwise-browse-edit-note))
              (should (eq (lookup-key orgwise-browse-mode-map (kbd "c")) #'orgwise-browse-recolor))
              (should (eq (lookup-key orgwise-browse-mode-map (kbd "C")) #'orgwise-browse-filter-color))
              (should (eq (lookup-key orgwise-browse-mode-map (kbd ".")) #'orgwise-act))
              (should (eq (lookup-key orgwise-browse-mode-map (kbd "a")) #'orgwise-act))
              ;; Verify orgwise-highlight-at-point resolves cleanly.
              (let ((hl (orgwise-highlight-at-point)))
                (should hl)
                (should (equal (plist-get hl :text) "Single row highlight text.")))
              ;; Verify single-row recolour (c).
              (orgwise-browse-recolor "green")
              (should (equal (plist-get (orgwise-highlight-at-point) :color) "green"))
              ;; Verify unified Review Tag editing (t).
              (cl-letf (((symbol-function 'completing-read-multiple)
                         (lambda (&rest _) '("alpha" "beta"))))
                (orgwise-browse-tag))
              (let ((tags (plist-get (orgwise-highlight-at-point) :review-tags)))
                (should (member "alpha" tags))
                (should (member "beta" tags)))))
        (when-let ((buf (get-buffer "*orgwise-browse*")))
          (kill-buffer buf))))))

(ert-deftest orgwise-search-consult-live-preview-and-fallback ()
  (orgwise-with-temp-home
    (let ((file (orgwise-test-write
                 "consult.org"
                 (concat "#+title: Consult Book\n\n"
                         "* Ideas\n"
                         "[[hl:green][Consult preview target highlight.]]\n"))))
      (orgwise-index)
      ;; 1. Consult live preview path via cl-letf stub.
      (let ((captured-state nil)
            (preview-saw-file nil)
            (preview-saw-text nil)
            (orig-buf (current-buffer)))
        (cl-letf (((symbol-function 'consult--read)
                   (lambda (candidates &rest plist)
                     (setq captured-state (plist-get plist :state))
                     (should (functionp captured-state))
                     (let ((cand (car candidates)))
                       (funcall captured-state 'setup nil)
                       (funcall captured-state 'preview cand)
                       (let ((vis (find-buffer-visiting file)))
                         (setq preview-saw-file (buffer-live-p vis))
                         (when vis
                           (with-current-buffer vis
                             (setq preview-saw-text
                                   (looking-at-p (regexp-quote "[[hl:green][Consult preview target"))))))
                       (funcall captured-state 'exit nil)
                       cand))))
          (orgwise-search))
        (should preview-saw-file)
        (should preview-saw-text)
        (should (equal (buffer-file-name) (file-truename file)))
        (when-let ((vis (find-buffer-visiting file)))
          (kill-buffer vis))
        (set-buffer orig-buf))
      ;; 2. Plain completing-read fallback when consult--read is absent.
      (cl-letf (((symbol-function 'consult--read) nil)
                ((symbol-function 'completing-read)
                 (lambda (_prompt collection &rest _)
                   (caar collection))))
        (orgwise-search)
        (should (equal (buffer-file-name) (file-truename file)))
        (when-let ((vis (find-buffer-visiting file)))
          (kill-buffer vis))))))

(ert-deftest orgwise-digest-renders-limit-and-close-safety ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "digest.org"
     (concat "#+title: Digest Book\n\n"
             "* Chapter 1\n"
             "[[hl:yellow][Digest passage one.]]\n\n"
             "[[hl:green][Digest passage two.]]\n\n"
             "[[hl:blue][Digest passage three.]]\n"))
    (orgwise-index)
    (let ((orgwise-digest-limit 2)
          (due-before (length (orgwise-due))))
      (should (= due-before 3))
      (unwind-protect
          (progn
            (orgwise-digest)
            (with-current-buffer "*orgwise-digest*"
              (should (eq major-mode 'orgwise-digest-mode))
              (let ((text (buffer-string)))
                (should (string-match-p "Digest passage one\\." text))
                (should (string-match-p "Digest passage two\\." text))
                (should-not (string-match-p "Digest passage three\\." text))))
            ;; Closing without acting must not grade or advance any highlight.
            (with-current-buffer "*orgwise-digest*"
              (quit-window t))
            (should (= (length (orgwise-due)) 3)))
        (when-let ((buf (get-buffer "*orgwise-digest*")))
          (kill-buffer buf))))))

(ert-deftest orgwise-digest-feedback-keep-all-and-undo ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "digest2.org"
     (concat "#+title: Digest Feedback\n\n"
             "* Notes\n"
             "[[hl:yellow][Card alpha.]]\n\n"
             "[[hl:green][Card beta.]]\n\n"
             "[[hl:blue][Card gamma.]]\n\n"
             "[[hl:purple][Card delta.]]\n"))
    (orgwise-index)
    (let ((id-a (plist-get (orgwise-test-find "Card alpha.") :id))
          (id-b (plist-get (orgwise-test-find "Card beta.") :id))
          (id-c (plist-get (orgwise-test-find "Card gamma.") :id))
          (id-d (plist-get (orgwise-test-find "Card delta.") :id)))
      (unwind-protect
          (progn
            (orgwise-digest (list :ids (list id-a id-b id-c id-d)))
            (with-current-buffer "*orgwise-digest*"
              ;; Card 1: Keep (good)
              (orgwise-digest-keep)
              (should (string-match-p "\\[Kept → " (buffer-string)))
              (should (> (plist-get (orgwise--public id-a) :repetitions) 0))
              ;; Card 2: Mute
              (orgwise-digest-mute)
              (should (string-match-p "\\[Muted\\]" (buffer-string)))
              (should (plist-get (orgwise--public id-b) :muted))
              ;; Keep all remaining (cards 3 and 4)
              (orgwise-digest-keep-remaining)
              (should (> (plist-get (orgwise--public id-c) :repetitions) 0))
              (should (> (plist-get (orgwise--public id-d) :repetitions) 0))
              (should (string-match-p "4/4 acted" (buffer-string)))
              ;; Undo Keep all remaining in one stroke
              (orgwise-digest-undo)
              (should (= (plist-get (orgwise--public id-c) :repetitions) 0))
              (should (= (plist-get (orgwise--public id-d) :repetitions) 0))
              (should (string-match-p "2/4 acted" (buffer-string)))
              ;; Undo Mute
              (orgwise-digest-undo)
              (should-not (plist-get (orgwise--public id-b) :muted))
              ;; Skip card 2 and undo skip
              (orgwise-digest-skip)
              (should (string-match-p "\\[Skipped\\]" (buffer-string)))
              (orgwise-digest-undo)
              (should-not (string-match-p "\\[Skipped\\]" (buffer-string)))))
        (when-let ((buf (get-buffer "*orgwise-digest*")))
          (kill-buffer buf))))))

(ert-deftest orgwise-digest-live-toggle-and-review-style ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "toggle.org"
     (concat "#+title: Toggle Book\n\n"
             "* Notes\n"
             "[[hl:yellow][Toggle one.]]\n\n"
             "[[hl:green][Toggle two.]]\n\n"
             "[[hl:blue][Toggle three.]]\n"))
    (orgwise-index)
    (let ((id-1 (plist-get (orgwise-test-find "Toggle one.") :id))
          (id-2 (plist-get (orgwise-test-find "Toggle two.") :id))
          (id-3 (plist-get (orgwise-test-find "Toggle three.") :id)))
      (unwind-protect
          (progn
            ;; orgwise-review-style = 'digest dispatches orgwise-review to Digest
            (let ((orgwise-review-style 'digest))
              (orgwise-review (list :ids (list id-1 id-2 id-3))))
            (should (get-buffer "*orgwise-digest*"))
            (with-current-buffer "*orgwise-digest*"
              (should (eq major-mode 'orgwise-digest-mode))
              ;; Act on card 1, then toggle to Single-Card Review
              (orgwise-digest-keep)
              (orgwise-digest-toggle-view))
            ;; Single-Card Review should have ONLY the 2 remaining cards (id-2, id-3)
            (with-current-buffer "*orgwise-review*"
              (should (eq major-mode 'orgwise-review-mode))
              (should (equal orgwise-review--queue (list id-2 id-3)))
              ;; Act on id-2 in Single-Card Review, then toggle back to Digest
              (orgwise-review-good)
              (orgwise-review-toggle-view))
            ;; Digest should now have ONLY the 1 remaining card (id-3)
            (with-current-buffer "*orgwise-digest*"
              (should (eq major-mode 'orgwise-digest-mode))
              (should (equal orgwise-digest--ids (list id-3)))))
        (dolist (name '("*orgwise-digest*" "*orgwise-review*"))
          (when-let ((buf (get-buffer name)))
            (kill-buffer buf)))))))

(ert-deftest orgwise-digest-context-scope-and-parity ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "ctx-digest.org"
     (concat "#+title: Context Digest\n\n"
             "* Section\n"
             "Preceding paragraph before highlight.\n\n"
             "[[hl:green][Green insight for digest.]]\n\n"
             "Following paragraph after highlight.\n\n"
             "[[hl:yellow][Yellow note excluded by scope.]]\n"))
    (orgwise-index)
    (unwind-protect
        (progn
          ;; Scoped Digest by colour
          (orgwise-digest '(:color "green"))
          (with-current-buffer "*orgwise-digest*"
            (let ((text (buffer-string)))
              (should (string-match-p "Green insight for digest\\." text))
              (should-not (string-match-p "Yellow note excluded by scope\\." text))
              (should (string-match-p "\\[colour: green (Idea)\\]" text)))
            ;; orgwise-highlight-at-point works inside a card
            (let ((hl (orgwise-highlight-at-point)))
              (should hl)
              (should (equal (plist-get hl :text) "Green insight for digest.")))
            ;; Inline multi-paragraph context toggle
            (orgwise-digest-toggle-context)
            (let ((expanded (buffer-string)))
              (should (string-match-p "Context (expanded)" expanded))
              (should (string-match-p "Preceding paragraph before highlight\\." expanded))
              (should (string-match-p "Following paragraph after highlight\\." expanded)))
            ;; Recolour in place
            (orgwise-digest-recolor "blue")
            (should (equal (plist-get (orgwise-test-find "Green insight for digest.")
                                      :color)
                           "blue"))
            ;; Tag editing + Undo
            (cl-letf (((symbol-function 'completing-read-multiple)
                       (lambda (&rest _) '("digesttag"))))
              (orgwise-digest-tag))
            (should (member "digesttag"
                            (plist-get (orgwise-test-find "Green insight for digest.")
                                       :review-tags)))
            (orgwise-digest-undo)
            (should-not (member "digesttag"
                                (plist-get (orgwise-test-find "Green insight for digest.")
                                           :review-tags)))))
      (when-let ((buf (get-buffer "*orgwise-digest*")))
        (kill-buffer buf)))))

(ert-deftest orgwise-color-candidates-and-read-color ()
  "Default Colour Roles appear in completion candidates and resolve cleanly."
  (let ((cands (orgwise--color-candidates)))
    (dolist (role '("Passage" "Action" "Idea" "Context" "Reference" "Question" "Legacy"))
      (should (member role cands))
      (should (member (orgwise-resolve-color role) orgwise-colors)))
    (should (equal (orgwise-resolve-color "Passage") "yellow"))
    (should (equal (orgwise-resolve-color "Action") "orange"))
    (should (equal (orgwise-resolve-color "Context") "aqua"))
    (should (equal (orgwise-resolve-color "Legacy") "red"))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt _coll &rest _) "aqua (Context)")))
      (should (equal (orgwise-read-color "Colour: ") "aqua")))))

(ert-deftest orgwise-cache-delete-rebuilds-on-read-with-tuning ()
  "Deleting cache transparently rebuilds highlights and preserves tuned intervals."
  (orgwise-with-temp-home
    (let ((orgwise-host-id "tune-host")
          (orgwise-now-function (lambda () (encode-time 0 0 12 10 5 2026 t))))
      (orgwise-test-write "tuned.org"
                          "#+title: Tuned Book\n* Chapter\n[[hl:green][tuned memory]]\n")
      (orgwise-index t)
      (let* ((hl0 (orgwise-test-find "tuned memory"))
             (id (plist-get hl0 :id))
             (skey (plist-get hl0 :source-key))
             (cfile (orgwise-cache-file)))
        (orgwise-tune 'source skey 'less)
        (orgwise-grade id 'good "2026-05-10")
        (let* ((before (orgwise-test-find "tuned memory"))
               (expected-interval (plist-get before :interval))
               (expected-due (plist-get before :due)))
          ;; With `less' (2.0x), first good grade (base 1 day) becomes 2 days.
          (should (= expected-interval 2))
          ;; Delete cache and reset in-memory state.
          (delete-file cfile)
          (should-not (file-exists-p cfile))
          (orgwise--reset-state)
          ;; Read API alone must rebuild highlights + replay tuning accurately.
          (let* ((all (orgwise-highlights))
                 (after (orgwise-test-find "tuned memory")))
            (should (= (length all) 1))
            (should after)
            (should (= (plist-get after :interval) expected-interval))
            (should (equal (plist-get after :due) expected-due))
            (should (file-readable-p cfile))))))))

(ert-deftest orgwise-highlight-at-point-unindexed-filetags ()
  "Unindexed Org buffer preserves #+filetags in `orgwise-highlight-at-point'."
  (with-temp-buffer
    (insert "#+title: Unindexed Notes\n#+filetags: :research:reading:\n\n* Section :local:\n[[hl:yellow][unindexed quote]]\n")
    (org-mode)
    (goto-char (point-min))
    (search-forward "unindexed quote")
    (let ((hl (orgwise-highlight-at-point)))
      (should hl)
      (should (equal (plist-get hl :file-tags) '("research" "reading")))
      (should (member "research" (plist-get hl :tags)))
      (should (member "reading" (plist-get hl :tags)))
      (should (member "local" (plist-get hl :tags))))))

(ert-deftest orgwise-highlight-at-point-missing-header-returns-nil ()
  "`orgwise-highlight-at-point' returns nil on header line in *orgwise-missing*."
  (orgwise-with-temp-home
    (let ((file (orgwise-test-write "gone.org" "* Notes\n[[hl:yellow][vanished quote]]\n")))
      (orgwise-index t)
      (delete-file file)
      (orgwise-index t)
      (orgwise-missing)
      (unwind-protect
          (with-current-buffer "*orgwise-missing*"
            (goto-char (point-min))
            (should (null (orgwise-highlight-at-point)))
            (let ((pos (next-single-property-change (point-min) 'orgwise-missing-id)))
              (should pos)
              (goto-char pos)
              (let ((hl (orgwise-highlight-at-point)))
                (should hl)
                (should (equal (plist-get hl :text) "vanished quote")))))
        (when (get-buffer "*orgwise-missing*")
          (kill-buffer "*orgwise-missing*"))))))

(ert-deftest orgwise-actions-transient-groups-test ()
  "Transient action layout groups actions by their GROUP label."
  (let* ((groups (orgwise--action-transient-groups))
         (names (mapcar (lambda (g) (aref g 0)) groups)))
    (should (member "Synthesize" names))
    (should (member "Edit" names))
    (should (member "Navigate" names))
    (should (>= (length groups) 3))
    ;; Every group parses cleanly as Transient children.
    (should (= (length (transient-parse-suffixes 'orgwise-act groups))
               (length groups)))))

(ert-deftest orgwise-autoload-smoke-test ()
  "Autoloaded entry points from every submodule work without loading `orgwise'."
  (let* ((tmp (make-temp-file "orgwise-autoload-test" t))
         (src-dir (expand-file-name "src" tmp))
         (org-dir (expand-file-name "org" tmp))
         (emacs-dir (expand-file-name "emacs" tmp))
         (autoloads-file (expand-file-name "orgwise-autoloads.el" src-dir))
         (kindle-fixture (orgwise-test-fixture "My Clippings.txt"))
         (koreader-fixture (orgwise-test-fixture "koreader.json"))
         (emacs (expand-file-name invocation-name invocation-directory))
         (el-files (directory-files orgwise-test-root nil
                                    "\\`orgwise\\(?:-.*\\)?\\.el\\'")))
    (unwind-protect
        (progn
          (make-directory src-dir t)
          (make-directory org-dir t)
          (make-directory emacs-dir t)
          (dolist (f el-files)
            (copy-file (expand-file-name f orgwise-test-root)
                       (expand-file-name f src-dir)))
          (with-temp-file (expand-file-name "sample.org" org-dir)
            (insert "#+title: Autoload Smoke\n\n"
                    "* Sample Source\n"
                    ":PROPERTIES:\n"
                    ":URL: https://example.com/autoload-smoke\n"
                    ":END:\n"
                    "Passage [[hl:green][Autoload smoke highlight]][fn:: Smoke note]\n"))
          ;; Generate autoloads in a clean batch process.
          (let ((gen-status
                 (call-process
                  emacs nil nil nil
                  "-Q" "--batch"
                  "--eval"
                  (prin1-to-string
                   `(progn
                      (require 'loaddefs-gen)
                      (loaddefs-generate ,src-dir ,autoloads-file))))))
            (should (= gen-status 0)))
          ;; Run representative autoloaded entry points from every submodule
          ;; without requiring the umbrella `orgwise' feature.
          (let* ((script
                  (prin1-to-string
                   `(progn
                      (setq org-directory ,org-dir
                            user-emacs-directory ,emacs-dir)
                      (load ,autoloads-file nil t)
                      (when (featurep 'orgwise)
                        (error "Umbrella orgwise feature should not be loaded before calls"))
                      ;; 1. Indexing (orgwise-index)
                      (let ((idx (orgwise-index)))
                        (unless (>= (plist-get idx :highlights) 1)
                          (error "Expected indexed highlights, got %S" idx)))
                      ;; Verify faces and version are defined via base layer.
                      (dolist (face '(orgwise-hl-yellow orgwise-hl-orange
                                      orgwise-hl-green orgwise-hl-aqua
                                      orgwise-hl-blue orgwise-hl-purple
                                      orgwise-hl-red orgwise-title
                                      orgwise-meta orgwise-note))
                        (unless (facep face)
                          (error "Face not defined under autoload: %S" face)))
                      (unless (and (boundp 'orgwise-version)
                                   (stringp orgwise-version))
                        (error "orgwise-version not bound under autoload"))
                      ;; 2. Single-Card Review (orgwise-review)
                      (orgwise-review)
                      (unless (get-buffer "*orgwise-review*")
                        (error "Expected *orgwise-review* buffer"))
                      (unless (>= (orgwise-due-count) 1)
                        (error "Expected at least 1 due highlight"))
                      (unless (orgwise-hotd)
                        (error "Expected orgwise-hotd to return a highlight"))
                      ;; 3. Daily Digest (orgwise-digest)
                      (orgwise-digest)
                      (unless (get-buffer "*orgwise-digest*")
                        (error "Expected *orgwise-digest* buffer"))
                      ;; 4. Browse & Stats (orgwise-browse)
                      (orgwise-browse)
                      (unless (get-buffer "*orgwise-browse*")
                        (error "Expected *orgwise-browse* buffer"))
                      (orgwise-stats)
                      (unless (get-buffer "*orgwise-stats*")
                        (error "Expected *orgwise-stats* buffer"))
                      ;; 5. Sources (orgwise-sources)
                      (orgwise-sources)
                      (unless (get-buffer "*orgwise-sources*")
                        (error "Expected *orgwise-sources* buffer"))
                      (let* ((sources (orgwise-sources-list))
                             (key (plist-get (car sources) :source-key)))
                        (unless key
                          (error "Expected a source key from orgwise-sources-list"))
                        (orgwise-source-view key))
                      ;; 6. Missing (orgwise-missing)
                      (orgwise-missing)
                      (unless (get-buffer "*orgwise-missing*")
                        (error "Expected *orgwise-missing* buffer"))
                      ;; 7. Synthesis Actions (orgwise-actions)
                      (with-current-buffer "*orgwise-review*"
                        (let ((hl (orgwise-highlight-at-point)))
                          (unless hl
                            (error "Expected highlight at point in *orgwise-review*"))
                          (let ((cit (orgwise-copy-citation hl 'markdown)))
                            (unless (and (stringp cit)
                                         (string-match-p "Autoload smoke highlight" cit))
                              (error "Unexpected citation: %S" cit)))))
                      (autoload-do-load (symbol-function 'orgwise-act) 'orgwise-act)
                      (unless (commandp 'orgwise-act)
                        (error "orgwise-act failed to autoload as command"))
                      ;; 8. Highlight authoring (orgwise-author)
                      (with-temp-buffer
                        (org-mode)
                        (insert "Authoring smoke target")
                        (orgwise-highlight-region (point-min) (point-max) "green")
                        (unless (equal (buffer-string)
                                       "[[hl:green][Authoring smoke target]]")
                          (error "Unexpected authored highlight: %S" (buffer-string))))
                      ;; 9. Kindle & KOReader import (orgwise-import)
                      (orgwise-import-kindle ,kindle-fixture)
                      (orgwise-import-koreader ,koreader-fixture)
                      ;; Umbrella `orgwise' must remain unloaded throughout.
                      (when (featurep 'orgwise)
                        (error "Umbrella orgwise feature was unexpectedly loaded")))))
                 (output-buf (generate-new-buffer " *orgwise-autoload-test*"))
                 (status nil))
            (unwind-protect
                (progn
                  (setq status (call-process emacs nil output-buf nil
                                             "-Q" "--batch" "-L" src-dir
                                             "--eval" script))
                  (unless (= status 0)
                    (ert-fail (format "Autoload smoke subprocess failed (%d):\n%s"
                                      status
                                      (with-current-buffer output-buf (buffer-string))))))
              (kill-buffer output-buf))))
      (delete-directory tmp t))))

(ert-deftest orgwise-parent-heading-tag-inheritance-indexed-and-live ()
  "Nested headings inherit ancestor tags in `:heading-tags' without duplicating filetags."
  (orgwise-with-temp-home
    (let ((org-text
           (concat
            "#+title: Deep Notes\n"
            "#+filetags: :filetag:shared:\n\n"
            "* Parent :parent:shared:\n"
            "** Child :child:\n"
            "*** Leaf\n"
            "[[hl:yellow][deeply nested quote]]\n")))
      ;; 1. Indexed path: vault indexing, tag filtering, and Frequency Tuning.
      (orgwise-test-write "nested.org" org-text)
      (orgwise-index t)
      (let ((hl (orgwise-test-find "deeply nested quote")))
        (should hl)
        (should (equal (plist-get hl :file-tags) '("filetag" "shared")))
        (should (member "parent" (plist-get hl :heading-tags)))
        (should (member "child" (plist-get hl :heading-tags)))
        (should (member "shared" (plist-get hl :heading-tags)))
        ;; #+filetags must NOT be duplicated into :heading-tags.
        (should-not (member "filetag" (plist-get hl :heading-tags)))
        ;; :tags unions file-tags and inherited heading-tags without duplicates.
        (should (member "filetag" (plist-get hl :tags)))
        (should (member "parent" (plist-get hl :tags)))
        (should (member "child" (plist-get hl :tags)))
        (should (= 1 (cl-count "shared" (plist-get hl :tags) :test #'equal)))
        ;; Filtering by inherited ancestor tag finds the highlight.
        (should (= 1 (length (orgwise-highlights :tag "parent"))))
        (should (= 1 (length (orgwise-highlights :tag "child"))))
        ;; Frequency Tuning on inherited ancestor tag applies to the highlight.
        (orgwise-tune 'tag "parent" 'less)
        (let ((tuned (orgwise-test-find "deeply nested quote")))
          (should (= 2.0 (orgwise-effective-multiplier tuned)))))
      ;; 2. Live unindexed Org buffer path via `orgwise-highlight-at-point'.
      (with-temp-buffer
        (insert org-text)
        (org-mode)
        (goto-char (point-min))
        (search-forward "deeply nested quote")
        (let ((live (orgwise-highlight-at-point)))
          (should live)
          (should (equal (plist-get live :file-tags) '("filetag" "shared")))
          (should (member "parent" (plist-get live :heading-tags)))
          (should (member "child" (plist-get live :heading-tags)))
          (should (member "shared" (plist-get live :heading-tags)))
          (should-not (member "filetag" (plist-get live :heading-tags)))
          (should (member "filetag" (plist-get live :tags)))
          (should (member "parent" (plist-get live :tags)))
          (should (member "child" (plist-get live :tags)))
          (should (= 1 (cl-count "shared" (plist-get live :tags) :test #'equal))))))))

(ert-deftest orgwise-hyphenated-review-tags-lifecycle ()
  "Hyphenated Review Tags work across add, remove, set, and bulk actions; invalid tags fail."
  (orgwise-with-temp-home
    (orgwise-test-write "tags.org" "* Notes\n[[hl:yellow][first quote]]\n[[hl:green][second quote]]\n")
    (orgwise-index t)
    (let* ((hl1 (orgwise-test-find "first quote"))
           (hl2 (orgwise-test-find "second quote"))
           (id1 (plist-get hl1 :id))
           (id2 (plist-get hl2 :id)))
      ;; Single add & remove with hyphenated tags.
      (let ((after-add (orgwise-add-tag id1 "deep-work")))
        (should (member "deep-work" (plist-get after-add :review-tags)))
        (should (member "deep-work" (plist-get after-add :tags))))
      (let ((after-rm (orgwise-remove-tag id1 "deep-work")))
        (should-not (member "deep-work" (plist-get after-rm :review-tags))))
      ;; Multi-tag set via `orgwise-set-review-tags'.
      (orgwise-set-review-tags id1 '("deep-work" "follow-up"))
      (let ((after-set (orgwise-test-find "first quote")))
        (should (member "deep-work" (plist-get after-set :review-tags)))
        (should (member "follow-up" (plist-get after-set :review-tags))))
      ;; Bulk add & remove via Browse buffer.
      (orgwise-browse)
      (unwind-protect
          (with-current-buffer "*orgwise-browse*"
            (orgwise-browse-mark-all)
            (orgwise-browse-bulk-add-tag "long-term")
            (should (member "long-term" (plist-get (orgwise-test-find "first quote") :review-tags)))
            (should (member "long-term" (plist-get (orgwise-test-find "second quote") :review-tags)))
            (orgwise-browse-bulk-remove-tag "long-term")
            (should-not (member "long-term" (plist-get (orgwise-test-find "first quote") :review-tags)))
            (should-not (member "long-term" (plist-get (orgwise-test-find "second quote") :review-tags)))
            ;; Bulk actions reject invalid tags.
            (dolist (bad '("" "   " "has space" "has:colon"))
              (should-error (orgwise-browse-bulk-add-tag bad) :type 'user-error)
              (should-error (orgwise-browse-bulk-remove-tag bad) :type 'user-error)))
        (when (get-buffer "*orgwise-browse*")
          (kill-buffer "*orgwise-browse*")))
      ;; Invalid tags (empty, whitespace, colon) still rejected everywhere.
      (dolist (bad '("" "has space" "has\ttab" "has:colon" ":leading"))
        (should-error (orgwise-add-tag id1 bad) :type 'user-error)
        (should-error (orgwise-remove-tag id1 bad) :type 'user-error))
      (dolist (bad '("has space" "has:colon"))
        (should-error (orgwise-set-review-tags id2 (list bad)) :type 'user-error)))))

(ert-deftest orgwise-highlight-region-rejects-overlapping-highlights ()
  "`orgwise-highlight-region' rejects regions overlapping existing highlights or their notes."
  (let ((initial "Before [[hl:yellow][existing passage]][fn:: keep note] after.\n"))
    (with-temp-buffer
      (org-mode)
      (insert initial)
      (let* ((hl-beg (save-excursion (goto-char (point-min)) (search-forward "[[hl:") (match-beginning 0)))
             (hl-mid (save-excursion (goto-char (point-min)) (search-forward "existing") (point)))
             (note-mid (save-excursion (goto-char (point-min)) (search-forward "keep") (point)))
             (note-end (save-excursion (goto-char (point-min)) (search-forward "keep note]") (point))))
        ;; 1. Fully containing the existing highlight and note.
        (should-error (orgwise-highlight-region (point-min) (point-max) "green") :type 'user-error)
        (should (equal (buffer-string) initial))
        ;; 2. Partially overlapping the start of the highlight.
        (should-error (orgwise-highlight-region (point-min) hl-mid "green") :type 'user-error)
        (should (equal (buffer-string) initial))
        ;; 3. Strictly inside the highlight.
        (should-error (orgwise-highlight-region (+ hl-beg 2) hl-mid "green") :type 'user-error)
        (should (equal (buffer-string) initial))
        ;; 4. Partially overlapping the end of the highlight/note.
        (should-error (orgwise-highlight-region hl-mid (point-max) "green") :type 'user-error)
        (should (equal (buffer-string) initial))
        ;; 5. Overlapping only the trailing [fn:: ...] inline note.
        (should-error (orgwise-highlight-region note-mid note-end "green") :type 'user-error)
        (should (equal (buffer-string) initial))
        ;; 6. Adjacent non-overlapping region before the highlight succeeds.
        (orgwise-highlight-region (point-min) (1- hl-beg) "blue")
        (should (string-prefix-p "[[hl:blue][Before]] [[hl:yellow][existing passage]][fn:: keep note]"
                                 (buffer-string))))
      ;; 7. Adjacent non-overlapping region immediately after the note succeeds.
      (let* ((after-start (save-excursion (goto-char (point-min)) (search-forward "keep note] ") (point)))
             (after-end (save-excursion (goto-char (point-min)) (search-forward "after") (point))))
        (orgwise-highlight-region after-start after-end "green")
        (should (string-match-p "\\[fn:: keep note\\] \\[\\[hl:green\\]\\[after\\]\\]\\."
                                (buffer-string)))))))

(ert-deftest orgwise-highlight-at-point-ignores-skippable-blocks ()
  "Highlight-at-point and Org authoring commands ignore `hl:' links in skippable blocks."
  (let ((org-text
         (concat
          "* Blocks\n"
          "#+begin_src org\n"
          "[[hl:yellow][in src block]]\n"
          "#+end_src\n"
          "#+begin_example\n"
          "[[hl:yellow][in example block]]\n"
          "#+end_example\n"
          "#+begin_export html\n"
          "[[hl:yellow][in export block]]\n"
          "#+end_export\n"
          "#+begin_comment\n"
          "[[hl:yellow][in comment block]]\n"
          "#+end_comment\n"
          "Outside [[hl:green][real highlight]] here.\n")))
    (with-temp-buffer
      (insert org-text)
      (org-mode)
      (dolist (marker '("in src block" "in example block"
                        "in export block" "in comment block"))
        (goto-char (point-min))
        (search-forward marker)
        (should (null (orgwise-highlight-at-point)))
        (should-error (orgwise-recolor-highlight "blue") :type 'user-error)
        (should-error (orgwise-unhighlight) :type 'user-error)
        (should-error (orgwise-annotate-highlight) :type 'user-error)
        (should (equal (buffer-string) org-text)))
      ;; Real highlight outside skippable blocks is still detected.
      (goto-char (point-min))
      (search-forward "real highlight")
      (let ((hl (orgwise-highlight-at-point)))
        (should hl)
        (should (equal (plist-get hl :text) "real highlight"))))))

(defun orgwise-test--transient-command (key)
  "Return the command registered for KEY in `orgwise-act' transient groups."
  (cl-some (lambda (group)
             (cl-some (lambda (item)
                        (when (and (listp item) (equal (car item) key))
                          (nth 2 item)))
                      (cdr (append group nil))))
           (orgwise--action-transient-groups)))

(ert-deftest orgwise-act-transient-interactive-dispatch-test ()
  "Transient dispatch runs interactive prompts/confirmations; programmatic stays silent."
  (orgwise-with-temp-home
    (orgwise-test-write
     "dispatch.org"
     (concat "#+title: Dispatch Source\n"
             "#+author: A. Author\n\n"
             "* Topic\n"
             "[[hl:yellow][Interactive dispatch highlight]]\n"))
    (orgwise-index)
    (let* ((notes-dir (expand-file-name "permanent" org-directory))
           (todo-file (expand-file-name "todo.org" org-directory))
           (existing-note (expand-file-name "existing.org" notes-dir))
           (orgwise-promote-backend 'plain)
           (orgwise-promote-directory notes-dir)
           (orgwise-promote-ensure-source-id nil)
           (orgwise-todo-file todo-file)
           (orgwise-capture-template nil)
           (kill-ring nil)
           (messages nil)
           (prompted-format nil)
           (prompted-title nil))
      (make-directory notes-dir t)
      (with-temp-file existing-note
        (insert "#+title: Existing Note\n"))
      (orgwise-review)
      (unwind-protect
          (with-current-buffer "*orgwise-review*"
            (cl-letf (((symbol-function 'completing-read)
                       (lambda (prompt &rest _args)
                         (setq prompted-format prompt)
                         "markdown"))
                      ((symbol-function 'read-string)
                       (lambda (prompt &rest _args)
                         (setq prompted-title prompt)
                         "Prompted Title"))
                      ((symbol-function 'read-file-name)
                       (lambda (&rest _args) existing-note))
                      ((symbol-function 'message)
                       (lambda (fmt &rest args)
                         (push (apply #'format fmt args) messages))))
              ;; 1. Copy quote + citation prompts for format and confirms.
              (call-interactively (orgwise-test--transient-command "c"))
              (should prompted-format)
              (should (string-match-p "^> Interactive dispatch highlight" (car kill-ring)))
              (should (cl-some (lambda (m) (string-match-p "copied markdown citation" m))
                               messages))
              ;; 2. Promote prompts for note title and confirms.
              (setq messages nil)
              (call-interactively (orgwise-test--transient-command "p"))
              (should prompted-title)
              (should (file-exists-p (expand-file-name "prompted-title.org" notes-dir)))
              (should (cl-some (lambda (m) (string-match-p "promoted to" m))
                               messages))
              ;; 3. Capture TODO confirms in echo area.
              (setq messages nil)
              (call-interactively (orgwise-test--transient-command "t"))
              (should (file-exists-p todo-file))
              (should (cl-some (lambda (m) (string-match-p "added TODO" m))
                               messages))
              ;; 4. Promote (append) confirms in echo area.
              (setq messages nil)
              (call-interactively (orgwise-test--transient-command "a"))
              (should (cl-some (lambda (m) (string-match-p "appended highlight" m))
                               messages))
              ;; 5. Custom non-interactive action still works via Transient.
              (let* ((custom-seen nil)
                     (orgwise-actions
                      (append orgwise-actions
                              (list (list "k" "Custom"
                                          (lambda (hl)
                                            (setq custom-seen (plist-get hl :text)))
                                          "Custom")))))
                (call-interactively (orgwise-test--transient-command "k"))
                (should (equal custom-seen "Interactive dispatch highlight")))
              ;; 6. Programmatic calls remain non-interactive (no prompts/messages).
              (setq prompted-format nil prompted-title nil messages nil)
              (let ((hl (orgwise-highlight-at-point)))
                (orgwise-copy-citation hl 'plain)
                (should-not prompted-format)
                (should-not messages)
                (orgwise-promote hl "Direct Programmatic Note")
                (should-not prompted-title)
                (should-not messages))))
        (when (get-buffer "*orgwise-review*")
          (kill-buffer "*orgwise-review*"))))))

(ert-deftest orgwise-act-refreshes-originating-views-test ()
  "Edit and promotion actions via `orgwise-act' refresh all four Orgwise views."
  (orgwise-with-temp-home
    (orgwise-test-write
     "views.org"
     "#+title: Views Source\n\n* Section\n[[hl:yellow][Refreshable highlight]]\n")
    (orgwise-index)
    (let* ((hl (orgwise-test-find "Refreshable highlight"))
           (skey (plist-get hl :source-key))
           (notes-dir (expand-file-name "permanent" org-directory))
           (orgwise-promote-backend 'plain)
           (orgwise-promote-directory notes-dir)
           (orgwise-promote-ensure-source-id nil)
           (orgwise-browse-preview t))
      (make-directory notes-dir t)
      (cl-labels
          ((make-moc (name)
             (let ((f (expand-file-name name notes-dir)))
               (with-temp-file f (insert (format "#+title: %s\n" name)))
               f))
           (commit-note (text)
             (with-current-buffer "*orgwise-note*"
               (erase-buffer)
               (insert text)
               (orgwise-note-edit-commit))))
        ;; 1. Single-Card Review
        (orgwise-review)
        (unwind-protect
            (with-current-buffer "*orgwise-review*"
              (let ((moc (make-moc "review-moc.org")))
                (cl-letf (((symbol-function 'orgwise-read-color)
                           (lambda (&rest _) "green"))
                          ((symbol-function 'read-string)
                           (lambda (&rest _) "Review Promo"))
                          ((symbol-function 'read-file-name)
                           (lambda (&rest _) moc)))
                  (call-interactively (orgwise-test--transient-command "r"))
                  (should (string-match-p (regexp-quote (orgwise-color-display-label "green"))
                                          (buffer-string)))
                  (call-interactively (orgwise-test--transient-command "n"))
                  (commit-note "Review updated note")
                  (should (string-match-p "Review updated note" (buffer-string)))
                  (call-interactively (orgwise-test--transient-command "p"))
                  (should (string-match-p "plain:review-promo\\.org" (buffer-string)))
                  (call-interactively (orgwise-test--transient-command "a"))
                  (should (string-match-p "plain:review-moc\\.org" (buffer-string))))))
          (when (get-buffer "*orgwise-review*")
            (kill-buffer "*orgwise-review*")))
        ;; 2. Daily Digest
        (orgwise-digest)
        (unwind-protect
            (with-current-buffer "*orgwise-digest*"
              (let ((moc (make-moc "digest-moc.org")))
                (cl-letf (((symbol-function 'orgwise-read-color)
                           (lambda (&rest _) "blue"))
                          ((symbol-function 'read-string)
                           (lambda (&rest _) "Digest Promo"))
                          ((symbol-function 'read-file-name)
                           (lambda (&rest _) moc)))
                  (call-interactively (orgwise-test--transient-command "r"))
                  (should (string-match-p (regexp-quote (orgwise-color-display-label "blue"))
                                          (buffer-string)))
                  (call-interactively (orgwise-test--transient-command "n"))
                  (commit-note "Digest updated note")
                  (should (string-match-p "Digest updated note" (buffer-string)))
                  (call-interactively (orgwise-test--transient-command "p"))
                  (should (string-match-p "plain:digest-promo\\.org" (buffer-string)))
                  (call-interactively (orgwise-test--transient-command "a"))
                  (should (string-match-p "plain:digest-moc\\.org" (buffer-string))))))
          (when (get-buffer "*orgwise-digest*")
            (kill-buffer "*orgwise-digest*")))
        ;; 3. Browse (with preview pane)
        (orgwise-browse)
        (unwind-protect
            (with-current-buffer "*orgwise-browse*"
              (let ((moc (make-moc "browse-moc.org")))
                (cl-letf (((symbol-function 'orgwise-read-color)
                           (lambda (&rest _) "purple"))
                          ((symbol-function 'read-string)
                           (lambda (&rest _) "Browse Promo"))
                          ((symbol-function 'read-file-name)
                           (lambda (&rest _) moc)))
                  (call-interactively (orgwise-test--transient-command "r"))
                  (should (string-match-p "purple\\|Question" (buffer-string)))
                  (call-interactively (orgwise-test--transient-command "n"))
                  (commit-note "Browse updated note")
                  (should (string-match-p
                           "Browse updated note"
                           (with-current-buffer orgwise-browse-preview-buffer
                             (buffer-string))))
                  (call-interactively (orgwise-test--transient-command "p"))
                  (should (string-match-p
                           "plain:browse-promo\\.org"
                           (with-current-buffer orgwise-browse-preview-buffer
                             (buffer-string))))
                  (call-interactively (orgwise-test--transient-command "a"))
                  (should (string-match-p
                           "plain:browse-moc\\.org"
                           (with-current-buffer orgwise-browse-preview-buffer
                             (buffer-string)))))))
          (when (get-buffer "*orgwise-browse*")
            (kill-buffer "*orgwise-browse*"))
          (when (get-buffer orgwise-browse-preview-buffer)
            (kill-buffer orgwise-browse-preview-buffer)))
        ;; 4. Source Reading View
        (let ((src-buf (orgwise-source-view skey)))
          (unwind-protect
              (with-current-buffer src-buf
                (orgwise-source-view-next)
                (let ((moc (make-moc "source-moc.org")))
                  (cl-letf (((symbol-function 'orgwise-read-color)
                             (lambda (&rest _) "orange"))
                            ((symbol-function 'read-string)
                             (lambda (&rest _) "Source Promo"))
                            ((symbol-function 'read-file-name)
                             (lambda (&rest _) moc)))
                    (call-interactively (orgwise-test--transient-command "r"))
                    (should (string-match-p (regexp-quote (orgwise-color-display-label "orange"))
                                            (buffer-string)))
                    (call-interactively (orgwise-test--transient-command "n"))
                    (commit-note "Source updated note")
                    (should (string-match-p "Source updated note" (buffer-string)))
                    (call-interactively (orgwise-test--transient-command "p"))
                    (should (string-match-p "plain:source-promo\\.org" (buffer-string)))
                    (call-interactively (orgwise-test--transient-command "a"))
                    (should (string-match-p "plain:source-moc\\.org" (buffer-string))))))
            (when (buffer-live-p src-buf)
              (kill-buffer src-buf))))))))

(ert-deftest orgwise-promote-append-refuses-duplicate-test ()
  "Refuse appending a highlight already promoted to the same target note."
  (orgwise-with-temp-home
    (orgwise-test-write
     "dup.org"
     "#+title: Dup Source\n\n* Section\n[[hl:yellow][Do not duplicate me]]\n")
    (orgwise-index)
    (let* ((hl (orgwise-test-find "Do not duplicate me"))
           (notes-dir (expand-file-name "permanent" org-directory))
           (moc (expand-file-name "moc.org" notes-dir))
           (orgwise-promote-backend 'plain)
           (orgwise-promote-directory notes-dir)
           (orgwise-promote-ensure-source-id nil))
      (make-directory notes-dir t)
      (with-temp-file moc (insert "#+title: MOC\n"))
      ;; First append succeeds.
      (orgwise-promote-append hl moc)
      (let ((after-first (with-temp-buffer
                           (insert-file-contents moc)
                           (buffer-string))))
        ;; Second append (even with stale hl plist) signals user-error and leaves file untouched.
        (let ((err (should-error (orgwise-promote-append hl moc) :type 'user-error)))
          (should (string-match-p "already promoted" (error-message-string err))))
        (should (equal after-first
                       (with-temp-buffer
                         (insert-file-contents moc)
                         (buffer-string)))))
      ;; Appending to a note created via `orgwise-promote' is also refused.
      (let* ((created (orgwise-promote hl "Fresh Target"))
             (before (with-temp-buffer
                       (insert-file-contents created)
                       (buffer-string))))
        (should-error (orgwise-promote-append hl created) :type 'user-error)
        (should (equal before
                       (with-temp-buffer
                         (insert-file-contents created)
                         (buffer-string))))))))

(ert-deftest orgwise-promote-plain-no-silent-overwrite-test ()
  "Plain-Org `orgwise-promote' disambiguates rather than overwriting existing notes."
  (orgwise-with-temp-home
    (orgwise-test-write
     "collision.org"
     (concat "#+title: Collision Source\n\n"
             "[[hl:yellow][First colliding idea]]\n\n"
             "[[hl:green][Second colliding idea]]\n"))
    (orgwise-index)
    (let* ((hl1 (orgwise-test-find "First colliding idea"))
           (hl2 (orgwise-test-find "Second colliding idea"))
           (notes-dir (expand-file-name "permanent" org-directory))
           (existing (expand-file-name "shared-title.org" notes-dir))
           (original "#+title: Hand-written note\n\nKeep me intact.\n")
           (orgwise-promote-backend 'plain)
           (orgwise-promote-directory notes-dir)
           (orgwise-promote-ensure-source-id nil))
      (make-directory notes-dir t)
      (with-temp-file existing (insert original))
      (let ((first-dest (orgwise-promote hl1 "Shared Title"))
            (second-dest (orgwise-promote hl2 "Shared Title")))
        ;; Pre-existing note is untouched.
        (should (equal original
                       (with-temp-buffer
                         (insert-file-contents existing)
                         (buffer-string))))
        ;; Disambiguated files are distinct and contain their highlights.
        (should-not (equal first-dest existing))
        (should-not (equal second-dest existing))
        (should-not (equal first-dest second-dest))
        (should (file-exists-p first-dest))
        (should (file-exists-p second-dest))
        (should (string-match-p "First colliding idea"
                                (with-temp-buffer
                                  (insert-file-contents first-dest)
                                  (buffer-string))))
        (should (string-match-p "Second colliding idea"
                                (with-temp-buffer
                                  (insert-file-contents second-dest)
                                  (buffer-string))))
        ;; Recorded promotion targets match the actual disambiguated filenames.
        (should (member (format "plain:%s" (file-name-nondirectory first-dest))
                        (plist-get (orgwise-test-find "First colliding idea")
                                   :promoted-to)))
        (should (member (format "plain:%s" (file-name-nondirectory second-dest))
                        (plist-get (orgwise-test-find "Second colliding idea")
                                   :promoted-to)))))))

(ert-deftest orgwise-buffer-aware-promote-append-and-capture-todo-test ()
  "Update visiting buffers in place for `orgwise-capture-todo' and `orgwise-promote-append'."
  (orgwise-with-temp-home
    (orgwise-test-write
     "bufaware.org"
     (concat "#+title: Live Buffers\n\n"
             "[[hl:yellow][Capture buffer task]]\n\n"
             "[[hl:green][Capture saved task]]\n"))
    (orgwise-index)
    (let* ((hl1 (orgwise-test-find "Capture buffer task"))
           (hl2 (orgwise-test-find "Capture saved task"))
           (todo-file (expand-file-name "todo.org" org-directory))
           (notes-dir (expand-file-name "permanent" org-directory))
           (moc-file (expand-file-name "moc.org" notes-dir))
           (orgwise-todo-file todo-file)
           (orgwise-capture-template nil)
           (orgwise-promote-backend 'plain)
           (orgwise-promote-directory notes-dir)
           (orgwise-promote-ensure-source-id nil))
      (make-directory notes-dir t)
      (with-temp-file todo-file (insert "#+title: Tasks\n"))
      (with-temp-file moc-file (insert "#+title: MOC\n"))
      ;; 1. `orgwise-capture-todo' with open todo.org buffer.
      (let ((todo-buf (find-file-noselect todo-file)))
        (unwind-protect
            (progn
              (with-current-buffer todo-buf
                (goto-char (point-max))
                (insert "* Existing unsaved task\n"))
              ;; When orgwise-save-notes is nil, update buffer only.
              (let ((orgwise-save-notes nil))
                (orgwise-capture-todo hl1))
              (with-current-buffer todo-buf
                (should (buffer-modified-p))
                (should (string-match-p "Existing unsaved task" (buffer-string)))
                (should (string-match-p "^\\* TODO Capture buffer task" (buffer-string))))
              (should-not (string-match-p "Capture buffer task"
                                          (with-temp-buffer
                                            (insert-file-contents todo-file)
                                            (buffer-string))))
              ;; When orgwise-save-notes is t, update buffer and save to disk.
              (let ((orgwise-save-notes t))
                (orgwise-capture-todo hl2))
              (with-current-buffer todo-buf
                (should-not (buffer-modified-p))
                (should (string-match-p "^\\* TODO Capture saved task" (buffer-string))))
              (should (string-match-p "^\\* TODO Capture saved task"
                                      (with-temp-buffer
                                        (insert-file-contents todo-file)
                                        (buffer-string)))))
          (when (buffer-live-p todo-buf)
            (with-current-buffer todo-buf (set-buffer-modified-p nil))
            (kill-buffer todo-buf))))
      ;; 2. `orgwise-promote-append' with open permanent note buffer.
      (let ((moc-buf (find-file-noselect moc-file)))
        (unwind-protect
            (progn
              (with-current-buffer moc-buf
                (goto-char (point-max))
                (insert "Unsaved draft line\n"))
              ;; When orgwise-save-notes is nil, update buffer only.
              (let ((orgwise-save-notes nil))
                (orgwise-promote-append hl1 moc-file))
              (with-current-buffer moc-buf
                (should (buffer-modified-p))
                (should (string-match-p "Unsaved draft line" (buffer-string)))
                (should (string-match-p "Capture buffer task" (buffer-string))))
              (should-not (string-match-p "Capture buffer task"
                                          (with-temp-buffer
                                            (insert-file-contents moc-file)
                                            (buffer-string))))
              ;; When orgwise-save-notes is t, update buffer and save to disk.
              (let ((orgwise-save-notes t))
                (orgwise-promote-append hl2 moc-file))
              (with-current-buffer moc-buf
                (should-not (buffer-modified-p))
                (should (string-match-p "Capture saved task" (buffer-string))))
              (let ((disk (with-temp-buffer
                            (insert-file-contents moc-file)
                            (buffer-string))))
                (should (string-match-p "Unsaved draft line" disk))
                (should (string-match-p "Capture saved task" disk))))
          (when (buffer-live-p moc-buf)
            (with-current-buffer moc-buf (set-buffer-modified-p nil))
            (kill-buffer moc-buf)))))))

(ert-deftest orgwise-rematch-alias-survives-cache-rebuild ()
  (orgwise-with-temp-home
    (let* ((orgwise-host-id "workstation")
           (orgwise-now-function (lambda () (encode-time 0 0 12 10 5 2026 t)))
           (file (orgwise-test-write
                  "essay.org"
                  (concat "* Essay\n\n"
                          "[[hl:green][Deliberate practice builds lasting mastery over time.]]\n\n"
                          "[[hl:blue][Simple systems outlast complex architectures.]]\n")))
           (_ (orgwise-index t))
           (h1 (orgwise-test-find "Deliberate practice builds lasting mastery over time."))
           (h2 (orgwise-test-find "Simple systems outlast complex architectures."))
           (id1 (plist-get h1 :id))
           (id2 (plist-get h2 :id))
           (cfile (orgwise-cache-file))
           (jfile (orgwise-host-journal-file "workstation")))
      ;; Populate full curation state on h1 and h2.
      (orgwise-grade id1 'good "2026-05-10")
      (orgwise-add-tag id1 "craft")
      (orgwise-mute id1)
      (orgwise-journal-append 'promote :hid id1 :target "plain:craft.org")
      (orgwise-journal-append 'hotd-pick :hid id1 :date "2026-05-10")
      (orgwise-grade id2 'good "2026-05-10")
      (orgwise-add-tag id2 "systems")
      ;; 1. Fuzzy text edit on h1 + Source Key change (:URL: added to heading) affecting h2.
      (orgwise-test-write
       "essay.org"
       (concat "* Essay\n:PROPERTIES:\n:URL: https://example.com/essay\n:END:\n\n"
               "[[hl:green][Deliberate practice builds enduring mastery over time.]]\n\n"
               "[[hl:blue][Simple systems outlast complex architectures.]]\n"))
      (orgwise-index)
      ;; Verify canonical IDs preserved before cache delete.
      (should (equal (plist-get (orgwise-test-find "Deliberate practice builds enduring mastery over time.") :id)
                     id1))
      (should (equal (plist-get (orgwise-test-find "Simple systems outlast complex architectures.") :id)
                     id2))
      ;; Verify path-free alias Journal Events were persisted.
      (let ((journal (with-temp-buffer
                       (insert-file-contents jfile)
                       (buffer-string))))
        (should (string-match-p ":type alias" journal))
        (should-not (string-match-p (regexp-quote file) journal))
        (should-not (string-match-p (regexp-quote (car orgwise-directories)) journal)))
      ;; Delete local cache completely and rebuild from Org files + events/*.eld.
      (delete-file cfile)
      (should-not (file-exists-p cfile))
      (orgwise--reset-state)
      (let ((rebuilt1 (orgwise-test-find "Deliberate practice builds enduring mastery over time."))
            (rebuilt2 (orgwise-test-find "Simple systems outlast complex architectures.")))
        (should rebuilt1)
        (should (equal (plist-get rebuilt1 :id) id1))
        (should (= (plist-get rebuilt1 :repetitions) 1))
        (should (= (plist-get rebuilt1 :interval) 1))
        (should (equal (plist-get rebuilt1 :due) "2026-05-11"))
        (should (equal (plist-get rebuilt1 :last-review) "2026-05-10"))
        (should (member "craft" (plist-get rebuilt1 :review-tags)))
        (should (plist-get rebuilt1 :muted))
        (should (member "plain:craft.org" (plist-get rebuilt1 :promoted-to)))
        (should (= (plist-get rebuilt1 :hotd-count) 1))
        (should rebuilt2)
        (should (equal (plist-get rebuilt2 :id) id2))
        (should (= (plist-get rebuilt2 :repetitions) 1))
        (should (member "systems" (plist-get rebuilt2 :review-tags)))))))

(ert-deftest orgwise-hids-rematch-alias-survives-cache-rebuild ()
  (orgwise-with-temp-home
    (let* ((orgwise-host-id "workstation")
           (orgwise-inject-ids t)
           (orgwise-now-function (lambda () (encode-time 0 0 12 10 5 2026 t)))
           (file (orgwise-test-write
                  "stamped.org"
                  "* Notes\n\n[[hl:aqua][Original phrasing before complete rewrite.]]\n"))
           (_ (orgwise-index t))
           (id (plist-get (orgwise-test-find "Original phrasing before complete rewrite.") :id))
           (cfile (orgwise-cache-file))
           (jfile (orgwise-host-journal-file "workstation")))
      (orgwise-grade id 'good "2026-05-10")
      (orgwise-add-tag id "rewritten")
      ;; Rewrite text completely while keeping ORGWISE_HIDS stamped in heading.
      (with-temp-file file
        (insert-file-contents file)
        (goto-char (point-min))
        (search-forward "Original phrasing before complete rewrite.")
        (replace-match "Totally unrelated wording after major edit."))
      (orgwise-index)
      (should (equal (plist-get (orgwise-test-find "Totally unrelated wording after major edit.") :id)
                     id))
      (let ((journal (with-temp-buffer
                       (insert-file-contents jfile)
                       (buffer-string))))
        (should (string-match-p ":type alias" journal))
        (should-not (string-match-p (regexp-quote file) journal)))
      ;; Now even strip ORGWISE_HIDS and delete the local cache to prove the
      ;; alias Journal Event alone preserves identity on rebuild.
      (orgwise-test-write
       "stamped.org"
       "* Notes\n\n[[hl:aqua][Totally unrelated wording after major edit.]]\n")
      (delete-file cfile)
      (orgwise--reset-state)
      (let ((rebuilt (orgwise-test-find "Totally unrelated wording after major edit.")))
        (should rebuilt)
        (should (equal (plist-get rebuilt :id) id))
        (should (= (plist-get rebuilt :repetitions) 1))
        (should (member "rewritten" (plist-get rebuilt :review-tags)))))))

(ert-deftest orgwise-multi-host-alias-converges-journal-first ()
  (orgwise-with-temp-home
    (let ((orgwise-now-function (lambda () (encode-time 0 0 12 10 5 2026 t)))
          id-orig)
      ;; Host A indexes, curates, then edits text + adds URL.
      (let ((orgwise-host-id "host-a"))
        (orgwise-test-write
         "article.org"
         "* Article\n\n[[hl:green][Deep focus requires protecting long uninterrupted blocks.]]\n")
        (orgwise-index t)
        (setq id-orig (plist-get (orgwise-test-find "Deep focus requires protecting long uninterrupted blocks.") :id))
        (orgwise-grade id-orig 'good "2026-05-10")
        (orgwise-add-tag id-orig "from_a")
        (orgwise-journal-append 'promote :hid id-orig :target "plain:focus-a.org")
        (orgwise-test-write
         "article.org"
         (concat "* Article\n:PROPERTIES:\n:URL: https://example.com/focus\n:END:\n\n"
                 "[[hl:green][Deep focus requires protecting long unbroken blocks.]]\n"))
        (orgwise-index))
      ;; Host B starts with both the edited Org file and events/host-a.eld present.
      (let ((orgwise-host-id "host-b"))
        (orgwise--reset-state)
        (let ((hl (orgwise-test-find "Deep focus requires protecting long unbroken blocks.")))
          (should hl)
          (should (equal (plist-get hl :id) id-orig))
          (should (= (plist-get hl :repetitions) 1))
          (should (equal (plist-get hl :due) "2026-05-11"))
          (should (member "from_a" (plist-get hl :review-tags)))
          (should (member "plain:focus-a.org" (plist-get hl :promoted-to))))))))

(ert-deftest orgwise-multi-host-alias-converges-org-first ()
  (orgwise-with-temp-home
    (let (id-orig host-a-journal staged-journal new-hash-id)
      ;; Host A indexes, curates on May 10, then edits text + Source Key.
      (let ((orgwise-host-id "host-a")
            (orgwise-now-function (lambda () (encode-time 0 0 10 10 5 2026 t))))
        (orgwise-test-write
         "article.org"
         "* Article\n\n[[hl:green][Deep focus requires protecting long uninterrupted blocks.]]\n")
        (orgwise-index t)
        (setq id-orig (plist-get (orgwise-test-find "Deep focus requires protecting long uninterrupted blocks.") :id))
        (orgwise-grade id-orig 'good "2026-05-10")
        (orgwise-add-tag id-orig "from_a")
        (orgwise-journal-append 'promote :hid id-orig :target "plain:focus-a.org")
        (orgwise-test-write
         "article.org"
         (concat "* Article\n:PROPERTIES:\n:URL: https://example.com/focus\n:END:\n\n"
                 "[[hl:green][Deep focus requires protecting long unbroken blocks.]]\n"))
        (orgwise-index)
        (setq host-a-journal (orgwise-host-journal-file "host-a")))
      ;; Simulate Org-first: hide host-a's journal before Host B indexes the edited file.
      (setq staged-journal (expand-file-name "host-a.eld.staged" (orgwise-store-directory)))
      (rename-file host-a-journal staged-journal t)
      (let ((orgwise-host-id "host-b")
            (orgwise-now-function (lambda () (encode-time 0 0 10 11 5 2026 t))))
        (orgwise--reset-state)
        (orgwise-index t)
        (setq new-hash-id (plist-get (orgwise-test-find "Deep focus requires protecting long unbroken blocks.") :id))
        (should-not (equal new-hash-id id-orig))
        ;; Host B curates locally under the new content hash before host-a's journal arrives.
        (orgwise-grade new-hash-id 'good "2026-05-11")
        (orgwise-add-tag new-hash-id "from_b")
        (orgwise-journal-append 'promote :hid new-hash-id :target "plain:focus-b.org")
        (orgwise-journal-append 'hotd-pick :hid new-hash-id :date "2026-05-11"))
      ;; Now host-a's journal arrives on Host B.
      (rename-file staged-journal host-a-journal t)
      (let ((orgwise-host-id "host-b")
            (orgwise-now-function (lambda () (encode-time 0 0 12 11 5 2026 t))))
        (orgwise--reset-state)
        (let* ((all (orgwise-highlights :include-missing t :include-muted t))
               (hl (orgwise-test-find "Deep focus requires protecting long unbroken blocks.")))
          (should (= (length all) 1))
          (should hl)
          (should (equal (plist-get hl :id) id-orig))
          (should (= (plist-get hl :repetitions) 2))
          (should (= (plist-get hl :interval) 6))
          (should (equal (plist-get hl :due) "2026-05-17"))
          (should (member "from_a" (plist-get hl :review-tags)))
          (should (member "from_b" (plist-get hl :review-tags)))
          (should (member "plain:focus-a.org" (plist-get hl :promoted-to)))
          (should (member "plain:focus-b.org" (plist-get hl :promoted-to)))
          (should (= (plist-get hl :hotd-count) 1))
          (should (equal (plist-get (orgwise-hotd "2026-05-11") :id) id-orig)))))))

(ert-deftest orgwise-relink-chain-forwards-concurrent-events-and-merges-schedule ()
  (orgwise-with-temp-home
    (let (id1 id2 id3)
      ;; Host A creates id1 -> rewrite -> id2 (relink) -> rewrite -> id3 (relink).
      (let ((orgwise-host-id "host-a")
            (orgwise-now-function (lambda () (encode-time 0 0 10 1 5 2026 t))))
        (orgwise-test-write "chain.org" "* Chain\n\n[[hl:yellow][First version alpha omega zeta.]]\n")
        (orgwise-index t)
        (setq id1 (plist-get (orgwise-test-find "First version alpha omega zeta.") :id))
        (orgwise-grade id1 'good "2026-05-01")
        (orgwise-add-tag id1 "v1")
        (orgwise-journal-append 'promote :hid id1 :target "plain:p1.org"))
      (let ((orgwise-host-id "host-a")
            (orgwise-now-function (lambda () (encode-time 0 0 10 2 5 2026 t))))
        (orgwise-test-write "chain.org" "* Chain\n\n[[hl:yellow][Completely different second wording about cooking.]]\n")
        (orgwise-index)
        (setq id2 (plist-get (orgwise-test-find "Completely different second wording about cooking.") :id))
        (should-not (equal id1 id2))
        (orgwise-relink id1 id2))
      (let ((orgwise-host-id "host-a")
            (orgwise-now-function (lambda () (encode-time 0 0 10 3 5 2026 t))))
        (orgwise-test-write "chain.org" "* Chain\n\n[[hl:yellow][Third unrelated sentence about orbital mechanics.]]\n")
        (orgwise-index)
        (setq id3 (plist-get (orgwise-test-find "Third unrelated sentence about orbital mechanics.") :id))
        (should-not (equal id2 id3))
        (orgwise-relink id2 id3))
      ;; Host B concurrently emits events targeting old IDs id1 and id2 after relinks.
      (let ((orgwise-host-id "host-b")
            (orgwise-now-function (lambda () (encode-time 0 0 10 4 5 2026 t))))
        (orgwise-journal-append 'grade :hid id1 :grade 'good :date "2026-05-04")
        (orgwise-journal-append 'tag-add :hid id1 :tag "late_tag")
        (orgwise-journal-append 'tag-remove :hid id1 :tag "v1")
        (orgwise-journal-append 'mute :hid id1)
        (orgwise-journal-append 'unmute :hid id2)
        (orgwise-journal-append 'promote :hid id1 :target "plain:late.org")
        (orgwise-journal-append 'hotd-pick :hid id1 :date "2026-05-04"))
      ;; Replay cleanly from disk and verify every event landed on id3.
      (let ((orgwise-host-id "host-a")
            (orgwise-now-function (lambda () (encode-time 0 0 12 4 5 2026 t))))
        (orgwise--reset-state)
        (let ((target (orgwise-test-find "Third unrelated sentence about orbital mechanics.")))
          (should target)
          (should (equal (plist-get target :id) id3))
          (should (= (plist-get target :repetitions) 2))
          (should (= (plist-get target :interval) 6))
          (should (equal (plist-get target :due) "2026-05-10"))
          (should (equal (plist-get target :review-tags) '("late_tag")))
          (should-not (plist-get target :muted))
          (should (member "plain:p1.org" (plist-get target :promoted-to)))
          (should (member "plain:late.org" (plist-get target :promoted-to)))
          (should (= (plist-get target :hotd-count) 1))
          (should (equal (plist-get (orgwise-hotd "2026-05-04") :id) id3)))))))

(ert-deftest orgwise-relink-preserves-reviewed-target-schedule ()
  (orgwise-with-temp-home
    (let ((orgwise-host-id "host-a")
          (orgwise-now-function (lambda () (encode-time 0 0 12 5 5 2026 t)))
          old-id new-id)
      (orgwise-test-write "merge.org" "* Merge\n\n[[hl:yellow][Original unreviewed sentence about gardens.]]\n")
      (orgwise-index t)
      (setq old-id (plist-get (orgwise-test-find "Original unreviewed sentence about gardens.") :id))
      ;; Only tag old-id (never graded).
      (orgwise-add-tag old-id "from_old")
      ;; Replace with completely new text and grade the new highlight.
      (orgwise-test-write "merge.org" "* Merge\n\n[[hl:yellow][Totally different reviewed sentence about glaciers.]]\n")
      (orgwise-index)
      (setq new-id (plist-get (orgwise-test-find "Totally different reviewed sentence about glaciers.") :id))
      (orgwise-grade new-id 'good "2026-05-05")
      (orgwise-add-tag new-id "from_new")
      ;; Relinking unreviewed old-id onto reviewed new-id must NOT wipe new-id's schedule.
      (orgwise-relink old-id new-id)
      (orgwise--reset-state)
      (let ((target (orgwise-test-find "Totally different reviewed sentence about glaciers.")))
        (should (equal (plist-get target :id) new-id))
        (should (= (plist-get target :repetitions) 1))
        (should (= (plist-get target :interval) 1))
        (should (equal (plist-get target :last-review) "2026-05-05"))
        (should (equal (plist-get target :due) "2026-05-06"))
        (should (member "from_old" (plist-get target :review-tags)))
        (should (member "from_new" (plist-get target :review-tags)))))))

(ert-deftest orgwise-replay-preserves-first-seen-due-date-for-unreviewed ()
  (orgwise-with-temp-home
    (let (id1 id2 id3 ev-grade)
      ;; Index three highlights on May 1.
      (let ((orgwise-host-id "host-a")
            (orgwise-now-function (lambda () (encode-time 0 0 12 1 5 2026 t))))
        (orgwise-test-write
         "seen.org"
         (concat "* Notes\n\n"
                 "[[hl:yellow][Unreviewed untouched highlight.]]\n\n"
                 "[[hl:green][Unreviewed tagged highlight.]]\n\n"
                 "[[hl:blue][Graded then undone highlight.]]\n"))
        (orgwise-index t)
        (setq id1 (plist-get (orgwise-test-find "Unreviewed untouched highlight.") :id)
              id2 (plist-get (orgwise-test-find "Unreviewed tagged highlight.") :id)
              id3 (plist-get (orgwise-test-find "Graded then undone highlight.") :id)))
      ;; On May 15: tag id2, grade id3 then undo that grade.
      (let ((orgwise-host-id "host-a")
            (orgwise-now-function (lambda () (encode-time 0 0 12 15 5 2026 t))))
        (orgwise-add-tag id2 "later")
        (setq ev-grade (orgwise-journal-append 'grade :hid id3 :grade 'good :date "2026-05-15"))
        (orgwise-undo (plist-get ev-grade :id)))
      ;; On May 20: another host appends an unrelated event, triggering replay on host-a.
      (let ((orgwise-host-id "host-b")
            (orgwise-now-function (lambda () (encode-time 0 0 12 20 5 2026 t))))
        (orgwise-tune 'color "yellow" 'more))
      (let ((orgwise-host-id "host-a")
            (orgwise-now-function (lambda () (encode-time 0 0 12 20 5 2026 t))))
        (orgwise--reset-state)
        (let ((h1 (orgwise-test-find "Unreviewed untouched highlight."))
              (h2 (orgwise-test-find "Unreviewed tagged highlight."))
              (h3 (orgwise-test-find "Graded then undone highlight.")))
          (should (equal (plist-get h1 :first-seen) "2026-05-01"))
          (should (equal (plist-get h1 :due) "2026-05-01"))
          (should (equal (plist-get h2 :first-seen) "2026-05-01"))
          (should (equal (plist-get h2 :due) "2026-05-01"))
          (should (equal (plist-get h3 :first-seen) "2026-05-01"))
          (should (equal (plist-get h3 :due) "2026-05-01"))
          (let ((due-may-1 (mapcar (lambda (h) (plist-get h :id))
                                   (orgwise-due "2026-05-01"))))
            (should (member id1 due-may-1))
            (should (member id2 due-may-1))
            (should (member id3 due-may-1))))))))

(ert-deftest orgwise-review-toggle-view-caps-at-digest-limit ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "toggle-limit.org"
     (concat "#+title: Toggle Limit\n\n"
             "* Notes\n"
             "[[hl:yellow][Batch item one.]]\n\n"
             "[[hl:yellow][Batch item two.]]\n\n"
             "[[hl:yellow][Batch item three.]]\n\n"
             "[[hl:yellow][Batch item four.]]\n\n"
             "[[hl:green][Batch item five.]]\n"))
    (orgwise-index)
    (let ((orgwise-review-style 'card)
          (orgwise-review-limit 10)
          (orgwise-review-new-limit 10)
          (orgwise-digest-limit 2)
          (ids (mapcar (lambda (text)
                         (plist-get (orgwise-test-find text) :id))
                       '("Batch item one." "Batch item two."
                         "Batch item three." "Batch item four."))))
      (unwind-protect
          (progn
            ;; Unscoped Single-Card Review -> Digest caps at orgwise-digest-limit.
            (orgwise-review)
            (let (expected-texts excluded-text)
              (with-current-buffer "*orgwise-review*"
                (should (= (length orgwise-review--queue) 5))
                (setq expected-texts
                      (mapcar (lambda (id) (plist-get (orgwise--public id) :text))
                              (seq-take orgwise-review--queue 2))
                      excluded-text
                      (plist-get (orgwise--public (nth 2 orgwise-review--queue)) :text))
                (orgwise-review-toggle-view))
              (with-current-buffer "*orgwise-digest*"
                (let ((text (buffer-string)))
                  (should (string-match-p "0/2 acted" text))
                  (dolist (item expected-texts)
                    (should (string-match-p (regexp-quote item) text)))
                  (should-not (string-match-p (regexp-quote excluded-text) text)))))
            ;; Scoped without :limit or :ids -> still caps at orgwise-digest-limit.
            (orgwise-review '(:color "yellow"))
            (with-current-buffer "*orgwise-review*"
              (orgwise-review-toggle-view))
            (with-current-buffer "*orgwise-digest*"
              (should (string-match-p "0/2 acted" (buffer-string))))
            ;; Explicit :limit -> preserves all 4 items.
            (orgwise-review '(:limit 4))
            (with-current-buffer "*orgwise-review*"
              (orgwise-review-toggle-view))
            (with-current-buffer "*orgwise-digest*"
              (should (string-match-p "0/4 acted" (buffer-string))))
            ;; Explicit :ids -> preserves all 4 items.
            (orgwise-review (list :ids ids))
            (with-current-buffer "*orgwise-review*"
              (orgwise-review-toggle-view))
            (with-current-buffer "*orgwise-digest*"
              (should (string-match-p "0/4 acted" (buffer-string)))))
        (dolist (name '("*orgwise-digest*" "*orgwise-review*"))
          (when-let ((buf (get-buffer name)))
            (kill-buffer buf)))))))

(ert-deftest orgwise-digest-backward-navigation-from-every-position ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "nav-digest.org"
     (concat "#+title: Nav Digest\n\n"
             "* Notes\n"
             "[[hl:yellow][Nav card one.]]\n\n"
             "[[hl:green][Nav card two.]]\n\n"
             "[[hl:blue][Nav card three.]]\n"))
    (orgwise-index)
    (let ((id-1 (plist-get (orgwise-test-find "Nav card one.") :id))
          (id-2 (plist-get (orgwise-test-find "Nav card two.") :id))
          (id-3 (plist-get (orgwise-test-find "Nav card three.") :id)))
      (unwind-protect
          (progn
            (orgwise-digest (list :ids (list id-1 id-2 id-3)))
            (with-current-buffer "*orgwise-digest*"
              ;; Start on card 1, step forward to card 2 and card 3.
              (should (equal (plist-get (orgwise-highlight-at-point) :id) id-1))
              (orgwise-digest-next-highlight)
              (should (equal (plist-get (orgwise-highlight-at-point) :id) id-2))
              (orgwise-digest-next-highlight)
              (should (equal (plist-get (orgwise-highlight-at-point) :id) id-3))
              ;; Backward from card 3 start -> card 2 -> card 1.
              (orgwise-digest-prev-highlight)
              (should (equal (plist-get (orgwise-highlight-at-point) :id) id-2))
              (orgwise-digest-prev-highlight)
              (should (equal (plist-get (orgwise-highlight-at-point) :id) id-1))
              ;; Backward from card 1 stays on card 1.
              (orgwise-digest-prev-highlight)
              (should (equal (plist-get (orgwise-highlight-at-point) :id) id-1))
              ;; Backward from middle of card 3 -> card 2 (must not skip to card 1).
              (orgwise-digest-next-highlight)
              (orgwise-digest-next-highlight)
              (forward-char 15)
              (should (equal (plist-get (orgwise-highlight-at-point) :id) id-3))
              (orgwise-digest-prev-highlight)
              (should (equal (plist-get (orgwise-highlight-at-point) :id) id-2))
              ;; Backward from middle of card 2 -> card 1.
              (forward-char 15)
              (should (equal (plist-get (orgwise-highlight-at-point) :id) id-2))
              (orgwise-digest-prev-highlight)
              (should (equal (plist-get (orgwise-highlight-at-point) :id) id-1))
              ;; Backward from point-max (end of final card) -> card 2.
              (goto-char (point-max))
              (orgwise-digest-prev-highlight)
              (should (equal (plist-get (orgwise-highlight-at-point) :id) id-2))))
        (when-let ((buf (get-buffer "*orgwise-digest*")))
          (kill-buffer buf))))))

(ert-deftest orgwise-live-context-strips-markup-preserving-paragraphs ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "clean-ctx.org"
     (concat "#+title: Clean Context\n\n"
             "* Chapter\n"
             "Opening paragraph with [[hl:blue][an earlier highlight]][fn:: side note].\n\n"
             "Middle paragraph with [[hl:yellow][the focal highlight]] [fn:: focal note] inside.\n\n"
             "Closing paragraph with [[hl:green][a later highlight]][fn:: tail note].\n"))
    (orgwise-index)
    (let* ((hl (orgwise-test-find "the focal highlight"))
           (id (plist-get hl :id))
           (ctx (orgwise-live-context hl)))
      (should ctx)
      (should-not (string-match-p "\\[\\[hl:" ctx))
      (should-not (string-match-p "\\[fn::" ctx))
      (should (string-match-p
               (regexp-quote
                (concat "Opening paragraph with an earlier highlight.\n\n"
                        "Middle paragraph with the focal highlight inside.\n\n"
                        "Closing paragraph with a later highlight."))
               ctx))
      (unwind-protect
          (progn
            ;; Single-Card Review expanded context
            (let ((orgwise-review-style 'card))
              (orgwise-review (list :ids (list id))))
            (with-current-buffer "*orgwise-review*"
              (orgwise-review-toggle-context)
              (let ((text (buffer-string)))
                (should (string-match-p "Context (expanded)" text))
                (should-not (string-match-p "\\[\\[hl:" text))
                (should-not (string-match-p "\\[fn::" text))
                (should (string-match-p
                         "Opening paragraph with an earlier highlight\\.\n\nMiddle paragraph with the focal highlight inside\\.\n\nClosing paragraph with a later highlight\\."
                         text))))
            ;; Daily Digest expanded context
            (orgwise-digest (list :ids (list id)))
            (with-current-buffer "*orgwise-digest*"
              (orgwise-digest-toggle-context)
              (let ((text (buffer-string)))
                (should (string-match-p "Context (expanded)" text))
                (should-not (string-match-p "\\[\\[hl:" text))
                (should-not (string-match-p "\\[fn::" text))
                (should (string-match-p
                         "Opening paragraph with an earlier highlight\\.\n\nMiddle paragraph with the focal highlight inside\\.\n\nClosing paragraph with a later highlight\\."
                         text)))))
        (dolist (name '("*orgwise-review*" "*orgwise-digest*"))
          (when-let ((buf (get-buffer name)))
            (kill-buffer buf)))))))

(ert-deftest orgwise-hotd-excludes-pruned-and-never-tuned ()
  (orgwise-with-temp-home
    (orgwise-test-write
     "hotd-a.org"
     (concat "#+title: Source A\n\n"
             "* Notes\n"
             "[[hl:yellow][Pruned candidate.]]\n\n"
             "[[hl:blue][Source never candidate.]]\n"))
    (orgwise-test-write
     "hotd-b.org"
     (concat "#+title: Source B\n\n"
             "* Tagged :skipme:\n"
             "[[hl:green][Tag never candidate.]]\n\n"
             "* Role\n"
             "[[hl:purple][Color never candidate.]]\n\n"
             "* Keep\n"
             "[[hl:aqua][Eligible survivor.]]\n"))
    (orgwise-index)
    (let* ((hl-pruned (orgwise-test-find "Pruned candidate."))
           (hl-source (orgwise-test-find "Source never candidate."))
           (hl-survivor (orgwise-test-find "Eligible survivor."))
           (skey-a (plist-get hl-source :source-key)))
      ;; Prune one, and exclude others by Source, tag, and Colour Role.
      (orgwise-prune (plist-get hl-pruned :id))
      (orgwise-tune 'source skey-a 'never)
      (orgwise-tune 'tag "skipme" 'never)
      (orgwise-tune 'color "purple" 'never)
      ;; Only the eligible survivor may be chosen across multiple dates.
      (dolist (date '("2026-12-06" "2026-12-07" "2026-12-08"))
        (let ((picked (orgwise-hotd date)))
          (should picked)
          (should (equal (plist-get picked :id)
                         (plist-get hl-survivor :id)))))
      ;; Tuning the sticky HOTD's colour to `never' invalidates the sticky pick.
      (orgwise-tune 'color "aqua" 'never)
      (should-not (orgwise-hotd "2026-12-08")))))

(ert-deftest orgwise-local-write-after-remote-journal-never-poisons-cache ()
  "Remote journals arriving mid-session are never poisoned by local saves or writes."
  (orgwise-with-temp-home
    (let ((orgwise-host-id "host-a")
          (orgwise-now-function (lambda () (encode-time 0 0 12 1 12 2026 t))))
      (orgwise-test-write
       "notes.org"
       (concat "#+title: Sync Notes\n\n"
               "[[hl:yellow][Highlight Alpha]]\n\n"
               "[[hl:green][Highlight Beta]]\n"))
      (orgwise-index)
      (let* ((id-a (plist-get (orgwise-test-find "Highlight Alpha") :id))
             (id-b (plist-get (orgwise-test-find "Highlight Beta") :id))
             (events-dir (orgwise-events-directory)))
        (make-directory events-dir t)
        ;; Part 1: host-b journal lands on disk while host-a is running,
        ;; then host-a saves its cache via orgwise-set-note (no journal replay yet).
        (let ((host-b-file (orgwise-host-journal-file "host-b"))
              (coding-system-for-write 'utf-8-unix))
          (write-region
           (concat
            (prin1-to-string
             (list :id "host-b:1" :type 'tag-add :ts "2026-12-01T13:00:00.000Z"
                   :host "host-b" :seq 1 :hid id-b :tag "from-host-b"))
            "\n"
            (prin1-to-string
             (list :id "host-b:2" :type 'mute :ts "2026-12-01T13:00:01.000Z"
                   :host "host-b" :seq 2 :hid id-b))
            "\n")
           nil host-b-file nil 'silent))
        (orgwise-set-note id-a "local note while remote waits")
        ;; Simulate Emacs restart: cache must NOT have poisoned host-b's fingerprint.
        (orgwise--reset-state)
        (let ((beta (orgwise-test-find "Highlight Beta")))
          (should (plist-get beta :muted))
          (should (member "from-host-b" (plist-get beta :review-tags))))
        ;; Part 2: host-c journal lands mid-session, then host-a writes a local
        ;; Journal Event; remote events must replay BEFORE the local write.
        (let ((host-c-file (orgwise-host-journal-file "host-c"))
              (coding-system-for-write 'utf-8-unix))
          (write-region
           (concat
            (prin1-to-string
             (list :id "host-c:1" :type 'tag-add :ts "2026-12-02T10:00:00.000Z"
                   :host "host-c" :seq 1 :hid id-a :tag "from-host-c"))
            "\n"
            (prin1-to-string
             (list :id "host-c:2" :type 'grade :ts "2026-12-02T10:00:01.000Z"
                   :host "host-c" :seq 2 :hid id-a :grade 'good :date "2026-12-02"))
            "\n")
           nil host-c-file nil 'silent))
        (let ((orgwise-now-function (lambda () (encode-time 0 0 12 3 12 2026 t))))
          (orgwise-add-tag id-a "from-host-a"))
        ;; Visible immediately in the live session:
        (let ((alpha-live (orgwise-test-find "Highlight Alpha")))
          (should (member "from-host-c" (plist-get alpha-live :review-tags)))
          (should (member "from-host-a" (plist-get alpha-live :review-tags)))
          (should (= (plist-get alpha-live :repetitions) 1)))
        ;; Still intact after a full state reset (simulated Emacs restart):
        (orgwise--reset-state)
        (let ((alpha-reloaded (orgwise-test-find "Highlight Alpha")))
          (should (member "from-host-c" (plist-get alpha-reloaded :review-tags)))
          (should (member "from-host-a" (plist-get alpha-reloaded :review-tags)))
          (should (= (plist-get alpha-reloaded :repetitions) 1)))))))

(ert-deftest orgwise-live-remote-journal-sync-before-views-and-sweeps ()
  "Newly arrived remote journals replay live before sweeps and every view."
  (orgwise-with-temp-home
    (let ((orgwise-host-id "host-a")
          (orgwise-now-function (lambda () (encode-time 0 0 12 6 12 2026 t)))
          (remote-seq 0))
      (cl-labels
          ((append-remote (type &rest payload)
             (setq remote-seq (1+ remote-seq))
             (let* ((events-dir (orgwise-events-directory))
                    (file (orgwise-host-journal-file "host-remote"))
                    (ev (append (list :id (format "host-remote:%d" remote-seq)
                                      :type type
                                      :ts (format "2026-12-06T12:%02d:%02d.000Z"
                                                  (/ remote-seq 60)
                                                  (mod remote-seq 60))
                                      :host "host-remote"
                                      :seq remote-seq)
                                payload))
                    (coding-system-for-write 'utf-8-unix))
               (make-directory events-dir t)
               (write-region (concat (prin1-to-string ev) "\n") nil file t 'silent))))
        (let ((file (orgwise-test-write
                     "live.org"
                     (concat "#+title: Live Book\n\n"
                             "[[hl:yellow][Card One]]\n\n"
                             "[[hl:green][Card Two]]\n\n"
                             "[[hl:blue][Card Three]]\n\n"
                             "[[hl:aqua][Card Four Missing]]\n"))))
          (orgwise-index)
          ;; Make Card Four missing.
          (let ((coding-system-for-write 'utf-8-unix))
            (write-region (concat "#+title: Live Book\n\n"
                                  "[[hl:yellow][Card One]]\n\n"
                                  "[[hl:green][Card Two]]\n\n"
                                  "[[hl:blue][Card Three]]\n")
                          nil file nil 'silent))
          (orgwise-index)
          (let* ((hl1 (orgwise-test-find "Card One"))
                 (hl2 (orgwise-test-find "Card Two"))
                 (hl3 (orgwise-test-find "Card Three"))
                 (hl4 (orgwise-test-find "Card Four Missing"))
                 (id1 (plist-get hl1 :id))
                 (id2 (plist-get hl2 :id))
                 (id3 (plist-get hl3 :id))
                 (id4 (plist-get hl4 :id))
                 (skey (plist-get hl1 :source-key)))
            (unwind-protect
                (progn
                  ;; 1. Freshness sweep picks up remote tag-add without Org edits.
                  (append-remote 'tag-add :hid id1 :tag "via-sweep")
                  (orgwise-sync-freshness)
                  (should (member "via-sweep"
                                  (plist-get (orgwise-test-find "Card One") :review-tags)))
                  ;; 2. orgwise-review replays remote mute live.
                  (append-remote 'mute :hid id1)
                  (orgwise-review)
                  (should (plist-get (orgwise-test-find "Card One") :muted))
                  ;; 3. orgwise-digest replays remote grade live.
                  (append-remote 'grade :hid id2 :grade 'good :date "2026-12-06")
                  (orgwise-digest)
                  (should (= (plist-get (orgwise-test-find "Card Two") :repetitions) 1))
                  ;; 4. orgwise-browse replays remote tag live.
                  (append-remote 'tag-add :hid id3 :tag "via-browse")
                  (orgwise-browse)
                  (with-current-buffer "*orgwise-browse*"
                    (should (string-match-p "via-browse" (buffer-string))))
                  ;; 5. orgwise-sources and orgwise-source-view replay remote tuning live.
                  (append-remote 'tune :scope 'source :target skey :level 'less)
                  (orgwise-sources)
                  (should (eq (orgwise-tuning-level 'source skey) 'less))
                  (append-remote 'tune :scope 'source :target skey :level 'more)
                  (orgwise-source-view skey)
                  (should (eq (orgwise-tuning-level 'source skey) 'more))
                  ;; 6. orgwise-missing replays remote prune live.
                  (append-remote 'prune :hid id4)
                  (orgwise-missing)
                  (with-current-buffer "*orgwise-missing*"
                    (should (string-match-p "No missing highlights" (buffer-string))))
                  ;; 7. orgwise-stats replays remote mute live.
                  (append-remote 'mute :hid id2)
                  (orgwise-stats)
                  (with-current-buffer "*orgwise-stats*"
                    (should (string-match-p "1 active, 2 muted" (buffer-string))))
                  ;; 8. orgwise-search replays remote tag live.
                  (append-remote 'tag-add :hid id3 :tag "via-search")
                  (cl-letf (((symbol-function 'completing-read)
                             (lambda (_prompt collection &rest _)
                               (caar collection)))
                            ((symbol-function 'orgwise-open) #'ignore))
                    (orgwise-search))
                  (should (member "via-search"
                                  (plist-get (orgwise-test-find "Card Three") :review-tags)))
                  ;; 9. orgwise-hotd replays remote tune-never live (even with sync-before-open nil).
                  (append-remote 'tune :scope 'source :target skey :level 'never)
                  (let ((orgwise-sync-before-open nil))
                    (should-not (orgwise-hotd "2026-12-06")))
                  ;; 10. Remote relink + post-relink tag forwards live during sweep.
                  (append-remote 'tune :scope 'source :target skey :level 'normal)
                  (append-remote 'relink :from id4 :to id3)
                  (append-remote 'tag-add :hid id4 :tag "forwarded-live")
                  (orgwise-sync-freshness)
                  (should (member "forwarded-live"
                                  (plist-get (orgwise-test-find "Card Three") :review-tags))))
              (dolist (buf (buffer-list))
                (when (string-prefix-p "*orgwise-" (buffer-name buf))
                  (kill-buffer buf))))))))))

(ert-deftest orgwise-auto-index-enabled-by-default-with-opt-out-and-toggle ()
  "Auto-indexing is enabled by default on load, honors pre-load opt-out, and toggles."
  (let ((emacs (expand-file-name invocation-name invocation-directory)))
    ;; Default load enables orgwise-auto-index-mode.
    (let ((status
           (call-process
            emacs nil nil nil
            "-Q" "--batch" "-L" orgwise-test-root
            "--eval"
            (prin1-to-string
             '(progn
                (require 'orgwise)
                (unless (and orgwise-auto-index
                             orgwise-auto-index-mode
                             (memq #'orgwise--after-save after-save-hook))
                  (error "Expected orgwise-auto-index-mode enabled by default"))
                (orgwise-auto-index-mode -1)
                (when (or orgwise-auto-index-mode
                          (memq #'orgwise--after-save after-save-hook))
                  (error "Expected orgwise-auto-index-mode to disable on toggle"))
                (orgwise-auto-index-mode 1)
                (unless (and orgwise-auto-index-mode
                             (memq #'orgwise--after-save after-save-hook))
                  (error "Expected orgwise-auto-index-mode to re-enable on toggle")))))))
      (should (= status 0)))
    ;; Setting orgwise-auto-index to nil before loading opts out cleanly.
    (let ((status
           (call-process
            emacs nil nil nil
            "-Q" "--batch" "-L" orgwise-test-root
            "--eval"
            (prin1-to-string
             '(progn
                (setq orgwise-auto-index nil)
                (require 'orgwise)
                (when (or orgwise-auto-index
                          orgwise-auto-index-mode
                          (memq #'orgwise--after-save after-save-hook))
                  (error "Expected orgwise-auto-index nil to prevent auto-enabling"))
                ;; Still interactively toggleable even after opting out.
                (orgwise-auto-index-mode 1)
                (unless (and orgwise-auto-index-mode
                             (memq #'orgwise--after-save after-save-hook))
                  (error "Expected orgwise-auto-index-mode to remain toggleable")))))))
      (should (= status 0)))))

(ert-deftest orgwise-set-note-and-color-with-auto-index-preserve-positions-and-hash ()
  "Editing note or colour in an open Org buffer with auto-index preserves positions and hash."
  (orgwise-with-temp-home
    (let* ((file (orgwise-test-write
                  "race.org"
                  (concat "#+title: Race Test\n\n"
                          "[[hl:yellow][First highlight]]\n"
                          "[[hl:aqua][Second highlight]]\n")))
           (orgwise-save-notes t))
      (orgwise-index)
      (orgwise-auto-index-mode 1)
      (let* ((id1 (plist-get (orgwise-test-find "First highlight") :id))
             (buf (find-file-noselect file)))
        (unwind-protect
            (progn
              ;; Shift positions in the open buffer before calling orgwise-set-note.
              (with-current-buffer buf
                (goto-char (point-min))
                (forward-line 2)
                (insert "Preamble line one\nPreamble line two\n"))
              (let ((updated (orgwise-set-note id1 "note line one\nnote line two")))
                (should (equal (plist-get updated :note) "note line one\nnote line two"))
                ;; Verify stored position and line match the actual saved buffer, not pre-edit values.
                (with-current-buffer buf
                  (goto-char (point-min))
                  (should (search-forward "[[hl:yellow][First highlight]]" nil t))
                  (let ((actual-pos (match-beginning 0))
                        (actual-line (line-number-at-pos (match-beginning 0))))
                    (should (= (plist-get updated :position) actual-pos))
                    (should (= (plist-get updated :line) actual-line)))
                  (should (search-forward "[[hl:aqua][Second highlight]]" nil t))
                  (let ((hl2 (orgwise-test-find "Second highlight"))
                        (actual-pos2 (match-beginning 0))
                        (actual-line2 (line-number-at-pos (match-beginning 0))))
                    (should (= (plist-get hl2 :position) actual-pos2))
                    (should (= (plist-get hl2 :line) actual-line2))))
                ;; File hash in cache must still be fresh (incremental index parses 0 files).
                (should (= (plist-get (orgwise-index) :parsed) 0)))
              ;; Now shift again and call orgwise-set-color.
              (with-current-buffer buf
                (goto-char (point-min))
                (forward-line 2)
                (insert "Another preamble line\n"))
              (let ((recolored (orgwise-set-color id1 "purple")))
                (should (equal (plist-get recolored :color) "purple"))
                (with-current-buffer buf
                  (goto-char (point-min))
                  (should (search-forward "[[hl:purple][First highlight]]" nil t))
                  (let ((actual-pos (match-beginning 0))
                        (actual-line (line-number-at-pos (match-beginning 0))))
                    (should (= (plist-get recolored :position) actual-pos))
                    (should (= (plist-get recolored :line) actual-line))))
                (should (= (plist-get (orgwise-index) :parsed) 0))))
          (when (buffer-live-p buf)
            (kill-buffer buf)))))))

;;; Ticket #23: Library views, Markdown export, nearest-match jump & importer

(ert-deftest orgwise-missing-view-formatting-initial-point-and-sync ()
  "Missing view omits ease, formats roles/headings/intervals, sets point, and syncs."
  (orgwise-with-temp-home
    (let* ((orgwise-now-function (lambda () (encode-time 0 0 12 10 4 2026 t)))
           (file (orgwise-test-write
                  "book.org"
                  (concat "#+title: Systems Book\n\n"
                          "* Part One\n"
                          "** Chapter Two\n"
                          "[[hl:green][Short interval vanished quote.]]\n"
                          "[[hl:blue][Long interval vanished quote.]]\n"
                          "[[hl:yellow][Still active quote.]]\n")))
           (_ (orgwise-index))
           (id-short (plist-get (orgwise-test-find "Short interval vanished quote.") :id))
           (id-long (plist-get (orgwise-test-find "Long interval vanished quote.") :id)))
      ;; Grade id-short twice -> 6d interval; grade id-long 5 times -> months interval.
      (orgwise-grade id-short 'good "2026-04-01")
      (orgwise-grade id-short 'good "2026-04-02")
      (orgwise-grade id-long 'good "2026-04-01")
      (orgwise-grade id-long 'good "2026-04-02")
      (orgwise-grade id-long 'good "2026-04-03")
      (orgwise-grade id-long 'good "2026-04-04")
      (orgwise-grade id-long 'good "2026-04-05")
      ;; Externally remove the two highlights without calling orgwise-index;
      ;; orgwise-missing should sync freshness on open.
      (let ((coding-system-for-write 'utf-8-unix))
        (write-region
         (concat "#+title: Systems Book\n\n"
                 "* Part One\n"
                 "** Chapter Two\n"
                 "[[hl:yellow][Still active quote.]]\n")
         nil file nil 'silent))
      (set-file-times file (time-add (current-time) 5))
      (unwind-protect
          (save-window-excursion
            (orgwise-missing)
            (with-current-buffer "*orgwise-missing*"
              (should (derived-mode-p 'orgwise-missing-mode))
              ;; Point lands directly on the first Missing entry.
              (let ((at-pt (orgwise-highlight-at-point)))
                (should at-pt)
                (should (member (plist-get at-pt :id) (list id-short id-long))))
              (let ((content (buffer-string)))
                ;; Omits SM-2 ease jargon.
                (should-not (string-match-p "\\bease\\b" content))
                ;; Formats intervals concisely (6d and months).
                (should (string-match-p "interval 6d\\b" content))
                (should (string-match-p "interval [0-9]+mo\\b" content))
                ;; Displays Colour Role labels rather than raw upcased colour names.
                (should (string-match-p "green (Idea)" content))
                (should (string-match-p "blue (Reference)" content))
                ;; Formats multi-level :heading paths as "Parent / Child".
                (should (string-match-p "Part One / Chapter Two" content))
                (should-not (string-match-p "(Part One Chapter Two)" content)))
              ;; Write a remote-host prune event for id-short while Emacs is running,
              ;; then press revert-buffer (`g') and confirm it syncs and disappears.
              (let ((remote-file (expand-file-name "remote-host.eld"
                                                   (orgwise-events-directory))))
                (make-directory (orgwise-events-directory) t)
                (let ((coding-system-for-write 'utf-8-unix))
                  (write-region
                   (concat (prin1-to-string
                            (list :id "remote-host:1"
                                  :type 'prune
                                  :ts "2026-04-10T12:00:05.000Z"
                                  :host "remote-host"
                                  :seq 1
                                  :hid id-short))
                           "\n")
                   nil remote-file nil 'silent)))
              (revert-buffer nil t)
              (let ((content (buffer-string)))
                (should-not (string-match-p "Short interval vanished quote\\." content))
                (should (string-match-p "Long interval vanished quote\\." content)))
              ;; Point still lands on the remaining Missing entry after revert.
              (let ((at-pt (orgwise-highlight-at-point)))
                (should at-pt)
                (should (equal (plist-get at-pt :id) id-long)))))
        (when (get-buffer "*orgwise-missing*")
          (kill-buffer "*orgwise-missing*"))))))

(ert-deftest orgwise-library-refresh-syncs-freshness-and-remote-journals ()
  "Refreshing Browse, Sources, Source Reading View, and Stats syncs live."
  (orgwise-with-temp-home
    (let* ((orgwise-now-function (lambda () (encode-time 0 0 12 10 4 2026 t)))
           (orgwise-browse-preview t)
           (file (orgwise-test-write
                  "alpha.org"
                  (concat "* Alpha Source\n"
                          ":PROPERTIES:\n"
                          ":URL: https://example.com/alpha\n"
                          ":END:\n"
                          "[[hl:yellow][Initial alpha highlight]]\n")))
           (_ (orgwise-index))
           (hl-id (plist-get (orgwise-test-find "Initial alpha highlight") :id))
           (remote-file (expand-file-name "peer-host.eld" (orgwise-events-directory)))
           (append-remote
            (lambda (seq type &rest payload)
              (make-directory (orgwise-events-directory) t)
              (let ((coding-system-for-write 'utf-8-unix))
                (write-region
                 (concat (prin1-to-string
                          (append (list :id (format "peer-host:%d" seq)
                                        :type type
                                        :ts (format "2026-04-10T12:00:%02d.000Z" seq)
                                        :host "peer-host"
                                        :seq seq)
                                  payload))
                         "\n")
                 nil remote-file 'append 'silent)))))
      (unwind-protect
          (save-window-excursion
            ;; 1. Browse: revert-buffer syncs external Org edit + remote journal,
            ;; updates header and preview, and prints the tabulated list once.
            (orgwise-browse)
            (with-current-buffer "*orgwise-browse*"
              (should (eq (key-binding (kbd "g")) #'revert-buffer))
              ;; Externally add a second highlight to alpha.org and a remote tag.
              (let ((coding-system-for-write 'utf-8-unix))
                (write-region
                 (concat "* Alpha Source\n"
                         ":PROPERTIES:\n"
                         ":URL: https://example.com/alpha\n"
                         ":END:\n"
                         "[[hl:yellow][Initial alpha highlight]]\n"
                         "[[hl:green][Second alpha highlight]]\n")
                 nil file nil 'silent))
              (set-file-times file (time-add (current-time) 5))
              (funcall append-remote 1 'tag-add :hid hl-id :tag "remote-synced")
              (let ((print-calls 0)
                    (orig-print (symbol-function 'tabulated-list-print)))
                (cl-letf (((symbol-function 'tabulated-list-print)
                           (lambda (&rest args)
                             (setq print-calls (1+ print-calls))
                             (apply orig-print args))))
                  (revert-buffer nil t))
                (should (= print-calls 1)))
              (let ((content (buffer-string)))
                (should (string-match-p "Second alpha highlight" content))
                (should (string-match-p "remote-synced" content)))
              (should (stringp header-line-format))
              (should (string-match-p "Orgwise" header-line-format))
              ;; Move to the tagged highlight and confirm preview reflects remote tag.
              (goto-char (point-min))
              (search-forward "Initial alpha highlight")
              (orgwise-browse--update-preview t)
              (with-current-buffer orgwise-browse-preview-buffer
                (should (string-match-p "remote-synced" (buffer-string)))))
            ;; 2. Sources: `g' is revert-buffer and syncs external file + remote tune.
            (orgwise-sources)
            (with-current-buffer "*orgwise-sources*"
              (should (eq (key-binding (kbd "g")) #'revert-buffer))
              (let ((beta (orgwise-test-write
                           "beta.org"
                           (concat "* Beta Source\n"
                                   ":PROPERTIES:\n"
                                   ":URL: https://example.com/beta\n"
                                   ":END:\n"
                                   "[[hl:blue][Beta highlight]]\n"))))
                (set-file-times beta (time-add (current-time) 10)))
              (funcall append-remote 2 'tune
                       :scope 'source :target "https://example.com/alpha" :level 'less)
              (revert-buffer nil t)
              (let ((content (buffer-string)))
                (should (string-match-p "Beta Source" content))
                (should (string-match-p "less" content))))
            ;; 3. Source Reading View: revert-buffer syncs external edit + remote tune.
            (let ((sbuf (orgwise-source-view "https://example.com/alpha")))
              (unwind-protect
                  (with-current-buffer sbuf
                    (let ((coding-system-for-write 'utf-8-unix))
                      (write-region
                       (concat "* Alpha Source\n"
                               ":PROPERTIES:\n"
                               ":URL: https://example.com/alpha\n"
                               ":END:\n"
                               "[[hl:yellow][Initial alpha highlight]]\n"
                               "[[hl:green][Second alpha highlight]]\n"
                               "[[hl:purple][Third alpha highlight]]\n")
                       nil file nil 'silent))
                    (set-file-times file (time-add (current-time) 15))
                    (funcall append-remote 3 'tune
                             :scope 'source :target "https://example.com/alpha" :level 'more)
                    (revert-buffer nil t)
                    (let ((content (buffer-string)))
                      (should (string-match-p "Third alpha highlight" content))
                      (should (string-match-p "Tuning: more" content))))
                (when (buffer-live-p sbuf) (kill-buffer sbuf))))
            ;; 4. Stats: revert-buffer syncs external file + remote mute.
            (orgwise-stats)
            (with-current-buffer "*orgwise-stats*"
              (should (string-match-p "Highlights: 4 active, 0 muted" (buffer-string)))
              (funcall append-remote 4 'mute :hid hl-id)
              (revert-buffer nil t)
              (should (string-match-p "Highlights: 3 active, 1 muted" (buffer-string)))))
        (dolist (name (list "*orgwise-browse*" orgwise-browse-preview-buffer
                            "*orgwise-sources*" "*orgwise-stats*"))
          (when (get-buffer name) (kill-buffer name)))))))

(ert-deftest orgwise-source-view-key-hint-and-initial-point ()
  "Source Reading View shows ]/[ key hint and places point on first Highlight."
  (orgwise-with-temp-home
    (orgwise-test-write
     "essay.org"
     (concat "* Clean Architecture\n"
             ":PROPERTIES:\n"
             ":URL: https://example.com/clean-arch\n"
             ":END:\n"
             "[[hl:yellow][First highlight in reading order]]\n"
             "[[hl:green][Second highlight in reading order]]\n"))
    (orgwise-index)
    (let ((buf (orgwise-source-view "https://example.com/clean-arch")))
      (unwind-protect
          (with-current-buffer buf
            (let ((content (buffer-string)))
              (should (string-match-p (regexp-quote "]/[ next/prev") content))
              (should-not (string-match-p (regexp-quote "[]/[]") content)))
            ;; Point lands immediately on the first Highlight without cursor movement.
            (let ((at-pt (orgwise-highlight-at-point)))
              (should at-pt)
              (should (equal (plist-get at-pt :text)
                             "First highlight in reading order")))
            ;; Actions (such as recolouring) work immediately at initial point.
            (orgwise-source-view-recolor "purple")
            (should (equal (plist-get (orgwise-test-find
                                       "First highlight in reading order")
                                      :color)
                           "purple")))
        (when (buffer-live-p buf) (kill-buffer buf))))))

(ert-deftest orgwise-markdown-exports-quote-multiline-highlights ()
  "Source summary and Browse bulk Markdown exports prefix every line with `> '."
  (orgwise-with-temp-home
    (orgwise-test-write
     "poetry.org"
     (concat "* Multiline Source\n"
             ":PROPERTIES:\n"
             ":URL: https://example.com/multiline\n"
             ":END:\n"
             "[[hl:green][First quoted line\n"
             "Second quoted line\n"
             "Third quoted line]][fn:: Multi-line note check]\n"))
    (orgwise-index)
    ;; 1. Source Reading View Markdown summary export.
    (let ((md (orgwise-format-source-summary "https://example.com/multiline" 'markdown)))
      (should (string-match-p
               (regexp-quote "> First quoted line\n> Second quoted line\n> Third quoted line\n")
               md)))
    ;; 2. Browse bulk Markdown export.
    (let ((out-file (expand-file-name "bulk.md" orgwise-directory)))
      (unwind-protect
          (save-window-excursion
            (orgwise-browse)
            (with-current-buffer "*orgwise-browse*"
              (orgwise-browse-bulk-export 'markdown out-file)))
        (when (get-buffer "*orgwise-browse*")
          (kill-buffer "*orgwise-browse*"))
        (when (get-buffer orgwise-browse-preview-buffer)
          (kill-buffer orgwise-browse-preview-buffer)))
      (let ((bulk-md (with-temp-buffer
                       (insert-file-contents out-file)
                       (buffer-string))))
        (should (string-match-p
                 (regexp-quote "> First quoted line\n> Second quoted line\n> Third quoted line\n")
                 bulk-md))))))

(ert-deftest orgwise-goto-highlight-jumps-to-nearest-duplicate ()
  "Opening or Consult-previewing duplicate Highlights lands on nearest match."
  (orgwise-with-temp-home
    (let* ((file (orgwise-test-write
                  "dups.org"
                  (concat "#+title: Duplicates\n\n"
                          "* Chapter One\n"
                          "Opening paragraph before first match.\n"
                          "[[hl:yellow][Repeated insight]]\n\n"
                          "* Chapter Two\n"
                          "Lots of intervening text between the two identical highlights.\n"
                          "[[hl:yellow][Repeated insight]]\n")))
           (_ (orgwise-index))
           (matches (sort (cl-remove-if-not
                           (lambda (h) (equal (plist-get h :text) "Repeated insight"))
                           (orgwise-highlights))
                          (lambda (a b)
                            (< (plist-get a :position) (plist-get b :position)))))
           (hl1 (nth 0 matches))
           (hl2 (nth 1 matches))
           (id1 (plist-get hl1 :id))
           (id2 (plist-get hl2 :id))
           (pos1 (plist-get hl1 :position))
           (pos2 (plist-get hl2 :position)))
      (should (= (length matches) 2))
      (should (< pos1 pos2))
      (unwind-protect
          (progn
            ;; 1. orgwise-open lands on the second occurrence for id2 and first for id1.
            (orgwise-open id2)
            (should (= (point) pos2))
            (orgwise-open id1)
            (should (= (point) pos1))
            ;; 2. Consult search preview lands on the second occurrence for id2.
            (let ((preview-point nil))
              (cl-letf (((symbol-function 'consult--read)
                         (lambda (cands &rest opts)
                           (let* ((state (plist-get opts :state))
                                  (cand2 (cl-find id2 cands
                                                  :test (lambda (id c)
                                                          (string-match-p (regexp-quote id) c)))))
                             (should cand2)
                             (funcall state 'setup nil)
                             (funcall state 'preview cand2)
                             (setq preview-point (window-point (selected-window)))
                             (funcall state 'return cand2)
                             cand2))))
                (orgwise-search))
              (should (= preview-point pos2))))
        (when-let ((buf (find-buffer-visiting file)))
          (kill-buffer buf))))))

(ert-deftest orgwise-importer-reimport-sanitizes-note-fills ()
  "Kindle and KOReader re-import note fills sanitize brackets and blank lines."
  (orgwise-with-temp-home
    ;; 1. Kindle re-import note fill with nested/unbalanced brackets and blank lines.
    (let ((clip1 (expand-file-name "clip1.txt" root))
          (clip2 (expand-file-name "clip2.txt" root))
          (coding-system-for-write 'utf-8-unix))
      (write-region
       (concat "Deep Systems (Ada Lovelace)\n"
               "- Your Highlight on page 10 | Location 100-110 | Added on Monday, January 1, 2026 10:00:00 AM\n"
               "\n"
               "Good abstractions hide complexity.\n"
               "==========\n")
       nil clip1 nil 'silent)
      (let ((res1 (orgwise-import-kindle clip1)))
        (should (= (plist-get res1 :added) 1))
        (should (= (plist-get res1 :notes) 0)))
      (write-region
       (concat "Deep Systems (Ada Lovelace)\n"
               "- Your Highlight on page 10 | Location 100-110 | Added on Monday, January 1, 2026 10:00:00 AM\n"
               "\n"
               "Good abstractions hide complexity.\n"
               "==========\n"
               "Deep Systems (Ada Lovelace)\n"
               "- Your Note on page 10 | Location 100 | Added on Monday, January 1, 2026 10:01:00 AM\n"
               "\n"
               "See [[ref] note\n\nSecond paragraph]\n"
               "==========\n")
       nil clip2 nil 'silent)
      (let ((res2 (orgwise-import-kindle clip2)))
        (should (= (plist-get res2 :added) 0))
        (should (= (plist-get res2 :notes) 1)))
      (let ((hl (orgwise-test-find "Good abstractions hide complexity.")))
        (should hl)
        (should (equal (plist-get hl :note) "See ref note Second paragraph"))))
    ;; 2. KOReader re-import note fill with brackets and blank lines.
    (let ((ko1 (expand-file-name "ko1.json" root))
          (ko2 (expand-file-name "ko2.json" root))
          (coding-system-for-write 'utf-8-unix))
      (write-region
       (json-encode
        `((title . "Clean Design")
          (author . "Grace Hopper")
          (entries . [((text . "Interfaces should stay shallow in surface.")
                       (page . 42))])))
       nil ko1 nil 'silent)
      (let ((res1 (orgwise-import-koreader ko1)))
        (should (= (plist-get res1 :added) 1))
        (should (= (plist-get res1 :notes) 0)))
      (write-region
       (json-encode
        `((title . "Clean Design")
          (author . "Grace Hopper")
          (entries . [((text . "Interfaces should stay shallow in surface.")
                       (note . "Check [a [b]]\n\nFollow up]")
                       (page . 42))])))
       nil ko2 nil 'silent)
      (let ((res2 (orgwise-import-koreader ko2)))
        (should (= (plist-get res2 :added) 0))
        (should (= (plist-get res2 :notes) 1)))
      (let ((hl (orgwise-test-find "Interfaces should stay shallow in surface.")))
        (should hl)
        (should (equal (plist-get hl :note) "Check a b Follow up"))))))

(ert-deftest orgwise-version-metadata-matches-package-header ()
  "Package header `Version:' in orgwise.el and `orgwise-version' report 0.2.1."
  (let* ((main-file (expand-file-name "orgwise.el" orgwise-test-root))
         (header-version
          (with-temp-buffer
            (insert-file-contents main-file)
            (goto-char (point-min))
            (when (re-search-forward "^;; Version: \\(.+\\)$" nil t)
              (string-trim (match-string 1))))))
    (should (equal orgwise-version "0.2.1"))
    (should (equal header-version orgwise-version))))

(ert-deftest orgwise-review-and-digest-revert-syncs-remote-journal ()
  "Reverting Review or Digest picks up mid-session remote Journal Events."
  (orgwise-with-temp-home
    (let ((orgwise-sync-before-open nil))
      (orgwise-test-write "sync.org" "#+title: Sync\n\n[[hl:yellow][mid-session highlight]]\n")
      (orgwise-index t)
      (let* ((hl (orgwise-test-find "mid-session highlight"))
             (id (plist-get hl :id))
             (events-dir (file-name-directory (orgwise-host-journal-file "local"))))
        (make-directory events-dir t)
        ;; 1. Single-Card Review revert-buffer picks up remote tag-add.
        (orgwise-review)
        (unwind-protect
            (with-current-buffer "*orgwise-review*"
              (should-not (string-match-p "synced-review" (buffer-string)))
              (let ((coding-system-for-write 'utf-8-unix))
                (write-region
                 (concat (prin1-to-string
                          (list :v 1 :id "remote-a:1" :ts "2026-06-01T10:00:00Z"
                                :host "remote-a" :seq 1 :type 'tag-add
                                :hid id :tag "synced-review"))
                         "\n")
                 nil (orgwise-host-journal-file "remote-a") nil 'silent))
              (revert-buffer nil t)
              (should (equal orgwise-review--queue (list id)))
              (should (string-match-p "synced-review" (buffer-string))))
          (when-let ((buf (get-buffer "*orgwise-review*")))
            (kill-buffer buf)))
        ;; 2. Daily Digest revert-buffer picks up remote tag-add.
        (orgwise-digest)
        (unwind-protect
            (with-current-buffer "*orgwise-digest*"
              (should-not (string-match-p "synced-digest" (buffer-string)))
              (let ((coding-system-for-write 'utf-8-unix))
                (write-region
                 (concat (prin1-to-string
                          (list :v 1 :id "remote-b:1" :ts "2026-06-01T10:05:00Z"
                                :host "remote-b" :seq 1 :type 'tag-add
                                :hid id :tag "synced-digest"))
                         "\n")
                 nil (orgwise-host-journal-file "remote-b") nil 'silent))
              (revert-buffer nil t)
              (should (equal orgwise-digest--ids (list id)))
              (should (string-match-p "synced-digest" (buffer-string))))
          (when-let ((buf (get-buffer "*orgwise-digest*")))
            (kill-buffer buf)))))))

(ert-deftest orgwise-promote-append-detects-remote-and-roam-denote-duplicates ()
  "Refuse `orgwise-promote-append' after remote promote or roam/denote promote."
  (orgwise-with-temp-home
    (orgwise-test-write
     "promo-dup.org"
     "#+title: Promo Dup\n\n* Section\n[[hl:yellow][Sync-aware promotion]]\n")
    (orgwise-index t)
    (let* ((hl (orgwise-test-find "Sync-aware promotion"))
           (id (plist-get hl :id))
           (notes-dir (expand-file-name "permanent" org-directory))
           (remote-moc (expand-file-name "remote-moc.org" notes-dir))
           (roam-file (expand-file-name "20260601120000-roam-note.org" notes-dir))
           (denote-file (expand-file-name "20260601T120000--denote-note.org" notes-dir))
           (orgwise-promote-directory notes-dir)
           (orgwise-promote-ensure-source-id nil))
      (make-directory notes-dir t)
      (make-directory (file-name-directory (orgwise-host-journal-file "local")) t)
      ;; 1. Mid-session remote promotion is synced and refused.
      (with-temp-file remote-moc (insert "#+title: Remote MOC\n"))
      (let ((coding-system-for-write 'utf-8-unix))
        (write-region
         (concat (prin1-to-string
                  (list :v 1 :id "remote-p:1" :ts "2026-06-01T11:00:00Z"
                        :host "remote-p" :seq 1 :type 'promote
                        :hid id :target "plain:remote-moc.org"))
                 "\n")
         nil (orgwise-host-journal-file "remote-p") nil 'silent))
      (let ((orgwise-promote-backend 'plain)
            (before (with-temp-buffer
                      (insert-file-contents remote-moc)
                      (buffer-string))))
        (should-error (orgwise-promote-append hl remote-moc) :type 'user-error)
        (should (equal before (with-temp-buffer
                                (insert-file-contents remote-moc)
                                (buffer-string)))))
      ;; 2. org-roam promote (records "roam:<title>") -> promote-append is refused.
      (let ((orgwise-promote-backend 'org-roam))
        (cl-letf (((symbol-function 'org-roam-node-create)
                   (lambda (&rest args) (plist-get args :title)))
                  ((symbol-function 'org-roam-capture-)
                   (lambda (&rest _args)
                     (with-temp-file roam-file
                       (insert "#+title: Roam Note\n\nBody\n")))))
          (orgwise-promote hl "Roam Note")
          (let ((before (with-temp-buffer
                          (insert-file-contents roam-file)
                          (buffer-string))))
            (should-error (orgwise-promote-append hl roam-file) :type 'user-error)
            (should (equal before (with-temp-buffer
                                    (insert-file-contents roam-file)
                                    (buffer-string)))))))
      ;; 3. denote promote (records "denote:<title>") -> promote-append is refused.
      (let ((orgwise-promote-backend 'denote))
        (cl-letf (((symbol-function 'denote)
                   (lambda (title _tags)
                     (with-temp-file denote-file
                       (insert (format "#+title: %s\n\n" title)))
                     denote-file)))
          (orgwise-promote hl "Denote Note")
          (let ((before (with-temp-buffer
                          (insert-file-contents denote-file)
                          (buffer-string))))
            (should-error (orgwise-promote-append hl denote-file) :type 'user-error)
            (should (equal before (with-temp-buffer
                                    (insert-file-contents denote-file)
                                    (buffer-string))))))))))

(provide 'orgwise-tests)
;;; orgwise-tests.el ends here
