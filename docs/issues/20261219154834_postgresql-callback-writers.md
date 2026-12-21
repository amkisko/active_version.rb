# PostgreSQL callback writers and notification identity

## Participants

Andrei Makarov (@amkisko)

## Decisions

Test the working tree at 0e5e5a5 including earlier uncommitted changes. A version count alone cannot show whether two writes compose. Use the actual committed version order for the oracle. Read persisted values under the source lock, leave the editor's object intact and clear the shared values on every exit from the save or destroy. Keep RFC-0007 caller coordination for detached SQL. No new dependency, schema migration or history rewrite.

For a source starting at x0 with n distinct title assignments, let (a_i, b_i) be update i in increasing audit version order, and r_i be revision i. Require a_1 = r_1 = x0. For every i > 1, require a_i = r_i = b_(i-1). The final stored title must equal b_n. The multiset of b_i must equal the submitted titles. Check both version ranges separately. This oracle assumes a single stable identity per source, no compaction, no debounce and both histories enabled.

For each of 20 rounds, all w workers load the same old value before any writes. Each assignment is unique. If every update records the originally loaded value, exactly w - 1 old values per round are wrong in each history. Independent rows and one writer are controls. The integration examples also force an actual lock dependency with pg_blocking_pids. These are bounded observations at READ COMMITTED.

## Effects

1. High impact, high confidence. At four writers all three initial runs had 60 broken pairs and 60 stale snapshots across 80 updates despite contiguous versions and the correct final title. The forced wait gave A to B then A to C. Locking the projected fields and using the stored preimage produced A to B then B to C. The final eight-writer comparison removed 140 mismatches per history in each run. Single and independent controls had zero throughout.
2. High impact, high confidence. A stale destroy and a pending unsaved edit could both put the wrong value into history. The first fix still lost an unloaded status and copied a stale mirror title. The locked read now supplies omitted physical snapshot fields and unchanged eligible mirror fields. Apply filters and masks before writing. Without PostgreSQL locks, discard unsaved destroy input using Active Record dirty tracking. This does not protect another adapter against a concurrent commit.
3. High impact, high confidence. A custom external key equal to a peer's primary key delivered that peer to an audit subscriber. The regression uses two synthetic rows. Audit events and reconstruction resolve declared source columns and do not guess an inverse for callables. Remove only the final audit suffix when inferring the source name. Retrying association setup for all models caused 14 SQLite and 15 PostgreSQL failures including unwanted validations. Reverted that approach. Register the inverse for a named custom key on its own destination, respecting existing associations.
4. Medium impact, high confidence. A synchronous listener raising NameError received one audit four times or one revision twice. Restrict fallback handling to version lookup. The event tests check delivery count and rollback. Without listeners a previously unconditional full source read disappeared. The test scopes subscriptions and measures one source read for the standard dual callback update.

## Measurements

Ruby 4.0.2, arm64 Darwin 24, Active Record 8.1.3, PostgreSQL 18.1, local Unix socket. Network is out of scope. Use three fresh processes per case. Medians below compare the same final meter on a saved copy of the initial library and on the final library. Diagnostic mode permits preimage mismatches only. The default probe fails on either mismatch.

- Four writers on one row, 80 updates. Worker SELECTs fell from 320 to 240 and Ruby allocations from 123778 to 114915. Client CPU moved from 124.055 to 110.813 ms and elapsed time from 143.019 to 127.978 ms. Median run p95 for lock SQL, the interval from query completion to COMMIT start and the complete update moved from 4.345, 1.525 and 6.971 ms to 4.029, 1.354 and 6.063 ms. Relation storage was 352256 bytes in both. Client peak RSS rose from 73957376 to 74448896 bytes.
- Eight writers on one row, 160 updates. SELECTs fell from 640 to 480. Median run p95 update time moved from 13.692 to 12.516 ms. Lock SQL p95 rose from 4.029 ms at four writers to 9.514 ms at eight after the fix. At one writer the median post-lock interval increased from 1.746 to 1.849 ms. Treat timings as local samples.
- The separate observation run found 60 waiting lock samples per process at four writers. The median of maximum observed wait ages moved from 1.119 to 1.276 ms. This is a sample about 1 ms after dispatch in each round. The lock SQL interval includes scheduling and statement execution. The post-lock interval is a lower bound on holding time. Neither measures exact server lock duration.
- The transfer run checked a two-row six-byte fixture including NULL. Returned worker rows fell from 480 to 400 and field bytes from 5524 to 1218. These are PG result field lengths before type conversion, excluding protocol framing, outgoing SQL and coordinator reads. TracePoint and wait observation run separately from timing comparisons.
- Sum of per-worker backend CPU deltas moved from 20 to 30 ms at four writers and 50 to 60 ms at eight. The sample granularity of ps was about 10 ms per process. Zeros can reflect rounding. No server CPU saving established. At four writers summed endpoint RSS moved from 62210048 to 61915136 bytes. Shared pages can be counted repeatedly. Background processes and the coordinator backend are excluded. CPU is a work proxy. Energy was not measured.

