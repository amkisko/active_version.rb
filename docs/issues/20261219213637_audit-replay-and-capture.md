# Audit replay, retention and callback capture

## Participants

Andrei Makarov (@amkisko)

## Decisions

Check the working tree at 0e5e5a5 including earlier local edits. Use disposable databases, synthetic values and ephemeral test keys. No application data, release or migrations. This pass covers Active Record callbacks, storage and readers. There is no user interface, device, model training or external service in this path.

Let S(i) be the title, body and status reloaded from the database after save i. For n saves and limit k, require the active versions to equal the integers from max(1, n - k + 1) through n. For each such i require all three readers, by version, by event time and from the event itself, to return S(i). Check after each save. The reference stores independent source snapshots and never folds the audit changes. The test assumes distinct event timestamps.

Six saves, three limits and four encodings give 128 retained snapshots and 384 reader comparisons. Include nil, false, empty and two-element arrays, nested values, a string and an unchanged field. Check that the first context survives. Separately require an excluded field to be independent of current source edits. A discarded prefix yields model defaults and the last matching event number.

For a merge of m events, require one target update and m - 1 marker updates. A short count or exception must leave the pre-merge rows intact. These counts do not detect a trigger that reports success while rewriting values. They do not reserve a version for delayed SQL.

## Effects

1. High impact, high confidence. Skipping the target update cleared the old changes and lost the only recorded body. Skipping the marker left a partial merge. Both adapters reproduced this with real triggers. An exception while encoding the marker also left a partial merge under silent handling. A savepoint and affected-row checks now cover both updates. Silent handling can keep the new event above the limit.
2. High impact, high confidence. Reading an event copied the current excluded body into a snapshot. Mutating a shared exclusion string or scoped list also allowed the next write to record an excluded body. Replay starts from model defaults. Public options readers and configuration inputs isolate strings and collections. Changing the options required application code. The tests show no external authorization bypass.
3. Medium impact, high confidence. Randomized ciphertext, a numbered provider and a custom JSON type left two active rows at a limit of one. Compare empty markers in SQL only for known encodings. Opaque storage requires O(n) reads and memory per compaction for n rows of this owner and can take quadratic work over repeated writes. Prior rows and metadata remain stored.
4. Medium impact, high confidence. The application setter ran twice. Replay now assigns stored columns via Active Record types. Rails 7.2 also wrapped the provider with a second serializer. Both Rails versions now decode through the named readers. Check bracket access to text columns before upgrading.
5. Medium impact, high confidence for malformed JSON at DEBUG. Parser messages reproduced fragments of synthetic input. Built-in JSON and YAML diagnostics now report the exception class. The default WARN level did not emit the test fragment. Application logs and custom providers are outside this result.

## Validation

Initially six of nine replay examples failed on each adapter. The expanded SQLite run failed 11 of 14. After the first fixes 98 SQLite and 127 PostgreSQL examples passed. The same PostgreSQL selection failed three times on Rails 7.2 before removing duplicate encoding, then passed all 127. Next, five of 26 failed on both adapters with skipped updates and shared options. The base reader still failed one of five isolation checks. Later four of 19 failed on the custom JSON type and discarded version. The first parallel run also saw those four failures while fixes were in progress. The final focused run passed 31 examples.

Active Record 8.1.3 with PostgreSQL 18.1 passed all 986 examples. SQLite ran 986 with 74 PostgreSQL skips and no failures. The Active Record 7.2 PostgreSQL subset passed 235 examples. Seeds 7, 42 and 71 each passed 118. Five parallel workers exited zero. The explicit merge of five fragments covered 3266 of 3444 lines (94.83 percent across 41 files). No skip_merge triggers remained in the test database.

All 44 mutation controls passed and all 44 corresponding mutations produced assertion failures. The first lint pass reported five correctable offenses. After fixes RuboCop inspected 168 files without offenses and RBS validation passed. Both gems verified with 78 paths. The original archive was 84992 bytes. The final archive including updated documentation was 85504 bytes. No dependency changes in this pass.

