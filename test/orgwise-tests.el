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
          (org-directory org-dir))
     (make-directory org-dir t)
     (unwind-protect
         (progn
           (orgwise--reset-state)
           ,@body)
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
  (should (eq (lookup-key orgwise-review-mode-map "a") #'orgwise-review-again))
  (should (eq (lookup-key orgwise-review-mode-map "h") #'orgwise-review-hard))
  (should (eq (lookup-key orgwise-review-mode-map "e") #'orgwise-review-easy))
  (should (eq (lookup-key orgwise-browse-mode-map (kbd "RET")) #'orgwise-browse-open)))

(ert-deftest orgwise-evil-byte-compiled-modes ()
  (let* ((tmp (make-temp-file "orgwise-elc-test" t))
         (emacs (expand-file-name invocation-name invocation-directory))
         (files '("orgwise.el" "orgwise-parse.el" "orgwise-index.el"
                  "orgwise-review.el" "orgwise-browse.el" "orgwise-import.el")))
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
          (let* ((script
                  (prin1-to-string
                   '(progn
                      (defvar orgwise-test-evil-states nil)
                      (defvar orgwise-test-evil-keys nil)
                      (defvar orgwise-test-evil-normal-modes nil)
                      (defmacro evil-define-key (&rest _args)
                        (error "evil-define-key macro must not be called"))
                      (defun evil-set-initial-state (mode state)
                        (push (cons mode state) orgwise-test-evil-states))
                      (defun evil-define-key* (state keymap &rest bindings)
                        (push (list state keymap bindings) orgwise-test-evil-keys))
                      (defun evil-normal-state (&optional _arg)
                        (push major-mode orgwise-test-evil-normal-modes))
                      (require 'orgwise)
                      (dolist (mode '(orgwise-review-mode
                                      orgwise-browse-mode
                                      orgwise-stats-mode))
                        (with-temp-buffer
                          (funcall mode)))
                      (let ((review-entry
                             (cl-find orgwise-review-mode-map orgwise-test-evil-keys
                                      :key #'cadr :test #'eq))
                            (browse-entry
                             (cl-find orgwise-browse-mode-map orgwise-test-evil-keys
                                      :key #'cadr :test #'eq))
                            (stats-entry
                             (cl-find orgwise-stats-mode-map orgwise-test-evil-keys
                                      :key #'cadr :test #'eq)))
                        (unless (and (eq (alist-get 'orgwise-review-mode orgwise-test-evil-states) 'normal)
                                     (eq (alist-get 'orgwise-browse-mode orgwise-test-evil-states) 'normal)
                                     (eq (alist-get 'orgwise-stats-mode orgwise-test-evil-states) 'normal))
                          (error "Missing evil-set-initial-state: %S" orgwise-test-evil-states))
                        (unless (and review-entry browse-entry stats-entry)
                          (error "Missing evil-define-key* entries: review=%S browse=%S stats=%S"
                                 (and review-entry t) (and browse-entry t) (and stats-entry t)))
                        (unless (and (memq 'orgwise-review-mode orgwise-test-evil-normal-modes)
                                     (memq 'orgwise-browse-mode orgwise-test-evil-normal-modes)
                                     (memq 'orgwise-stats-mode orgwise-test-evil-normal-modes))
                          (error "Missing evil-normal-state calls: %S" orgwise-test-evil-normal-modes))))))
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
                                      (with-current-buffer output-buf (buffer-string))))))
              (kill-buffer output-buf))))
      (delete-directory tmp t))))

(provide 'orgwise-tests)
;;; orgwise-tests.el ends here
