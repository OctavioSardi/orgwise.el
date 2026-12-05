# Unified resurfacing schedule with cadence feedback and interval tuning

Every active Highlight owns one Schedule shared by Single-Card Review and Daily Digest, rather than splitting spaced repetition and Readwise-style resurfacing into two separate tracks. Because Orgwise resurfaces ideas rather than drilling flashcards, both review surfaces expose Resurfacing Feedback (`Keep`, `Sooner`, `Less`, `Mute`, plus `Skip`) instead of Anki difficulty grades (`Again`, `Hard`, `Good`, `Easy`), mapped onto the existing scheduler transitions (`good`, `hard`, `easy`) for backward compatibility. Per-Source, per-tag, and per-Colour Role Frequency Tuning scales the computed next interval (with `never` excluding matching highlights and combined multipliers clamped), capped by a customizable maximum interval (default 365 days) so valued highlights continue to resurface periodically.

## Considered Options

- **Two separate systems** (impression-based resurfacing for Digest, opt-in SM-2 for flashcards): mirrors Readwise + Anki literally, but forces users to sort highlights into two buckets and risks double-reviewing the same passage.
- **Keep Anki's four difficulty grades in the UI**: preserves v0.1.0 terminology, but frames highlight resurfacing as memory recall testing and introduces unnecessary friction (`Again` / lapses / EF jargon).
- **Queue-priority weighting only**: reorders which due highlights appear first when `due > limit`, but has no effect on resurfacing cadence once a user clears their queue.

## Consequences

- Both Daily Digest and Single-Card Review present identical Resurfacing Feedback actions with tuning-adjusted next-due previews; `again` remains available only in the programmatic `orgwise-grade` API for v0.1.0 compatibility.
- Both Colour Role labels and Frequency Tuning multipliers are user-customizable; default multipliers stay neutral (`1.0`), and `never` on any matching scope overrides numeric multipliers.
- Setting `orgwise-max-interval` (default `365` days, `nil` for uncapped) prevents frequently kept highlights from drifting out for decades.