## Pressure loop

The stage calibration returned 19, 119 and 219 before the baseline and again before the final comparison. The first correction fixed continuity while retaining 320 SELECTs. After removing the unused notification lookup, run 12 isolated trials on the four-writer workload. For every trial the primary target was median Ruby allocations at least one below the last accepted median. Start at 116031. Require all 82 focused tests and three clean runs. Other fixed median limits were 240 SELECTs, 155 ms client CPU, 185 ms wall, p95 stages 7.3, 2.52 and 10.61 ms, 80 ms worker backend CPU, summed backend start and end RSS 68000000 and 72000000 bytes, 352256 relation bytes and 86000000 client peak bytes.

Keep trials 1, 3, 4, 5 and 6. Reject 2 and 12 on p95 update, 7 on CPU and wall, 8 on wall and storage, 9 on wall and two p95 stages, and 10 on wall. Trial 11 passed by a single object and was discarded as noise. No threshold was widened. The final meter separates the workload and observer helpers, adding a few allocations. Compare only like meters. Tighten the four-writer allocation target for the next local run to 115000, with the same correctness requirements. There is no portable CI timing threshold here.

## Reproduction and checks

Use a disposable local cluster and a fresh checkout of each library state with the same benchmark. The base path below holds the working copy saved before implementation, including the previous changes. The packaged gem excludes this directory. The PostgreSQL test suite resets test tables. Run it separately from the pressure probe.

```sh
mkdir -p tmp/contend/base
cp -R lib tmp/contend/base/
gem build active_version.gemspec --output tmp/contend/base.gem
pg_ctl -D tmp/writers/data -l "$PWD/tmp/contend/server.log" -o "-h '' -k $PWD/tmp/contend -p 55450" -w start
export PGHOST="$PWD/tmp/contend" PGPORT=55450 PGUSER=postgres TEST_DB_NAME=active_version_test POLYRUN_COVERAGE_DISABLE=1
bundle exec ruby benchmarks/postgresql_writers.rb --self-test
bundle exec rspec spec/integration/{audit_batch_writers,audit_callbacks}_spec.rb
bundle exec rspec spec/integration/{audit_batch_writers,audit_callbacks,audit_projection,revision_boundaries,revision_writers,revision_navigation_writers,configurable_identity,table_storage_without_changes_column,jsonb_audit_payload,custom_fields}_spec.rb
bundle exec rspec spec/integration/{audit_batch_writers,table_storage_without_changes_column}_spec.rb
bundle exec rspec spec/integration/{audit_callbacks,configurable_identity,table_storage_without_changes_column}_spec.rb
bundle exec rspec spec/integration/{audit_batch_writers,audit_callbacks,audit_projection,table_storage_without_changes_column,revision_writers}_spec.rb
bundle exec rspec spec/integration/{audit_batch_writers,audit_callbacks,audit_projection,revision_boundaries,revision_writers,revision_navigation_writers,configurable_identity,table_storage_without_changes_column,jsonb_audit_payload,custom_fields}_spec.rb spec/active_version/{audits/audit_record,instrumentation}_spec.rb
HISTORY_TRIPLES=1 BUNDLE_GEMFILE=gemfiles/rails72.gemfile bundle exec rspec spec/integration/{audit_batch_writers,audit_callbacks,audit_projection,revision_boundaries,revision_writers,revision_navigation_writers,configurable_identity,table_storage_without_changes_column,jsonb_audit_payload,custom_fields}_spec.rb spec/active_version/{audits/audit_record,instrumentation}_spec.rb
HISTORY_TRIPLES=1 bundle exec rspec
```

