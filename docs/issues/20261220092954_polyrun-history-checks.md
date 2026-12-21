# History checks with Polyrun 3.3.0

## Participants

Andrei Makarov (@amkisko)

## Decisions

Use the experimental property runner in a separate SQLite suite. Share the expected branch and command execution with the database-backed RSpec traces. Keep the 44 hand-written mutations for changes the operator and method body generators do not express. See [running the checks](../../spec/README.md#history-properties-and-mutations).

## Effects

Polyrun 2.2.9 reported unknown command for property run. With 3.3.0 the old RSpec require failed. The suite now loads polyrun/rspec_support and lets RSpecSupport decide whether per-example quality collection is enabled. The development dependency and Rails demo test dependency use 3.3.0 as their floor. The runtime dependencies are unchanged.

Local checks on the working tree including pending history changes used these commands.

- BUNDLE_FROZEN=1 make test-history
- RBENV_VERSION=3.4.13 BUNDLE_FROZEN=1 CI=true make test-history

Both passed 13 audit histories and 12 revision histories. Seed 1729 exercised 300 transitions including 43 expected rejections. Both mutation runs detected all 16 generated edits. The reports recorded five new_title failures, six previous_title failures, one body failure and four cursor failures. These counts apply only to the three selected methods.

- ./bin/polyrun --suite history property run --id revision_branch --cases 20 --steps 80 --seed 42 passed 1600 transitions including 219 expected rejections.
- ./bin/polyrun --suite history property run --id audit_replay --cases 60 --shrink --seed 42 passed 61 histories including the explicit case.
- POLYRUN_COVERAGE_DISABLE=1 HISTORY_TRIPLES=1 bin/rspec spec/integration/revision_traces_spec.rb passed nine examples.
- bundle exec ruby usr/scripts/check_history_mutations.rb detected all 44 edits.
- RUBOCOP_CACHE_ROOT="$PWD/tmp/polyrun-upgrade/rubocop" make lint passed RuboCop on 170 files and RBS validation.

The four local matrix runs used the following loop with the PostgreSQL host in pg.yml set to a private socket. All five workers exited successfully for each combination. The host ran PostgreSQL 18. The CI service uses 16.

```sh
for item in 3.4.13:rails72 3.4.13:rails8ruby34 4.0.2:rails8ruby4 truffleruby-40.0.0:rails8truffleruby; do
  name=${item#*:}
  RBENV_VERSION=${item%:*} BUNDLE_FROZEN=1 BUNDLE_GEMFILE="$PWD/gemfiles/$name.gemfile" POLYRUN_COVERAGE_DISABLE=1 ./bin/polyrun -c tmp/polyrun-upgrade/pg.yml parallel-rspec --workers 5 --merge-failures
done
```

A fresh copy with the socket configuration at pg.yml avoided merging old local coverage fragments. The five RSpec JSON files reported 985 examples, zero failures, zero pending and zero errors outside examples. Line coverage was 3266 of 3444 lines (94.83%).

```sh
CI=true POLYRUN_COVERAGE=1 ./bin/polyrun -c pg.yml parallel-rspec --workers 5 --merge-failures -- bundle exec rspec --format documentation
./bin/polyrun report-junit -i "tmp/rspec-*.json" -o coverage/junit-coverage.xml
./bin/polyrun report-coverage -i coverage/merged.json -o coverage --basename coverage --format json,lcov,cobertura,console,html
```

## Next

Track the [Rails demo incompatibility and existing advisory matches](../dependencies/20261220092954_polyrun-upgrade.md) separately.

## Source

- [RubyGems version metadata](https://rubygems.org/api/v2/rubygems/polyrun/versions/3.3.0.json)
- [Quality commands](https://github.com/amkisko/polyrun.rb/blob/main/docs/QUALITY.md)
- [History properties](../../spec/properties/history.rb)
