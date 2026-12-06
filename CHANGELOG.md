# Changelog

## 0.2.1 - 2026-12-06

Reliability, multi-machine sync integrity, Doom/Evil ergonomics, and polish across all surfaces.

### Multi-machine sync & persistence
- Persist path-free `alias` Journal Events whenever an edited Highlight or Source Key change rematches an existing Highlight, so cache rebuilds and second machines preserve the full Schedule and review history in both Org-first and journal-first sync orders
- Detect and replay newly arrived remote Journal Events live during an Emacs session (before views and before local writes) without poisoning the local cache fingerprint across restarts
- Forward post-Re-link Journal Events transitively through relink chains onto the target Highlight, including `hotd-pick`
- Preserve unreviewed Highlights' `:first-seen` due dates across journal replay instead of shifting them forward
- Enable `orgwise-auto-index-mode` by default on load via `orgwise-auto-index` (set to `nil` before loading to opt out), and fix the save-hook race when editing notes or recolouring Highlights in open Org buffers

### Lazy-loading & Doom/Evil ergonomics
- Extract shared customization group, version metadata, user options, faces, and Evil helpers into `orgwise-core.el` so every autoloaded command works cleanly without requiring `orgwise` first
- Exclude all read-only Orgwise modes from `evil-snipe` (`evil-snipe-disabled-modes` and buffer-local suppression) so `s`, `t`, `T`, and `f` are never shadowed
- Open the popup note editor (`orgwise-note-edit-mode`) in Evil insert state at end of text with `ZZ`/`ZQ` bindings in normal state

### Authoring, resurfacing & library polish
- Inherit parent heading tags (respecting `org-use-tag-inheritance` and `org-tags-exclude-from-inheritance`) in both indexed and live at-point Highlights without duplicating file tags
- Allow hyphens in Review Tags across add, remove, and edit commands
- Reject overlapping `orgwise-highlight-region` calls without mutating buffer text, and ignore `[[hl:...]]` links inside skippable blocks (`src`, `example`, `export`, `comment`)
- Enforce `orgwise-digest-limit` when switching from Single-Card Review to Daily Digest with `v` unless an explicit `:limit` or `:ids` scope is active
- Fix Daily Digest backward navigation (`[` / `M-p`) across card boundaries, strip raw `[[hl:...]]` / `[fn:: ...]` markup from expanded live context while preserving paragraphs, and exclude Pruned or `never`-tuned Highlights from Highlight of the Day
- Dispatch Synthesis Actions interactively from `orgwise-act` (restoring prompts, confirmation messages, and originating-view refreshes), prevent duplicate `orgwise-promote-append` entries, prevent silent plain-Org file overwrites in `orgwise-promote`, and edit open visiting buffers cleanly for `todo.org` and permanent notes
- Clean up the Missing triage view (drop SM-2 ease jargon, format headings with `" / "`, display Colour Role badges, sync on open/revert), fix Browse double redraw and revert sync, fix Source Reading View key-hint typo and initial point placement, prefix every line of multi-line Highlights with `> ` in Markdown exports, jump to the nearest matching occurrence on duplicate Highlight text, and sanitize brackets and blank lines when filling notes on Kindle/KOReader re-import

## 0.2.0 - 2026-12-05

Idea-first resurfacing, multi-machine event sync, synthesis hub, and library views.

- **Unified resurfacing & Daily Digest**: Shared Schedule across Single-Card Review (`orgwise-review`) and scrollable Daily Digest (`orgwise-digest`, toggled with `v` or `orgwise-review-style`), Resurfacing Feedback (`Keep`, `Sooner`, `Less`, `Mute`, `Skip`, plus `K` keep-remaining and compensating `u` undo), Colour Roles (`orgwise-color-roles`), Frequency Tuning (`orgwise-tune` by Source, tag, or Colour Role), and customizable `orgwise-max-interval`
- **Multi-machine persistence**: Split monolithic `store.eld` into synced, path-free append-only per-host Journal Events (`events/<host>.eld`) plus a local rebuildable cache (`cache-<host>.eld`) with automatic v1 migration, fast freshness sweep (`orgwise-sync-before-open`), and `orgwise-auto-index-mode`
- **Authoring**: Inline Org authoring commands (`orgwise-highlight-region`, `orgwise-recolor-highlight`, `orgwise-unhighlight`, `orgwise-annotate-highlight`, `orgwise-edit-note`) with a popup note editor and `hl:` Org link registration
- **Synthesis Actions & Promotion**: Extensible Transient hub (`orgwise-act`) with Promotion to `org-roam`, `denote`, or plain Org notes (`orgwise-promote`, `orgwise-promote-append`), task capture (`orgwise-capture-todo`), citation copy (`orgwise-copy-citation`), and inline edit/navigation actions
- **Library & triage**: Sources directory (`orgwise-sources`), Source Reading View (`orgwise-source-view`) with Org/Markdown summary export, Browse live preview pane and bulk mark/tag/mute/export/review actions, and Missing triage view (`orgwise-missing`) with Re-link and Prune

## 0.1.0 - 2026-11-28

First release. Orgwise indexes `[[hl:COLOR][text]]` highlights, reviews
them with SM-2, and imports Kindle and KOReader clippings into the same
format.

- Index of configurable Org directories, with stable ids and fuzzy re-match
- Review buffer, daily limits, and an optional agenda summary
- Highlight of the day, stats, browse, and completion search
- Kindle `My Clippings.txt` and KOReader sidecar / JSON / Markdown import
- `orgwise-highlights`, `orgwise-random`, `orgwise-due`, `orgwise-hotd`,
  and `orgwise-export-json`
