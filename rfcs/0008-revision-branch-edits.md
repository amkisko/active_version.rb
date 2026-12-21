# RFC 0008: Revision branch edits

- Type: Standards Track
- Status: Draft
- Created: 2026-12-19
- Author: Andrei Makarov (@amkisko)
- Relates: RFC 0004

## Summary

Reject an automatic branch edit when the selected revision or redo history has changed since selection.

## Motivation

After undo, another editor can reuse the same version number with a different snapshot. Reloading the first editor refreshes source locking attributes but preserves its earlier cursor. Editing can then erase the replacement.

## Guide-level explanation

After undo, redo or switch, editing a changed source discards the selected redo suffix. An intervening branch change raises ActiveRecord::StaleObjectError. Keep the pending input, fetch a fresh instance, review its history and choose whether to reapply it. A rollback restores the original cursor. A rejected or aborted edit must leave both histories unchanged even if the caller commits an outer transaction. A duplicate for a new record starts without a selection.

## Reference-level explanation

Associate a cursor with the ordered revision keys, version numbers and modification timestamps from the selection through the last stored snapshot. The first undo, an explicit switch and an appended snapshot make a new selection. Another undo prepends its predecessor to the existing selection. Redo consumes the first entry only if the successor still matches. A missing successor returns false and a replacement raises ActiveRecord::StaleObjectError before changing the source. Neither adjacent move adopts an unseen extension. Navigation during revision batch capture raises ActiveVersion::ConfigurationError because queued snapshots cannot be selected yet. Implicit single-record SQL versions start above the stored maximum, even when the cursor is below it. On an automatic branch edit, compare this evidence against uncached rows under lock in the source transaction. Reject a mismatch before deleting anything. Restrict deletion to the observed redo keys for this identity. A save without pending changes leaves the selection alone.

On PostgreSQL at READ COMMITTED, take a source row lock before selecting a destination inside the navigation transaction. Read the destination outside the query cache. A first undo checks persisted snapshot fields against the originally loaded source values before appending the redo snapshot. Reject a mismatch with ActiveRecord::StaleObjectError. An explicit switch reads the committed target after waiting. A failing synchronous subscriber must roll back redo and cursor movement even when an outer transaction continues. Delivered notifications cannot be recalled.

Assume stable, unique destination row keys, one transactional database and an immutable history except for supported branch operations. Direct SQL that rewrites rows in place without changing their timestamp cannot be detected from this evidence. Serialize such writers and detached SQL at the caller. The check guards deletion of revision rows. Concurrent changes to the live source still need application locking.

## Drawbacks

Navigation, updates and destroys may require a savepoint. Source locks last until the outer transaction ends. An explicit selection and a branch edit transfer keys and timestamps proportional to the suffix length. Adjacent moves share the tail and read one snapshot per move. Savepoints may retain prior selections until transaction completion.

## Rationale and alternatives

Comparing the maximum version misses slot reuse. Resetting the cursor on every reload breaks existing navigation even without competing edits. A conflict lets callers decide how to reconcile changes.

## Prior art

RFC 0004 defines linear workflow snapshots. See docs/issues/20261219094035_revision-cursor-after-peer-edits.md for the two-editor example.

## Unresolved questions

Should a future protocol use a durable branch generation for deep histories and in-place updates?
