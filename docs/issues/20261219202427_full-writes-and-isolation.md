# Full writes, partial reads and PostgreSQL isolation

## Participants

Andrei Makarov (@amkisko)

## Decisions

Test the working tree at 0e5e5a5 including the preceding uncommitted changes. Started 2026-12-19 20:24:27 UTC. Finished 2026-12-19 20:36:47 UTC. Keep the existing API and the source transaction as the boundary. The source remains under application control. Earlier history and dependencies are unchanged. No UI, external service, public identity or production data was involved.

For a full save let W be the loaded fields Active Record permits in the UPDATE and P the audit projection. For physical fields, compare each field in W intersect P with the stored value. Include unequal pairs, then apply redaction. Locally dirty keys alone miss overwritten fields. The source values for a snapshot come from the stored projection, including permitted columns omitted by SELECT. An unchanged save preserves the cursor and redo suffix. On a branch edit skip a new preimage only if the stored values equal the selected revision. Test this with a peer writing outside revision capture.

## Effects

1. High severity, high confidence, observed in ChangeFilters and HasRevisions. With partial_updates disabled, a stale full save changed a peer's body back to its earlier value while the audit recorded just the title. A clean save with touch disabled restored A over B with no audit and no recoverable B. The repair compares writable fields with the stored row and keeps exclusions and masks in force. It uses Active Record's attributes_for_update filter, checked on 7.2 and 8.1. This records the overwrite. Preventing lost edits still requires application concurrency control.
2. High severity, high confidence, observed in create_revision_before_update and latest_revision_matches_current_state?. The old unchanged check missed an automatically advanced timestamp. A save after undo discarded redo. A separate branch edit omitted a peer's unversioned change because the comparison used the editor's stale value. Check the stored projection before truncation and compare it with the selected snapshot when deciding whether to append. Keep the old guard for ordinary partial writes. For SQLite the necessary uncached reads provide sequential preimages without a row-lock guarantee.
3. Medium severity, high confidence, observed in translated_copies. Selecting id and title raised MissingAttributeError for body. Skipping the unloaded translation field alone exposed a second failure, a null SQLite snapshot body. Fetch the missing projected values for automatic history without hydrating the editor's object.
4. Medium severity, high confidence, observed in audit_update_columns. A false revision condition still transferred 5243474 bytes of result fields for 80 short title updates. Deferring the revision projection reduced that to 594 bytes in all three initial corrective runs. No snapshot was written. An accepted condition can cost one additional SELECT. It runs once at the normal callback point. Returned database bytes are a resource measure. No unauthorized external disclosure was observed.

The isolation controls waited for pg_blocking_pids to confirm a source dependency. Both REPEATABLE READ and SERIALIZABLE raised ActiveRecord::SerializationFailure on the competing captured update before any fix. The callback block ran once. A subsequent write produced consecutive versions with the committed preimage. This covers the tested schedule only. The caller must handle conflicts outside the transaction and serialize detached SQL generation through execution.

## Regression evidence

The first PostgreSQL set failed five of 81 examples. The SQLite full-write set failed all five. The focused translation test failed before and after the first guard for different reasons. The first combined correction passed 101 PostgreSQL examples. The transfer guard then rejected the oversized result. After deferring the fields, the combined set passed on PostgreSQL and on SQLite with 25 PostgreSQL skips.

The de Bruijn trace covers 343 command triples in each of two write modes. Setup and overlaps add up to 458 steps per mode. The check compares source, cursor and snapshots after every step. Before the branch correction, three of 35 examples failed on each adapter. Deletion shrinking reduced one trace to a single unchanged write, expected zero snapshots, observed one. Afterwards both sets passed with one PostgreSQL skip on SQLite. The mutation runner now also checks full writes, missing snapshot fields, timestamp-only redo and an unversioned branch edit. All 25 mutations were detected with passing controls.

The complete PostgreSQL 18.1 suite on Active Record 8.1.3 passed all 900 examples. SQLite ran 900 examples with zero failures and 59 pending. The 7.2.3.2 PostgreSQL subset passed all 150 examples. Seeds 7, 42 and 71 passed 84 each. All five parallel workers exited successfully. The worker-only merge reported 3251 of 3443 lines across 40 files (94.42 percent). RuboCop inspected 161 files without offenses. RBS and git diff --check passed. Both gems verified with 77 paths. The compressed package grew from 83456 to 83968 bytes. The last schema count was zero.

## Pressure protocol

Ruby 4.0.2 on arm64 Darwin 24. Use the writer probe and local PostgreSQL socket from the preceding episode. The fixture generates a deterministic text body. Verify all snapshots against the exact body, each preceding title and each version, and check the final source and complete audit chain. The skip case requires zero snapshots and at most 64 returned field bytes per update. The transfer meter checks a six-byte result before sampling. The stage calibration returned 19, 119 and 219. A one-writer calibration produced lock SQL, post-lock and update p95 values of 0.067, 1.941 and 2.341 ms, with 28.929 ms client CPU and 35.158 ms wall.

