# RFC 0007: Audit batch writers

- Type: Standards Track
- Status: Draft
- Created: 2026-12-19
- Author: Andrei Makarov (@amkisko)
- Relates: RFC 0005

## Summary

Keep source changes, audit version selection and insertion together in the existing Active Record audit batch executor. Serialize competing writes to the same persisted source row on PostgreSQL.

## Motivation

Two connections can both read maximum version 1 and generate version 2. A unique index rejects the second insert. A callback block can already have committed changes to the source by then.

## Guide-level explanation

Use PostAudit.batch_insert([post], force: true) to write immediately. When building SQL separately, lock the source with post.with_lock and generate and execute inside the block. Discard unused SQL. Keep a unique index covering the type, complete identity and version.

## Reference-level explanation

Run the executing batch once inside a transaction on the audit connection. Source writes on that connection participate. An escaping exception rolls back the batch. An outer transaction controls the final commit.

At PostgreSQL READ COMMITTED, lock existing source rows before reading current versions in a separate uncached query. Acquire locks in primary key order across overlapping lists of the same model. Keep pending attributes intact. Ordinary update and destroy callbacks must follow the same lock order. Captured writes already modify their source rows. Select their maxima after the block, preserving event order for repeated identities.

Inside an executing capture, a nested batch_insert for the same audit class queues its surviving events in source order. The inner call returns 0 because it executes no insert. Each capture supplies its own context. The outer capture controls combine and assigns versions once. Different destinations keep independent queues. Detached SQL capture uses its own queue and requires caller coordination.

Reject a mismatched destination with ActiveVersion::ConfigurationError. If a persisted source with a primary key disappears from the lock query, raise ActiveRecord::RecordNotFound. Discard captured events rolled back to a savepoint. Execute every separate statement for combine: false.

The guarantee requires one durable source row per history, the same database connection for source and destination and cooperation from every competing writer. A deleted row, an identity shared by different source rows, stronger snapshot isolation or another adapter requires host coordination. Source changes in a block must follow a consistent order. Propagate conflicts. Never replay a block.

SQL-only generation retains its existing interface and runs the supplied block immediately. It does not reserve versions. Explicit audit inserts and separate SQL execution remain caller responsibilities.

## Drawbacks

Row locks add reads and can delay unrelated updates to the same source. Holding locks through an outer transaction extends the wait. An application that acquires other locks in a different order can deadlock. A rollback cannot reverse external effects.

## Rationale and alternatives

Locking the latest audit misses an empty history. Retrying generated SQL preserves stale version numbers. A separate counter or allocation API would require a distinct design and migration.

## Prior art

RFC 0005 describes audit tables. The unique version collision example in spec/integration/audits_spec.rb already uses post.with_lock.

## Unresolved questions

Should a later design support multiple source rows sharing one audit identity?