## Pressure checks

Ruby 4.0.2 on arm64 Darwin 24. Use in-memory SQLite. Warm up twice, then measure 20 batches per process. Capture includes source writes in the build stage. Counters in order are batch size, SELECTs, Ruby allocations, process CPU ms, wall ms, build p95 ms, insert p95 ms, SQLite bytes and process lifetime peak RSS bytes. No network or energy sample. Both stage tests returned [19,119]. A separate direct batch probe returned [5,20,35692,24.686,24.761,1.516,0.052,102400]. The two loads had median allocations of 35693 and 155995.

The profiler counts traced allocations by source line in one warmed batch with GC paused. Option array copies fell from 800 to 300 for 25 creates. It runs separately from the timing probe. Timing uses standard records. These measurements do not estimate encryption costs, remote latency or lock contention.

Use the corrected tree as control for each candidate. Require at least 200 fewer allocations than the last accepted median. Hold reads and batch size constant. Other median ceilings are 1.15 times the control sample maxima. Three fresh processes per trial. Each candidate ran 120 examples with 23 PostgreSQL skips and no failures. The first boolean is the focused test outcome and the last is acceptance. Revert rejected edits before continuing. These are local thresholds only.

```text
C control [25, 20, 159994, 112.514, 112.727, 7.9, 0.104, 258048, 74268672] [25, 20, 159994, 132.2477, 132.6203, 9.09075, 0.14145, 296755.19999999995, 85635072.0]
1 C objects 159794 read identity column settings internally
1 True [25, 20, 153993, 110.726, 111.173, 7.986, 0.152, 258048, 73400320] False
2 C objects 159794 read resolver directly
2 True [25, 20, 156993, 111.526, 111.648, 7.867, 0.098, 258048, 73695232] True
3 C objects 156793 read conditional callbacks together
3 True [25, 20, 150993, 108.792, 108.946, 7.442, 0.105, 258048, 73777152] True
4 C objects 150793 read storage choice directly
4 True [25, 20, 147994, 107.63, 107.834, 7.562, 0.101, 258048, 73744384] True
5 C objects 147794 read type override without copying unrelated keys
5 True [25, 20, 144994, 103.984, 104.337, 6.196, 0.108, 258048, 73334784] True
6 C objects 144794 use mapped changes symbol name
6 True [25, 20, 144492, 103.408, 103.56, 5.511, 0.143, 258048, 73498624] False
7 C objects 144794 use mapped uuid symbol name
7 True [25, 20, 144494, 105.718, 105.905, 5.903, 0.118, 258048, 73285632] True
8 C objects 144294 use mapped address symbol name
8 True [25, 20, 143994, 103.486, 103.633, 5.665, 0.099, 258048, 73416704] True
9 C objects 143794 skip absent comment mapping
9 True [25, 20, 143494, 104.344, 104.582, 5.55, 0.092, 258048, 73449472] True
10 C objects 143294 initialize action directly
10 True [25, 20, 143494, 103.294, 103.512, 5.743, 0.098, 258048, 73285632] False
11 C objects 143294 avoid primary key splat on single key
11 True [25, 20, 143493, 102.721, 102.903, 5.484, 0.09, 258048, 73400320] False
12 C objects 143294 skip mapping without customizations
12 True [25, 20, 143493, 103.778, 103.954, 5.324, 0.094, 258048, 73449472] False
```

Alternating five fresh processes per build gave 155995 to 143494 median allocations for 500 captures, about 8 percent fewer. SELECTs stayed at 20 and database bytes at 258048. Median build p95 fell from 7.867 to 7.239 ms with overlapping ranges. No general speed guarantee. A separate depth check at 1000 events instantiated 20000 dense and 60 retained records across 20 reads of each history.

