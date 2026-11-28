# orgwise.el

A Readwise-like **highlights** service that lives in Emacs. Orgwise
indexes the inline highlights written by
[Org Web Clipper](https://github.com/OctavioSardi/org-web-clipper) and
painted by [org-reader](https://github.com/OctavioSardi/org-reader.el),
then reviews them with spaced repetition.

It does not manage articles, links, or general captures. Those belong
to `org-capture` and the browser clipper. Version 0.1.0 has no network
server.

Needs Emacs 29.1 or later (tested on 29 and 30). MIT licensed.

## Highlight format

The contract shared with the clipper and org-reader is an Org link,
optionally followed by an inline footnote:

```org
GNU Emacs is an [[hl:green][extensible, customizable]][fn:: the core idea] editor.
```

- **Colour.** The link path: `yellow`, `orange`, `green`, `aqua`,
  `blue`, `purple`, or the legacy colour `red`. Aliases
  (`idea`, `pink`, …) are accepted and stored as the canonical colour.
- **Text.** The link description. It may contain newlines, not a blank
  line. Inline markup is left as you wrote it.
- **Note.** An optional `[fn:: …]` placed directly after the link.
  Horizontal whitespace before the footnote is accepted; the form
  org-reader paints has none.

A clip's source lives on the enclosing heading and file, not on the
link. Orgwise reads, in order:

| What | Where it comes from |
| --- | --- |
| URL | inherited `:URL:`, then `:ROAM_REFS:` when it looks like a URL, then `#+source:`, then a `:SOURCE:` property of the same shape, then an `http` link on the heading |
| Title | the heading that defines `URL` or `ROAM_REFS`, else `#+title`, else the current heading |
| Author, site | `:AUTHOR:`, `:SITE:` |
| Tags | `#+filetags` and the heading's own tags |

Org Web Clipper writes `:URL:`, `:SITE:`, `:AUTHOR:`, `:PUBLISHED:`,
`:DESCRIPTION:`, `:IMAGE:`, and `:CLIPPED:` in the entry drawer.
Standalone files also get `:ROAM_REFS:` (before `#+title`), `#+title`,
`#+filetags` (often `:reader:`), `#+date`, and `#+source:`.

`examples/sample.org` is a small file in that shape.

## Install

### Doom Emacs

`packages.el`:

```elisp
(package! orgwise :recipe (:host github :repo "OctavioSardi/orgwise.el"))
```

`config.el`:

```elisp
(use-package! orgwise
  :commands (orgwise-index orgwise-review orgwise-browse orgwise-search
             orgwise-stats orgwise-highlight-of-the-day
             orgwise-import-kindle orgwise-import-koreader
             orgwise-export-json)
  :init
  (setq orgwise-directories '("~/org")
        orgwise-review-limit 20)
  (map! :leader
        (:prefix ("n" . "notes")
         (:prefix ("w" . "orgwise")
          "i" #'orgwise-index
          "r" #'orgwise-review
          "b" #'orgwise-browse
          "s" #'orgwise-search
          "d" #'orgwise-highlight-of-the-day
          "t" #'orgwise-stats
          "k" #'orgwise-import-kindle
          "o" #'orgwise-import-koreader
          "e" #'orgwise-export-json))))
```

`SPC n` is Doom's notes prefix, so the keys land on `SPC n w …`.
Run `doom sync` after changing `packages.el`.

Optional, after the package loads:

```elisp
(add-hook '+doom-dashboard-functions #'orgwise-doom-dashboard-widget)
(add-hook 'org-agenda-finalize-hook #'orgwise-agenda-insert-block)
```

### Vanilla Emacs

Emacs 30:

```elisp
(use-package orgwise
  :vc (:url "https://github.com/OctavioSardi/orgwise.el")
  :commands (orgwise-index orgwise-review orgwise-browse)
  :custom
  (orgwise-directories '("~/org"))
  (orgwise-review-limit 20))
```

Emacs 29 with `package-vc`, or straight:

```elisp
(package-vc-install "https://github.com/OctavioSardi/orgwise.el")

;; or
(straight-use-package
 '(orgwise :type git :host github :repo "OctavioSardi/orgwise.el"))
```

## Quickstart

```elisp
(add-to-list 'load-path "~/src/orgwise.el")
(require 'orgwise)
(setq orgwise-directories '("~/src/orgwise.el/examples"))
(orgwise-index)
(orgwise-highlights)
(orgwise-highlight-of-the-day)
```

`orgwise-index` scans `orgwise-directories` (nil means `org-directory`
when that directory exists) and every file in `orgwise-files`. With a
prefix argument it reparses files whose text has not changed.

`M-x orgwise-review` then shows one due highlight at a time.

The index and the review cards live in `orgwise-directory`:
`org-directory/.orgwise` when that parent exists, otherwise
`user-emacs-directory/orgwise/`. Your Org files are not modified unless
you edit a note or set `orgwise-inject-ids`.

## Review

| Key | Command | |
| --- | --- | --- |
| `a` | `orgwise-review-again` | reset to 1 day |
| `h` | `orgwise-review-hard` | pass, shorter interval |
| `g` | `orgwise-review-good` | SM-2's normal interval |
| `e` | `orgwise-review-easy` | good, then `orgwise-sm2-easy-bonus` |
| `s` | `orgwise-review-skip` | leave it for later, not again this session |
| `o` | `orgwise-review-open` | visit the Org source |
| `n` | `orgwise-review-edit-note` | edit the `[fn::]` note |
| `d` | `orgwise-review-discard` | mute it (the Org text stays) |
| `t` | `orgwise-review-tag` | add a review tag, stored outside the file |
| `q` | `quit-window` | close the session |

The same keys are bound in Evil's normal state. In that state `g`
grades Good. The scheduler is documented in [DESIGN.md](DESIGN.md):
SM-2 qualities again=1, hard=3, good=4, easy=5, ease floored at 1.3,
intervals 1 then 6 (3 for the second Hard) then × EF.

`orgwise-review-limit` (default 20) caps a session.
`orgwise-review-new-limit` caps how many of those may be cards you have
never graded. Due reviews are offered first.

`orgwise-due` ignores the limits and returns every card due on or
before a date.

### Agenda

Neither hook is installed for you.

```elisp
(add-hook 'org-agenda-finalize-hook #'orgwise-agenda-insert-summary)
;; or the longer list, capped by orgwise-agenda-block-limit:
(add-hook 'org-agenda-finalize-hook #'orgwise-agenda-insert-block)
```

`orgwise-agenda-summary` returns a string such as
`Orgwise: 5 due (2 overdue)`. `orgwise-due-count` returns the number.

## Highlight of the day

`M-x orgwise-highlight-of-the-day` shows one highlight. The choice is
deterministic for the date and prefers highlights that have been the
highlight of the day less often. It sticks for the rest of that date.

- `orgwise-hotd` returns the plist.
- `orgwise-hotd-string` returns one line, for a dashboard or another tool.
- `orgwise-doom-dashboard-widget` inserts that line. Add it to
  `+doom-dashboard-functions`.

## Browse, search, stats

`M-x orgwise-browse` is a tabulated list.

| Key | |
| --- | --- |
| `RET`, `o` | open the source |
| `n` | edit the note |
| `d` / `u` | mute / unmute |
| `t` | add a review tag |
| `/` | filter by text |
| `c` | filter by colour |
| `s` | filter by source |
| `T` | filter by tag |
| `m` | toggle muted rows |
| `DEL` | clear filters |
| `g` | reload |

`M-x orgwise-search` jumps with completion. It uses Consult when
`consult--read` is defined, and `completing-read` otherwise.

`M-x orgwise-stats` shows totals, counts by colour, tag, source, and
month, the review streak, and how many cards are due or overdue. The
streak is the run of days with at least one grade, ending today, or
ending yesterday if you have not reviewed yet today.

## Import

Importers write `hl:` links under `orgwise-import-directory` (default
`org-directory/orgwise-imports`, one Org file per book, `#+filetags:
:reader:` plus `:kindle:` or `:koreader:`). Put that directory inside a
scanned directory, which the default is. Re-import does not duplicate a
highlight and fills a note only when the existing one is empty.

`orgwise-import-style` chooses the layout of a new file:

- `flow` (default): the highlights one after another, for org-reader.
- `heading`: one subheading per highlight, with `PAGE`, `LOCATION`,
  `CHAPTER`, and `ADDED` when the source has them.

An existing file that already has a second-level heading stays in
heading style.

### Kindle — `M-x orgwise-import-kindle`

Point it at `My Clippings.txt`. Entries are split on lines of ten or
more `=`. The trailing `(Author)` on the title line is the author.
Metadata is recognised in English, Spanish, German, French, Portuguese,
and Italian. A byte-order mark and CR LF are accepted.

- Bookmarks are skipped.
- A note at the same title and start location as a highlight becomes
  `[fn:: …]`. If both sides name a page and the pages differ, the note
  is not attached.
- Any other note becomes its own highlight, in `orgwise-kindle-note-color`
  (default blue). Highlights use `orgwise-kindle-color` (default yellow).
- The same highlight text twice in one book is stored once.
- `]]` and a trailing `]` in the clipped text are adjusted so the Org
  link stays valid. Page and location are kept in heading style only.

### KOReader — `M-x orgwise-import-koreader`

Pass a file or a directory.

- **`metadata*.lua` sidecars.** A small reader for the subset KOReader
  writes (`return {…}`, comments, long strings, escapes). It collects
  `annotations` and the older `highlight` / `highlights` tables, and
  `doc_props.title` / `authors`. Entries with no text are skipped.
  `color` is mapped through the same aliases as other highlights
  (`gray` becomes aqua, `red` stays red).
- **JSON.** An array of objects, or an object with `highlights`,
  `annotations`, `entries`, or `items`. Text is `text`, `quote`, or
  `content`. A note is `note`, `annotation`, or `comment`.
- **Markdown.** The first heading is the title, later headings are
  chapters, consecutive `>` lines are one highlight, and a following
  `Note:` line is the note.

A directory import selects `metadata*.lua` and files whose names
contain `highlight`, `annotation`, `clipping`, `export`, or `koreader`.
Pass a single file when the name does not match.

## Configuration

`M-x customize-group RET orgwise`.

| Option | Default | |
| --- | --- | --- |
| `orgwise-directory` | nil | store location; nil picks `.orgwise` under `org-directory` or `user-emacs-directory/orgwise/` |
| `orgwise-directories` | nil | directories to scan; nil means `org-directory` when it exists |
| `orgwise-files` | nil | extra Org files |
| `orgwise-exclude-regexps` | `.git`, `.orgwise`, `.attach` | matched against absolute paths |
| `orgwise-inject-ids` | nil | write `:ORGWISE_HIDS:` into headings |
| `orgwise-rematch-threshold` | 0.82 | fuzzy re-match ratio |
| `orgwise-skip-archived` | t | skip archived subtrees |
| `orgwise-color-aliases` | pink, idea, … | labels mapped to canonical colours |
| `orgwise-review-limit` | 20 | cards per session |
| `orgwise-review-new-limit` | 20 | new cards per session |
| `orgwise-sm2-hard-factor` | 1.2 | interval multiplier for later Hard grades |
| `orgwise-sm2-easy-bonus` | 1.3 | extra multiplier for Easy |
| `orgwise-import-directory` | nil | `org-directory/orgwise-imports` |
| `orgwise-import-style` | `flow` | `flow` or `heading` |
| `orgwise-kindle-color` | yellow | Kindle highlights |
| `orgwise-kindle-note-color` | blue | Kindle notes with no highlight |
| `orgwise-agenda-block-limit` | 8 | lines in the agenda block |

Mirror your clipper labels into `orgwise-color-aliases` when Org Web
Clipper is not loaded. When it is loaded, `org-clipper-color-labels`
(`(("green" . "idea"))`) is read as well.

## API

All of these load the store and do not rescan. Call `orgwise-index`
after files change.

```elisp
(orgwise-highlights)                 ; list of plists
(orgwise-highlights :color "green" :tag "reader" :source "Emacs" :text "extensible")
(orgwise-random)                     ; one active plist, or nil
(orgwise-due)                        ; due on or before today
(orgwise-due "2026-11-28")
(orgwise-hotd)                       ; highlight of the day
(orgwise-hotd-string)
(orgwise-grade id 'good)             ; again, hard, good, easy
(orgwise-export-json "~/orgwise.json")
```

A highlight plist includes `:id`, `:text`, `:color`, `:note`,
`:source-title`, `:source-url`, `:author`, `:file`, `:heading`,
`:position`, `:file-tags`, `:heading-tags`, `:tags`, `:first-seen`,
`:due`, `:interval`, `:repetitions`, `:ease`, `:lapses`,
`:last-review`, and `:muted`. `:ease` is the SM-2 factor as a float
(2.5 for a new card). `:tags` joins file, heading, and review tags.

`orgwise-export-json` writes a JSON object with `version`, `generated`,
and `highlights`. A prefix argument includes muted highlights. Missing
highlights are left out.

`orgwise-format-highlight` and `orgwise-parse-string` are the link
formatter and the parser, if another tool wants the same contract.

## Development

```sh
make compile          # byte-compile, warnings are errors
make test             # ERT
make checkdoc
make lint             # package-lint; downloads it on first run
```

Fixtures live in `examples/sample.org` and `test/fixtures/`. The design
of the id, the scheduler, and the importers is in
[DESIGN.md](DESIGN.md).

## Roadmap

Not in 0.1.0:

- Sync with an Orgwise mobile client.
- Readwise import and export.
- An FSRS scheduler beside SM-2.
- org-roam links from a highlight to a note.

## License

MIT © 2026 Octavio Sardi
