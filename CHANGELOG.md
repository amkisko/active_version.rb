# CHANGELOG

## 2.2.2 (2026-12-31)

- Restore direct reads and preloading of `auditable` when several models share a default audit class. Support the same lookups when `as:` names an audit class that does not follow the model naming convention.

## 2.2.1 (2026-12-21)

- Record the parent selected by `associated_with` in callbacks, generated SQL and audit batches. Include related events in `own_and_associated_audits` when the parent columns have custom names.
- Write audits to tables with only `created_at` and skip optional metadata when its columns are absent.
- Preserve nested translations when creating a record. Use the supplied default translation in either input order and generate one only when missing.

## 2.2.0 (2026-12-21)

- Serialize competing audit batches and update or destroy callbacks on the same persisted row at PostgreSQL `READ COMMITTED`. For separately generated SQL, hold the source lock from generation through commit.
- Roll back failed audit and revision batches with source writes on the same connection. Omit changes reverted inside the block and reject mixed destinations.
- Run audit capture blocks once, even when empty. Nested `batch_insert` calls for the same destination return `0` and queue events in order for the outer batch.
- Group version reads for up to 500 integer audit identities at a time, including captured writes. Execute every separate audit and revision insert on SQLite.
- Roll back history when a callback cancels an update or destroy. Propagate database cancellations and lock timeouts even with silent or logged error handling.
- Record stored values after a PostgreSQL lock wait and changes overwritten by full-row saves. Exclude unsaved edits from destroy audits.
- Reject stale source keys and raise `ActiveVersion::ConfigurationError` when a resolver omits an identity column. Return no matches for incomplete or malformed history lookups.
- Use the same owner for version selection and insertion. Honor custom audit keys and `class_name` in history queries, reconstruction, compaction and notifications.
- Apply destination encryption and custom serializers to generated history SQL. Regenerate queued SQL and review older rows for plaintext and excluded fields. Existing history is unchanged.
- Apply audit field restrictions to generated snapshots, virtual attributes and mirror columns. Keep exclusions intact when callers edit option copies.
- Mask redacted and encrypted collections without revealing their length in snapshots. Preserve redaction when normalizing enums.
- Preserve arrays in mirror audits and capture collections and context as they were at write time.
- Return read-only snapshots from `audit.revision`. Leave excluded fields at model defaults and avoid running custom setters twice.
- Read decoded payloads through `audited_changes` and `audited_context`. On Rails 7.2, direct bracket reads of text columns can now return encoded strings.
- Honor `max_audits` with encrypted and custom storage. Roll back incomplete merges and preserve unchanged fields under the current exclusion and redaction rules.
- Skip discarded JSON events when reading retained history. Return the last matching audit number when all matching events have been compacted.
- Omit database statement details from failure notifications and audit warnings. Keep malformed payload contents out of built-in parser diagnostics.
- Reject stale undo, replaced redo targets and edits that would discard a changed redo branch. After `ActiveRecord::StaleObjectError`, review the pending edit against a fresh record.
- Read committed revisions after waiting for a PostgreSQL writer. Reduce reads on long undo and redo chains and restore the cursor on rollback.
- Preserve redo after unchanged or timestamp-only saves and appended restores. Keep unversioned peer edits recoverable when branching.
- Apply `has_revisions` field restrictions to snapshots, batches and restores. Complete partially loaded snapshots from stored values.
- Run undo, redo and switch operations outside revision capture. Assign implicit revision upserts a version above the stored branch.
- Keep translated searches within the requested locale, source keys and existing filters. Match string and symbol locale keys and honor custom locale columns in notifications.
- Copy loaded translation fields without invoking model commands or replacing unloaded values. Roll back source creation if the default translation fails validation.
- Isolate `with_context` across fibers. Inherit enclosing keys in nested blocks and omit request defaults in explicit blocks. Restore the prior PostgreSQL context when a transactional block exits.
- Deliver events to late subscribers and avoid duplicate notifications when a listener raises `NameError`.
- Generate PostgreSQL triggers for the matching history tables and skip cancelled updates. Reduce work on wide rows and support version columns named `new_version`. Reinstall existing triggers in a new migration to adopt these changes.

