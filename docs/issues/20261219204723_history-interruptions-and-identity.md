# Interrupted history writes and source identity

## Participants

Andrei Makarov (@amkisko)

## Decisions

Test the working tree at 0e5e5a5 including earlier uncommitted changes. Started 2026-12-19 20:47:23 UTC. Finished 2026-12-19 21:04:04 UTC. The scope was Active Record history on the local test databases. There was no UI, production data, remote service, dependency change or public release.

Let S = (source, ordered audits, ordered revisions). When an insert raises a transaction interruption, require S after rollback to equal S before the save. Preserve the exception class. The next successful edit must start at the last committed value. A captured block must run once. Compare committed rows after the writer transaction returns.

For each persisted input r with original primary key k, require its pending key to equal k. For a stable named resolver over source columns F, compare the tuple r[F] with the values stored at k after acquiring the source lock. A peer can commit a change or roll back. Only the latter should let a waiting write use the old key. Check all copies of each key. Grouping by primary key bounds source reads to ceil(distinct keys / 500) per model per checked batch. The work includes sorting keys and O(inputs) extra space. Existing PostgreSQL callback reads include the extra columns. An additional projection can require another read if the first one lacks a field.

## Effects

1. High impact, high confidence. The PostgreSQL interruption suite initially failed five of seven examples. With a logger available, lock and statement timeouts on either history table allowed four saves to commit B with only part of its history. Cancellation during a revision insert surfaced as RuntimeError. Both handlers now propagate Active Record cancellation, timeout and transaction rollback exceptions through the savepoint even under silent or logged handling. Ordinary errors retain the configured policy. The tests wait for pg_blocking_pids before cancelling a test session or observing its timeout.
2. High impact, high confidence. A pending primary key redirected an explicit audit to a peer. An editor with an obsolete named key could write stale history or delete dependent revisions. The first SQLite owner fixture also exposed an association bound too early. Deferring the inverse until registration fixed the owner lookup. After correcting that setup, 13 of 14 PostgreSQL tests still failed. Source checks now reject the stale owner on the tested update, destroy, snapshot, batch, switch and revert paths. An eight-case PostgreSQL matrix checks commit and rollback for captured updates, explicit audits, explicit revisions and snapshots. On both adapters 501 distinct keys plus a repeated audit yielded 502 audits and 501 revisions with four source reads across both batches.
3. High impact for an unstable resolver, high confidence in the reproducer. Two SQLite examples with alternating keys failed. One first snapshot took version 2 from a peer's maximum. A debounce merge returned the peer's revision. Use the resolved snapshot identity for the maximum and retry. Reload the merged row. A focused rerun caught two broken append calls after the retry signature changed. Correcting the other caller restored both. Keep callable resolvers stable. No general ownership proof is possible for arbitrary Ruby code.
4. Medium impact, high confidence in the synthetic test. A statement error containing a private field reached an ActiveVersion audit warning and failure notification. The warning now records the action, model and exception class. Notifications filter StatementInvalid messages. Both handlers tolerate a missing logger. The original exception still reaches callers when raised. This test makes no claim about application loggers, database logs, notification subscribers or non-statement error text.

## Validation

Four of twelve initial error handling examples failed. The combined error and instrumentation suite then passed 29. PostgreSQL passed 67 interruption and writer checks, then 81 including identity checks. SQLite passed the 69-example snapshot and debounce set with one PostgreSQL skip. The extended PostgreSQL focused set passed 43 examples with each of seeds 7, 42 and 71. The Active Record 7.2.3.2 subset passed 112 examples. The complete PostgreSQL suite passed 935 examples. SQLite ran 935 with no failures and 74 PostgreSQL skips. All five parallel workers exited successfully. Merging worker fragments alone covered 3301 of 3495 lines in 40 files (94.45 percent). The final schema check found zero probe schemas and the private server stopped.