Hold four writers and 20 rounds constant. First raise the body from four to 65536 bytes. Separately add 2 ms of local sleep after each uncached worker SQL event. This includes transaction control. The lock SQL measurement ends before the sleep. The interval from lock SQL completion to COMMIT start includes waiting introduced by the observer. No remote database was provisioned. Network is not_in_scope. The synthetic pause does not reproduce bandwidth limits, server scheduling or a real round trip. Field lengths exclude framing and outgoing statements. Backend RSS sums can count shared pages multiple times. CPU is a work proxy, with backend CPU rounded per process by ps. No energy measurement.

At 65536 bytes the corrected control median was 115237 allocations. Every trial targeted at least 40 fewer allocations than the last retained median, above the observed one or two object variation. Each used the same 101 tests and three fresh Ruby children with process_lifetime peak RSS from separate parents. Require zero continuity errors and at most 240 SELECTs. The other caps used the largest initial corrective sample plus about 15 percent, rounded once before the trials. Median limits were 169 ms client CPU, 329 ms wall, p95 stages 10.16, 3.49 and 15.04 ms, 150 ms summed worker backend CPU, 79000000 and 97000000 bytes summed worker RSS endpoints, 8451000 relation bytes and 106610000 client peak bytes. Keep the earlier small-row target of 115000 allocations. No timing limit was widened.

Keep trials 1 through 8. Each passed all tests and caps. The last retained median was 112755 allocations. Trials 9 through 12 failed to save 40 objects. Trial 12 also exceeded lock and update p95. Each failed change was reverted. Stop after four trials within the allocation noise floor. The later branch repairs required another measurement of the final tree.

The final comparisons alternate the original and final libraries. The first wide comparison on a busy host missed timing and CPU limits on both versions. Median wall was 923.660 ms before and 1044.031 ms after. A reverse-order recheck returned 341.492 and 346.823 ms. The high-load samples are retained below. One-minute host load reached 27.02 on 14 logical CPUs. These runs cannot establish a latency win.

A final five-sample pair on the same host returned the following medians before and after the fixes.

- Allocations 115076 to 112754. Worker reads 240 to 240. Wide snapshots returned 5243778 field bytes in both transfer runs. With a false condition, returned bytes fell from 5243474 to 594, with 160 SELECTs and 240 result rows on each side.
- Wall 430.192 to 404.195 ms. Median run p95 for lock SQL 17.301 to 16.182, post-lock interval 7.061 to 6.829 and full update 24.615 to 23.697 ms.
- CPU 186.572 to 179.847 ms on the client and 160 to 160 ms for worker backends. Client peak RSS 92864512 to 92946432 bytes. Relation storage 7290880 to 7331840 bytes.
- Limits exceeded before the change were client CPU, wall, lock SQL p95, post-lock p95, update p95, backend CPU. Limits exceeded after the change were client CPU, wall, lock SQL p95, post-lock p95, update p95, backend CPU. Keep the allocation and transfer evidence separate from timing. No absolute budget was promoted.
- With the separate 2 ms delay, median p95 update time was 145.803 ms before and 138.635 ms after. Each run still returned a continuous history. There was no time gate for the delay simulation.

## Reproduction

Run in a disposable local cluster. The integration suite resets test tables. Each writer process creates and drops its own schema. The original working copy was saved before edits. For a new comparison supply the two library states and run the same probe with the small transfer gate disabled on the baseline only. The old copy predates that gate. The primary metric and timing region are the same.

```sh
mkdir -p tmp/isolation/base
cp -R lib tmp/isolation/base/
gem build active_version.gemspec --output tmp/isolation/base.gem
pg_ctl -D tmp/writers/data -l "$PWD/tmp/isolation/server.log" -o "-h '' -k $PWD/tmp/isolation -p 55451" -w start
export PGHOST="$PWD/tmp/isolation" PGPORT=55451 PGUSER=postgres TEST_DB_NAME=active_version_test POLYRUN_COVERAGE_DISABLE=1
psql -d active_version_test -Atc "show server_version"
bundle exec rspec spec/integration/{full_row_writes,audit_batch_writers,audit_projection,revision_boundaries,revision_writers,table_storage_without_changes_column}_spec.rb
bundle exec rspec spec/integration/{full_row_writes,audit_batch_writers,audit_projection,revision_boundaries,revision_writers,table_storage_without_changes_column}_spec.rb spec/integration/translations_spec.rb
HISTORY_TRIPLES=1 bundle exec rspec spec/integration/{full_row_writes,revision_boundaries,revision_traces}_spec.rb
HISTORY_TRIPLES=1 BUNDLE_GEMFILE=gemfiles/rails72.gemfile bundle exec rspec spec/integration/{full_row_writes,audit_batch_writers,audit_projection,revision_boundaries,revision_writers,table_storage_without_changes_column}_spec.rb spec/integration/{translations,revision_traces,configurable_identity,audit_callbacks}_spec.rb >tmp/isolation/rails72 2>&1
for seed in 7 42 71; do bundle exec rspec spec/integration/{full_row_writes,audit_batch_writers,audit_projection,revision_boundaries,revision_writers,table_storage_without_changes_column}_spec.rb --order rand:$seed >tmp/isolation/seed$seed 2>&1; done
HISTORY_TRIPLES=1 bundle exec rspec >tmp/isolation/fullpg 2>&1
```

