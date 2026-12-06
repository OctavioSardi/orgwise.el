# orgwise.el

A Readwise-like **Highlights** resurfacing, curation, and synthesis system
that lives in Emacs. Orgwise indexes the inline Highlights written by
[Org Web Clipper](https://github.com/OctavioSardi/org-web-clipper) and
painted by [org-reader](https://github.com/OctavioSardi/org-reader.el),
resurfaces them over a unified Schedule, and turns them into permanent notes
or tasks without taking over article or reading-list management.

Articles, links, and general captures stay in `org-capture` and the browser
clipper. Orgwise 0.2.1 has no network server; multi-machine sync works
directly over your existing Syncthing or Git vault via append-only per-host
event journals.

Needs Emacs 29.1 or later (tested on 29 and 30) and Org 9.6+. MIT licensed.

## Highlight format

The contract shared with Org Web Clipper and `org-reader` is an Org link,
optionally followed by an inline footnote:

```org
GNU Emacs is an [[hl:green][extensible, customizable]][fn:: the core idea] editor.
```

- **Colour.** The link path: `yellow`, `orange`, `green`, `aqua`,
  `blue`, `purple`, or the legacy colour `red`. Aliases
  (`idea`, `pink`, `question`, `reference`, `todo`, …) are accepted and
  stored as the canonical colour.
- **Text.** The link description. It may contain newlines, not a blank
  line. Inline markup is left as you wrote it.
- **Note.** An optional `[fn:: …]` placed directly after the link.
  Horizontal whitespace before the footnote is accepted; the canonical form
  `org-reader` paints has none.

A Highlight's Source metadata lives on the enclosing heading and file, not
on the link. Orgwise reads, in order:

| What | Where it comes from |
| --- | --- |
| URL | inherited `:URL:`, then `:ROAM_REFS:` when it looks like a URL or `scheme:` key, then `#+source:`, then a `:SOURCE:` property of the same shape, then an `http(s)` link on the heading |
| Title | the heading that defines `URL` or `ROAM_REFS`, else `#+title`, else the current heading |
| Author, site | `:AUTHOR:`, `:SITE:` |
| Tags | `#+filetags` and inherited heading tags (respecting `org-use-tag-inheritance` and `org-tags-exclude-from-inheritance`) |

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
  :commands (orgwise-index orgwise-review orgwise-digest orgwise-browse
             orgwise-sources orgwise-missing orgwise-search orgwise-stats
             orgwise-highlight-of-the-day orgwise-act orgwise-tune
             orgwise-highlight-region orgwise-annotate-highlight
             orgwise-import-kindle orgwise-import-koreader
             orgwise-export-json)
  :init
  (setq orgwise-directories '("~/org")
        orgwise-review-style 'digest
        orgwise-digest-limit 7
        orgwise-review-limit 20)
  (map! :leader
        (:prefix ("n" . "notes")
         (:prefix ("w" . "orgwise")
          "i" #'orgwise-index
          "r" #'orgwise-review
          "D" #'orgwise-digest
          "b" #'orgwise-browse
          "S" #'orgwise-sources
          "m" #'orgwise-missing
          "s" #'orgwise-search
          "d" #'orgwise-highlight-of-the-day
          "a" #'orgwise-act
          "t" #'orgwise-stats
          "k" #'orgwise-import-kindle
          "o" #'orgwise-import-koreader
          "e" #'orgwise-export-json))))
```

`SPC n` is Doom's notes prefix, so the keys land on `SPC n w …`.
Run `doom sync` after changing `packages.el`.

#### Doom & Evil ergonomics

- **Clean lazy-loading**: All options, faces, and Evil helpers live in
  `orgwise-core.el`, required transitively by every submodule, so any
  autoloaded command works without loading the umbrella `orgwise` package
  first.
- **`evil-snipe` exclusion**: All read-only Orgwise views register
  themselves in `evil-snipe-disabled-modes` and turn off
  `evil-snipe-local-mode` / `evil-snipe-override-local-mode` on entry, so
  `s`, `t`, `T`, and `f` are never shadowed.
- **Insert-state note editor**: The popup note editor
  (`orgwise-note-edit-mode`) opens in Evil insert state at the end of the
  note, with `ZZ` (commit) and `ZQ` (cancel) bound in normal state
  alongside `C-c C-c` and `C-c C-k`.

Optional hooks (install after the package loads or via `:config`):

```elisp
(add-hook '+doom-dashboard-functions #'orgwise-doom-dashboard-widget)
(add-hook 'org-agenda-finalize-hook #'orgwise-agenda-insert-block)
```

### Vanilla Emacs

Emacs 30:

```elisp
(use-package orgwise
  :vc (:url "https://github.com/OctavioSardi/orgwise.el")
  :commands (orgwise-index orgwise-review orgwise-digest orgwise-browse
             orgwise-sources orgwise-missing orgwise-act)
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

### Automatic indexing & freshness

- **Save-time auto-indexing** is enabled by default when Orgwise loads
  (`orgwise-auto-index` is `t`), activating `orgwise-auto-index-mode` so
  saving a watched Org file re-indexes only that file immediately. To opt
  out, set `(setq orgwise-auto-index nil)` before loading Orgwise (for
  example in `:init`). You can also toggle `M-x orgwise-auto-index-mode`
  at any time.
- **Fast freshness sweep**: When `orgwise-sync-before-open` is non-nil
  (the default), opening or refreshing Orgwise views checks watched files
  by modification time and size, re-parsing only externally modified files,
  and replays any newly arrived remote Journal Events.

Your Org files are never modified by reviewing, tuning, tagging, or muting.
Only explicit content edits (highlighting, recolouring, editing a note),
optional `:ID:` creation during Promotion (`orgwise-promote-ensure-source-id`),
or opting into `orgwise-inject-ids` write to Org files.

## Resurfacing: Daily Digest & Single-Card Review

Every active Highlight owns one unified **Schedule** shared across both
review surfaces:

- **`M-x orgwise-review`** opens Single-Card Review (`*orgwise-review*`),
  or Daily Digest when `orgwise-review-style` is set to `'digest`.
- **`M-x orgwise-digest`** opens the scrollable **Daily Digest**
  (`*orgwise-digest*`), showing up to `orgwise-digest-limit` (default 7)
  due Highlights together.
- Press **`v`** in either buffer to switch between Single-Card Review and
  Daily Digest mid-session without losing progress.
- Scoped sessions (`orgwise-review-scoped`, `orgwise-digest-scoped`, or
  launching from Sources / Browse) filter the queue by Source, tag, colour,
  or explicit Highlight IDs.

Both surfaces use **Resurfacing Feedback** instead of flashcard difficulty
grades, with tuning-adjusted next-due previews shown inline:

| Key | Action | Meaning |
| --- | --- | --- |
| `g`, `SPC` | Keep | Normal resurfacing cadence |
| `h` | Sooner | Tighten cadence (shorter interval) |
| `e` | Less | Relax cadence (longer interval) |
| `d`, `m` | Mute | Exclude from resurfacing (Org file untouched) |
| `s` | Skip | Leave unacted for now, skip for this session |
| `K` | Keep remaining | *(Daily Digest)* Keep all unacted Highlights in the digest |
| `u` | Undo | Append a compensating undo Journal Event and restore the Highlight |
| `v` | Toggle view | Switch between Single-Card Review and Daily Digest |
| `x`, `TAB` | Live context | Toggle surrounding paragraphs from the Org file (clean plain text) |
| `n` | Edit note | Open the popup note editor for `[fn:: …]` |
| `c` | Recolour | Change the Highlight's canonical colour in its Org file |
| `t` | Review Tags | Edit Orgwise-managed Review Tags (supports hyphens) |
| `a`, `.` | Synthesis Actions | Open the `orgwise-act` Transient menu |
| `o`, `RET` | Open source | Jump to the exact Highlight in its Org file |
| `]`, `M-n` | Next Highlight | *(Daily Digest; also `C-n` in Evil)* |
| `[`, `M-p` | Previous Highlight | *(Daily Digest; also `C-p` in Evil)* |
| `q` | Quit | Close the buffer (unacted Digest Highlights stay due) |
| `?` | Help | Show mode documentation |

In Evil normal state the same keys are bound (`g` is Keep).
`orgwise-review-limit` (default 20) and `orgwise-review-new-limit`
(default 20) cap Single-Card Review sessions; `orgwise-digest-limit`
(default 7) caps Daily Digest sessions (including when switching from
Single-Card Review via `v` without an explicit scope). `orgwise-due`
ignores session limits and returns every Highlight due on or before a date.

### Colour Roles & Frequency Tuning

Each canonical colour maps to a semantic **Colour Role** in
`orgwise-color-roles` (default: yellow=Passage, orange=Action, green=Idea,
aqua=Context, blue=Reference, purple=Question, red=Legacy), with an
optional default interval multiplier.

Use **`M-x orgwise-tune`** (or `f` in Sources / Source Reading View) to
set **Frequency Tuning** on any Source, tag, or Colour Role:

- `more` (`0.5×` interval — resurface twice as often)
- `normal` (`1.0×` — default cadence)
- `less` (`2.0×` — resurface half as often)
- `never` (exclude matching Highlights from review queues and Highlight of the Day)

Numeric multipliers across matching scopes multiply together and are
clamped to `orgwise-tuning-clamp` (default `(0.25 . 4.0)`). Any matching
`never` overrides numeric multipliers. Computed intervals are capped by
`orgwise-max-interval` (default `365` days; `nil` for uncapped).

### Agenda integration

Neither hook is installed automatically:

```elisp
(add-hook 'org-agenda-finalize-hook #'orgwise-agenda-insert-summary)
;; or the longer list, capped by orgwise-agenda-block-limit:
(add-hook 'org-agenda-finalize-hook #'orgwise-agenda-insert-block)
```

`orgwise-agenda-summary` returns a string such as
`Orgwise: 5 due (2 overdue)`. `orgwise-due-count` returns the count.

## Highlight of the Day

`M-x orgwise-highlight-of-the-day` shows one active Highlight. The pick is
deterministic for the calendar date, favours less-seen Highlights, excludes
Muted, Missing, Pruned, and `never`-tuned Highlights, and sticks for the
rest of that date.

- `orgwise-hotd` returns the plist.
- `orgwise-hotd-string` returns one line, for a dashboard or status bar.
- `orgwise-doom-dashboard-widget` inserts that line into
  `+doom-dashboard-functions`.

## Synthesis Actions & Promotion

Press **`a`** or **`.`** in any Orgwise view—or run **`M-x orgwise-act`**
with point on a `[[hl:...]]` link in an Org buffer—to open the Transient
hub of **Synthesis Actions** defined in `orgwise-actions`:

| Key | Action | Command |
| --- | --- | --- |
| `p` | Promote to new note | `orgwise-promote` |
| `a` | Promote (append to note) | `orgwise-promote-append` |
| `t` | Capture / Create TODO | `orgwise-capture-todo` |
| `c` | Copy quote + citation | `orgwise-copy-citation` |
| `r` | Recolour highlight | `orgwise-action-recolor` |
| `n` | Edit note | `orgwise-action-edit-note` |
| `o` | Open source | `orgwise-action-open` |

**Promotion** turns a Highlight into a permanent note with a backlink to
its Source and records the link in curation state (`:promoted-to`):

- Backends (`orgwise-promote-backend`, default `'auto`): detects
  `org-roam`, then `denote`, and falls back to `plain` Org files under
  `orgwise-promote-directory`.
- Plain-Org Promotion refuses to silently overwrite an existing note file;
  `orgwise-promote-append` guards against appending the same Highlight
  twice to the same note.
- When `orgwise-promote-ensure-source-id` is non-nil (default), Promotion
  ensures the source heading has an `:ID:` property for rename-proof `id:`
  backlinks. Set it to `nil` to keep source headings untouched.
- Both `orgwise-promote-append` and `orgwise-capture-todo` update open
  visiting Emacs buffers cleanly instead of writing behind them on disk.

## Authoring Highlights in Org

Orgwise registers the `hl:` Org link type automatically and provides
inline authoring commands for Org buffers:

- `M-x orgwise-highlight-region` — wrap the active region in `[[hl:COLOR][…]]`
  (splits across blank lines; rejects regions overlapping an existing
  Highlight without modifying the buffer)
- `M-x orgwise-recolor-highlight` — change the colour of the Highlight at point
- `M-x orgwise-unhighlight` — unwrap the Highlight at point back to plain text
- `M-x orgwise-annotate-highlight` / `M-x orgwise-edit-note` — open the
  popup note editor for the Highlight at point (or by ID)

Links inside `src`, `example`, `export`, and `comment` blocks are ignored
by both the parser and authoring commands.

## Library: Browse, Sources, Missing, Search & Stats

### Browse — `M-x orgwise-browse`

A tabulated list of all Highlights with a live preview pane
(`orgwise-browse-preview`, default `t`) and bulk operations:

| Key | Action |
| --- | --- |
| `RET`, `o` | Open source in Org |
| `p`, `SPC` | Toggle live preview pane |
| `n` | Edit note |
| `c` | Recolour Highlight |
| `t` | Edit Review Tags |
| `a`, `.` | Synthesis Actions (`orgwise-act`) |
| `m` / `u` | Mark / unmark row |
| `*` / `U` | Mark all / unmark all |
| `d` / `D` | Mute / unmute marked (or row at point) |
| `+` / `-` | Bulk add / remove Review Tag |
| `E` | Bulk export marked Highlights (Org or Markdown) |
| `R` / `W` | Launch scoped Single-Card Review / Daily Digest on marked |
| `/` | Filter by text |
| `C` | Filter by colour |
| `s` | Filter by Source |
| `T` | Filter by tag |
| `M` | Toggle muted rows |
| `DEL` | Clear filters |
| `g` | Sync and reload |
| `q` | Quit (closes preview pane) |

### Sources & Source Reading View — `M-x orgwise-sources`

`M-x orgwise-sources` lists every logical Source (grouped by **Source Key**)
with Highlight counts, due counts, and active Frequency Tuning:

| Key | Action |
| --- | --- |
| `RET` | Open Source Reading View (`orgwise-source-view`) |
| `f` | Tune resurfacing frequency for this Source |
| `r` / `D` | Launch scoped Single-Card Review / Daily Digest for this Source |
| `e` | Export Source summary (Org or Markdown) |
| `g` | Sync and reload |
| `q` | Quit |

Inside **Source Reading View**, Highlights appear in reading order with
their notes and Colour Role badges. Keys: `RET`/`o` open, `n` edit note,
`c` recolour, `a`/`.` `orgwise-act`, `f` tune Source, `r`/`D` scoped
review/digest, `e` export summary, `]`/`[`/`TAB`/`<backtab>`/`M-n`/`M-p`
navigate between Highlights, `g` sync and refresh, `q` quit.

### Missing triage — `M-x orgwise-missing`

When a Highlight's text is heavily rewritten or removed from its Org file,
Orgwise marks it **Missing** while preserving its Schedule and review
history. `M-x orgwise-missing` lets you triage Missing Highlights:

| Key | Action |
| --- | --- |
| `r` | **Re-link** — attach the preserved Schedule & history to an active Highlight |
| `p`, `d` | **Prune** — retire the Missing Highlight from views and stats (Org file untouched) |
| `o`, `RET` | Open the last known Org location |
| `g` | Sync and refresh |
| `q` | Quit |

### Search & Stats

- `M-x orgwise-search` jumps to any Highlight with completion (using
  Consult with live preview when `consult--read` is available, else
  `completing-read`).
- `M-x orgwise-stats` displays totals, counts by colour, tag, Source, and
  month, the review streak, and due/overdue counts.

## Multi-machine sync

Orgwise stores all state under `orgwise-directory` (default
`org-directory/.orgwise` when that parent exists, otherwise
`user-emacs-directory/orgwise/`):

```text
.orgwise/
  events/
    laptop.eld        # synced append-only Journal Events from host "laptop"
    desktop.eld       # synced append-only Journal Events from host "desktop"
  cache-laptop.eld    # local rebuildable cache (safe to exclude from sync)
```

- **Zero sync conflicts**: Each host appends only to its own
  `events/<host>.eld` file using path-free Highlight IDs and Source Keys.
  Concurrent events across hosts merge deterministically on replay.
- **Live remote sync**: Newly arrived `events/*.eld` files from other
  machines are detected and replayed automatically before views open and
  before local writes—no Emacs restart needed.
- **Zero-loss cache rebuild**: Deleting `cache-<host>.eld` loses no review
  history. Identity rematches (edited Highlight text or Source Key changes)
  are recorded as path-free `alias` Journal Events so cache rebuilds and
  second machines reconstruct exact Highlight identity.
- **Automatic v1 migration**: Existing 0.1.0 `store.eld` files are migrated
  automatically into `events/` on first load.

See [DESIGN.md](DESIGN.md) and [docs/adr/](docs/adr/) for the full
persistence architecture.

## Import

Importers write `hl:` links under `orgwise-import-directory` (default
`org-directory/orgwise-imports`, one Org file per book, `#+filetags:
:reader:` plus `:kindle:` or `:koreader:`). Put that directory inside a
scanned directory, which the default is. Re-import does not duplicate a
Highlight and fills a note only when the existing one is empty (sanitizing
brackets and blank lines so inline footnotes stay well formed).

`orgwise-import-style` chooses the layout of a new file:

- `flow` (default): Highlights one after another, for `org-reader`.
- `heading`: one subheading per Highlight, with `PAGE`, `LOCATION`,
  `CHAPTER`, and `ADDED` when the source has them.

An existing file that already has a second-level heading stays in
heading style.

### Kindle — `M-x orgwise-import-kindle`

Point it at `My Clippings.txt`. Entries are split on lines of ten or
more `=`. The trailing `(Author)` on the title line is the author.
Metadata is recognised in English, Spanish, German, French, Portuguese,
and Italian. A byte-order mark and CR LF are accepted.

- Bookmarks are skipped.
- A note at the same title and start location as a Highlight becomes
  `[fn:: …]`. If both sides name a page and the pages differ, the note
  is not attached.
- Any other note becomes its own Highlight, in `orgwise-kindle-note-color`
  (default blue). Highlights use `orgwise-kindle-color` (default yellow).
- The same Highlight text twice in one book is stored once.
- `]]` and a trailing `]` in the clipped text are adjusted so the Org
  link stays valid. Page and location are kept in heading style only.

### KOReader — `M-x orgwise-import-koreader`

Pass a file or a directory.

- **`metadata*.lua` sidecars.** A small reader for the subset KOReader
  writes (`return {…}`, comments, long strings, escapes). It collects
  `annotations` and the older `highlight` / `highlights` tables, and
  `doc_props.title` / `authors`. Entries with no text are skipped.
  `color` is mapped through the same aliases as other Highlights
  (`gray` becomes aqua, `red` stays red).
- **JSON.** An array of objects, or an object with `highlights`,
  `annotations`, `entries`, or `items`. Text is `text`, `quote`, or
  `content`. A note is `note`, `annotation`, or `comment`.
- **Markdown.** The first heading is the title, later headings are
  chapters, consecutive `>` lines are one Highlight, and a following
  `Note:` line is the note.

A directory import selects `metadata*.lua` and files whose names
contain `highlight`, `annotation`, `clipping`, `export`, or `koreader`.
Pass a single file when the name does not match.

## Configuration

`M-x customize-group RET orgwise`.

### Indexing & sync

| Option | Default | Description |
| --- | --- | --- |
| `orgwise-directory` | `nil` | Store location; `nil` picks `.orgwise` under `org-directory` or `user-emacs-directory/orgwise/` |
| `orgwise-directories` | `nil` | Directories scanned recursively; `nil` means `org-directory` when it exists |
| `orgwise-files` | `nil` | Extra Org files to index |
| `orgwise-exclude-regexps` | `.git`, `.orgwise`, `.attach` | Regexps matched against absolute paths |
| `orgwise-inject-ids` | `nil` | Write `:ORGWISE_HIDS:` into heading property drawers |
| `orgwise-rematch-threshold` | `0.82` | Minimum similarity ratio for fuzzy re-match |
| `orgwise-context-chars` | `280` | Max surrounding context characters stored per Highlight |
| `orgwise-skip-archived` | `t` | Skip Highlights inside archived subtrees |
| `orgwise-sync-before-open` | `t` | Run fast freshness & remote-journal sync before opening views |
| `orgwise-auto-index` | `t` | Enable `orgwise-auto-index-mode` on load (set `nil` before load to opt out) |
| `orgwise-save-notes` | `t` | Auto-save visiting Org buffers after `orgwise-set-note` / recolour edits |

### Resurfacing, Colour Roles & Frequency Tuning

| Option | Default | Description |
| --- | --- | --- |
| `orgwise-color-aliases` | `pink`, `idea`, … | Labels and legacy names mapped to canonical colours |
| `orgwise-color-roles` | Passage, Action, Idea, … | Semantic Colour Roles and default multipliers per colour |
| `orgwise-tuning-multipliers` | `more` 0.5, `normal` 1.0, `less` 2.0, `never` nil | Interval multipliers for Frequency Tuning levels |
| `orgwise-tuning-clamp` | `(0.25 . 4.0)` | Min/max clamp for combined Frequency Tuning multipliers |
| `orgwise-max-interval` | `365` | Maximum resurfacing interval in days (`nil` for uncapped) |
| `orgwise-review-style` | `card` | Default view opened by `orgwise-review` (`card` or `digest`) |
| `orgwise-review-limit` | `20` | Max Highlights per Single-Card Review session |
| `orgwise-review-new-limit` | `20` | Max never-reviewed Highlights per review session |
| `orgwise-digest-limit` | `7` | Max Highlights per Daily Digest session |
| `orgwise-sm2-hard-factor` | `1.2` | Interval multiplier for later `hard` (Sooner) feedback |
| `orgwise-sm2-easy-bonus` | `1.3` | Extra interval multiplier for `easy` (Less) feedback |
| `orgwise-agenda-block-limit` | `8` | Max lines inserted by `orgwise-agenda-insert-block` |

### Synthesis Actions, Promotion & Browse

| Option | Default | Description |
| --- | --- | --- |
| `orgwise-actions` | 7 built-in actions | Registry of `(KEY DESC FN [GROUP])` shown in `orgwise-act` |
| `orgwise-promote-backend` | `auto` | Promotion backend (`auto`, `org-roam`, `denote`, or `plain`) |
| `orgwise-promote-directory` | `nil` | Directory for plain-Org promoted notes (`org-directory/notes` fallback) |
| `orgwise-promote-ensure-source-id` | `t` | Ensure source heading has an `:ID:` before promoting |
| `orgwise-promote-format-function` | `nil` | Custom `(HL BACKLINK)` formatter for promoted note bodies |
| `orgwise-todo-file` | `nil` | Fallback Org file for `orgwise-capture-todo` (`org-directory/todo.org`) |
| `orgwise-capture-template` | `nil` | Optional `org-capture` template key for `orgwise-capture-todo` |
| `orgwise-browse-preview` | `t` | Open live preview pane alongside `orgwise-browse` |

### Import

| Option | Default | Description |
| --- | --- | --- |
| `orgwise-import-directory` | `nil` | Directory for imported Org files (`org-directory/orgwise-imports`) |
| `orgwise-import-style` | `flow` | Layout for new imported files (`flow` or `heading`) |
| `orgwise-kindle-color` | `"yellow"` | Canonical colour for Kindle Highlights |
| `orgwise-kindle-note-color` | `"blue"` | Canonical colour for standalone Kindle notes |

Mirror your clipper labels into `orgwise-color-aliases` when Org Web
Clipper is not loaded. When it is loaded, `org-clipper-color-labels`
(`(("green" . "idea"))`) is consulted automatically.

## API

Query functions load the store without rescanning. Call `orgwise-index`
or `orgwise-sync-freshness` when files have changed outside Emacs.

```elisp
(orgwise-highlights)                 ; list of plists
(orgwise-highlights :color "green" :tag "reader" :source "Emacs" :text "extensible")
(orgwise-random)                     ; one active plist, or nil
(orgwise-due)                        ; due on or before today
(orgwise-due "2026-12-06")
(orgwise-hotd)                       ; Highlight of the Day plist
(orgwise-hotd-string)
(orgwise-grade id 'good)             ; good (Keep), hard (Sooner), easy (Less), again
(orgwise-tune 'source source-key 'more)
(orgwise-sources-list)               ; list of Source plists
(orgwise-export-json "~/orgwise.json")
```

A Highlight plist includes `:id`, `:text`, `:color`, `:color-role`,
`:note`, `:source-title`, `:source-url`, `:source-key`, `:author`,
`:site`, `:file`, `:heading`, `:position`, `:line`, `:context`,
`:file-tags`, `:heading-tags`, `:review-tags`, `:tags`, `:first-seen`,
`:content-hash`, `:missing`, `:due`, `:interval`, `:repetitions`, `:ease`,
`:lapses`, `:last-review`, `:muted`, `:hotd-count`, `:tuning`, and
`:promoted-to`. `:tags` is the union of file tags, inherited heading tags,
and Review Tags.

`orgwise-export-json` writes a JSON object with `version`, `generated`,
and `highlights`. A prefix argument includes muted Highlights. Missing and
pruned Highlights are left out.

`orgwise-format-highlight` and `orgwise-parse-string` expose the link
formatter and parser for external tools sharing the same contract.

## Development

```sh
make compile          # byte-compile, warnings are errors
make test             # ERT test suite
make checkdoc         # docstring style checks
make lint             # package-lint; downloads it on first run
make clean            # remove .elc files
```

Fixtures live in `examples/sample.org` and `test/fixtures/`. Architecture
details, domain vocabulary, and decision records live in
[DESIGN.md](DESIGN.md), [GLOSSARY.md](GLOSSARY.md), and
[docs/adr/](docs/adr/).

## Roadmap

Planned for 0.3+:

- An FSRS scheduler alongside the current scheduler.
- Cloze / active-recall cards for opt-in retention drills.
- Related-Highlights discovery sidebar.
- Readwise import/export and mobile client sync.

## License

MIT © 2026 Octavio Sardi
