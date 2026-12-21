# Preserve audit parents and nested translations

## Participants

Andrei Makarov

## Decisions

Keep the changes under Unreleased. The current commit already carries the 2.2.0 tag. Keep the existing schema, version and release tag. The fixes apply to new writes. Earlier rows with missing parents cannot be reconstructed from the current association alone.

## Effects

The supplied spec failed five of six examples. The expanded suite executes the generated statements, checks persisted parent pairs and exercises rollback, retry and commit. All 18 examples pass.

Use the same parent and timestamp projection for callback writes, captured writes, single SQL and explicit batches. Write both mapped parent fields when the destination supports the pair. Direct foreign keys need no parent query. Custom methods and scoped associations may load records. Omit optional fields absent from the table. Read related audits through the configured association.

Check for a pending default before generating a translation. Preserve the collection for autosave. Scope the default check to the create so that each nested row does not repeat it. A failed transaction leaves the next save free to check again.

## Validation

```sh
bin/rspec spec/integration/write_replication_spec.rb
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/write_replication_spec.rb
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/active_version/translations/has_translations_spec.rb
POLYRUN_COVERAGE_DISABLE=1 bin/rspec
BUNDLE_GEMFILE=gemfiles/rails72.gemfile TEST_DB_NAME=active_version_test POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/{write_replication,translations,audit_projection,audit_callbacks,audit_payload_writers,configurable_identity,history_identity_writers,audit_batch_writers}_spec.rb
make test
./bin/polyrun merge-coverage -i 'coverage/polyrun-fragment-worker*.json' -o tmp/replication/merged.json --format json,cobertura,console
git diff --check
```

The first command reproduced the original failures. The standalone translation group went from three failures to six passes after giving it its own database setup. SQLite ran 1030 examples with 74 PostgreSQL skips and zero failures. Rails 7.2 passed 157 PostgreSQL examples.

`make test` exited zero. RuboCop inspected 177 files without offenses. RBS validation passed. All 13 audit histories and 12 revision histories passed. The mutation checks killed 20 variants with zero survivors. All five PostgreSQL workers exited successfully. The default merge included five older fragments. Merging only the five current worker fragments covered 3333 of 3512 lines across 41 files (94.90 percent). The whitespace check passed.

## Source

- [Replication cases](../../spec/integration/write_replication_spec.rb)
- [Findings, pressure trials and raw samples](../issues/20261221145433_write-replication.md)
- [Release notes](../../CHANGELOG.md)