All 29 SQLite mutations were detected after passing controls. The new cases suppress a rollback, allow a changed primary key, validate only the first input copy or resolve the maximum again. RuboCop initially reported six offenses. After splitting the page check and correcting style, all 164 files passed and RBS validated. Both packages verified with 77 paths. The compressed gem grew from 83968 to 85504 bytes. No dependency was added. The earlier wide-write report had a truncated shell quotation and repeated sections. Bash rejected block four before repair. The corrected blocks pass syntax checks. The prior measurements were left unchanged.

## Pressure checks

Ruby 4.0.2 on arm64 Darwin 24, Active Record 8.1.3, PostgreSQL 18.1 over a local socket. Use a disposable database. A source has a four-byte body. Each worker makes 20 title changes. Check each predecessor, version, assignment, snapshot and final row. Both probes returned [19,119,219] for the stage calibration. The direct original one-worker probe produced lock, held interval and update p95 of 0.080, 1.989 and 2.514 ms. Client CPU was 33.446 ms and wall time was 40.289 ms. The held interval excludes commit. RSS is a process lifetime peak on the client and a sum of endpoint samples on the worker backends. Backend CPU has coarse resolution. Returned field bytes exclude protocol overhead.

Raise the load from one to four competing sessions. Use three fresh processes per series. The primary metric for each trial was the median number of allocated Ruby objects. Require a drop of at least 40 from the last accepted median. Start at the corrected control of 112195. Require zero chain errors, at most 240 SELECTs, passing focused tests and medians no higher than 1.15 times the maximum corrected sample for client CPU, wall, each p95, backend CPU, both backend RSS readings, relation bytes and client RSS. The selected improvements skipped conversion of empty encryption lists and built the ignored column list in one array. Revert each failed trial before the next. All 12 trials passed 91 examples each. These local limits are experimental and do not change CI.

The final comparisons alternate the original and final implementations. Median allocations went from 28316 to 28116 with one writer, 112594 to 111794 with four and 224964 to 223371 with eight. The four-writer medians passed the limits. The median of update p95 values in ms went from 2.468 to 2.845, 7.667 to 7.321 and 16.326 to 16.927 respectively. Four-writer lock SQL p95 rose from 4.824 to 5.237 ms. No consistent latency gain was shown. Both four-worker transfer probes returned 400 rows and 1218 field bytes per sample. Across 72 sampled processes and 5700 measured edits the two error counts were zero and reads stayed at three per edit. This budget covers the callback workload only.

## Reproduction

Save the comparison tree before making changes. Use a disposable local cluster initialized under tmp/writers/data with the test database already created. The suite resets tables. The writer probe creates a separate schema and removes it. Start from an empty output directory. Commands below use a shell with brace expansion.

```sh
mkdir -p tmp/interrupt/base
cp -R lib tmp/interrupt/base/
gem build active_version.gemspec --output tmp/interrupt/base.gem
pg_ctl -D tmp/writers/data -l "$PWD/tmp/interrupt/server.log" -o "-h '' -k $PWD/tmp/interrupt -p 55452" -w start
export PGHOST="$PWD/tmp/interrupt" PGPORT=55452 PGUSER=postgres TEST_DB_NAME=active_version_test POLYRUN_COVERAGE_DISABLE=1
psql -d active_version_test -Atc 'show server_version'
bundle exec rspec spec/integration/history_interruptions_spec.rb
bundle exec rspec spec/integration/{history_interruptions,audit_batch_writers}_spec.rb spec/active_version/{error_handling,instrumentation}_spec.rb
bundle exec rspec spec/integration/history_identity_writers_spec.rb
bundle exec rspec spec/integration/{history_interruptions,history_identity_writers,configurable_identity,audit_batch_writers,revision_writers}_spec.rb
for seed in 7 42 71; do bundle exec rspec spec/integration/{history_interruptions,history_identity_writers}_spec.rb spec/active_version/error_handling_spec.rb --order rand:$seed >tmp/interrupt/seed$seed 2>&1 || { tail -14 tmp/interrupt/seed$seed; exit 1; }; tail -4 tmp/interrupt/seed$seed; done
set -e
HISTORY_TRIPLES=1 BUNDLE_GEMFILE=gemfiles/rails72.gemfile bundle exec rspec spec/integration/{history_interruptions,history_identity_writers,audit_batch_writers,revision_writers,configurable_identity,revision_traces}_spec.rb spec/active_version/error_handling_spec.rb >tmp/interrupt/pg72final 2>&1
HISTORY_TRIPLES=1 bundle exec rspec >tmp/interrupt/finalpg 2>&1
unset TEST_DB_NAME POLYRUN_COVERAGE_DISABLE HISTORY_TRIPLES
POLYRUN_COVERAGE=1 ./bin/polyrun parallel-rspec --workers 5 --merge-failures -- env -u DATABASE_URL bundle exec rspec >tmp/interrupt/parallel 2>&1
./bin/polyrun merge-coverage -i 'coverage/polyrun-fragment-worker*.json' -o tmp/interrupt/merged.json --format json,cobertura,console >tmp/interrupt/mergedlog 2>&1
psql -d active_version_test -Atc "select count(*) from pg_namespace where nspname ~ '^av_writers_[0-9a-f]{12}$'"
```