With the PostgreSQL variables unset, run the following checks.

```sh
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/translations_spec.rb -e 'unloaded translated'
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/full_row_writes_spec.rb
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/{full_row_writes,audit_batch_writers,audit_projection,revision_boundaries,revision_writers,table_storage_without_changes_column}_spec.rb spec/integration/translations_spec.rb
POLYRUN_COVERAGE_DISABLE=1 HISTORY_TRIPLES=1 bin/rspec spec/integration/{full_row_writes,revision_boundaries,revision_traces}_spec.rb
POLYRUN_COVERAGE_DISABLE=1 HISTORY_TRIPLES=1 bin/rspec
bundle exec ruby usr/scripts/check_history_mutations.rb
RUBOCOP_CACHE_ROOT=tmp/isolation/rubocop make lint
gem build active_version.gemspec --output tmp/isolation/final.gem
bundle exec ruby -rrubygems/package -e 'ARGV.each { |f| package = Gem::Package.new(f); package.verify; files = package.spec.files; abort unless files.include?("lib/active_version/identity.rb") && files.none? { |name| name.start_with?("benchmarks/", "tmp/") }; p [f, File.size(f), files.size] }' tmp/isolation/{base,final}.gem
git diff --check
```

Use the socket variables above for the pressure runs. The wrapper below is tmp/isolation/sample. Save the baseline meter in the copied tree before changing the implementation.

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
mkdir -p tmp/isolation/base/{spec/support,benchmarks}
cp spec/support/{database,models}.rb tmp/isolation/base/spec/support
cp benchmarks/{pressure_probe,postgresql_writers}.rb tmp/isolation/base/benchmarks
sed 's@"benchmarks/@"tmp/isolation/base/benchmarks/@' tmp/isolation/sample >tmp/isolation/old
bundle exec ruby tmp/isolation/base/benchmarks/postgresql_writers.rb --self-test
BODY_BYTES=4 bundle exec ruby tmp/isolation/base/benchmarks/postgresql_writers.rb 1
BODY_BYTES=4 sh tmp/isolation/old 4
BODY_BYTES=65536 sh tmp/isolation/old 4
BODY_BYTES=65536 sh tmp/isolation/old 4 --transfer --conditional-skip
BODY_BYTES=65536 SQL_DELAY_MS=2 sh tmp/isolation/old 4
BODY_BYTES=65536 sh tmp/isolation/old 4 --transfer
BODY_BYTES=65536 bundle exec ruby benchmarks/postgresql_writers.rb 4 --transfer --conditional-skip
BODY_BYTES=65536 sh tmp/isolation/sample 4 --transfer --conditional-skip
BODY_BYTES=65536 sh tmp/isolation/sample 4
sed 's/for i in 1 2 3/for i in 1/' tmp/isolation/sample >tmp/isolation/After
sed 's/for i in 1 2 3/for i in 1/' tmp/isolation/old >tmp/isolation/Before
set -e
bundle exec ruby tmp/isolation/base/benchmarks/postgresql_writers.rb --self-test
bundle exec ruby benchmarks/postgresql_writers.rb --self-test
for test in small wide skip delay fields; do
  export BODY_BYTES=65536 SQL_DELAY_MS=0
  set -- 4
  case "$test" in
    small) export BODY_BYTES=4 ;;
    skip) set -- 4 --transfer --conditional-skip ;;
    delay) export SQL_DELAY_MS=2 ;;
    fields) set -- 4 --transfer ;;
  esac
  for run in Before After After Before Before After; do
    sh tmp/isolation/$run "$@" >>tmp/isolation/$test$run
  done
  tail -1 tmp/isolation/${test}After
done
psql -d active_version_test -Atc "select count(*) from pg_namespace where nspname ~ '^av_writers_[0-9a-f]{12}$'"
unset BODY_BYTES SQL_DELAY_MS TEST_DB_NAME POLYRUN_COVERAGE_DISABLE HISTORY_TRIPLES
POLYRUN_COVERAGE=1 ./bin/polyrun parallel-rspec --workers 5 --merge-failures -- env -u DATABASE_URL bundle exec rspec >tmp/isolation/parallel 2>&1
./bin/polyrun merge-coverage -i 'coverage/polyrun-fragment-worker*.json' -o tmp/isolation/merged.json --format json,cobertura,console >tmp/isolation/mergedlog 2>&1
export TEST_DB_NAME=active_version_test POLYRUN_COVERAGE_DISABLE=1
set -e
for size in 65536 4; do
  for run in After Before Before After After Before; do
    BODY_BYTES=$size sh tmp/isolation/$run 4 >>tmp/isolation/recheck${size}${run}
  done
