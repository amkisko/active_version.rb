# Audit history and batch pressure

## Participants

Andrei Makarov (@amkisko)

## Decisions

- Ship the audit history, identity, field-filter, context isolation, and batch-read fixes recorded in the live issue.
- Apply RFC-0007 to the audit executor. Keep separately generated SQL under caller control.

## Effects

- Incomplete audit lookups return an empty relation. A missing identity column raises `ActiveVersion::ConfigurationError` before the query.
- Audit `only` and `except` apply on each write, including virtual attributes and tables without an `audited_changes` column.
- Nested `with_context` blocks inherit enclosing keys. Explicit blocks omit request defaults. PostgreSQL transactional context restores the previous setting on exit.
- Callback-capture batch blocks run once even when they produce no audits.
- Both explicit and captured audit batches read version maxima in groups of at most 500 single integer identities.
- On PostgreSQL at READ COMMITTED, the executor and ordinary update and destroy callbacks lock persisted source rows before reading versions. A missing lock target raises ActiveRecord::RecordNotFound.
- Failed batches roll back writes on the same connection. Reverted savepoint events stay out of the batch. Mixed destinations raise ActiveVersion::ConfigurationError. SQLite executes every separate insert.

- Nested captures queue changes in source order. The outer batch writes surviving events.
- Retained audit versions preserve snapshot values and update pairs. Compaction uses the current field policy and supports native JSON and destinations without a comment.
- Restoring with append keeps the existing branch. A rollback restores the object cursor. Locale lookup accepts string and symbol keys.
- Saving with no changes preserves the redo branch. Generated SQL uses filtered snapshots on create and destroy. Redacted collections produce a single mask in snapshots and two in updates.
- Version and time reads skip empty JSON payloads in the database. The history table retains the original rows.

## Next

- For separate SQL generation and execution, hold the same source lock across both steps. See README.md.

## Source

- docs/issues/20261219092519_history-traces-and-depth.md
- docs/issues/20261219083311_executable-history-checks.md
- docs/issues/20261219081528_audit-batch-writers.md
- `docs/issues/20261218052717_audit-history-and-batch-pressure.md`
- `CHANGELOG.md` section 2.2.0
