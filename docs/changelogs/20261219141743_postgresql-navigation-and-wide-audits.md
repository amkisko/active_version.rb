# PostgreSQL revision selection and audit triggers

## Participants

Andrei Makarov (@amkisko)

## Decisions

Extend the RFC-0008 draft to cover source lock waits during navigation. Keep the redo savepoint even when the caller already has an open transaction. Compare the selected revision keys before deleting any redo rows.

## Effects

After waiting at READ COMMITTED, navigation observes the committed history. The first undo rejects a stale live snapshot. A synchronous subscriber exception rolls back redo even if the outer caller rescues it. Large integer redo sets use a PostgreSQL array. Composite keys still use the relation predicate.

Generated audit SQL converts each row once per update. Both trigger functions qualify the destination version column. Existing installations require a separate migration. Package and test counts from the previous draft are superseded by the linked run.

## Next

Coordinate live source edits and detached SQL in the application. Review existing installations before replacing trigger functions.

## Source

- docs/issues/20261219141743_postgresql-navigation-and-wide-audits.md
- rfcs/0008-revision-branch-edits.md
- CHANGELOG.md section 2.2.0