## 2.1.2 (2026-11-18)

- Fix audit `json` / `jsonb` writes so payloads stay native objects; text-backed columns still store JSON strings, and string-shaped legacy rows still decode on read.

## 2.1.1 (2026-11-07)

- Use a single shallow `dup` of the merged global context when audit instance context is empty, instead of `dup.merge({})`.
- Encode audit/revision SQL and serializer JSON through `ActiveVersion.json_encode` (`JSON.generate`); use the same encoder in `with_transactional_context`.
- Cache `Query` `column_mapper` lookups per `(model, kind, field)`; share identity-map helpers; return the model class `none` when the version class is missing.
- Memoize `ActiveSupport::Notifications.listening?` per instrumentation event name (reset in specs).
- Merge audit batch context with `merge!` when the existing context is already a Hash; skip `stringify_keys` when keys are already strings.
- Remove `AV_PRESSURE_BUILD` / `pressure_build_phase_enabled?` from lib; drop the pressure-cooker harness and its episode docs.
- Maintainer load harness: `benchmarks/load.rb` and `benchmarks/pressure_probe.rb` with `make bench-load` / `make bench-fiber`.

## 2.1.0 (2026-10-29)

- Record PostgreSQL audit updates as changed-field pairs and support quoted table and column names.
- Copy source table columns into generated revision tables so custom attributes retain their values.
- Keep inherited model audits visible through ActiveRecord polymorphic associations.

- Fix `without_auditing` and `without_revisions` to use per-fiber/thread depth so other threads keep writing history.
- Restore only request-scoped context after `with_context` so persistent keys do not shadow a later `with_context!`; clear persistent context via the Railtie executor `to_complete` hook on request end.
- Honor `with_context(..., transactional: false)` by skipping the PostgreSQL `SET LOCAL` path.
- Fix `at(time:)` / `revision_at` to return the live state between updates (earliest revision after the time), matching pre-change snapshot semantics.
- Keep the earliest pre-change revision payload when debounce merges callback-driven updates inside the window.
- Skip pending-save columns when refreshing default-function attributes during revision snapshots.
- Map `action` and optional user/address/request fields in `Migrators::Audited`.
- Skip `redacted` and `encrypted_attributes` when copying shared columns for `:mirror_columns` storage.
- Validate `audit_error_behavior` and `revision_error_behavior` in `Configuration#validate!`.
- Require `Rails::Railtie` before loading the railtie; raise `required_ruby_version` to `>= 3.1` to match Active Support 7.2+.
- Document sharding as host-connection follow-through, not gem-owned routing.

## 2.0.0 (2026-08-21)

- BREAKING: Require Active Support and Active Record `>= 7.2.3.2` and `< 9.0`.
- Retry unique version collisions so a revision snapshot or audit still writes after a concurrent insert, including inside an open PostgreSQL transaction.
- Add `rfcs/` starter pack: process (RFC 0001), positioning (RFC 0002), and Standards Track design RFCs 0003–0006 for translations, revisions, audits, and generators.

## 1.4.0 (2026-07-13)

- Add `revision_error_behavior` configuration (`:exception`, `:log`, `:silent`) and per-model `has_revisions error_behavior:` override for revision snapshot failures.
- Skip post-update revision bookkeeping when snapshot creation returns nil under `:log` or `:silent` revision error handling.
- Route audit warning output through `ActiveVersion.logger` so non-Rails apps and custom log sinks receive audit write failures consistently.
- Align audit writer fallback error behavior with the configuration default (`:exception`) when neither per-model nor global audit error behavior is set.
- Fix audit combining to refresh the cached audits association instead of reloading the auditable record, and bound combiner queries with COUNT and LIMIT instead of loading the full audit history each iteration.
- Fix thread-local audited options reader installation on Rails 6.1 models with delegated class methods.
- Log debug detail for deferred audit setup, instrumentation probes, and unparseable audit payloads when `ActiveVersion.logger` supports debug output.