The initial callback runs failed 9 of 50 then 10 of 51 examples. The first correction passed 122. The next two probes failed 3 of 30 and 2 of 39. The final focused sets passed 166 each on Active Record 8.1.3 and 7.2.3.2. The 8.1.3 full run passed all 889 examples with the optional command triples enabled.

The following is the sample wrapper used at tmp/contend/sample. Each child has a fresh parent so peak RSS is process_lifetime. The oldsample copy uses tmp/contend/base/benchmarks/postgresql_writers.rb.

```sh
set -e
n=$1
shift
for i in 1 2 3; do
python3 -c 'import json,resource,subprocess,sys
row=json.loads(subprocess.check_output(["bundle","exec","ruby","benchmarks/postgresql_writers.rb",*sys.argv[1:]]))
print(json.dumps(row+[resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss*(1 if sys.platform=="darwin" else 1024)]))' "$n" "$@"
done
```

```sh
sh tmp/contend/sample 1
sh tmp/contend/sample 4 --diagnose
sh tmp/contend/sample 4 --independent
sh tmp/contend/sample 4 --diagnose --observe
sh tmp/contend/sample 4
mkdir -p tmp/contend/base/{spec/support,benchmarks}
cp spec/support/{database,models}.rb tmp/contend/base/spec/support
cp benchmarks/{pressure_probe,postgresql_writers}.rb tmp/contend/base/benchmarks
sed 's@"benchmarks/@"tmp/contend/base/benchmarks/@' tmp/contend/sample >tmp/contend/oldsample
set -e
bundle exec ruby tmp/contend/base/benchmarks/postgresql_writers.rb --self-test
bundle exec ruby benchmarks/postgresql_writers.rb --self-test
for case_name in single hot separate observe stress transfer; do
  case "$case_name" in
    single) set -- 1 ;;
    hot) set -- 4 ;;
    separate) set -- 4 --independent ;;
    observe) set -- 4 --observe ;;
    stress) set -- 8 ;;
    transfer) set -- 4 --transfer ;;
  esac
  sh tmp/contend/oldsample "$@" --diagnose >tmp/contend/${case_name}Before
  sh tmp/contend/sample "$@" >tmp/contend/${case_name}After
  tail -1 tmp/contend/${case_name}After
done
psql -d active_version_test -Atc "select count(*) from pg_namespace where nspname ~ '^av_writers_[0-9a-f]{12}$'"
set -e
for seed in 7 42 71; do bundle exec rspec spec/integration/{audit_batch_writers,audit_callbacks,configurable_identity,table_storage_without_changes_column}_spec.rb --order rand:$seed >tmp/contend/seed$seed 2>&1; grep 'examples,' tmp/contend/seed$seed; done
unset TEST_DB_NAME POLYRUN_COVERAGE_DISABLE HISTORY_TRIPLES
POLYRUN_COVERAGE=1 ./bin/polyrun parallel-rspec --workers 5 --merge-failures -- env -u DATABASE_URL bundle exec rspec >tmp/contend/parallel 2>&1
./bin/polyrun merge-coverage -i 'coverage/polyrun-fragment-worker*.json' -o tmp/contend/merged.json --format json,cobertura,console >tmp/contend/mergedlog 2>&1
tail -3 tmp/contend/mergedlog
pg_ctl -D tmp/writers/data -m fast -w stop
```

Each random order passed 69 examples. All five workers exited successfully. The worker-only coverage merge reported 3232 of 3421 lines across 40 files (94.48 percent). The schema check returned zero. The server stopped.

With PostgreSQL connection variables unset, run the SQLite and packaging checks.