With the database variables unset, run the SQLite and packaging checks.

```sh
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/active_version/error_handling_spec.rb
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/active_version/{error_handling,instrumentation}_spec.rb
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/history_identity_writers_spec.rb
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/history_identity_writers_spec.rb -e 'single resolved'
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/history_identity_writers_spec.rb spec/active_version/revisions/{has_revisions,debounce_time}_spec.rb
POLYRUN_COVERAGE_DISABLE=1 HISTORY_TRIPLES=1 bin/rspec >tmp/interrupt/finalsqlite 2>&1
bundle exec ruby usr/scripts/check_history_mutations.rb >tmp/interrupt/mutants 2>&1
RUBOCOP_CACHE_ROOT=tmp/interrupt/rubocop make lint
gem build active_version.gemspec --output tmp/interrupt/final.gem
bundle exec ruby -rrubygems/package -e 'ARGV.each { |f| package = Gem::Package.new(f); package.verify; files = package.spec.files; abort unless files.include?("lib/active_version/identity.rb") && files.none? { |name| name.start_with?("benchmarks/", "tmp/") }; p [f, File.size(f), files.size] }' tmp/interrupt/{base,final}.gem
git diff --check
```

Use the socket variables from the first block for writer probes. Save this wrapper as tmp/interrupt/sample. The last field records peak child RSS in bytes.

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

The corrected control and each single-change trial used the same six focused files and the same three four-worker samples. Trial changes were temporary. The final comparison uses the extracted baseline and the checked-out library.

```sh
export PGHOST="$PWD/tmp/interrupt" PGPORT=55452 PGUSER=postgres TEST_DB_NAME=active_version_test POLYRUN_COVERAGE_DISABLE=1
mkdir -p tmp/interrupt/base/{spec/support,benchmarks}
cp spec/support/{database,models}.rb tmp/interrupt/base/spec/support
cp benchmarks/{pressure_probe,postgresql_writers}.rb tmp/interrupt/base/benchmarks
sed 's@"benchmarks/@"tmp/interrupt/base/benchmarks/@' tmp/interrupt/sample >tmp/interrupt/old
bundle exec ruby -r./tmp/interrupt/base/benchmarks/pressure_probe -e 'abort unless $LOADED_FEATURES.any? { |file| file.end_with?("/tmp/interrupt/base/lib/active_version.rb") }; puts "baseline loaded"'
bundle exec ruby tmp/interrupt/base/benchmarks/postgresql_writers.rb --self-test
bundle exec ruby tmp/interrupt/base/benchmarks/postgresql_writers.rb 1
sh tmp/interrupt/old 1 >tmp/interrupt/single
sh tmp/interrupt/old 4 >tmp/interrupt/hot
sh tmp/interrupt/old 4 --transfer >tmp/interrupt/transfer
bundle exec rspec spec/integration/{full_row_writes,history_identity_writers,configurable_identity,audit_batch_writers,audit_projection,revision_writers}_spec.rb
sh tmp/interrupt/sample 4
sed 's/for i in 1 2 3/for i in 1/' tmp/interrupt/old >tmp/interrupt/Before
sed 's/for i in 1 2 3/for i in 1/' tmp/interrupt/sample >tmp/interrupt/After
set -e
bundle exec ruby tmp/interrupt/base/benchmarks/postgresql_writers.rb --self-test
bundle exec ruby benchmarks/postgresql_writers.rb --self-test
for test in one four eight fields; do
  case "$test" in
    one) set -- 1 ;;
    four) set -- 4 ;;
    eight) set -- 8 ;;
    fields) set -- 4 --transfer ;;
  esac
  for run in Before After After Before Before After; do
    sh tmp/interrupt/$run "$@" >>tmp/interrupt/$test$run
  done
  tail -1 tmp/interrupt/${test}After
done
psql -d active_version_test -Atc "select count(*) from pg_namespace where nspname ~ '^av_writers_[0-9a-f]{12}$'"
pg_ctl -D tmp/writers/data -m fast -w stop
```

