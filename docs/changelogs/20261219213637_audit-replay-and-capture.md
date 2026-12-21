# Replay and compact audit history

## Participants

Andrei Makarov (@amkisko)

## Decisions

Use the same read-only reconstruction for an event and its source. Use the source for identity, and take recorded fields from history. Allow the application to inspect or edit copies of audit options without changing the configured filters.

## Effects

Replaying a stored value skips the application's attribute writer. Excluded fields retain model defaults. Previously the event reader could return today's values for fields missing from the event stream.

Compaction counts decoded events for opaque encodings. It rolls back both updates if either write fails or affects fewer rows than expected. With silent error handling an uncompacted pair can remain. Earlier rows and their metadata stay in the table.

Use audited_changes and audited_context to read decoded values. Rails 7.2 now follows the Rails 8.1 accessor path. Direct bracket reads of text columns can therefore return encoded strings. Built-in JSON and YAML diagnostics omit parser messages.

## Next

Review past history and debug logs under the application's retention policy. Check code that reads audit columns directly or expects to edit a record returned by an event.

## Source

- docs/issues/20261219213637_audit-replay-and-capture.md
- CHANGELOG.md section 2.2.0