## 1.3.0 (2026-04-15)

- Add `polyrun` `~> 1.3.0` development dependency; `bin/polyrun`, `bin/rspec`, `polyrun.yml`, and `config/polyrun_coverage.yml` for parallel RSpec and merged coverage.
- Add `script/create_postgres_shard_databases.sh` for CI and local Postgres shard databases; document in `spec/README.md`; set job-level `DATABASE_URL` in GitHub Actions test workflow.
- Add internal library logger.
- Fix audits, Sequel foreign keys, revision debounce, and versions walk edge cases.
- Adjust RSpec and RuboCop test configuration; update spec coverage.

## 1.2.0 (2026-03-27)

- Fixed SQL generation for audit creation to avoid duplicate `created_at` and `updated_at` columns (or other possible duplicate columns)

## 1.1.0 (2026-03-27)

- Added `audit_auditable_optional` configuration option to control polymorphic `belongs_to :auditable` optionality

## 1.0.1 (2026-03-11)

- Fixed Rails 7.2 thread-local audited options handling in `with_audited_options`
- Added Rails 6 appraisal and CI matrix coverage
- Improved test DB connection setup to honor `DATABASE_URL` and fail fast when PostgreSQL is explicitly requested
- Added compatibility fix for ActiveSupport on older Rails with newer Ruby by loading `logger` early
- Updated generator integration spec behavior on TruffleRuby to avoid known native extension incompatibility

## 1.0.0 (2026-03-08)

- Initial release of ActiveVersion library
- Added translations module with locale-based versioning and `has_translations` declaration
- Added `translate(attr, locale:)` and `translation(locale:)` methods for accessing translations
- Added `translated_scopes` for dynamic scopes and `translated_copies` for value copying
- Added automatic default translation creation and locale-based queries
- Added revisions module with schema-aligned snapshots and `has_revisions` declaration
- Added automatic revision creation on update with version numbering
- Added `at_version(version)`, `at(time:, version:)`, and `at!(time:, version:)` methods for version access
- Added `undo!`, `redo!`, and `switch_to!(version)` methods for version control
- Added `diff_from(time:, version:)` for diff generation and `create_snapshot!` for manual snapshots
- Added `without_revisions` for temporarily disabling revision tracking
- Added audits module with JSONB and table storage options and `has_audits` declaration
- Added automatic audit creation on create/update/destroy operations
- Added `audit_sql` for single record SQL generation and `batch_insert_sql` for batch operations
- Added context tracking (global and per-model) for audits
- Added comment support, user tracking, request UUID and remote address tracking
- Added revision reconstruction from audits
- Added conditional auditing with `if:` and `unless:` options
- Added audit combining for storage limits and redaction support for sensitive data
- Added encrypted attributes filtering
- Added PostgreSQL trigger functions for audits and revisions with trigger generators
- Added ability to disable triggers via session variables and context support via session variables
- Added sharding support with connection routing per model, global and per-model shard configuration
- Added `connection_for`, `adapter_for`, and `with_connection` methods for shard management
- Added query builder with `ActiveVersion::Query.audits(record, opts)`, `ActiveVersion::Query.translations(record, opts)`, and `ActiveVersion::Query.revisions(record, opts)` methods
- Added shard-aware queries
- Added migration helpers with `ActiveVersion::Migrators::Base` base class and `ActiveVersion::Migrators::Audited` for audited gem migration
- Added Rails generators: `rails g active_version:install`, `rails g active_version:translations Model`, `rails g active_version:revisions Model`, `rails g active_version:audits Model --storage=json_column`, `rails g active_version:triggers Model --type=audit`
- Added instrumentation hooks via ActiveSupport::Notifications
- Added configurable column naming and per-model and global configuration options
- Added comprehensive test suite with unit tests, integration tests, and test helpers
