# Revision reads in the Polyrun history suite

## Participants

Andrei Makarov (@amkisko)

## Decisions

Keep Polyrun as a development and test dependency. The root, four appraisal locks and Rails demo already selected 3.3.1. Require that patch or a later 3.x release in both manifests. The 3.3.1 partition fix concerns assignments by example across checkout paths. This project partitions by file and has no saved example plan to regenerate. The property API is still experimental.

Run the same history checks in make test and CI. Keep make properties independent of make mutate. Use the existing revision model to predict reads up to one version past the end, unchanged saves and rolled-back edits. Compare the loaded title as well as persisted state after every step. See [running the checks](../../spec/README.md#history-properties-and-mutations).

## Effects

Before adding the read command, the control passed and all four at_version body replacements survived. After adding it, the same control passed and the read result exposed all four replacements at step index 6 of case 0.

```sh
BUNDLE_FROZEN=1 ./bin/polyrun --suite history mutate --subject 'ActiveVersion::Revisions::HasRevisions::RevisionQueries#at_version' --workers 2
```

Both Ruby 4.0.2 and 3.4.13 passed 13 audit histories and 12 revision histories on SQLite. Seed 1729 covered 300 commands including 30 reads, 31 rollbacks, 28 unchanged saves and 54 expected rejections. All 20 generated changes to the four selected methods were detected after a passing control. Seed 42 passed 1600 commands with 200 expected rejections and 61 audit histories. The separate checkout lint run inspected 170 files without offenses and validated RBS.

```sh
BUNDLE_FROZEN=1 make test-history
RBENV_VERSION=3.4.13 BUNDLE_FROZEN=1 CI=true make test-history
BUNDLE_FROZEN=1 ./bin/polyrun --suite history property run --id revision_branch --cases 20 --steps 80 --seed 42
BUNDLE_FROZEN=1 ./bin/polyrun --suite history property run --id audit_replay --seed 42 --cases 60 --shrink
BUNDLE_FROZEN=1 RUBOCOP_CACHE_ROOT="$PWD/tmp/polyrun-331/rubocop" make lint
```

All five workers exited successfully for each matrix entry on PostgreSQL 18.1. The first Rails 7.2 attempt rejected the long encoded socket path in DATABASE_URL before loading any examples. The loop below used PGHOST for the private socket, PGUSER=postgres and the worker database names. Ruby 3.4 and TruffleRuby loaded the verified gem from temporary installation directories on GEM_PATH.

```sh
for item in 3.4.13:rails72 3.4.13:rails8ruby34 4.0.2:rails8ruby4 truffleruby-40.0.0:rails8truffleruby; do
  name=${item#*:}
  RBENV_VERSION=${item%:*} BUNDLE_FROZEN=1 BUNDLE_GEMFILE="$PWD/gemfiles/$name.gemfile" POLYRUN_COVERAGE_DISABLE=1 ./bin/polyrun parallel-rspec --workers 5 --merge-failures -- env -u DATABASE_URL bundle exec rspec
done
```

In a fresh copy using a short socket path and separate database names in polyrun.yml, make test passed both history checks and 985 RSpec examples with zero pending, failures or errors outside examples. Five new fragments gave 3266 of 3444 lines (94.83%). RuboCop skipped files under tmp, so the 170-file result above comes from the main checkout. Both report commands produced their requested files. The temporary server was stopped after testing.

```sh
BUNDLE_FROZEN=1 CI=true POLYRUN_COVERAGE=1 RUBOCOP_CACHE_ROOT="$dir/rubocop" make test
./bin/polyrun report-junit -i "tmp/rspec-*.json" -o coverage/junit-coverage.xml
./bin/polyrun report-coverage -i coverage/merged.json -o coverage --basename coverage --format json,lcov,cobertura,console,html
```

## Source

- [Registry metadata](https://rubygems.org/api/v2/rubygems/polyrun/versions/3.3.1.json)
- [Polyrun release notes](https://github.com/amkisko/polyrun.rb/blob/main/CHANGELOG.md)
- [Previous history checks](20261220092954_polyrun-history-checks.md)
- [Dependency checks](../dependencies/20261220092954_polyrun-upgrade.md)
