# Design notes for Orgwise 0.1.0

Orgwise is a highlights service inside Emacs. It does not store
articles, links, or general captures. Those stay with `org-capture`
and [Org Web Clipper](https://github.com/OctavioSardi/org-web-clipper).
[org-reader](https://github.com/OctavioSardi/org-reader.el) is the
reading view for the same files.

## Highlight contract

An inline highlight is an Org link, optionally followed immediately by
an inline footnote:

```org
[[hl:green][extensible, customizable]][fn:: the core idea]
```

The link path is a colour: `yellow`, `orange`, `green`, `aqua`,
`blue`, `purple`, or the legacy colour `red`. Aliases in
`orgwise-color-aliases` (and `org-clipper-color-labels` when Org Web
Clipper is loaded) are accepted and stored as the canonical colour.
A highlight description may contain newlines but not a blank line,
matching org-reader. Horizontal whitespace is allowed before `[fn::]`.
The canonical form, which org-reader paints, has none.

Source metadata is read from the enclosing entry and the file header,
in this order for the URL:

1. Inherited heading property `URL` (Org Web Clipper's `:properties`
   drawer writes `:URL:`).
2. Inherited `ROAM_REFS`, when it looks like a URL or a `scheme:` key.
   Standalone clips put this drawer before `#+title`.
3. `#+source:` (standalone clips write the page URL here).
4. Inherited property `SOURCE`, same shape.
5. The first `https?://` link on the heading line.

A value counts as a URL when it matches `scheme:` (`https://…`,
`kindle:…`, `koreader:…`). A bare word does not.

The source title is the heading that locally defines `URL` or
`ROAM_REFS`, otherwise `#+title`, otherwise the current heading.
`AUTHOR` and `SITE` are stored when present. `#+filetags` and the
heading's own tags are stored separately. File tags often include
`reader`. Archived subtrees are skipped when `orgwise-skip-archived`
is non-nil. Source blocks are always skipped.

## Identity

The id is the first 16 hex characters of the SHA-256 of the normalised
text, a newline, and a source key. The source key is the URL, else the
title, else the file truename. A second identical highlight in the
same file gets `#N` appended to the source key, N starting at 1.

Normalised text is downcased, with Org emphasis characters
`*_/=~+` removed and whitespace collapsed.

The id is stored in the Orgwise store, not in the Org file. Review
history is keyed by it.

On a later index of a changed file, highlights are paired in this
order:

1. `ORGWISE_HIDS` on the heading, when it lists one unique id per
   highlight in that heading, in buffer order.
2. Exact content hash, including a hash that now lives in another file
   (the record moves).
3. Exact normalised text, in order, among this file's previous records.
4. Fuzzy match (`orgwise-similar-enough-p`) against this file's
   remaining records. A one-character edit matches when both strings
   have at least 8 characters; otherwise the Levenshtein ratio must
   reach `orgwise-rematch-threshold` (default 0.82).

The original id is kept, so a typo fix does not reset SM-2. Unmatched
old records that still point at this file are marked missing. Their
review cards stay. They come back if a later index pairs them again.

Two copies of the same text and the same URL in two files share one
record; the file indexed later wins the position. Identical text with
no URL and the same title also shares one record. Different files with
no URL and no title stay distinct because the file path is the source
key.

Indexing does not run `org-mode-hook`. A user's hook may assume a real
visit.

Files whose decoded text hash has not changed are not parsed again.
Turning on `orgwise-inject-ids` forces a reparse until the ids have
been written. Dotfiles, backups, lock files, and
`orgwise-exclude-regexps` are skipped. `.git` and `.orgwise` are
excluded by default.

## Optional ids in the Org file

`orgwise-inject-ids` is nil by default, so indexing does not modify
Org files. When non-nil, each heading that contains highlights gets

```org
:ORGWISE_HIDS: id1 id2
```

one id per highlight, in buffer order. The preamble uses the file
property drawer. The property is positional: reordering highlights
inside the heading reassigns the ids. The default (hash plus fuzzy
match) is the better choice when highlights move. Once a property is
present it is honoured even if the option is later turned off.

`orgwise-set-note` is the other writer. It inserts or replaces the
`[fn:: …]` after the link. Brackets in the note are removed so the
footnote stays well formed.

## Store

One file, `store.eld`, under `orgwise-directory`. The default
directory is `org-directory/.orgwise` when that parent exists, and
`user-emacs-directory/orgwise/` otherwise. The file is a readable plist,
version 1:

- `:files` — path, content hash, whether ids were injected
- `:highlights` — the index
- `:reviews` — SM-2 cards
- `:reviewed-days` — alist of `(YYYY-MM-DD . count)`
- `:hotd` — the sticky highlight of the day

A write goes to `store.eld.tmp` and is renamed into place. An unreadable
file is renamed to `store.eld.bad` and Orgwise starts empty. Review
state is never written into the Org files except for the optional id
property and note edits.

`:ease` in the store and in `orgwise-sm2-apply` is the SM-2 easiness
factor as a float (a new card is 2.5). The arithmetic uses integer
hundredths so the documented sequences do not drift.

## Scheduler

Four grades map onto SM-2 qualities: again 1, hard 3, good 4, easy 5.
The ease update is Wozniak's formula, floored at 1.3:

```
EF' = EF + (0.1 - (5-q) * (0.08 + (5-q) * 0.02))
```

Intervals, in days:

| Grade | First success | Second success | Later |
| --- | --- | --- | --- |
| again | reset, 1 day, lapse + 1 | same | same |
| hard | 1 | 3 | previous × `orgwise-sm2-hard-factor` (1.2) |
| good | 1 | 6 | previous × new EF |
| easy | 1, then × easy bonus | 6, then × easy bonus | good's interval × `orgwise-sm2-easy-bonus` (1.3) |

The new ease is the one multiplied for a `good` interval. `again`
always counts a lapse. Due dates are calendar days added at noon so a
daylight-saving shift cannot change the date.

A new highlight is due today, with repetitions 0. `orgwise-due` returns
every non-muted, non-missing card due on or before a date. A review
session is a subset: due reviews first (oldest due date first), then
new cards, capped by `orgwise-review-limit` and
`orgwise-review-new-limit`. Skip leaves the card ungraded and does not
show it again in that session. Discard sets `:muted` in the store and
does not touch the Org file.

The review keymap is the mode map, so vanilla Emacs and Evil's emacs
state both see it. When Evil is loaded the buffer starts in normal
state and the same keys are bound there, which replaces Evil's `g`
prefix with Good.

## Highlight of the day

`orgwise-pick-hotd` minimises `hash * (1 + impressions)`. `hash` is the
first eight hex digits of SHA-256 of the date, a newline, and the id,
read as an integer. Ties break toward the id that sorts first. The
result is deterministic. Less-seen highlights tend to win.

`orgwise-hotd` remembers the winner for that date. Calling it again the
same day returns the same highlight and does not increment
`:hotd-count`. The count increases once, when the day is first chosen.
A muted or missing winner is replaced.

## Importers

Importers write one Org file per book under `orgwise-import-directory`
(default `org-directory/orgwise-imports`, which a recursive scan of
`org-directory` already covers). The header is `#+title`, `#+filetags`
(`:reader:kindle:` or `:reader:koreader:`), `#+author`, `#+source`
(`kindle:Title` or `koreader:Title`), and a level-1 heading with
`AUTHOR` and `SOURCE` properties.

`orgwise-import-style` is `flow` or `heading`. Flow is a sequence of
`hl:` links. Heading is one subheading per highlight and keeps `PAGE`,
`LOCATION`, `CHAPTER`, and `ADDED` when the source has them. An existing
file that already contains a second-level heading stays in heading
style. Re-import matches on normalised text, does not duplicate, and
fills a note only when the existing note is empty. User edits to the
wording are left alone.

Kindle `My Clippings.txt` entries are separated by lines of ten or more
`=`. The title line's trailing `(Author)` is the author. Metadata is
recognised in English, Spanish, German, French, Portuguese, and
Italian. Bookmarks are skipped. A note with the same title and start
location as a highlight becomes that highlight's note, unless both
sides name a page and the pages differ. Any other note becomes its own
highlight in `orgwise-kindle-note-color`. A BOM and CR LF are accepted.
Duplicate highlight text in one book is dropped. Link descriptions
cannot contain `]]` or a trailing `]`; importers adjust those.

KOReader input is a small Lua reader, not a Lua interpreter. It accepts
`return { … }`, comments, long strings, escapes, and both array and
map tables. Sidecars contribute `annotations` and the older `highlight`
/ `highlights` tables, plus `doc_props.title` and `authors`. Entries
with no text are skipped. JSON may be an array of objects or an object
with `highlights`, `annotations`, `entries`, or `items`. Markdown uses
the first heading as the title, later headings as chapters, consecutive
`>` lines as one highlight, and a following `Note:` line as the note.
A directory import picks `metadata*.lua` and files whose names contain
`highlight`, `annotation`, `clipping`, `export`, or `koreader`.

## API

`orgwise-highlights` returns plists and does not rescan. Call
`orgwise-index` first. `:ease` is the float EF. `:tags` is the union of
file tags, heading tags, and review tags. `orgwise-export-json` writes
the same records as JSON. There is no network server in 0.1.0.

## Not in 0.1.0

Sync with an Orgwise mobile app, Readwise import and export, an FSRS
scheduler, and org-roam links. See the roadmap in the README.
