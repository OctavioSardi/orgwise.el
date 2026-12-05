# Org files own highlight content; the Orgwise store owns curation and scheduling

Orgwise indexes inline highlights from Org files shared with `org-reader` and `org-web-clipper`, where users expect plain-text portability and zero surprise diffs. We split ownership strictly: Highlight content (text, colour, and inline note) is owned by the Org file—so editing a note or recolouring a highlight writes back to the Org source—while all curation and scheduling state (review history, Mute status, frequency tuning, and Orgwise tags) lives exclusively in the Orgwise store and never mutates Org files.

## Considered Options

- **Everything in Org files** (properties/tags/drawers per highlight): keeps state portable inside Org, but pollutes reading prose with noisy diffs on every review keypress and breaks clean Syncthing/Git workflows.
- **Everything in the Orgwise store** (shadow notes and colour overrides): keeps Org files completely read-only, but causes highlights painted by `org-reader` to drift out of sync with edits made during review.

## Consequences

- Org file and heading tags are read-only signals inside Orgwise; only Review Tags can be added or removed from Orgwise UIs.
- Recolouring or editing a note on a Missing highlight is disallowed until the highlight is re-linked to a real Org location.
- Promotion is the only Synthesis Action that may write an `:ID:` property onto a source heading (to keep `id:` backlinks resilient across renames), and users can opt out to keep source headings untouched.