```text
Before
[25, 20, 155995, 108.439, 108.595, 7.704, 0.118, 258048, 73875456]
[25, 20, 155995, 110.444, 110.63, 7.974, 0.192, 258048, 73728000]
[25, 20, 155995, 110.177, 110.436, 7.867, 0.107, 258048, 74285056]
[25, 20, 155994, 110.539, 110.695, 7.389, 0.112, 258048, 74121216]
[25, 20, 155995, 110.93, 111.194, 8.238, 0.1, 258048, 73760768]
After
[25, 20, 143495, 105.292, 105.443, 7.574, 0.087, 258048, 73383936]
[25, 20, 143493, 100.232, 100.365, 5.175, 0.094, 258048, 72957952]
[25, 20, 143494, 107.672, 107.981, 8.194, 0.109, 258048, 73891840]
[25, 20, 143495, 106.259, 106.488, 7.239, 0.108, 258048, 73580544]
[25, 20, 143493, 102.986, 103.202, 5.459, 0.091, 258048, 73580544]
```

## Reproduction

Use a disposable local cluster initialized under tmp/writers/data with the test database already created. Tests reset tables. Capture the original library and package before changing them. For the before profile, instrument the saved benchmark with the same profile block as the final one. The sample wrapper appends child RSS. The commands below include the focused regression checks and final validations. Keep the two library trees and run the timed comparison without other tests competing for CPU.

```sh
set -e
mkdir -p tmp/codecs tmp/replay/base/{spec/support,benchmarks}
cp -R lib tmp/replay/base/
cp spec/support/{database,models}.rb tmp/replay/base/spec/support
cp benchmarks/{pressure_probe,audit_batch,audit_depth}.rb tmp/replay/base/benchmarks
gem build active_version.gemspec --output tmp/replay/base.gem
cat >tmp/replay/sample <<'SH'
set -e
n=$1
shift
for i in 1 2 3; do
python3 -c 'import json,resource,subprocess,sys
row=json.loads(subprocess.check_output(["bundle","exec","ruby","benchmarks/audit_batch.rb",*sys.argv[1:]]))
print(json.dumps(row+[resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss*(1 if sys.platform=="darwin" else 1024)]))' "$n" "$@"
done
SH
sed 's@"benchmarks/@"tmp/replay/base/benchmarks/@' tmp/replay/sample >tmp/replay/old
bundle exec ruby tmp/replay/base/benchmarks/audit_batch.rb --self-test
bundle exec ruby tmp/replay/base/benchmarks/audit_depth.rb --self-test
bundle exec ruby tmp/replay/base/benchmarks/audit_batch.rb 5 --capture
sh tmp/replay/old 5 --capture >tmp/replay/light
sh tmp/replay/old 25 --capture >tmp/replay/hot
```

With the final files in place, run these checks from a fresh shell. The pressure trials used the same focused selection and three-process sample for each candidate.

```sh
set -e
cp benchmarks/audit_batch.rb tmp/replay/base/benchmarks/profile.rb
bundle exec ruby tmp/replay/base/benchmarks/profile.rb 25 --capture --profile >tmp/replay/profileBefore
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/audit_replay_codecs_spec.rb
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/{audit_replay_codecs,audit_projection}_spec.rb
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/{audit_replay_codecs,audit_projection,audit_payload_writers,audit_history,audit_batch_writers}_spec.rb
sh tmp/replay/sample 25 --capture
bundle exec ruby benchmarks/audit_batch.rb --self-test
bundle exec ruby benchmarks/audit_depth.rb --self-test
bundle exec ruby benchmarks/audit_batch.rb 25 --capture --profile >tmp/replay/profileAfter
sed 's/for i in 1 2 3/for i in 1/' tmp/replay/sample >tmp/replay/After
sed 's/for i in 1 2 3/for i in 1/' tmp/replay/old >tmp/replay/Before
for run in Before After After Before Before After After Before Before After; do
  sh tmp/replay/$run 25 --capture >>tmp/replay/check$run
done
bundle exec ruby benchmarks/audit_depth.rb 1000 --check
cat tmp/replay/profileAfter
HISTORY_TRIPLES=1 POLYRUN_COVERAGE_DISABLE=1 bin/rspec >tmp/replay/sqlite 2>&1
bundle exec ruby usr/scripts/check_history_mutations.rb >tmp/replay/mutants 2>&1
RUBOCOP_CACHE_ROOT=tmp/replay/rubocop make lint >tmp/replay/lint 2>&1
bundle exec rbs validate >tmp/replay/rbs 2>&1
gem build active_version.gemspec --output tmp/replay/final.gem
bundle exec ruby -rrubygems/package -e 'ARGV.each { |f| package = Gem::Package.new(f); package.verify; files = package.spec.files; abort unless files.include?("lib/active_version/identity.rb") && files.none? { |name| name.start_with?("benchmarks/", "tmp/") }; abort if f.end_with?("/final.gem") && !files.include?("lib/active_version/history_sql.rb"); p [f, File.size(f), files.size] }' tmp/replay/{base,final}.gem
git diff --check
```

