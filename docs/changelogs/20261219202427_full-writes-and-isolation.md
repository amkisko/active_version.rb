# Full-row history and partial reads

## Participants

Andrei Makarov (@amkisko)

## Decisions

Use the columns Active Record writes when partial updates are disabled. Keep branch selection intact when a save only advances the timestamp. Compare the selected revision with the stored preimage before skipping a snapshot on a branch edit.

## Effects

An overwritten peer edit now appears in history even on a clean full save. An unversioned change remains recoverable after a branch edit. Translation copying skips unloaded fields and automatic snapshots can fill missing projected values from storage. Conditional snapshots defer the extra fields until the callback accepts a write.

## Next

Review retained history for incomplete pairs or snapshots. Earlier data was left in place. Applications remain responsible for preventing lost source edits.

## Source

- docs/issues/20261219202427_full-writes-and-isolation.md
- rfcs/0008-revision-branch-edits.md
- CHANGELOG.md section 2.2.0
