# ActiveVersion

[![Gem Version](https://badge.fury.io/rb/active_version.svg)](https://badge.fury.io/rb/active_version) [![Test Status](https://github.com/amkisko/active_version.rb/actions/workflows/test.yml/badge.svg)](https://github.com/amkisko/active_version.rb/actions/workflows/test.yml) [![codecov](https://codecov.io/gh/amkisko/active_version.rb/graph/badge.svg?token=2U6NXJOVVM)](https://app.codecov.io/github/amkisko/active_version.rb)

A unified versioning library for ActiveRecord that handles translations, revisions, and audits in a single, extensible architecture.

Design changes go through `rfcs/` (RFC 0001).

## Features

- Translations: Locale-based versioning with automatic value copying
- Revisions: Schema-aligned snapshots for workflow management
- Audits: `:json_column`, `:yaml_column`, or `:mirror_columns` change tracking
- Database Triggers: Optional PostgreSQL triggers for database writes
- Sharding: Follows the host app connection; this gem does not route shards
- SQL Generation: Batch operations via SQL generation
- Configurable: Flexible column naming and per-model configuration

## Deliberate Differences from PaperTrail, Audited, and Similar Gems

ActiveVersion intentionally chooses explicitness and operational readability over implicit defaults.

- Do not enable ActiveVersion together with `audited` or `paper_trail` on the same model.
  These libraries will start conflicting with each other on method names occupation.
- Manual provisioning is required per model and feature.
  You explicitly generate and wire audits, revisions, and translations tables/models for each domain model. We do not auto-provision global defaults behind the scenes.
  Example: unlike gems that create and rely on a single default audits table automatically, ActiveVersion expects deliberate setup per model.
- Audit schema is configured explicitly on destination audit models.
  Storage mode and audit column mapping belong to the audit model/table contract (`configure_audit`), not hidden global magic.
- Revision/translation schema is also destination-model owned.
  Version/locale and identity key semantics are declared on revision/translation models.
- No incremental/delta-chain storage for revisions or audits.
  ActiveVersion avoids patch-chain persistence and reconstruction complexity as a core design choice.
- No diff/patch-based persistence layer.
  We prefer straightforward record payloads and predictable query/debug behavior.
  Rationale: diff/patch persistence is costly to implement and maintain at scale, while storage footprint is usually manageable with retention policies, archival, partitioning, or cold storage.

## Installation

Add this line to your application's Gemfile:

```ruby
gem 'active_version'
```

And then execute:

```bash
$ bundle install
```

Or install it yourself as:

```bash
$ gem install active_version
```

### Setting up in an existing project

For a step-by-step guide (prerequisites, generators, migrations, model setup, and optional triggers), see [docs/SETUP_IN_EXISTING_PROJECT.md](docs/SETUP_IN_EXISTING_PROJECT.md).

Quick checklist: add the gem → `bundle install` → `rails g active_version:install` → run the feature generators for your models (e.g. `rails g active_version:audits Post --storage=json_column`) → `rails db:migrate` → include the concerns and `has_translations` / `has_revisions` / `has_audits` in each model.

For production usage, also configure destination models (`PostAudit`, `PostRevision`, `PostTranslation`) with `configure_audit`, `configure_revision`, and `configure_translation`.

## Quick Start

### Setup

```bash
# Generate initializer
rails g active_version:install
```

### Translations

```ruby
# Generate translation support
rails g active_version:translations Post

# In your model
class Post < ApplicationRecord
  has_translations
end

# Usage
post = Post.create!(title: "Hello", body: "World")
post.translations.create!(locale: "fi", title: "Hei", body: "Maailma")

post.translate(:title, locale: "fi")  # => "Hei"
post.translation(locale: "fi")        # => PostTranslation instance
```

Pass a single string or symbol for the locale. Use `fallback: false` for an exact match. Otherwise `translate` tries the requested locale, the default locale, another nonblank translation and then the source attribute. Pending removals and reassigned copies are excluded. Use trusted model code for `presence_check` and allowlist readable fields at the application boundary.

Translated scopes join on the configured source keys. Declare the key columns for these scopes. A callable resolver alone cannot define a SQL join. If the default translation fails validation, source creation rolls back.

### Revisions

```ruby
# Generate revision support
rails g active_version:revisions Post

# In your model
class Post < ApplicationRecord
  has_revisions
end

# Usage
post = Post.create!(title: "v1")
post.update!(title: "v2")  # Creates revision automatically

post.current_version        # => 1
post.revision(version: 1)   # => Read-only Post at version 1
post.at_version(1)         # => Post instance at version 1
post.undo!                  # => Revert to previous version
post.diff_from(version: 1) # => { "changes" => { "title" => {...} } }
```

The undo cursor belongs to the current object. It survives `reload` on that object. A fresh lookup starts at the highest stored revision. Editing after undo drops the redo branch. Saving without changes keeps it available. Use `undo!(append: true)` to append the restored state above the existing branch. After a transaction rollback, reload the source before continuing with that object.

Adjacent undo and redo moves retain the original redo branch. Redo raises `ActiveRecord::StaleObjectError` if its target was replaced. An explicit `switch_to!` selects the current stored branch.

On PostgreSQL at `READ COMMITTED`, navigation locks the source before reading the destination. A first undo raises `ActiveRecord::StaleObjectError` if the stored snapshot fields no longer match the values originally loaded. Keep pending input and inspect a fresh instance before trying again. An explicit switch reads the committed version after waiting. Hold an application lock from the initial read through commit if live edits must be serialized. A successful move writes the source.

An automatic edit raises `ActiveRecord::StaleObjectError` if another editor changed the selected snapshot or its redo branch. Keep the pending input and review a fresh instance before deciding whether to reapply it. This check compares stored row keys, versions and modification timestamps. It assumes stable revision keys and a shared transaction. Direct in-place replacements that preserve all three values are invisible. Use source locking for competing live edits. See [RFC 0008](rfcs/0008-revision-branch-edits.md).

Use `has_revisions only: [:title, :status], except: :status` to store and restore only the title. Per-snapshot filters can narrow the configured fields. They do not record a per-row restore policy. Ensure omitted columns allow nulls or have appropriate defaults. A reconstructed source retains its current values for fields outside the model policy. Raw revision rows and existing snapshots remain available to anyone with table access. Audit, translation and trigger policies are separate.

### Audits

```ruby
# Generate audit support
rails g active_version:audits Post --storage=json_column

# In your model
class Post < ApplicationRecord
  has_audits
end

# Usage
post = Post.create!(title: "Hello")
post.update!(title: "World")

post.audits.count                    # => 2
post.audits.last.audited_changes      # => {"title" => ["Hello", "World"]}
post.audit_revision(version: 1)      # => Post instance at audit version 1

# Generate SQL for batch operations
sql = post.audit_sql
PostAudit.batch_insert_sql([post1, post2], force: true)
PostRevision.batch_insert_sql(version: 1) do |batch|
  post1 = Post.create!(title: "A")
  post2 = Post.create!(title: "B")
  post3 = Post.create!(title: "C")
  post1.update!(title: "A1")
  post2.update!(title: "B1")
  post3.destroy!
end
PostAudit.batch_insert(force: true) do |batch|
  batch << post1
  batch << post2
end
```

When the source exists, `audit.revision` returns a read-only snapshot with its ID and audit version. Replay uses stored column values without running custom setters again. Fields missing from history retain model defaults. Use `audit.audited_changes` and `audit.audited_context` to decode payloads. On Rails 7.2, direct bracket reads of text columns can now return encoded strings.

With `max_audits`, ordinary writes can merge older changes into the oldest retained event. Read retained versions via `active_audits`. Earlier rows remain in the table with empty changes and may still contain metadata. A merged update represents a carried snapshot field as `[nil, value]`. A two-element array already present in a legacy update is interpreted as a change pair. Unreadable payloads can prevent compaction. Check existing data separately against your retention policy.

Compaction rolls back both changes if a write fails or the database skips a row. Silent error handling can leave more active events than the limit. Encrypted or custom encodings can require reading and decoding the entire history of one record on each merge.

### History column types

Declare the storage type on each destination model. Generated Active Record SQL applies the destination's attribute types, including `encrypts`, to the values being inserted. If a revision column needs encryption, configure it on the revision model. Keep source and destination types compatible for restore. Audit changes and context use the audit storage provider before the column type converts the result.

Earlier SQL writes could leave plaintext in history columns configured for encryption. Review retained rows and regenerate stored SQL after upgrading. Treat the SQL and any logs containing it as sensitive. The upgrade does not rewrite existing data. SQL generation does not run destination model validations or callbacks.

### Batch Semantics and Feature Interaction

- `batch_insert` builds and executes the batch. `batch_insert_sql` returns the SQL for you to execute.
- By default, clean records are skipped. Use `force: true` or `allow_saved: true` to include them.
- Explicit audit records in the same batch share a timestamp. Order events for a given owner by version.
- Pass records as an array or add them to the collector with `|batch| batch << record`. Both builders ignore the block's return value.
- Use a block without parameters to capture writes from callbacks. The block runs once even if it produces no audits. Changes to source records happen immediately.
- Inside an executing audit capture, nested `batch_insert` calls for the same audit class queue events in source order and return `0`. The outer call assigns versions and controls `combine`. Each capture uses its own context. Rolled-back events are discarded. Keep detached SQL generation separate.
- Generated audit SQL records filtered snapshots for create and destroy, and old/new pairs for updates. A destroy snapshot can contain unchanged allowed fields. Review `only`, `except` and `redacted` when upgrading.
- Pass records belonging to the same audit class. Audit `batch_insert` runs the block and inserts in one transaction. If an exception escapes, source writes on that connection roll back with the audits.
- Revision `batch_insert` runs the block and inserts together on its connection. It discards rolled-back captures and queues nested callback captures for the same destination. Navigate with `undo!`, `redo!` or `switch_to!` outside revision capture, since the queued snapshots are not yet readable. Navigation during capture raises `ActiveVersion::ConfigurationError`.
- Use one revision destination per batch. Explicit records default to version 1. Captured snapshots use the stored maximum and pending changes for each identity. Serialize competing revision batches at the caller. Mixed field sets can generate multiple upsert statements. Prefer `batch_insert` to execute all statements on SQLite.
- In batch mode, merge-style features are intentionally not applied:
  - audit compaction (`max_audits` / combine flow) is not executed
  - revision debounce merge window is not executed
- Other behavior still applies from model configuration:
  - identity resolution and foreign key mapping
  - destination schema configuration
  - context merging (`options[:context]` for audit batch helpers)

### Concurrent audit writers

Keep a unique index on the audit type, all identity columns and the version. For example, use `[:auditable_type, :auditable_id, :version]` for the default mapping.

On PostgreSQL at `READ COMMITTED`, use `PostAudit.batch_insert` for immediate writes. It locks persisted source rows before reading versions. Ordinary update and destroy callbacks take the same lock. A captured block holds its source writes through the audit insert. Acquire rows in the same order in every block and keep transactions short. Locks last until the outer transaction ends. A missing persisted source raises `ActiveRecord::RecordNotFound` if the executor cannot lock it.

For Active Record callbacks at this isolation level, an update reads the stored fields under the source lock. If two editors load A, the first saves B and the second saves C, the second audit records B to C and its revision holds B. An assignment already committed by a peer produces no changed pair. Destroy audits use stored values. The object can still have stale fields after saving. Reload before relying on them. To reject conflicting edits, use optimistic locking or lock before reading.

With `partial_updates = false`, Rails can write a loaded value over a peer's change even if the editor never touched that field. History callbacks compare the writable fields with the stored row. A timestamp-only save preserves redo. An automatic snapshot can read omitted columns after a partial select. Include the source key and every field needed by your identity resolver.

If a conditional revision callback accepts a write, it may need a second source read. The condition runs at its normal callback point. Under PostgreSQL `REPEATABLE READ` or `SERIALIZABLE`, a conflicting source write can raise `ActiveRecord::SerializationFailure`. Handle that conflict outside the transaction. ActiveVersion does not replay the block.

Active Record query cancellations, statement and lock timeouts, deadlocks and serialization failures propagate through the audit and revision error handlers even with `:log` or `:silent`. Handle these exceptions outside the transaction. ActiveVersion filters statement errors in its failure notifications. Application and database logs need their own filtering.

Use stable, unique keys. A pending change to a persisted primary key raises `ActiveRecord::StaleObjectError` on save or destroy. Automatic history writes, explicit batch execution and revision snapshots also check named identity columns against the stored source. On a mismatch, discard the stale object and review the current owner before writing. Keep callable and computed resolvers stable yourself. A check against the current row cannot detect historical key reuse.

Generated SQL contains fixed versions. For `audit_sql` or `batch_insert_sql`, lock before generating and execute before releasing the lock. Start with a clean record because `with_lock` reloads it.

```ruby
post.with_lock do
  sql = PostAudit.batch_insert_sql([post], force: true)
  PostAudit.connection.execute(sql) unless sql.empty?
end
```

All competing writers must coordinate on the same row. Use one connection for the source and audits. Direct inserts, shared identities across source rows, missing primary keys, deleted or unsaved records, other adapters and stronger isolation levels need application-level coordination. Discard stale SQL after a conflict. The executor never retries your block.

## Configuration

### Global Configuration

```ruby
# config/initializers/active_version.rb
ActiveVersion.configure do |config|
  config.auditing_enabled = true
  config.current_user_method = :current_user

  # Global fallback naming (prefer destination audit model config instead)
  config.translation_locale_column = :locale
  config.revision_version_column = :version
end
```

### Destination Audit Model Configuration (Preferred)

The gem defines `belongs_to :auditable` (or your configured column) once, with `optional: false` by default (see `config.audit_auditable_optional`). Set `config.audit_auditable_optional = true` if `auditable_id` is composite or synthetic so polymorphic `load` may not resolve even when columns are valid. Do not re-declare `belongs_to :auditable` in subclasses to tweak options, that can leave duplicate validators from Rails. For presence checks without relying on association load, validate `auditable_type` and `auditable_id` explicitly.

```ruby
class PostAudit < ApplicationRecord
  include ActiveVersion::Audits::AuditRecord

  configure_audit do
    storage :json_column   # :json_column | :yaml_column | :mirror_columns
    action_column :action
    changes_column :audited_changes
    context_column :audited_context
    comment_column :comment
    version_column :version
    user_column :user_id
  end
end
```

Custom storage providers can be registered per audit model:

```ruby
class PostAudit < ApplicationRecord
  include ActiveVersion::Audits::AuditRecord

  register_storage_provider(:msgpack) do |_audit_class, _column_name|
    MyMsgpackCodec.new # must respond to #load and #dump
  end

  configure_audit do
    storage :msgpack
    action_column :action
    changes_column :audited_changes
    context_column :audited_context
  end
end
```

### Destination Revision/Translation Configuration (Preferred)

```ruby
class PostRevision < ApplicationRecord
  include ActiveVersion::Revisions::RevisionRecord

  configure_revision do
    version_column :version
    foreign_key :post_id
  end
end

class PostTranslation < ApplicationRecord
  include ActiveVersion::Translations::TranslationRecord

  configure_translation do
    locale_column :locale
    foreign_key :post_id
  end
end
```

Keyword-argument style is also supported:

```ruby
configure_revision(version_column: :version, foreign_key: :post_id)
configure_translation(locale_column: :locale, foreign_key: :post_id)
```

### Schema Evolution and Sync Strategy

When using `:mirror_columns` audits, revisions, and translations, destination tables must stay schema-compatible with their source model payload.

- Keep source and destination columns in sync for attributes you persist.
- Avoid destructive one-shot renames/drops across source and destination.
- Prefer gradual schema rollout:
  1. add new column(s) to source and destination
  2. deploy write path that can populate both shapes
  3. backfill historical rows as needed
  4. migrate readers to the new shape
  5. deprecate and later remove old columns in a separate rollout

This phased approach avoids runtime mismatches and preserves audit/revision/translation continuity during deploys.

### Per-Model Configuration

Use stable, unique source columns for audit identities. Audit notifications and `audit.revision` can resolve a named column or an ordered list of columns. A callable resolver has no general inverse. In that case the event carries `auditable: nil` and `audit.revision` returns `nil`. Notifications run inside the write. A listener exception can roll back the transaction, and any external effect already performed by the listener remains.

For composite identities, return one value per configured column, in order, or a hash keyed by destination column names. A missing key raises `ActiveVersion::ConfigurationError` during resolution. An incomplete `auditable_finder` lookup returns an empty relation. Apply application access checks before querying history.

```ruby
class Post < ApplicationRecord
  has_audits(
    table_name: "custom_post_audits",
    identity_resolver: :external_id, # optional: use custom identity value for auditable_id
    only: [:title, :body],        # Only track these fields
    except: [:internal_notes],    # Don't track these
    max_audits: 100,               # Limit active events on ordinary writes
    associated_with: :company,     # Track associated model
    if: :should_audit?,            # Conditional auditing
    comment_required: true         # Require comments
  )
  
  has_revisions(
    # Revisions are always table-based
    table_name: "custom_post_revisions",
    foreign_key: :record_uuid,         # optional: custom FK column in revision table
    identity_resolver: :external_id    # optional: source value used for FK writes/queries
  )
  
  has_translations(
    # Translations are always table-based
    table_name: "custom_post_translations",
    foreign_key: :record_uuid          # optional: custom FK column in translation table
  )
end
```

## Advanced Features

### Database Triggers

```bash
# Generate trigger for audits
rails g active_version:triggers Post --type=audit

# Generate trigger for revisions
rails g active_version:triggers Post --type=revision
```

Generated migrations for `Post` use `post_audits` and `post_revisions`. The revision trigger records the old row after a successful update. It skips rows with identical PostgreSQL text representations. Review existing migrations and replace previously installed triggers and functions in a new migration to adopt these changes. Updating the gem leaves installed SQL unchanged.

New PostgreSQL audit triggers convert each side of an update to JSONB once and skip equal JSONB rows. SQL null and JSON null have the same audit representation. PostgreSQL audit triggers capture complete rows on create and destroy, and changed-field old/new pairs on update. Disable the matching Ruby callbacks with `has_audits auto: false` or `has_revisions auto: false` before installing triggers so each change has one history writer. They do not apply Ruby-side `only`, `except`, or `redacted` filters from `has_audits`. Use triggers only when you want complete row snapshots at the database layer, or generate custom trigger SQL that matches your column policy.

### Infrastructure Ownership

```ruby
# Keep infrastructure concerns in application code:
# - connection topology routing / connected_to blocks
# - partition management
# - replication / topology policy
#
# ActiveVersion intentionally does not route between connections/topologies.
# It follows your current ActiveRecord connection and declared model schema.
```

### Runtime Adapter (Advanced)

```ruby
# Default runtime is ActiveRecord-backed.
ActiveVersion.runtime_adapter

# Advanced/non-AR integrations can provide their own adapter object:
# - base_connection
# - connection_for(model_class, version_type)
# Optional capability hooks:
# - supports_transactional_context?(connection)
# - supports_current_transaction_id?(connection)
#
# Example:
# ActiveVersion.runtime_adapter = MyCustomAdapter.new

# Optional boot-time contract check:
# ActiveVersion::Runtime.valid_adapter?(ActiveVersion.runtime_adapter) # => true/false
```

Required adapter contract:

```ruby
class MyCustomAdapter
  def base_connection
    # returns a connection-like object for global/runtime operations
  end

  def connection_for(model_class, version_type)
    # returns the connection-like object used for this source model/type
  end

  # Optional capability hooks. If omitted, ActiveVersion falls back to
  # adapter_name-based PostgreSQL detection.
  def supports_transactional_context?(connection)
    connection.adapter_name.to_s.casecmp("postgresql").zero?
  end

  def supports_current_transaction_id?(connection)
    connection.adapter_name.to_s.casecmp("postgresql").zero?
  end

  def supports_partition_catalog_checks?(connection)
    connection.adapter_name.to_s.casecmp("postgresql").zero?
  end
end
```

See runnable samples:
- [`examples/sinatra_demo/runtime_adapter_example.rb`](examples/sinatra_demo/runtime_adapter_example.rb)
- [`examples/sinatra_demo/sequel_like_runtime_adapter_example.rb`](examples/sinatra_demo/sequel_like_runtime_adapter_example.rb)

For partitioning and connection-topology suggestions, see [docs/PARTITIONING_AND_SHARDING.md](docs/PARTITIONING_AND_SHARDING.md).
For non-ActiveRecord runtime adapter guidance, see [docs/NON_ACTIVE_RECORD.md](docs/NON_ACTIVE_RECORD.md).
For dependency/license disclosure, see [docs/THIRD_PARTY_NOTICES.md](docs/THIRD_PARTY_NOTICES.md).

### Query Builder

```ruby
# Unified query interface
ActiveVersion::Query.audits(post, preload: :user, order_by: { desc: :created_at })
ActiveVersion::Query.translations(post, locale: "en")
ActiveVersion::Query.revisions(post, version: 2)
```

### Context Tracking

Nested `with_context` blocks inherit the enclosing block's keys. Inner values take precedence. Audit callbacks keep persistent context and omit request defaults inside explicit blocks. In an open PostgreSQL transaction, the default adapter restores the previous database setting when the block exits. Use `transactional: false` to skip database context changes.

```ruby
# Set global context
ActiveVersion.with_context(ip: request.ip, user_agent: request.user_agent) do
  post.update!(title: "New")
end

# Set per-model context
post.audit_context = { request_id: "123" }
post.save!
```

### Disabling Versioning

```ruby
# Global
ActiveVersion.without_auditing do
  # ...
end

# Per-model
Post.without_auditing do
  # ...
end

# Per-instance
post.without_auditing do
  # ...
end
```

## Migration from Other Gems

### From audited

```ruby
# 1. Generate audit tables
rails g active_version:audits Post --storage=json_column

# 2. Migrate data
ActiveVersion::Migrators::Audited.migrate(Post)

# 3. Update code
# Replace audited with has_audits
```

### From paper_trail

```ruby
# 1. Generate revision tables
rails g active_version:revisions Post

# 2. Migrate data (manual or via migrator)
# 3. Update code
```

## Benchmarking

Benchmarks are available under RSpec with `:benchmark` tag and are excluded from normal runs by default.
Latest published results and analysis are in [BENCHMARK.md](BENCHMARK.md).
The report includes per-record overhead vs ActiveRecord baseline (`p5`, `mean`, `p95`).
The report also separates ActiveRecord and Sequel benchmark groups to avoid cross-ORM baseline mixing.

```bash
# Normal test run (benchmarks excluded) — parallel OS processes via Polyrun (same as CI)
./bin/polyrun

# Explicit benchmark run
usr/bin/benchmark.rb
```

`usr/bin/benchmark.rb` runs two sections by default: `sqlite` and `postgresql`.

Environment knobs:

- `ACTIVE_VERSION_BENCH_ITERATIONS` (default: `5000`)
- `ACTIVE_VERSION_BENCH_WARMUP` (default: `200`)
- `ACTIVE_VERSION_BENCH_ROUNDS` (default: `5`)
- `BENCHMARK=1` (set automatically by `usr/bin/benchmark.rb`)

## API Reference

### Translations

- `has_translations` - Declare model has translations
- `translate(attr, locale:)` - Get translated attribute
- `translation(locale:)` - Get translation record
- `translated_scopes(*attrs)` - Generate scopes for translated attributes
- `translated_copies(*attrs)` - Generate copy methods

### Revisions

- `has_revisions` - Declare model has revisions
- `current_version` - Get current version number
- `revision(version:)` - Get revision record
- `at_version(version)` - Get copy at version
- `at(time:, version:)` - Get copy at time/version
- `at!(time:, version:)` - Revert to time/version
- `undo!` - Revert to previous version
- `redo!` - Restore to future version
- `switch_to!(version)` - Switch to version
- `diff_from(time:, version:)` - Get diff from time/version
- `create_snapshot!` - Manually create snapshot

### Audits

- `has_audits` - Declare model has audits
- `audit_sql` - Generate SQL for single audit
- `batch_insert_sql(records, **options)` - Generate SQL for batch inserts (also supports block)
- `batch_insert(records, **options)` - Execute batch inserts (also supports block)
- `revision(version:)` - Reconstruct from audits
- `revision_at(time:)` - Reconstruct at time
- `own_and_associated_audits` - Get own and associated audits

## Requirements

- Ruby >= 3.1.0
- ActiveRecord >= 7.2.3.2 and < 9.0 (default runtime)
- SQLite or MySQL or PostgreSQL (optional, for triggers and JSONB support)

## Contributing

Bug reports and pull requests are welcome on GitHub at https://github.com/amkisko/active_version.rb.

[Polyrun](https://rubygems.org/gems/polyrun) runs parallel RSpec, collects coverage and generates CI reports. Run `make test-history` to check [audit properties, revision invariants and mutation detection](spec/README.md#history-properties-and-mutations) on in-memory SQLite. Development with Polyrun requires Ruby 3.4 or newer.

## Links

- [GitHub](https://github.com/amkisko/active_version.rb)
- [GitLab](https://gitlab.com/amkisko/active_version.rb)
- [RubyGems](https://rubygems.org/gems/active_version)
- [Versions Atom](https://rubygems.org/gems/active_version/versions.atom) (feed id `10668858017926`)
- [libraries.io](https://libraries.io/rubygems/active_version)
- [Deps.dev](https://deps.dev/rubygems/active_version)
- [SonarCloud](https://sonarcloud.io/project/overview?id=amkisko_active_version.rb)
- [Snyk](https://snyk.io/test/github/amkisko/active_version.rb)
- [Codecov](https://app.codecov.io/github/amkisko/active_version.rb)
- [OpenSSF Scorecard](https://scorecard.dev/viewer/?uri=github.com/amkisko/active_version.rb)

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).

## Sponsors

Sponsored by [Kisko Labs](https://www.kiskolabs.com).

<a href="https://www.kiskolabs.com">
  <img src="kisko.svg" width="200" alt="Sponsored by Kisko Labs" />
</a>
