# Append-only per-host event journals with a local rebuildable cache

Orgwise vaults are commonly synced across machines via Syncthing or Git, where a single monolithic `store.eld` rewritten on every grade produces sync conflicts and breaks when absolute file paths differ across hosts. We split persistence into synced, path-free append-only per-host journals (`events/<host>.eld`) and a local rebuildable cache storing parsed file hashes, local paths, and projected schedules.

## Considered Options

- **Single `store.eld` snapshot (v0.1.0)**: simple, but every review rewrites the whole file, causing frequent Syncthing/Git conflicts and leaking machine-specific absolute paths.
- **SQLite database**: strong local query performance, but binary files conflict catastrophically under Syncthing/Git and still require external sync logic.

## Consequences

- Every durable mutation (`baseline`, `grade`, `mute`, `unmute`, `tag-add`, `tag-remove`, `tune`, `hotd-pick`, `promote`, `relink`, `alias`, `prune`, `undo`) is appended as an immutable event keyed only by Highlight ID or canonical Source key, never by file path.
- Concurrent events across hosts merge deterministically via `(timestamp, host, seq)` replay; undo appends a compensating `undo` event instead of rewriting or truncating synced journal files.
- Deleting or invalidating the local cache loses zero review history—it rebuilds cleanly from Org files plus `events/*.eld`.