```sh
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/audit_callbacks_spec.rb -e 'unsaved fields'
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/{audit_callbacks,configurable_identity}_spec.rb
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/audit_callbacks_spec.rb -e 'does not deliver'
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/configurable_identity_spec.rb -e 'custom audit'
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/configurable_identity_spec.rb spec/active_version/{callback_control,audits/callback_ordering,audits/audit_record,query,error_handling}_spec.rb
POLYRUN_COVERAGE_DISABLE=1 HISTORY_TRIPLES=1 bin/rspec
bundle exec ruby usr/scripts/check_history_mutations.rb
RUBOCOP_CACHE_ROOT=tmp/contend/rubocop make lint
gem build active_version.gemspec --output tmp/contend/final.gem
bundle exec ruby -rrubygems/package -e 'ARGV.each { |f| package = Gem::Package.new(f); package.verify; files = package.spec.files; abort unless files.include?("lib/active_version/identity.rb") && files.none? { |name| name.start_with?("benchmarks/", "tmp/") }; p [f, File.size(f), files.size] }' tmp/contend/{base,final}.gem
git diff --check
```

The destroy, notification and inverse checks each failed before their respective fixes. The narrowed association implementation passed 73 focused examples. The final SQLite run had 889 examples, zero failures and 57 PostgreSQL skips. All 21 mutations were detected after passing controls. RuboCop inspected 160 files with no offenses. RBS and whitespace checks passed. Both gems verified at 77 paths each. Compressed bytes grew from 82432 to 83456. No UI changed.

## Raw samples

Each row gives writers, distinct rows, broken audit pairs, broken snapshots, worker SELECTs, client allocations, client CPU ms, wall ms, p95 lock SQL ms, p95 post-lock interval ms, p95 update ms, backend CPU ms, summed backend RSS bytes before and after, relation bytes, sampled waits, maximum sampled age ms or null, optional transfer rows and field bytes, then client peak RSS bytes. Client CPU, wall and objects include coordinator loading. The warmup, verification and ps calls are outside the timed interval. Relation sizes include warmup records, indexes and other fixture tables.