```sh
set -e
export PGHOST="$PWD/tmp/codecs" PGPORT=55454 PGUSER=postgres TEST_DB_NAME=active_version_test POLYRUN_COVERAGE_DISABLE=1
pg_ctl -D tmp/writers/data -l "$PWD/tmp/replay/server.log" -o "-h '' -k $PWD/tmp/codecs -p 55454" -w start
psql -d active_version_test -Atc 'show server_version'
bundle exec rspec spec/integration/{audit_replay_codecs,audit_combiner,audit_projection,audit_history,configurable_identity,jsonb_audit_payload,audit_payload_writers,history_codecs}_spec.rb
BUNDLE_GEMFILE=gemfiles/rails72.gemfile bundle exec rspec spec/integration/{audit_replay_codecs,audit_combiner,audit_projection,audit_history,configurable_identity,jsonb_audit_payload,audit_payload_writers,history_codecs}_spec.rb
HISTORY_TRIPLES=1 BUNDLE_GEMFILE=gemfiles/rails72.gemfile bundle exec rspec spec/integration/{audit_replay_codecs,audit_combiner,configurable_identity,audit_history,history_codecs,audit_payload_writers,revision_writers,audit_projection,table_storage_without_changes_column,jsonb_audit_payload,history_identity_writers,audit_batch_writers,revision_traces}_spec.rb spec/active_version/error_handling_spec.rb >tmp/replay/pg72final 2>&1
for seed in 7 42 71; do
  bundle exec rspec spec/integration/{audit_replay_codecs,audit_combiner,history_codecs,audit_payload_writers,history_identity_writers,audit_projection,revision_writers}_spec.rb --order rand:$seed >tmp/replay/seed$seed 2>&1
done
HISTORY_TRIPLES=1 bundle exec rspec >tmp/replay/finalpg 2>&1
unset TEST_DB_NAME POLYRUN_COVERAGE_DISABLE HISTORY_TRIPLES
POLYRUN_COVERAGE=1 ./bin/polyrun parallel-rspec --workers 5 --merge-failures -- env -u DATABASE_URL bundle exec rspec >tmp/replay/parallel 2>&1
./bin/polyrun merge-coverage -i 'coverage/polyrun-fragment-worker*.json' -o tmp/replay/merged.json --format json,cobertura,console >tmp/replay/mergedlog 2>&1
psql -d active_version_test -Atc "select count(*) from pg_trigger where tgname = 'skip_merge'"
pg_ctl -D tmp/writers/data -m fast -w stop
```

## Next

Review existing rows for loss, exclusions and plaintext under application policy. Check existing debug logs. No history was rewritten. Measure long encrypted histories with application codecs. A bounded scan would need a reliable way to distinguish earlier marked rows from active events, including interrupted and legacy merges. Caller coordination still spans SQL generation, execution and commit.

## Source

- docs/changelogs/20261219213637_audit-replay-and-capture.md
- docs/issues/20261219212053_history-column-codecs.md
- spec/integration/audit_replay_codecs_spec.rb
- spec/integration/audit_projection_spec.rb
- usr/scripts/check_history_mutations.rb
- benchmarks/audit_batch.rb
- benchmarks/audit_depth.rb