## Measurements

Trial rows give the allocation target followed by the proposed change. The next line gives its number, focused test result, median vector and acceptance. The vector starts with the two error counts and SELECTs, then allocations, client CPU and wall ms, p95 lock SQL, held interval and update ms, backend CPU ms, backend RSS at start and finish, relation size and peak client RSS in bytes. In trial 12 the proposed Array conversion actually increased allocations.

```text
control [0, 0, 240, 112195, 119.455, 138.858, 4.654, 1.55, 7.697, 30, 58949632, 62029824, 352256, 74301440]
caps [0, 0, 240, 112195, 144.73784999999998, 169.98725, 5.498149999999999, 1.99985, 9.557649999999999, 34.5, 67810918.39999999, 71409664.0, 405094.39999999997, 85785804.8]
1 objects 112155 skip empty encrypted attribute conversions
1 True [0, 0, 240, 112035, 121.752, 142.673, 4.908, 1.683, 7.37, 20, 58818560, 61947904, 352256, 74235904] True
2 objects 111995 avoid empty revision field filters
2 True [0, 0, 240, 112034, 144.844, 176.933, 7.012, 2.4, 10.81, 20, 58736640, 61898752, 352256, 74170368] False
3 objects 111995 use one source array for excluded names
3 True [0, 0, 240, 111794, 132.155, 156.283, 5.439, 1.783, 8.002, 0, 59965440, 63193088, 352256, 74219520] True
4 objects 111754 skip redundant empty exclusion union
4 True [0, 0, 240, 111715, 137.875, 162.665, 5.585, 1.944, 8.251, 0, 60014592, 63111168, 352256, 74252288] False
5 objects 111754 avoid allocating scalar identity validation pairs
5 True [0, 0, 240, 111794, 136.848, 161.263, 5.16, 1.79, 8.065, 0, 60096512, 63111168, 352256, 74055680] False
6 objects 111754 check keys directly when validating stored fields
6 True [0, 0, 240, 111714, 137.297, 163.424, 5.696, 1.76, 7.954, 0, 60145664, 63078400, 352256, 74268672] False
7 objects 111754 reuse revision callback literals
7 True [0, 0, 240, 111794, 135.216, 161.231, 5.202, 1.928, 7.938, 10, 59785216, 62996480, 352256, 74022912] False
8 objects 111754 reuse audit source literals
8 True [0, 0, 240, 111795, 130.213, 152.461, 5.415, 1.904, 8.006, 30, 59867136, 63094784, 352256, 74170368] False
9 objects 111754 reuse revision destination literals
9 True [0, 0, 240, 111794, 121.243, 140.658, 4.827, 1.666, 7.324, 10, 59752448, 62881792, 352256, 74072064] False
10 objects 111754 reuse audit event literals
10 True [0, 0, 240, 111795, 121.941, 150.517, 5.439, 1.826, 7.795, 20, 59785216, 62963712, 352256, 74121216] False
11 objects 111754 reuse instrumentation literals
11 True [0, 0, 240, 111794, 148.784, 178.336, 5.945, 1.925, 8.958, 10, 60047360, 63193088, 352256, 74235904] False
12 objects 111754 avoid array conversion for normal revision key
12 True [0, 0, 240, 111954, 166.285, 205.181, 6.796, 2.438, 10.538, 40, 59916288, 62996480, 352256, 74334208] False
```