done
psql -d active_version_test -Atc "select count(*) from pg_namespace where nspname ~ '^av_writers_[0-9a-f]{12}$'"
sysctl -n hw.ncpu
for run in Before After After Before Before After After Before Before After; do
  BODY_BYTES=65536 sh tmp/isolation/$run 4 >>tmp/isolation/last$run
done
psql -d active_version_test -Atc "select count(*) from pg_namespace where nspname ~ '^av_writers_[0-9a-f]{12}$'"
pg_ctl -D tmp/writers/data -m fast -w stop
```

## Raw samples

Each row lists writers, sources, broken pairs, broken snapshots, worker SELECTs, client allocations, CPU and wall ms, p95 lock SQL, post-lock interval and update ms, backend CPU ms, summed backend start and finish RSS bytes, relation bytes, sampled wait count and age, optional transfer rows and field bytes, then peak child RSS bytes. No wait sampling was requested here. The original probe description gives the warmup and measurement boundaries.


```text
old-small
[4, 1, 0, 0, 240, 114917, 121.742, 141.47, 4.773, 1.722, 7.014, 30, 58064896, 61112320, 352256, 0, null, 74383360]
[4, 1, 0, 0, 240, 114916, 122.122, 142.039, 4.521, 1.571, 7.035, 30, 58605568, 61882368, 352256, 0, null, 74088448]
[4, 1, 0, 0, 240, 114917, 118.22, 136.298, 4.474, 1.612, 7.481, 30, 58376192, 61456384, 352256, 0, null, 74153984]
old-wide
[4, 1, 0, 0, 240, 115077, 138.44, 252.531, 8.835, 2.811, 13.219, 120, 68321280, 84312064, 7307264, 0, null, 91471872]
[4, 1, 0, 0, 240, 115077, 133.554, 240.958, 8.214, 2.705, 11.748, 120, 67649536, 84295680, 7266304, 0, null, 94437376]
[4, 1, 0, 0, 240, 115078, 134.094, 245.173, 8.39, 2.928, 11.984, 120, 67780608, 83574784, 7340032, 0, null, 92323840]
old-skip
[4, 1, 0, 0, 160, 71303, 73.846, 87.676, 2.38, 0.707, 3.828, 0, 62963712, 65765376, 1474560, 0, null, 240, 5243474, 87785472]
[4, 1, 0, 0, 160, 71303, 72.812, 85.316, 2.251, 0.662, 3.702, 0, 62554112, 65519616, 1449984, 0, null, 240, 5243474, 88047616]
[4, 1, 0, 0, 160, 71303, 75.861, 89.835, 2.418, 0.738, 4.055, 0, 62390272, 65486848, 1449984, 0, null, 240, 5243474, 88227840]
old-delay
[4, 1, 0, 0, 240, 115082, 301.382, 2756.39, 98.566, 33.954, 137.603, 200, 67518464, 85032960, 7315456, 0, null, 93159424]
[4, 1, 0, 0, 240, 115082, 272.664, 2694.556, 97.303, 33.97, 136.511, 170, 67682304, 85147648, 7274496, 0, null, 92536832]
[4, 1, 0, 0, 240, 115082, 266.361, 2677.511, 95.851, 32.818, 134.238, 160, 68124672, 85164032, 7266304, 0, null, 99778560]
old-fields
[4, 1, 0, 0, 240, 117957, 160.684, 287.954, 9.995, 4.211, 15.576, 120, 68452352, 85442560, 7282688, 0, null, 400, 5243778, 92979200]
[4, 1, 0, 0, 240, 117959, 152.795, 273.471, 9.425, 2.927, 13.2, 120, 68648960, 84738048, 7348224, 0, null, 400, 5243778, 98205696]
[4, 1, 0, 0, 240, 117958, 148.599, 264.365, 8.908, 2.899, 12.979, 120, 68108288, 84213760, 7307264, 0, null, 400, 5243778, 92061696]
skipfirst
[4, 1, 0, 0, 160, 69143, 85.806, 107.437, 3.306, 1.097, 5.963, 0, 63635456, 66240512, 1449984, 0, null, 240, 594, 80560128]
[4, 1, 0, 0, 160, 69144, 84.663, 103.585, 2.9, 0.964, 4.739, 0, 63946752, 66650112, 1458176, 0, null, 240, 594, 80609280]
[4, 1, 0, 0, 160, 69143, 80.745, 96.528, 2.625, 0.863, 4.484, 0, 63111168, 65617920, 1458176, 0, null, 240, 594, 81641472]
start
[4, 1, 0, 0, 240, 115237, 143.345, 256.907, 8.771, 2.868, 12.54, 120, 67928064, 83984384, 7274496, 0, null, 92700672]
[4, 1, 0, 0, 240, 115239, 146.628, 285.559, 8.832, 3.034, 13.077, 130, 68681728, 84246528, 7348224, 0, null, 91881472]
[4, 1, 0, 0, 240, 115237, 142.109, 250.135, 8.732, 2.897, 12.253, 120, 68403200, 84148224, 7348224, 0, null, 91471872]
corrected
[4, 1, 0, 0, 240, 115237, 141.84, 246.583, 8.134, 2.804, 11.713, 120, 67616768, 83787776, 7274496, 0, null, 92323840]
[4, 1, 0, 0, 240, 115237, 139.131, 239.996, 8.081, 2.707, 11.993, 120, 68730880, 84295680, 7315456, 0, null, 92110848]
[4, 1, 0, 0, 240, 115237, 150.405, 258.47, 8.504, 3.198, 12.349, 120, 66338816, 82509824, 7315456, 0, null, 92438528]
1 objects 115197 reuse completely projected snapshot
[4, 1, 0, 0, 240, 113555, 130.51, 229.873, 7.91, 2.721, 11.34, 120, 67960832, 83771392, 7307264, 0, null, 92323840]
[4, 1, 0, 0, 240, 113555, 148.759, 256.483, 8.828, 2.97, 12.722, 120, 68648960, 84475904, 7340032, 0, null, 91799552]
[4, 1, 0, 0, 240, 113555, 143.573, 274.598, 8.686, 2.916, 12.608, 130, 67715072, 84262912, 7299072, 0, null, 92946432]
2 objects 113515 avoid intersecting covered keys
[4, 1, 0, 0, 240, 113474, 145.579, 255.808, 8.708, 2.914, 12.375, 120, 68206592, 83935232, 7364608, 0, null, 92340224]
[4, 1, 0, 0, 240, 113474, 164.826, 316.408, 10.878, 3.99, 17.059, 150, 67289088, 83623936, 7274496, 0, null, 91930624]
[4, 1, 0, 0, 240, 113475, 140.43, 245.335, 8.133, 2.8, 11.907, 120, 68337664, 84082688, 7307264, 0, null, 91881472]
3 objects 113434 assemble stored values without zipped pairs
[4, 1, 0, 0, 240, 113155, 136.623, 264.772, 8.032, 2.832, 12.017, 130, 67436544, 83623936, 7340032, 0, null, 92536832]
[4, 1, 0, 0, 240, 113155, 136.034, 242.7, 8.03, 2.819, 11.533, 120, 67108864, 82919424, 7290880, 0, null, 91521024]
[4, 1, 0, 0, 240, 113155, 152.517, 296.498, 10.391, 3.194, 15.456, 140, 69484544, 85344256, 7282688, 0, null, 92798976]
4 objects 113115 copy revision identity into output directly
[4, 1, 0, 0, 240, 113075, 140.479, 259.912, 9.488, 2.909, 14.269, 120, 68419584, 84721664, 7258112, 0, null, 91340800]
[4, 1, 0, 0, 240, 113075, 146.988, 255.685, 8.683, 3.007, 13.027, 120, 69222400, 85229568, 7446528, 0, null, 92635136]
[4, 1, 0, 0, 240, 113074, 143.639, 252.178, 8.529, 3.058, 12.611, 120, 69189632, 85229568, 7258112, 0, null, 97665024]
5 objects 113035 merge identity into fresh type hash in place
[4, 1, 0, 0, 240, 112995, 134.644, 241.137, 8.357, 2.892, 12.135, 120, 66797568, 83542016, 7266304, 0, null, 98205696]
[4, 1, 0, 0, 240, 112994, 132.571, 237.354, 8.008, 2.668, 11.284, 120, 66977792, 83410944, 7299072, 0, null, 92340224]
[4, 1, 0, 0, 240, 112994, 153.39, 273.395, 9.635, 3.892, 13.871, 120, 68108288, 84574208, 7290880, 0, null, 93143040]
6 objects 112954 share immutable change filter strings
[4, 1, 0, 0, 240, 112915, 152.606, 277.25, 9.551, 3.222, 13.557, 120, 68468736, 84672512, 7340032, 0, null, 94109696]
[4, 1, 0, 0, 240, 112915, 134.649, 246.862, 8.243, 2.893, 11.714, 120, 69025792, 84869120, 7290880, 0, null, 92078080]
[4, 1, 0, 0, 240, 112915, 142.31, 255.779, 8.487, 3.094, 12.546, 120, 69287936, 84836352, 7307264, 0, null, 92618752]
7 objects 112875 avoid fresh action strings for callback writes
[4, 1, 0, 0, 240, 112835, 182.353, 315.885, 11.207, 3.675, 15.8, 160, 69025792, 85131264, 7266304, 0, null, 91471872]
[4, 1, 0, 0, 240, 112834, 147.351, 263.798, 9.868, 3.279, 14.48, 120, 68796416, 85245952, 7307264, 0, null, 91783168]
[4, 1, 0, 0, 240, 112834, 152.845, 273.217, 9.682, 3.109, 13.717, 120, 68632576, 84672512, 7274496, 0, null, 91488256]
8 objects 112794 read mapped audit columns only when version is absent
[4, 1, 0, 0, 240, 112754, 141.732, 257.875, 8.831, 2.857, 12.702, 120, 69091328, 85164032, 7364608, 0, null, 91914240]
[4, 1, 0, 0, 240, 112755, 148.95, 269.096, 8.987, 3.02, 13.198, 120, 69009408, 85639168, 7315456, 0, null, 95043584]
[4, 1, 0, 0, 240, 112755, 162.585, 294.826, 13.007, 4.452, 18.271, 120, 68993024, 86196224, 7266304, 0, null, 92635136]
9 objects 112715 skip copying already filtered attributes
[4, 1, 0, 0, 240, 112754, 141.734, 253.761, 8.414, 3.15, 12.739, 120, 68272128, 84656128, 7290880, 0, null, 92487680]
[4, 1, 0, 0, 240, 112754, 131.178, 238.042, 8.213, 2.623, 11.879, 120, 68845568, 84836352, 7266304, 0, null, 92389376]
[4, 1, 0, 0, 240, 112755, 136.974, 244.83, 8.088, 2.723, 11.826, 120, 68206592, 84574208, 7340032, 0, null, 92782592]
10 objects 112715 reserve a single hash for audit insert
[4, 1, 0, 0, 240, 112755, 147.163, 262.203, 8.773, 2.891, 12.586, 120, 67731456, 84017152, 7258112, 0, null, 92618752]
[4, 1, 0, 0, 240, 112754, 154.052, 288.233, 9.139, 3.032, 13.934, 130, 68878336, 85311488, 7299072, 0, null, 92700672]
[4, 1, 0, 0, 240, 112754, 180.85, 318.701, 10.443, 4.919, 16.733, 160, 70975488, 87392256, 7282688, 0, null, 92405760]
11 objects 112715 avoid copying paired change keys when no fields changed
[4, 1, 0, 0, 240, 112755, 142.836, 263.426, 8.376, 2.987, 13.981, 130, 67289088, 84164608, 7282688, 0, null, 92094464]
[4, 1, 0, 0, 240, 112756, 168.387, 290.471, 9.955, 3.437, 14.657, 120, 68714496, 84852736, 7274496, 0, null, 92798976]
[4, 1, 0, 0, 240, 112756, 158.929, 302.871, 13.915, 3.754, 20.011, 140, 68468736, 85639168, 7258112, 0, null, 93913088]
12 objects 112715 deduplicate revision callback string literals
[4, 1, 0, 0, 240, 112756, 191.521, 334.636, 11.403, 7.249, 19.099, 150, 68829184, 86409216, 7266304, 0, null, 92160000]
[4, 1, 0, 0, 240, 112755, 156.833, 300.769, 10.762, 3.44, 15.143, 140, 68681728, 84869120, 7323648, 0, null, 92356608]
[4, 1, 0, 0, 240, 112754, 132.346, 234.231, 7.865, 2.779, 11.248, 120, 68157440, 84705280, 7315456, 0, null, 92372992]
smallBefore
[4, 1, 0, 0, 240, 114916, 169.928, 230.235, 11.262, 3.475, 16.39, 40, 59260928, 62554112, 352256, 0, null, 74514432]
[4, 1, 0, 0, 240, 114916, 162.235, 200.791, 7.428, 2.438, 11.452, 30, 59392000, 62652416, 352256, 0, null, 74170368]
[4, 1, 0, 0, 240, 114916, 150.736, 179.175, 5.832, 2.229, 8.655, 10, 59523072, 62767104, 352256, 0, null, 74399744]
smallAfter
[4, 1, 0, 0, 240, 112595, 221.649, 490.929, 25.248, 10.583, 40.312, 40, 59277312, 62603264, 352256, 0, null, 74334208]
[4, 1, 0, 0, 240, 112596, 193.38, 348.618, 19.138, 6.33, 30.331, 40, 59523072, 62472192, 352256, 0, null, 74219520]
[4, 1, 0, 0, 240, 112594, 199.989, 333.673, 11.892, 5.455, 20.462, 40, 59588608, 62619648, 352256, 0, null, 74334208]
wideBefore
[4, 1, 0, 0, 240, 115076, 380.35, 2473.822, 89.093, 31.563, 111.698, 260, 68747264, 86589440, 7258112, 0, null, 92504064]
[4, 1, 0, 0, 240, 115077, 332.875, 857.735, 33.877, 13.851, 49.931, 200, 69140480, 86147072, 7266304, 0, null, 93356032]
[4, 1, 0, 0, 240, 115077, 320.693, 923.66, 46.15, 15.499, 56.265, 220, 68108288, 85295104, 7274496, 0, null, 91881472]
wideAfter
[4, 1, 0, 0, 240, 112754, 299.017, 1044.031, 45.097, 18.645, 62.322, 200, 68272128, 85508096, 7274496, 0, null, 91373568]
[4, 1, 0, 0, 240, 112755, 403.647, 1285.303, 52.804, 19.622, 85.73, 210, 66977792, 85442560, 7307264, 0, null, 91422720]
[4, 1, 0, 0, 240, 112754, 371.913, 978.49, 35.183, 14.227, 47.764, 240, 66912256, 85196800, 7258112, 0, null, 92094464]
skipBefore
[4, 1, 0, 0, 160, 71303, 175.58, 324.244, 9.26, 3.043, 14.682, 80, 64438272, 67584000, 1449984, 0, null, 240, 5243474, 87457792]
[4, 1, 0, 0, 160, 71303, 119.991, 180.9, 5.713, 1.769, 8.657, 40, 64864256, 67911680, 1523712, 0, null, 240, 5243474, 88014848]
[4, 1, 0, 0, 160, 71304, 82.969, 98.991, 2.893, 0.911, 4.661, 20, 65077248, 67780608, 1531904, 0, null, 240, 5243474, 87015424]
skipAfter
[4, 1, 0, 0, 160, 68664, 119.751, 210.06, 5.346, 1.993, 11.51, 40, 64864256, 67534848, 1548288, 0, null, 240, 594, 81379328]
[4, 1, 0, 0, 160, 68663, 119.83, 189.734, 5.666, 1.889, 8.914, 40, 64192512, 66764800, 1515520, 0, null, 240, 594, 80494592]
[4, 1, 0, 0, 160, 68663, 74.252, 88.64, 2.417, 0.781, 3.943, 0, 64028672, 66764800, 1466368, 0, null, 240, 594, 80904192]
delayBefore
[4, 1, 0, 0, 240, 115080, 261.086, 2802.518, 104.554, 43.893, 145.803, 180, 68943872, 85737472, 7258112, 0, null, 97304576]
[4, 1, 0, 0, 240, 115080, 253.616, 2720.677, 98.378, 34.661, 135.492, 160, 67977216, 85131264, 7290880, 0, null, 95633408]
[4, 1, 0, 0, 240, 115080, 350.286, 2925.319, 103.586, 42.663, 147.017, 200, 68976640, 85377024, 7258112, 0, null, 95371264]
delayAfter
[4, 1, 0, 0, 240, 112757, 278.834, 2727.363, 99.168, 34.779, 138.635, 160, 69091328, 85229568, 7372800, 0, null, 99287040]
[4, 1, 0, 0, 240, 112758, 320.826, 2974.943, 110.279, 44.367, 153.537, 210, 68501504, 86474752, 7323648, 0, null, 92733440]
[4, 1, 0, 0, 240, 112758, 278.86, 2722.643, 96.111, 34.812, 134.577, 160, 68304896, 85590016, 7274496, 0, null, 98123776]
fieldsBefore
[4, 1, 0, 0, 240, 117957, 190.563, 530.371, 27.735, 19.726, 37.068, 160, 68272128, 85524480, 7266304, 0, null, 400, 5243778, 92569600]
[4, 1, 0, 0, 240, 117958, 180.656, 337.885, 10.738, 3.788, 16.175, 150, 67682304, 83968000, 7307264, 0, null, 400, 5243778, 91865088]
[4, 1, 0, 0, 240, 117957, 173.561, 311.431, 11.004, 4.559, 15.403, 130, 68534272, 84525056, 7331840, 0, null, 400, 5243778, 92504064]
fieldsAfter
[4, 1, 0, 0, 240, 115636, 180.203, 310.18, 11.123, 3.657, 15.669, 140, 68665344, 84885504, 7299072, 0, null, 400, 5243778, 95191040]
[4, 1, 0, 0, 240, 115636, 182.133, 367.833, 19.894, 10.515, 28.382, 150, 68534272, 85639168, 7315456, 0, null, 400, 5243778, 92880896]
[4, 1, 0, 0, 240, 115636, 169.499, 307.414, 10.078, 3.375, 14.327, 140, 68829184, 84590592, 7307264, 0, null, 400, 5243778, 95289344]
recheck65536Before
[4, 1, 0, 0, 240, 115078, 169.03, 316.492, 10.293, 3.73, 16.914, 130, 67239936, 83247104, 7266304, 0, null, 91635712]
[4, 1, 0, 0, 240, 115077, 212.145, 671.469, 55.135, 24.534, 67.815, 160, 68485120, 85082112, 7438336, 0, null, 94142464]
[4, 1, 0, 0, 240, 115078, 183.368, 341.492, 11.515, 5.841, 16.98, 160, 68829184, 84639744, 7307264, 0, null, 92585984]
recheck65536After
[4, 1, 0, 0, 240, 112754, 184.407, 336.42, 11.119, 4.004, 17.7, 160, 68075520, 84099072, 7315456, 0, null, 91652096]
[4, 1, 0, 0, 240, 112754, 183.503, 374.95, 16.323, 6.928, 23.347, 160, 68567040, 84705280, 7315456, 0, null, 91881472]
[4, 1, 0, 0, 240, 112754, 184.004, 346.823, 12.221, 5.59, 18.606, 160, 68550656, 84590592, 7348224, 0, null, 93028352]
recheck4Before
[4, 1, 0, 0, 240, 114919, 141.137, 167.87, 5.516, 1.89, 8.521, 40, 58982400, 62111744, 352256, 0, null, 74153984]
[4, 1, 0, 0, 240, 114916, 144.681, 176.484, 5.883, 2.056, 9.109, 10, 59129856, 62275584, 352256, 0, null, 74219520]
[4, 1, 0, 0, 240, 114916, 150.429, 179.913, 6.085, 2.217, 9.124, 10, 58785792, 62144512, 352256, 0, null, 74252288]
recheck4After
[4, 1, 0, 0, 240, 112595, 170.452, 233.196, 8.491, 5.096, 16.952, 40, 58638336, 61718528, 352256, 0, null, 74235904]
[4, 1, 0, 0, 240, 112594, 147.35, 177.599, 6.158, 2.33, 9.351, 10, 58949632, 62242816, 352256, 0, null, 73728000]
[4, 1, 0, 0, 240, 112594, 142.753, 171.074, 5.662, 2.002, 8.492, 10, 58998784, 62177280, 352256, 0, null, 74022912]
lastBefore
[4, 1, 0, 0, 240, 115078, 186.572, 324.036, 11.444, 3.768, 16.093, 160, 68616192, 85114880, 7290880, 0, null, 95420416]
[4, 1, 0, 0, 240, 115076, 181.841, 317.341, 10.972, 3.718, 15.546, 160, 68304896, 84213760, 7282688, 0, null, 91308032]
[4, 1, 0, 0, 240, 115076, 188.146, 430.192, 17.301, 7.264, 25.473, 160, 68665344, 84819968, 7307264, 0, null, 91471872]
[4, 1, 0, 0, 240, 115079, 176.897, 432.176, 18.525, 7.061, 24.615, 150, 67338240, 83394560, 7290880, 0, null, 92864512]
[4, 1, 0, 0, 240, 115076, 189.767, 479.619, 19.139, 8.054, 27.12, 160, 68599808, 84541440, 7315456, 0, null, 93077504]
lastAfter
[4, 1, 0, 0, 240, 112754, 174.206, 404.195, 15.848, 7.095, 23.697, 130, 68419584, 84328448, 7323648, 0, null, 92946432]
[4, 1, 0, 0, 240, 112754, 183.668, 332.228, 11.427, 4.148, 16.794, 160, 68124672, 84426752, 7331840, 0, null, 92946432]
[4, 1, 0, 0, 240, 112754, 166.837, 415.141, 16.182, 6.829, 23.121, 130, 68419584, 85082112, 7397376, 0, null, 92291072]
[4, 1, 0, 0, 240, 112754, 179.847, 456.34, 19.656, 7.491, 27.179, 160, 67780608, 83460096, 7331840, 0, null, 93372416]
[4, 1, 0, 0, 240, 112754, 186.526, 387.279, 17.854, 6.676, 24.872, 160, 67190784, 83755008, 7315456, 0, null, 92454912]
```

## Next

Repeat the latency check on a dedicated host before adopting tighter time budgets. Measure real network latency and bandwidth with an authorized remote test database. Test rows with custom codecs separately. The [interruption and identity checks](20261219204723_history-interruptions-and-identity.md) cover statement cancellation and changes to named source keys. Review historical rows for missing preimages under the applicable retention policy. The tests do not extend version reservation to detached SQL.

## Source

- docs/issues/20261219154834_postgresql-callback-writers.md
- docs/changelogs/20261219202427_full-writes-and-isolation.md
- rfcs/0007-audit-batch-writers.md
- rfcs/0008-revision-branch-edits.md
- benchmarks/postgresql_writers.rb
- spec/integration/full_row_writes_spec.rb
- spec/integration/revision_boundaries_spec.rb
- spec/integration/revision_traces_spec.rb
- spec/integration/audit_batch_writers_spec.rb
- spec/integration/translations_spec.rb
- usr/scripts/check_history_mutations.rb
