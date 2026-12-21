# Revision branch and writer safety

## Participants

Andrei Makarov (@amkisko)

## Decisions

Protect workflow history across peer edits, restricted snapshots and interrupted writes. RFC-0008 describes the draft conflict policy. No schema changes or historical rewrites.

## Effects

After a conflict, keep the pending edit and fetch a new source instance before continuing. Use model field restrictions consistently across revision writes and restores. Run navigation outside revision capture. Explicit batches accept one destination. Executing a batch with separate statements now inserts every row on SQLite. An update or destroy that a later callback aborts rolls its history writes back within an outer transaction.

## Next

Review existing snapshots against the intended field policy. Check that destination columns omitted by that policy are nullable or have suitable defaults. Review code that rescues conflicts or navigates while collecting revisions.

## Source

- rfcs/0008-revision-branch-edits.md
- docs/issues/20261219100221_revision-branch-and-writer-pressure.md
- spec/integration/revision_boundaries_spec.rb
- spec/integration/revision_writers_spec.rb
