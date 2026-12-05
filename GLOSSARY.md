# Orgwise

Orgwise is a highlights resurfacing, curation, and synthesis system inside Emacs. It sits downstream of reading and clipping tools, turning inline Org highlights into a browsable library and a scheduled review loop without taking over article or reading-list management.

## Language

**Highlight**:
A marked passage in an Org file, consisting of quoted text, a canonical colour, and an optional inline note.
_Avoid_: Clip, snippet, card

**Source**:
A logical work—such as an article, book, or standalone document—from which one or more Highlights originate, identified independently of how Org files are organized.
_Avoid_: File, document, clip

**Source Key**:
The portable, path-free identifier for a Source—derived from its URL or scheme key, falling back to an Org ID or vault-relative path—so identity and tuning stay consistent across machines.
_Avoid_: File path, URI

**Schedule**:
The unified resurfacing cadence owned by a single Highlight, shared across every review surface rather than split into separate review tracks.
_Avoid_: Deck, track, flashcard

**Resurfacing Feedback**:
The user's cadence signal on a reviewed Highlight—Keep (normal cadence), Sooner (tighten cadence), Less (relax cadence), or Mute (exclude from review)—focused on surfacing ideas rather than testing memory recall.
_Avoid_: Difficulty grade, recall score

**Daily Digest**:
A scrollable review view that presents a day's due Highlights together for Resurfacing Feedback over the shared Schedule.
_Avoid_: Feed, newsletter

**Highlight of the Day**:
A single active Highlight chosen deterministically once per calendar day for ambient display outside a review session.
_Avoid_: Random highlight

**Mute**:
A reversible curation state that excludes a Highlight from review and resurfacing without altering its Org file.
_Avoid_: Discard, delete, archive

**Missing**:
The state of a Highlight whose underlying text can no longer be matched in its Org file while its review history is preserved.
_Avoid_: Orphaned, broken, deleted

**Colour Role**:
A user-configurable semantic meaning—such as Passage, Idea, Reference, or Question—associated with a canonical highlight colour.
_Avoid_: Category, highlight type

**Frequency Tuning**:
A user-adjustable interval multiplier (`more`, `normal`, `less`, or `never`) scoped to a Source, tag, or Colour Role that controls how often matching Highlights resurface.
_Avoid_: Priority, weight, boost

**Review Tag**:
A tag managed exclusively inside Orgwise curation state, distinct from read-only file and heading tags parsed from Org files.
_Avoid_: Org tag, metadata tag

**Source Reading View**:
A library view presenting all Highlights from a single Source in reading order together with their notes, tuning controls, and summary export.
_Avoid_: Book view, file view

**Synthesis Action**:
An extensible operation invoked on a Highlight in focus, such as promoting it to a permanent note, capturing a task, or copying a formatted citation.
_Avoid_: Command hook, exporter

**Promotion**:
A Synthesis Action that turns a Highlight into a permanent note (either creating a new note or appending to an existing one) with a backlink to its Source, recorded in curation state so the Highlight tracks its linked note(s).
_Avoid_: Export, note dump

**Re-link**:
The triage action that attaches a Missing Highlight's preserved Schedule and review history to an active Highlight after major text edits or file moves.
_Avoid_: Merge, repair

**Prune**:
The triage action that retires a Missing Highlight from active views and statistics without modifying any Org file.
_Avoid_: Delete, purge

**Journal Event**:
An immutable, path-free record of a single scheduling or curation mutation—including compensating undo entries—replayed across hosts to reconstruct review state.
_Avoid_: Snapshot, diff