Raw rows use the same order with writer count and source count prepended. After relation size come wait sample count and maximum age, optional transfer rows and field bytes, then peak client RSS. Wait sampling was off.

```text
single
[1, 1, 0, 0, 60, 28316, 30.53, 37.108, 0.065, 1.694, 2.188, 0, 15286272, 15777792, 294912, 0, null, 69795840]
[1, 1, 0, 0, 60, 28316, 27.46, 33.367, 0.057, 1.311, 1.808, 0, 15302656, 15777792, 294912, 0, null, 69632000]
[1, 1, 0, 0, 60, 28316, 33.633, 40.897, 0.082, 2.124, 2.999, 0, 15286272, 15761408, 294912, 0, null, 69681152]
hot
[4, 1, 0, 0, 240, 112594, 118.917, 136.497, 4.375, 1.526, 6.694, 30, 58933248, 61882368, 352256, 0, null, 74252288]
[4, 1, 0, 0, 240, 112594, 123.491, 143.108, 4.605, 1.808, 7.168, 20, 58687488, 61800448, 352256, 0, null, 73875456]
[4, 1, 0, 0, 240, 112596, 124.824, 144.046, 5.115, 1.662, 7.717, 20, 58998784, 62029824, 352256, 0, null, 73990144]
transfer
[4, 1, 0, 0, 240, 115476, 117.828, 135.95, 4.307, 1.628, 6.588, 10, 58507264, 61767680, 352256, 0, null, 400, 1218, 73809920]
[4, 1, 0, 0, 240, 115477, 118.001, 136.638, 4.325, 1.617, 6.831, 20, 58490880, 61685760, 352256, 0, null, 400, 1218, 74268672]
[4, 1, 0, 0, 240, 115475, 140.223, 162.68, 5.484, 1.939, 8.485, 20, 58818560, 61915136, 352256, 0, null, 400, 1218, 74121216]
corrected
[4, 1, 0, 0, 240, 112195, 116.195, 133.697, 4.654, 1.415, 8.311, 30, 58966016, 62029824, 352256, 0, null, 74596352]
[4, 1, 0, 0, 240, 112194, 125.859, 147.815, 4.781, 1.739, 7.697, 0, 58916864, 61865984, 352256, 0, null, 74301440]
[4, 1, 0, 0, 240, 112195, 119.455, 138.858, 4.472, 1.55, 7.681, 30, 58949632, 62095360, 352256, 0, null, 74285056]
sample1
[4, 1, 0, 0, 240, 112035, 122.258, 143.937, 4.908, 1.749, 7.424, 30, 58818560, 61947904, 352256, 0, null, 74235904]
[4, 1, 0, 0, 240, 112035, 121.752, 142.673, 5.092, 1.683, 7.37, 20, 59162624, 62062592, 352256, 0, null, 74301440]
[4, 1, 0, 0, 240, 112034, 114.945, 132.544, 4.367, 1.461, 6.931, 10, 58671104, 61718528, 352256, 0, null, 74072064]
sample2
[4, 1, 0, 0, 240, 112035, 144.844, 176.933, 7.012, 2.4, 10.81, 10, 58687488, 61849600, 352256, 0, null, 74170368]
[4, 1, 0, 0, 240, 112034, 123.613, 144.377, 4.999, 1.553, 7.823, 20, 59752448, 62898176, 352256, 0, null, 74399744]
[4, 1, 0, 0, 240, 112034, 149.5, 185.643, 9.098, 3.619, 15.113, 30, 58736640, 61898752, 352256, 0, null, 74104832]
sample3
[4, 1, 0, 0, 240, 111795, 141.414, 170.945, 7.148, 1.886, 9.997, 0, 59899904, 62963712, 352256, 0, null, 74219520]
[4, 1, 0, 0, 240, 111794, 132.155, 156.283, 5.439, 1.642, 8.002, 0, 59965440, 63225856, 352256, 0, null, 74235904]
[4, 1, 0, 0, 240, 111794, 130.81, 153.543, 5.105, 1.783, 7.547, 0, 60096512, 63193088, 352256, 0, null, 73973760]
sample4
[4, 1, 0, 0, 240, 111714, 148.833, 185.174, 6.209, 4.313, 14.337, 0, 60080128, 63111168, 352256, 0, null, 74252288]
[4, 1, 0, 0, 240, 111715, 137.875, 162.665, 5.585, 1.944, 8.251, 0, 60014592, 63127552, 352256, 0, null, 74153984]
[4, 1, 0, 0, 240, 111715, 130.497, 153.766, 4.985, 1.71, 7.693, 30, 58982400, 62242816, 352256, 0, null, 74432512]
sample5
[4, 1, 0, 0, 240, 111795, 138.212, 163.669, 5.16, 1.79, 8.26, 0, 59834368, 63111168, 352256, 0, null, 74055680]
[4, 1, 0, 0, 240, 111794, 136.848, 161.263, 5.509, 1.835, 8.065, 0, 60096512, 63045632, 352256, 0, null, 74022912]
[4, 1, 0, 0, 240, 111794, 123.204, 144.793, 4.697, 1.689, 7.567, 0, 60293120, 63291392, 352256, 0, null, 74055680]
sample6
[4, 1, 0, 0, 240, 111714, 137.297, 163.424, 6.01, 1.76, 8.493, 0, 59768832, 62898176, 352256, 0, null, 74301440]
[4, 1, 0, 0, 240, 111714, 139.485, 164.837, 5.251, 1.743, 7.954, 0, 60178432, 63078400, 352256, 0, null, 74268672]
[4, 1, 0, 0, 240, 111714, 133.896, 159.191, 5.696, 1.769, 7.913, 0, 60145664, 64421888, 352256, 0, null, 73924608]
sample7
[4, 1, 0, 0, 240, 111794, 155.495, 189.081, 7.278, 2.737, 10.417, 20, 59932672, 63045632, 352256, 0, null, 73973760]
[4, 1, 0, 0, 240, 111794, 135.216, 161.231, 5.202, 1.928, 7.938, 10, 59785216, 62996480, 352256, 0, null, 74465280]
[4, 1, 0, 0, 240, 111795, 125.518, 145.85, 5.015, 1.595, 7.486, 0, 59015168, 62160896, 352256, 0, null, 74022912]
sample8
[4, 1, 0, 0, 240, 111796, 126.699, 148.295, 5.415, 1.904, 8.006, 30, 59867136, 63094784, 352256, 0, null, 74170368]
[4, 1, 0, 0, 240, 111795, 154.662, 190.906, 8.223, 3.459, 11.959, 30, 60063744, 63094784, 352256, 0, null, 73957376]
[4, 1, 0, 0, 240, 111794, 130.213, 152.461, 5.406, 1.782, 7.826, 10, 59555840, 62750720, 352256, 0, null, 74432512]
sample9
[4, 1, 0, 0, 240, 111794, 126.46, 147.36, 5.148, 1.718, 7.325, 0, 59703296, 62881792, 352256, 0, null, 74072064]
[4, 1, 0, 0, 240, 111795, 121.243, 140.658, 4.58, 1.505, 7.22, 10, 59801600, 62947328, 352256, 0, null, 73924608]
[4, 1, 0, 0, 240, 111794, 118.941, 139.02, 4.827, 1.666, 7.324, 10, 59752448, 62767104, 352256, 0, null, 74252288]
sample10
[4, 1, 0, 0, 240, 111795, 132.26, 158.22, 5.439, 1.826, 7.795, 20, 59080704, 62291968, 352256, 0, null, 73662464]
[4, 1, 0, 0, 240, 111794, 121.941, 141.196, 5.095, 1.507, 7.444, 30, 59801600, 63143936, 352256, 0, null, 74121216]
[4, 1, 0, 0, 240, 111795, 114.288, 150.517, 6.128, 4.394, 10.164, 20, 59785216, 62963712, 352256, 0, null, 74366976]
sample11
[4, 1, 0, 0, 240, 111794, 148.784, 178.336, 6.636, 1.923, 9.071, 10, 60047360, 63209472, 352256, 0, null, 74170368]
[4, 1, 0, 0, 240, 111795, 144.643, 172.152, 5.787, 1.925, 8.411, 10, 60129280, 63193088, 352256, 0, null, 74235904]
[4, 1, 0, 0, 240, 111794, 152.378, 182.858, 5.945, 1.976, 8.958, 30, 59981824, 63193088, 352256, 0, null, 74399744]
sample12
[4, 1, 0, 0, 240, 111954, 166.285, 205.181, 6.796, 2.438, 10.538, 40, 60030976, 63143936, 352256, 0, null, 74334208]
[4, 1, 0, 0, 240, 111955, 168.204, 238.321, 8.96, 2.917, 13.497, 40, 59916288, 62996480, 352256, 0, null, 74317824]
[4, 1, 0, 0, 240, 111954, 146.815, 175.077, 5.908, 1.956, 8.576, 20, 59817984, 62996480, 352256, 0, null, 74465280]
oneBefore
[1, 1, 0, 0, 60, 28317, 30.106, 36.512, 0.088, 1.749, 2.19, 0, 15384576, 15958016, 294912, 0, null, 69369856]
[1, 1, 0, 0, 60, 28316, 31.174, 38.409, 0.061, 1.914, 2.468, 0, 15351808, 15843328, 294912, 0, null, 69812224]
[1, 1, 0, 0, 60, 28316, 33.168, 40.535, 0.069, 2.131, 2.759, 0, 15466496, 15810560, 294912, 0, null, 70123520]
oneAfter
[1, 1, 0, 0, 60, 28116, 33.996, 42.121, 0.086, 2.201, 2.845, 0, 15433728, 15876096, 294912, 0, null, 69926912]
[1, 1, 0, 0, 60, 28116, 29.985, 36.222, 0.064, 2.021, 2.578, 0, 15417344, 15958016, 294912, 0, null, 70189056]
[1, 1, 0, 0, 60, 28116, 35.898, 45.368, 0.099, 2.682, 3.237, 0, 15450112, 15925248, 294912, 0, null, 69713920]
fourBefore
[4, 1, 0, 0, 240, 112594, 147.766, 191.068, 7.065, 3.971, 11.372, 10, 59850752, 62947328, 352256, 0, null, 74170368]
[4, 1, 0, 0, 240, 112596, 122.651, 143.736, 4.514, 1.596, 7.113, 20, 59555840, 62619648, 352256, 0, null, 73891840]
[4, 1, 0, 0, 240, 112594, 128.783, 151.55, 4.824, 1.673, 7.667, 30, 59523072, 62783488, 352256, 0, null, 74448896]
fourAfter
[4, 1, 0, 0, 240, 111794, 126.672, 163.284, 7.26, 4.406, 11.217, 10, 59244544, 62406656, 352256, 0, null, 73842688]
[4, 1, 0, 0, 240, 111794, 121.063, 141.764, 5.237, 1.695, 7.158, 20, 59670528, 62767104, 352256, 0, null, 74760192]
[4, 1, 0, 0, 240, 111794, 123.275, 144.139, 4.912, 1.592, 7.321, 20, 59604992, 62816256, 352256, 0, null, 73859072]
eightBefore
[8, 1, 0, 0, 480, 224964, 242.959, 285.989, 10.477, 1.735, 13.657, 50, 117653504, 125812736, 507904, 0, null, 75399168]
[8, 1, 0, 0, 480, 224964, 247.177, 317.093, 12.5, 3.884, 16.326, 40, 118128640, 125239296, 557056, 0, null, 75186176]
[8, 1, 0, 0, 480, 224963, 245.575, 323.322, 13.221, 3.93, 17.182, 30, 119324672, 125927424, 647168, 0, null, 74760192]
eightAfter
[8, 1, 0, 0, 480, 223371, 277.914, 335.377, 16.69, 3.352, 21.866, 40, 117293056, 125534208, 507904, 0, null, 74973184]
[8, 1, 0, 0, 480, 223371, 262.942, 321.149, 13.226, 1.9, 16.927, 20, 118226944, 126156800, 507904, 0, null, 74579968]
[8, 1, 0, 0, 480, 223372, 251.254, 296.657, 11.842, 1.794, 14.946, 0, 117751808, 125353984, 507904, 0, null, 74956800]
fieldsBefore
[4, 1, 0, 0, 240, 115476, 128.953, 151.011, 5.072, 1.66, 7.72, 10, 59621376, 62865408, 352256, 0, null, 400, 1218, 73908224]
[4, 1, 0, 0, 240, 115477, 125.755, 147.672, 4.734, 1.664, 7.181, 10, 59703296, 63062016, 352256, 0, null, 400, 1218, 74039296]
[4, 1, 0, 0, 240, 115477, 131.471, 154.896, 5.225, 1.815, 7.741, 20, 59211776, 62210048, 352256, 0, null, 400, 1218, 73891840]
fieldsAfter
[4, 1, 0, 0, 240, 114675, 130.987, 166.276, 5.317, 2.279, 11.159, 20, 59736064, 62832640, 352256, 0, null, 400, 1218, 74350592]
[4, 1, 0, 0, 240, 114676, 132.374, 155.092, 5.257, 1.972, 7.544, 30, 58441728, 61685760, 352256, 0, null, 400, 1218, 74170368]
[4, 1, 0, 0, 240, 114678, 130.586, 153.336, 4.825, 1.792, 7.303, 20, 59457536, 62668800, 352256, 0, null, 400, 1218, 74268672]
```

