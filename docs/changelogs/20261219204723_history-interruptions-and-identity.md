# Interrupted writes and history ownership

## Decisions

Keep the source and its automatic history in the same transaction. Let callers handle cancellation and rollback exceptions after the transaction ends. Check stable named source keys against stored values. Preserve the existing coordination requirement for separately generated SQL.

## Effects

A lock timeout or cancelled history insert can no longer silently commit the source edit through the audit or revision error handler. ActiveVersion filters statement details in failure notifications and omits the raw error from audit warnings.

A pending primary key or a changed stored identity can no longer redirect the tested history writes to a peer. Repeated inputs are checked against the same source row. A snapshot uses the resolved key for its version lookup. A debounce merge returns the updated revision. An audit destination can load before the source declares a custom key.

## Next

Review existing history for gaps and misplaced events under the application's retention policy. Earlier rows were left in place.

## Source

- docs/issues/20261219204723_history-interruptions-and-identity.md
- CHANGELOG.md section 2.2.0