```text
single0
[1, 1, 0, 0, 80, 31035, 29.767, 35.622, 0.089, 1.676, 2.196, 0, 15138816, 15630336, 294912, 0, null, 70074368]
[1, 1, 0, 0, 80, 31035, 29.788, 35.581, 0.071, 1.723, 2.403, 0, 15171584, 15712256, 294912, 0, null, 70008832]
[1, 1, 0, 0, 80, 31035, 30.532, 36.827, 0.101, 1.545, 2.496, 0, 15253504, 15712256, 294912, 0, null, 70025216]
hot0
[4, 1, 60, 60, 320, 123773, 126.181, 145.092, 4.417, 1.535, 7.082, 30, 58687488, 61882368, 352256, 0, null, 74252288]
[4, 1, 60, 60, 320, 123773, 124.616, 142.552, 4.453, 1.553, 6.942, 30, 58671104, 61505536, 352256, 0, null, 74334208]
[4, 1, 60, 60, 320, 123775, 127.176, 147.288, 4.848, 1.687, 7.383, 10, 58540032, 61603840, 352256, 0, null, 74121216]
separate0
[4, 4, 0, 0, 320, 123771, 146.125, 141.925, 0.9, 6.146, 7.931, 30, 58540032, 61325312, 352256, 0, null, 74039296]
[4, 4, 0, 0, 320, 123771, 144.508, 139.78, 0.818, 6.295, 8.336, 20, 58916864, 61669376, 352256, 0, null, 74252288]
[4, 4, 0, 0, 320, 123771, 141.075, 137.288, 0.757, 5.619, 7.599, 30, 58441728, 61276160, 352256, 0, null, 73957376]
observe0
[4, 1, 60, 60, 320, 124573, 120.589, 137.504, 4.147, 1.437, 6.447, 20, 58769408, 61947904, 352256, 60, 2.332, 74219520]
[4, 1, 60, 60, 320, 124574, 120.596, 137.874, 4.316, 1.465, 6.692, 30, 58408960, 61587456, 352256, 60, 1.112, 74186752]
[4, 1, 60, 60, 320, 124574, 130.837, 151.412, 4.983, 1.904, 8.504, 30, 58621952, 61800448, 352256, 60, 1.048, 74088448]
hot1
[4, 1, 0, 0, 320, 123131, 135.626, 156.801, 5.495, 1.785, 8.031, 30, 58490880, 61751296, 352256, 0, null, 74301440]
[4, 1, 0, 0, 320, 123131, 133.738, 156.375, 5.424, 2.153, 7.933, 0, 58638336, 61833216, 352256, 0, null, 74203136]
[4, 1, 0, 0, 320, 123131, 135.673, 155.659, 5.229, 1.666, 7.723, 30, 58212352, 61407232, 352256, 0, null, 74301440]
start
[4, 1, 0, 0, 240, 116110, 138.771, 168.624, 6.27, 2.183, 9.218, 20, 58654720, 61636608, 352256, 0, null, 74334208]
[4, 1, 0, 0, 240, 116111, 119.264, 137.688, 4.374, 1.535, 6.553, 30, 58867712, 61997056, 352256, 0, null, 74301440]
[4, 1, 0, 0, 240, 116110, 122.151, 141.833, 4.605, 1.661, 6.953, 30, 58114048, 61407232, 352256, 0, null, 74399744]
corrected
[4, 1, 0, 0, 240, 116031, 153.89, 184.058, 6.324, 2.32, 9.827, 10, 58949632, 62242816, 352256, 0, null, 74317824]
[4, 1, 0, 0, 240, 116032, 150.281, 190.485, 6.06, 2.217, 9.589, 20, 58884096, 61816832, 352256, 0, null, 74416128]
[4, 1, 0, 0, 240, 116030, 150.212, 179.757, 6.003, 2.105, 8.944, 20, 58130432, 61227008, 352256, 0, null, 74448896]
1 objects 116030 skip duplicating fresh attributes
[4, 1, 0, 0, 240, 115953, 137.315, 162.768, 5.095, 1.82, 8.165, 20, 59359232, 62406656, 417792, 0, null, 74596352]
[4, 1, 0, 0, 240, 115951, 141.86, 168.722, 5.569, 1.896, 8.442, 0, 59228160, 62226432, 352256, 0, null, 74268672]
[4, 1, 0, 0, 240, 115954, 147.976, 187.092, 6.287, 2.528, 9.517, 20, 58507264, 61554688, 352256, 0, null, 74285056]
2 objects 115952 use fresh hash returned by except
[4, 1, 0, 0, 240, 115871, 138.973, 181.738, 5.727, 2.288, 11.112, 0, 57933824, 61030400, 352256, 0, null, 74268672]
[4, 1, 0, 0, 240, 115870, 148.922, 238.871, 13.841, 7.155, 24.219, 30, 58998784, 61964288, 352256, 0, null, 74530816]
[4, 1, 0, 0, 240, 115870, 147.309, 180.413, 5.886, 2.008, 8.807, 10, 58818560, 62062592, 352256, 0, null, 74072064]
3 objects 115952 scalar predicate for a simple primary key
[4, 1, 0, 0, 240, 115712, 149.467, 176.786, 5.886, 2.086, 8.89, 20, 58359808, 61669376, 352256, 0, null, 74498048]
[4, 1, 0, 0, 240, 115711, 143.804, 176.422, 6.2, 2.027, 9.409, 20, 58130432, 61292544, 352256, 0, null, 73678848]
[4, 1, 0, 0, 240, 115711, 134.917, 176.764, 6.273, 4.652, 11.437, 10, 58998784, 62111744, 352256, 0, null, 74366976]
4 objects 115710 skip filtering empty readonly set
[4, 1, 0, 0, 240, 115392, 150.783, 181.766, 5.931, 2.026, 9.042, 10, 58867712, 62029824, 352256, 0, null, 74448896]
[4, 1, 0, 0, 240, 115391, 133.727, 174.135, 6.336, 3.02, 10.899, 10, 59047936, 62144512, 352256, 0, null, 74170368]
[4, 1, 0, 0, 240, 115392, 145.192, 171.013, 5.512, 1.974, 8.226, 0, 59228160, 62324736, 352256, 0, null, 74678272]
5 objects 115391 reuse immutable SQL lock literal
[4, 1, 0, 0, 240, 115070, 139.467, 167.279, 5.36, 1.879, 8.06, 10, 59031552, 62177280, 352256, 0, null, 74252288]
[4, 1, 0, 0, 240, 115071, 140.202, 167.096, 5.543, 1.876, 8.142, 10, 59080704, 62357504, 352256, 0, null, 74055680]
[4, 1, 0, 0, 240, 115072, 146.608, 181.952, 5.765, 1.891, 8.56, 20, 59047936, 61997056, 352256, 0, null, 74039296]
6 objects 115070 reuse immutable audit writer literals
[4, 1, 0, 0, 240, 114912, 141.373, 167.803, 5.466, 1.838, 8.247, 10, 59129856, 62226432, 352256, 0, null, 74465280]
[4, 1, 0, 0, 240, 114911, 143.262, 171.475, 5.651, 1.97, 8.39, 20, 58802176, 62029824, 352256, 0, null, 74350592]
[4, 1, 0, 0, 240, 114910, 135.418, 182.742, 6.239, 2.192, 10.893, 0, 59424768, 62504960, 434176, 0, null, 73908224]
7 objects 114910 copy identity without intermediate hash
[4, 1, 0, 0, 240, 114831, 157.061, 191.298, 6.833, 2.336, 10.349, 10, 59162624, 62210048, 352256, 0, null, 74088448]
[4, 1, 0, 0, 240, 114830, 149.123, 179.112, 5.996, 1.998, 9.039, 20, 58933248, 62291968, 352256, 0, null, 74350592]
[4, 1, 0, 0, 240, 114831, 161.322, 202.956, 6.641, 2.451, 12.004, 20, 59408384, 62652416, 352256, 0, null, 74366976]
8 objects 114910 reuse immutable change filter literals
[4, 1, 0, 0, 240, 114830, 150.09, 190.104, 5.934, 2.135, 9.497, 20, 59211776, 62259200, 360448, 0, null, 74448896]
[4, 1, 0, 0, 240, 114830, 139.766, 178.437, 6.685, 2.239, 9.558, 10, 59932672, 62816256, 442368, 0, null, 74285056]
[4, 1, 0, 0, 240, 114831, 140.004, 185.763, 6.294, 2.112, 10.326, 0, 59392000, 62734336, 352256, 0, null, 74170368]
9 objects 114910 skip intersecting a covered projection
[4, 1, 0, 0, 240, 114831, 155.101, 211.801, 7.841, 3.497, 12.729, 20, 59441152, 62619648, 352256, 0, null, 74629120]
[4, 1, 0, 0, 240, 114830, 154.479, 198.917, 6.786, 2.823, 10.776, 20, 59244544, 62619648, 360448, 0, null, 74366976]
[4, 1, 0, 0, 240, 114832, 152.381, 188.541, 6.531, 2.373, 9.555, 20, 59392000, 62586880, 352256, 0, null, 74186752]
10 objects 114910 use block zip without array of pairs
[4, 1, 0, 0, 240, 114590, 146.943, 176.844, 5.934, 1.969, 8.694, 20, 59031552, 62324736, 352256, 0, null, 74350592]
[4, 1, 0, 0, 240, 114590, 156.948, 198.348, 6.849, 2.291, 10.284, 20, 59195392, 62308352, 352256, 0, null, 74776576]
[4, 1, 0, 0, 240, 114590, 151.674, 189.684, 6.591, 2.428, 9.83, 10, 59457536, 62554112, 352256, 0, null, 74104832]
11 objects 114910 avoid discarded initial revision column lookup
[4, 1, 0, 0, 240, 114911, 139.387, 176.185, 5.898, 1.983, 8.969, 10, 59539456, 62603264, 352256, 0, null, 74629120]
[4, 1, 0, 0, 240, 114910, 128.935, 167.083, 5.392, 2.23, 8.957, 0, 59473920, 62619648, 352256, 0, null, 74252288]
[4, 1, 0, 0, 240, 114910, 147.733, 188.36, 5.891, 2.286, 9.407, 10, 59392000, 62488576, 352256, 0, null, 74186752]
12 objects 114909 skip duplicate payload filtering for locked physical snapshot
[4, 1, 0, 0, 240, 113228, 133.418, 169.196, 5.221, 2.05, 11.038, 30, 58195968, 61292544, 352256, 0, null, 73891840]
[4, 1, 0, 0, 240, 113229, 150.997, 190.769, 6.611, 2.326, 11.519, 30, 59801600, 62996480, 442368, 0, null, 73809920]
[4, 1, 0, 0, 240, 113228, 129.937, 155.547, 5.094, 1.852, 7.926, 20, 59211776, 62177280, 352256, 0, null, 74104832]
single Before
[1, 1, 0, 0, 80, 31039, 30.281, 36.852, 0.057, 1.812, 2.463, 0, 15482880, 15974400, 294912, 0, null, 69844992]
[1, 1, 0, 0, 80, 31039, 30.027, 36.365, 0.081, 1.746, 2.321, 0, 15335424, 15941632, 294912, 0, null, 70074368]
[1, 1, 0, 0, 80, 31039, 28.913, 34.693, 0.05, 1.434, 2.334, 0, 15482880, 15925248, 294912, 0, null, 69894144]
single After
[1, 1, 0, 0, 60, 28896, 29.548, 35.426, 0.059, 1.836, 2.296, 0, 15384576, 15908864, 294912, 0, null, 69828608]
[1, 1, 0, 0, 60, 28896, 30.135, 35.719, 0.058, 1.973, 2.36, 0, 15450112, 15941632, 294912, 0, null, 69763072]
[1, 1, 0, 0, 60, 28896, 30.101, 36.129, 0.061, 1.849, 2.322, 0, 15417344, 15925248, 294912, 0, null, 69795840]
separate Before
[4, 4, 0, 0, 320, 123776, 140.294, 136.539, 0.799, 6.441, 8.337, 30, 59129856, 62062592, 352256, 0, null, 74350592]
[4, 4, 0, 0, 320, 123775, 141.279, 137.603, 0.758, 5.969, 7.825, 30, 59097088, 61767680, 352256, 0, null, 74235904]
[4, 4, 0, 0, 320, 123777, 141.763, 137.438, 0.794, 7.543, 9.174, 30, 59424768, 62160896, 352256, 0, null, 74072064]
separate After
[4, 4, 0, 0, 240, 114915, 138.41, 133.445, 0.737, 5.186, 6.816, 30, 58621952, 61325312, 352256, 0, null, 74022912]
[4, 4, 0, 0, 240, 114916, 136.957, 132.918, 0.724, 5.207, 6.994, 30, 59326464, 62078976, 352256, 0, null, 74104832]
[4, 4, 0, 0, 240, 114915, 135.884, 132.354, 0.708, 5.195, 7.359, 30, 58703872, 61489152, 352256, 0, null, 74334208]
hot Before
[4, 1, 60, 60, 320, 123775, 120.609, 138.212, 4.208, 1.5, 6.63, 30, 58900480, 62160896, 352256, 0, null, 73957376]
[4, 1, 60, 60, 320, 123779, 124.68, 143.093, 4.516, 1.525, 7.104, 20, 58982400, 62210048, 352256, 0, null, 74334208]
[4, 1, 60, 60, 320, 123778, 124.055, 143.019, 4.345, 1.709, 6.971, 20, 59228160, 62242816, 352256, 0, null, 73957376]
hot After
[4, 1, 0, 0, 240, 114915, 110.714, 127.978, 3.978, 1.333, 5.987, 30, 58982400, 62013440, 352256, 0, null, 74465280]
[4, 1, 0, 0, 240, 114915, 111.104, 128.513, 4.075, 1.401, 6.166, 30, 58818560, 61915136, 352256, 0, null, 74104832]
[4, 1, 0, 0, 240, 114915, 110.813, 127.936, 4.029, 1.354, 6.063, 30, 58671104, 61800448, 352256, 0, null, 74448896]
stress Before
[8, 1, 140, 140, 640, 247433, 234.112, 269.867, 9.951, 1.69, 13.037, 70, 114835456, 122978304, 507904, 0, null, 75284480]
[8, 1, 140, 140, 640, 247432, 243.181, 281.938, 10.468, 1.51, 14.104, 50, 116801536, 124928000, 507904, 0, null, 75350016]
[8, 1, 140, 140, 640, 247432, 243.566, 281.172, 10.551, 1.525, 13.692, 50, 117342208, 125239296, 507904, 0, null, 75268096]
stress After
[8, 1, 0, 0, 480, 229604, 227.854, 262.337, 9.497, 1.433, 12.409, 60, 117063680, 125059072, 507904, 0, null, 75038720]
[8, 1, 0, 0, 480, 229604, 230.271, 265.775, 9.707, 1.529, 12.661, 70, 116129792, 123846656, 507904, 0, null, 75431936]
[8, 1, 0, 0, 480, 229605, 226.31, 260.479, 9.514, 1.499, 12.516, 50, 117227520, 125124608, 507904, 0, null, 75530240]
observe Before
[4, 1, 60, 60, 320, 124577, 141.177, 164.123, 5.677, 1.998, 8.972, 10, 59113472, 62373888, 352256, 60, 1.055, 73973760]
[4, 1, 60, 60, 320, 124577, 127.013, 145.394, 4.582, 1.664, 7.279, 20, 59277312, 62619648, 352256, 60, 1.119, 74039296]
[4, 1, 60, 60, 320, 124578, 122.761, 141.226, 4.591, 1.576, 7.281, 20, 59031552, 62177280, 352256, 60, 1.133, 74170368]
observe After
[4, 1, 0, 0, 240, 115716, 114.019, 130.577, 4.142, 1.385, 6.949, 30, 58425344, 61554688, 352256, 60, 1.276, 74383360]
[4, 1, 0, 0, 240, 115718, 113.396, 129.687, 4.088, 1.428, 6.109, 30, 58458112, 61685760, 352256, 60, 1.265, 74399744]
[4, 1, 0, 0, 240, 115717, 114.312, 131.197, 4.178, 1.459, 6.249, 30, 59375616, 62504960, 352256, 60, 1.302, 74399744]
transfer Before
[4, 1, 60, 60, 320, 126976, 118.233, 135.784, 4.296, 1.502, 6.821, 30, 59326464, 62488576, 352256, 0, null, 480, 5524, 73924608]
[4, 1, 60, 60, 320, 126977, 120.017, 138.263, 4.22, 1.466, 6.769, 30, 59572224, 62455808, 352256, 0, null, 480, 5531, 74219520]
[4, 1, 60, 60, 320, 126978, 121.148, 139.532, 4.513, 1.548, 7.149, 10, 59441152, 62586880, 352256, 0, null, 480, 5524, 74268672]
transfer After
[4, 1, 0, 0, 240, 117796, 112.781, 129.974, 4.014, 1.408, 6.457, 20, 59408384, 62619648, 352256, 0, null, 400, 1218, 74350592]
[4, 1, 0, 0, 240, 117796, 115.411, 133.613, 4.699, 1.684, 7.402, 30, 59326464, 62750720, 352256, 0, null, 400, 1218, 74334208]
[4, 1, 0, 0, 240, 117795, 114.076, 131.453, 4.136, 1.422, 6.572, 30, 59064320, 62291968, 352256, 0, null, 400, 1218, 74416128]
```

## Next

Measure lock waits with a remote database and wider payloads before extrapolating. Check application-specific identity uniqueness and retention rules. A stale live edit can still overwrite another edit. Hold the source lock from the application read if that matters. Serialize separate SQL generation and execution through commit. Explicit SQL snapshots, triggers, touch callbacks, other isolation levels and cross-database writes are outside this result.

## Source

- docs/issues/20261219141743_postgresql-navigation-and-wide-audits.md
- docs/changelogs/20261219154834_postgresql-callback-writers.md
- rfcs/0007-audit-batch-writers.md
- benchmarks/postgresql_writers.rb
- spec/integration/audit_batch_writers_spec.rb
- spec/integration/audit_callbacks_spec.rb
- spec/integration/configurable_identity_spec.rb
- spec/integration/table_storage_without_changes_column_spec.rb
- usr/scripts/check_history_mutations.rb