Run the following command from the repository root to recompute the trial decisions from the recorded data. The expected output is [[1, 3], 111794, 111794]. The first element lists accepted trials. The other elements give the last accepted and final allocation medians.

```sh
ruby - docs/issues/20261219204723_history-interruptions-and-identity.md <<'RUBY'
require "json"
DATA_LINES = File.readlines(ARGV.fetch(0), chomp: true)
def samples(name)
  start = DATA_LINES.index(name) || abort(name)
  rows = DATA_LINES.slice(start + 1, 3).map { |line| JSON.parse(line) }
  abort name unless rows.size == 3 && rows.all? { |r| r[2, 3] == [0, 0, 60 * r[0]] }
  rows.map { |r| [*r[5..14], r.last] }.transpose
end
control = samples("corrected")
limits = control.drop(1).map { |series| series.max * 1.15 }
best = control.first.sort[1]
accepted = (1..12).select do |trial|
  medians = samples("sample#{trial}").map { |series| series.sort[1] }
  next unless medians.first <= best - 40 && medians.drop(1).zip(limits).all? { |value, limit| value <= limit }
  best = medians.first
end
final = samples("fourAfter").map { |series| series.sort[1] }
abort unless final.first <= best && final.drop(1).zip(limits).all? { |value, limit| value <= limit }
p [accepted, best, final.first]
RUBY
```

## Next

The [history codec checks](20261219212053_history-column-codecs.md) cover custom serialization separately. Measure waits on a dedicated host before tightening latency limits. Callable resolvers, historical key reuse, separate database connections and SQL generated for later execution still require application coordination. Review existing history under the retention policy. The tests do not rewrite older rows or reserve versions for detached SQL.

## Source

- docs/changelogs/20261219204723_history-interruptions-and-identity.md
- docs/issues/20261219202427_full-writes-and-isolation.md
- spec/integration/history_interruptions_spec.rb
- spec/integration/history_identity_writers_spec.rb
- spec/active_version/error_handling_spec.rb
- usr/scripts/check_history_mutations.rb
- benchmarks/postgresql_writers.rb
