# Concurrent callback writes and audit notifications

## Participants

Andrei Makarov (@amkisko)

## Decisions

Keep the source lock and read the fields needed for history under that lock. Keep pending edits on the caller's object. Leave detached SQL execution under caller control.

## Effects

PostgreSQL update callbacks at READ COMMITTED now use the preceding stored values for changed pairs, mirror columns and revision snapshots. Destroy audits omit pending input. Earlier rows remain unchanged.

Notifications and reconstruction look up named source columns and return no source for a callable identity. Audit notifications skip the source lookup without listeners. A listener raising NameError no longer causes repeated delivery from version lookup error handling.

## Next

Review retained rows according to application policy. Check notification consumers that require an invertible source identity.

## Source

- docs/issues/20261219154834_postgresql-callback-writers.md
- rfcs/0007-audit-batch-writers.md
- CHANGELOG.md section 2.2.0
