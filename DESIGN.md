# Design notes for Orgwise 0.2.1

Orgwise is a Highlights resurfacing, curation, and synthesis system inside
Emacs. It does not manage articles, links, or general captures; those stay
with `org-capture` and
[Org Web Clipper](https://github.com/OctavioSardi/org-web-clipper).
[org-reader](https://github.com/OctavioSardi/org-reader.el) is the reading
view for the same Org files.

Canonical domain terminology is defined in [GLOSSARY.md](GLOSSARY.md).
Key architectural decisions are recorded in:

- [ADR-0001: Org content vs. store curation split](docs/adr/0001-org-content-store-curation-split.md)
- [ADR-0002: Append-only per-host event journals with local rebuildable cache](docs/adr/0002-append-only-per-host-event-journal.md)
- [ADR-0003: Unified resurfacing schedule with cadence feedback and interval tuning](docs/adr/0003-unified-schedule-with-interval-tuning.md)

## Module layout

Orgwise is split into focused modules with a strict dependency DAG so any
autoloaded command works cleanly under lazy-loading setups (Doom
`use-package! :commands`, Vanilla `use-package`) without requiring the
umbrella `orgwise` feature first:

| Module | Responsibility |
| --- | --- |
| `orgwise-core.el` | Base layer (zero Orgwise requires): `defgroup`, `orgwise-version`, all `defcustom` options, all `defface` definitions, and optional Evil / `evil-snipe` helpers |
| `orgwise-parse.el` | `[[hl:COLOR][text]][fn:: note]` parser, formatter, colour alias/role helpers, inherited heading tags, skippable-block detection, fuzzy similarity |
| `orgwise-index.el` | Indexing, Source Keys, reconciliation, per-host event journal & cache persistence, live remote-journal sync, auto-indexing, Frequency Tuning, query/search/jump API |
| `orgwise-author.el` | `hl:` Org link registration, safe inline authoring (`highlight-region`, `recolor`, `unhighlight`), and popup note editor (`orgwise-note-edit-mode`) |
| `orgwise-review.el` | Unified resurfacing scheduler, Review Tags, Single-Card Review UI, Org Agenda integration, Highlight of the Day, Doom dashboard widget |
| `orgwise-digest.el` | Scrollable Daily Digest UI sharing the same Schedule and session toggling (`v`) |
| `orgwise-browse.el` | Tabulated Highlight browser with live preview pane, filters, bulk actions, stats view, and JSON export |
| `orgwise-missing.el` | Missing Highlight triage view (`Re-link` and `Prune`) |
| `orgwise-actions.el` | Extensible `orgwise-act` Transient hub, highlight-at-point resolvers, Promotion (`org-roam` / `denote` / `plain`), TODO capture, and citation copy |
| `orgwise-sources.el` | Sources directory grouped by Source Key, Source Reading View, and Org/Markdown summary export |
| `orgwise-import.el` | Kindle `My Clippings.txt` and KOReader Lua/JSON/Markdown importers |
| `orgwise.el` | Umbrella entry point requiring all submodules |

## Highlight contract & ownership (ADR-0001)

An inline Highlight is an Org link, optionally followed immediately by an
inline footnote:

```org
[[hl:green][extensible, customizable]][fn:: the core idea]
```

- **Ownership split**: Org files own Highlight content (text, canonical
  colour, and inline note). Editing a note or recolouring a Highlight
  writes back to the Org source. Curation and scheduling state (Schedule,
  Mute status, Frequency Tuning, Review Tags, Promotions, Re-link/Prune
  triage) lives exclusively in the Orgwise store and never mutates Org
  files.
- **Colour & roles**: Canonical colours are `yellow`, `orange`, `green`,
  `aqua`, `blue`, `purple`, and legacy `red`. Aliases in
  `orgwise-color-aliases` (and `org-clipper-color-labels` when loaded) map
  to canonical colours; semantic labels and optional multipliers live in
  `orgwise-color-roles`.
- **Text & notes**: Link descriptions may span newlines but not a blank
  line. Horizontal whitespace before `[fn:: …]` is accepted on parse; the
  canonical form `org-reader` paints has none. Notes cannot contain blank
  lines or unbalanced/nested brackets (`orgwise-validate-note`); importers
  sanitize incoming notes via `orgwise--note-text`.
- **Skippable blocks & safe authoring**: Highlights inside `src`,
  `example`, `export`, and `comment` blocks are skipped by both
  `orgwise-parse-buffer` and `orgwise--hl-link-at-point`.
  `orgwise-highlight-region` checks for any intersection with existing
  `[[hl:…]]` links before mutating the buffer and signals `user-error`
  without modifying text if an overlap is detected.

Source metadata is read from the enclosing entry and file header, in this
order for the URL:

1. Inherited heading property `URL` (Org Web Clipper's `:PROPERTIES:` drawer).
2. Inherited `ROAM_REFS`, when it looks like a URL or a `scheme:` key.
3. `#+source:` (standalone clips).
4. Inherited property `SOURCE` of the same shape.
5. The first `https?://` link on the heading line.

A value counts as a URL when it matches `scheme:` (`https://…`,
`kindle:…`, `koreader:…`). A bare word does not.

The Source title is the heading that locally defines `URL` or `ROAM_REFS`,
otherwise `#+title`, otherwise the current heading. `AUTHOR` and `SITE`
are stored when present.

**Tags**: `#+filetags` (`:file-tags`) and inherited heading tags
(`:heading-tags`, computed via `(let ((org-file-tags nil)) (org-get-tags))`
so `org-use-tag-inheritance` and `org-tags-exclude-from-inheritance` are
honoured without duplicating file tags) are stored separately from
Orgwise-managed **Review Tags** (`:review-tags`). Both indexed Highlights
and live unindexed at-point Highlights share the same tag-inheritance
helper. Org file and heading tags are read-only inside Orgwise; Review
Tags allow `[[:alnum:]_@#%-]+` (including hyphens, rejecting empty
strings, whitespace, and `:`).

Archived subtrees are skipped when `orgwise-skip-archived` is non-nil.

## Source Keys & identity

Every Source has a portable, path-free **Source Key** (`orgwise-source-key`),
derived in order:

1. Canonical URL / `scheme:` key (`source-url`).
2. `org-id:<ID>` when the enclosing entry or file has an Org `:ID:`.
3. `rel:<path>` relative to the matching scanned directory.
4. `file:<basename>` when outside configured scan directories.
5. Source title fallback.

A Highlight's content hash (`orgwise-content-hash`) is the first 16 hex
characters of SHA-256 of the normalised text, a newline, and the Source
Key (with `\n#N` appended for repeated identical passages in the same
file, N starting at 1). Normalised text is downcased with Org emphasis
markers `*_/=~+` stripped and whitespace collapsed.

On re-index of a changed file, Highlights are reconciled in this order:

1. `:ORGWISE_HIDS:` on the heading, when it lists one unique ID per
   Highlight in that heading in buffer order.
2. Exact content hash—consulting both active records and the journal's
   durable `alias` table (`hash → canonical-id`), including across file
   moves (skipping Pruned/Re-linked IDs).
3. Exact normalised text among this file's previous records.
4. Fuzzy match (`orgwise-similar-enough-p`) against this file's remaining
   records (a 1-character edit when both strings have ≥ 8 characters, else
   Levenshtein ratio ≥ `orgwise-rematch-threshold`, default 0.82), best
   similarity first.
5. Otherwise a fresh ID (`orgwise--fresh-id`).

**Durable identity rematches (`alias` events)**: Whenever reconciliation
pairs a Highlight to an existing canonical ID whose current `:content-hash`
differs (due to a fuzzy text edit or a Source Key change such as adding a
URL or `:ID:`), Orgwise appends a deduplicated, path-free `alias` Journal
Event `(:hid CANONICAL :hash NEW-HASH)`. On cache rebuilds, Orgwise loads
the alias map from `events/*.eld` *before* scanning Org files; if a remote
`alias` arrives after a local host already indexed the edited text under
its new hash (journal-first vs. Org-first sync), replay rekeys the record
and merges any local events onto the canonical ID.

Unmatched old records still pointing at a file are marked **Missing**.
Their Schedule and review history stay intact until the user **Re-links**
or **Prunes** them in `orgwise-missing`, or a later index rematches them.

**Navigation**: Jumping to a Highlight (`orgwise-open` /
`orgwise--goto-highlight`) uses nearest-match location around the recorded
`:position` so duplicate Highlight text in the same file lands on the
intended occurrence rather than always jumping to the first match.

**Auto-indexing & freshness**: Indexing never runs `org-mode-hook`. Files
whose decoded text hash has not changed are skipped. Save-time
auto-indexing (`orgwise-auto-index-mode`) is enabled by default on load
when `orgwise-auto-index` is non-nil (users can set it to `nil` before
loading to opt out). In-place Org edits (`orgwise-set-note`,
`orgwise-set-color`) inhibit the auto-index save hook during the write
and explicitly re-index the file afterward so fresh buffer positions and
hashes are never overwritten by a stale pre-edit snapshot.

## Persistence & multi-machine sync (ADR-0002)

Orgwise stores all state under `orgwise-directory` (default
`org-directory/.orgwise` when that parent exists, else
`user-emacs-directory/orgwise/`):

- **`events/<host>.eld`** — synced, append-only per-host event journals
  containing one readable Elisp plist per line. Every Journal Event is
  keyed exclusively by Highlight ID or Source Key—never by local file
  path—and carries `(:id "HOST:SEQ" :type TYPE :ts ISO-MS :host HOST :seq N ...)`.
- **`cache-<host>.eld`** — local rebuildable cache (format version 2,
  written atomically via `.tmp` + rename; corrupted caches are renamed to
  `.bad` and rebuilt). Stores parsed file metadata/hashes, local paths,
  projected review/curation state, and the exact journal fingerprint that
  was last replayed.

### Journal Event types

All 13 immutable event types:

- `baseline` — initial migrated state from a v1 `store.eld`
- `grade` — Resurfacing Feedback transition (`good`, `hard`, `easy`, `again`)
- `mute` / `unmute` — reversible Mute state
- `tag-add` / `tag-remove` — Review Tag mutations
- `tune` — Frequency Tuning `(scope target level)`
- `hotd-pick` — sticky Highlight of the Day selection
- `promote` — recorded Promotion target reference
- `relink` — transfer Schedule, tags, Mute, HOTD count, and Promotions from a Missing ID to an active target ID
- `alias` — path-free identity rematch mapping a new content hash to a canonical Highlight ID
- `prune` — retire a Missing Highlight from active views and stats
- `undo` — compensating undo targeting a prior event ID without rewriting synced files

### Deterministic replay, relink chains & live sync

- **Ordering**: Events across all `events/*.eld` files are sorted
  deterministically by `(timestamp, host, seq)`. Undo events are resolved
  first so undone events are skipped during replay.
- **Transitive `relink` chains**: Replay resolves `:hid` transitively
  through `orgwise--relinks` (with a cycle guard) for `grade`, `mute`,
  `unmute`, `tag-add`, `tag-remove`, `promote`, and `hotd-pick`, so
  concurrent events recorded on another host against a previously
  Re-linked ID forward cleanly onto the final target.
- **`:first-seen` preservation**: After replay, unreviewed Highlights
  without `grade` events are seeded with `:due` equal to their
  `:first-seen` date rather than shifting forward to today on every load.
- **Live remote-journal sync & fingerprint integrity**: The cache stores
  the fingerprint of the journal files actually replayed, never a blindly
  recomputed on-disk snapshot at save time. When a local event is
  appended, only the local host's fingerprint entry is updated. Before
  opening or refreshing any view (`orgwise-sync-before-open`) and before
  every `orgwise-journal-append`, Orgwise compares the on-disk
  `events/*.eld` fingerprint against the replayed fingerprint and replays
  live whenever a remote journal changed—preventing both missed remote
  updates and cache-fingerprint poisoning across restarts.
- **v1 migration**: If a legacy `store.eld` (version 1) exists and no
  `events/` files exist yet, Orgwise migrates it automatically into a
  `baseline` event on first load.

## Unified Schedule & Resurfacing Feedback (ADR-0003)

Every active Highlight owns one Schedule shared by **Single-Card Review**
(`orgwise-review`) and **Daily Digest** (`orgwise-digest`).

UI Resurfacing Feedback maps onto the underlying SM-2 transition engine
(integer hundredths internally to prevent float drift; ease floored at
1.3, initial ease 2.5):

| Feedback | Internal grade | First success | Second success | Later |
| --- | --- | --- | --- | --- |
| Keep (`g`, `SPC`) | `good` (q=4) | 1 day | 6 days | `previous × new EF` |
| Sooner (`h`) | `hard` (q=3) | 1 day | 3 days | `previous × orgwise-sm2-hard-factor` (1.2) |
| Less (`e`) | `easy` (q=5) | `1 × bonus` | `6 × bonus` | `good interval × orgwise-sm2-easy-bonus` (1.3) |
| *(API only)* | `again` (q=1) | reset to 1 day, lapse + 1 | same | same |

After computing the base interval:

1. **Frequency Tuning** multiplies the interval by the product of
   matching multipliers across Source, tags, and Colour Role (from
   `orgwise-tuning-multipliers` and `orgwise-color-roles`), clamped to
   `orgwise-tuning-clamp` (default `(0.25 . 4.0)`). Any matching `never`
   excludes the Highlight from review queues and Highlight of the Day.
2. **Maximum interval**: The tuned interval is capped by
   `orgwise-max-interval` (default `365` days; `nil` for uncapped).
3. **Due dates**: Calendar days are added at noon UTC/local boundary so
   daylight-saving shifts cannot alter the calendar date.

Session queues offer due reviews first (oldest due date first), then
never-reviewed Highlights, capped by `orgwise-review-limit` /
`orgwise-review-new-limit` for Single-Card Review and
`orgwise-digest-limit` (default 7) for Daily Digest (including when
switching Review → Digest with `v` unless an explicit `:limit` or `:ids`
scope is active). Scrolling or closing Daily Digest never silently grades
unacted Highlights.

Expanded live context (`x` / `TAB`) reads surrounding paragraphs from the
source Org file and strips `[[hl:…]]` and `[fn:: …]` markup while
preserving paragraph breaks.

## Highlight of the Day

`orgwise-pick-hotd` minimises `hash * (1 + impressions)` over active
candidates (excluding Muted, Missing, Pruned, and `never`-tuned
Highlights). `hash` is the first eight hex digits of SHA-256 of the date,
a newline, and the ID, read as an integer; ties break lexicographically
by ID. `orgwise-hotd` persists the day's winner via a `hotd-pick` Journal
Event so it sticks across hosts for that date, replacing the winner only
if it becomes Muted, Missing, Pruned, or excluded.

## Synthesis Actions, Library & Evil ergonomics

- **Synthesis Actions (`orgwise-act`)**: A Transient menu built
  dynamically from `orgwise-actions`. Suffixes dispatch commands
  interactively (`call-interactively`) so prompts, confirmation messages,
  and originating-view refreshes run normally. Promotion supports
  `org-roam`, `denote`, and `plain` Org notes, refuses silent plain-Org
  overwrites, deduplicates `orgwise-promote-append` against
  `:promoted-to`, and updates open visiting buffers cleanly for both
  promoted notes and `todo.org`.
- **Library views**: `orgwise-browse` (tabulated list with live preview
  pane, filters, bulk mark/mute/tag/export/review), `orgwise-sources` &
  `orgwise-source-view` (grouped by Source Key, reading order, Org and
  multi-line-safe `> ` Markdown exports), and `orgwise-missing` (Re-link
  and Prune with Colour Role badges and `" / "` heading paths).
- **Evil / Doom ergonomics**: Shared helpers in `orgwise-core.el` install
  normal-state bindings (working whether Evil loads before or after
  Orgwise), register all read-only Orgwise modes in
  `evil-snipe-disabled-modes` plus turn off buffer-local snipe modes on
  entry, and open `orgwise-note-edit-mode` in insert state at `point-max`
  with `ZZ`/`ZQ` in normal state.

## Importers

Importers write one Org file per book under `orgwise-import-directory`
(default `org-directory/orgwise-imports`). Headers include `#+title`,
`#+filetags` (`:reader:kindle:` or `:reader:koreader:`), `#+author`,
`#+source` (`kindle:Title` or `koreader:Title`), and a level-1 heading
with `AUTHOR` and `SOURCE` properties.

- `orgwise-import-style` chooses `flow` (default) or `heading` (keeps
  `PAGE`, `LOCATION`, `CHAPTER`, `ADDED`). Existing files with a level-2
  heading stay in heading style.
- Re-import matches on normalised text, avoids duplicates, and fills an
  empty note only after sanitizing brackets and blank lines via
  `orgwise--note-text`.
- **Kindle**: Parses `My Clippings.txt` (BOM/CRLF safe, 6 metadata
  languages, skips bookmarks, attaches same-location notes unless pages
  disagree, adjusts `]]` / trailing `]`).
- **KOReader**: Built-in minimal Lua table reader for `metadata*.lua`
  sidecars, plus JSON and Markdown readers.

## Scope & future work

Out of scope for 0.2.1 (planned for 0.3+): FSRS scheduler alongside SM-2,
cloze / active-recall cards, related-Highlights discovery sidebar, and
Readwise cloud or mobile server sync.
