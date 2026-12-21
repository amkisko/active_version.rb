# PostgreSQL revision navigation and wide audit updates

## Participants

Andrei Makarov (@amkisko)

## Decisions

Test the working tree at 0e5e5a5 including the earlier uncommitted changes. The episode ran from 14:17:43 through 14:32:26 UTC on 2026-12-19. Use RFC-0008 for the proposed branch behavior. Keep the existing public API, caller coordination for detached SQL, and separate migration for installed triggers. No historical data or dependencies changed.

## Effects

1. High impact, high confidence. At READ COMMITTED, a writer held the source lock, the reader selected a snapshot, then the writer replaced the branch before committing. Waiting on the subsequent save was too late. Redo accepted a replaced slot. Undo restored B and explicit switch restored C when the committed target was D. A populated Active Record query cache independently hid replacement. The tests wait for pg_blocking_pids to confirm the actual dependency, and include a rollback control. Lock the source before querying the history, read uncached and keep the lock through restore. Recheck the selected identity on redo.
2. High impact, high confidence. Even after the first fix, opening undo could save a stale B as the redo snapshot after a peer committed C. Compare the projected database values with the originally loaded values while obtaining the source lock. Reject a mismatch and let the caller inspect a fresh instance. This is a first-undo check. A successful explicit switch can still replace a live edit. Applications requiring serialization across their initial read and subsequent edits must lock for that whole interval. The experiments assume one transactional database, stable keys and cooperative history writers.
3. High impact, high confidence. In a separate SQLite control, a failing notification listener left the source at C and an extra audit when the outer transaction rescued the exception. Joining that transaction reproduced the failure. A savepoint restores B, its branch cursor and the original audits. The new mutation tests this distinction. Already delivered notifications cannot be recalled.
4. Medium impact, high confidence. Both PostgreSQL trigger functions failed with an ambiguous column when the destination version column was named new_version. Qualify the column with the destination table. Wide audit updates converted OLD to JSONB in the predicate for every field and again for every changed field. Convert each row once and stop before expanding equal rows. A 128-column regression checks exact sparse, dense, null and nested pairs, event counts and a no-op. Audit comparisons still use JSONB equivalence. SQL null and JSON null have the same audit representation.
5. Medium impact, high confidence for the measured fixture. Keep exact suffix comparison and identity scoping. Use a single PostgreSQL bigint array for at least 100 integer keys. The cutoff is a local implementation choice. Composite and other keys retain Active Record predicates. Tests interleave two sparse 501-version histories, roll back an edit, redo across a gap and retry. A separate partitioned fixture checks composite keys. Explicit selection and validation still transfer O(s) keys and timestamps for a suffix of length s. The optimization reduces allocation during deletion.

Only synthetic fields were used. The trigger retains full create and destroy data, including any identifying fields in a real source. It does not apply the application audit filters. Existing log, notification, backup and retention policies are outside this run. No new telemetry, network recipient, interactive UI, authentication, deployment, device, messaging or learned model is involved. Reviewed the README recovery steps and commands as plain text. The release check covers a local package only.

## Reproduction

The test suite clears its tables. Use an isolated cluster and a shell with brace expansion. The existing disposable cluster had five shard databases. Run SQLite commands separately with no PostgreSQL environment and no reachable default server.

```sh
mkdir -p tmp/pgdepth/base
cp -R lib tmp/pgdepth/base/
gem build active_version.gemspec --output tmp/pgdepth/base.gem
pg_ctl -D tmp/writers/data -l "$PWD/tmp/pgdepth/server.log" -o "-h '' -k $PWD/tmp/pgdepth -p 55449" -w start
export PGHOST="$PWD/tmp/pgdepth" PGPORT=55449 PGUSER=postgres TEST_DB_NAME=active_version_test POLYRUN_COVERAGE_DISABLE=1
bundle exec rspec spec/integration/{revision_navigation_writers,wide_trigger}_spec.rb
bundle exec rspec spec/integration/{revision_navigation_writers,postgresql_trigger_contract,wide_trigger}_spec.rb
bundle exec rspec spec/integration/{revision_navigation_writers,postgresql_trigger_contract,wide_trigger,revision_boundaries,revision_traces,generated_triggers}_spec.rb
bundle exec rspec spec/integration/{revision_boundaries,partitioned_tables_postgresql}_spec.rb
bundle exec rspec spec/integration/revision_navigation_writers_spec.rb -e 'first redo'
bundle exec rspec spec/integration/{revision_navigation_writers,revision_boundaries,partitioned_tables_postgresql,revisions,revision_traces,revision_writers,configurable_identity,generated_triggers,wide_trigger,postgresql_trigger_contract}_spec.rb
for seed in 7 42 71; do bundle exec rspec spec/integration/revision_navigation_writers_spec.rb --order rand:$seed; done
HISTORY_TRIPLES=1 bundle exec rspec
HISTORY_TRIPLES=1 BUNDLE_GEMFILE=gemfiles/rails72.gemfile bundle exec rspec spec/integration/{revision_navigation_writers,revision_boundaries,partitioned_tables_postgresql,revisions,revision_traces,revision_writers,configurable_identity,generated_triggers,wide_trigger,postgresql_trigger_contract}_spec.rb
psql -d active_version_test -Atc "select count(*) from pg_namespace where nspname = 'av_probe'"
unset TEST_DB_NAME POLYRUN_COVERAGE_DISABLE HISTORY_TRIPLES
POLYRUN_COVERAGE=1 ./bin/polyrun parallel-rspec --workers 5 --merge-failures -- env -u DATABASE_URL bundle exec rspec
./bin/polyrun merge-coverage -i 'coverage/polyrun-fragment-worker*.json' -o tmp/pgdepth/merged.json --format json,cobertura,console
```

The first two runs failed 3 of 5 and 6 of 17 examples. The first fixes passed 43 examples. The deeper branch controls passed 22. The stale head example failed, then the expanded set passed 99. All three randomized runs passed 6 examples. The pre-subscriber serial suite passed 872 examples and the five parallel workers exited 0. Merging worker fragments alone measured 3197 of 3404 lines (93.92 percent) across 40 files.

```sh
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/{revision_boundaries,revision_traces,revisions}_spec.rb spec/active_version/revisions
for build in base join current; do POLYRUN_COVERAGE_DISABLE=1 bundle exec ruby -Itmp/pgdepth/$build/lib -S rspec spec/integration/revision_boundaries_spec.rb -e 'rolls redo back'; done
POLYRUN_COVERAGE_DISABLE=1 HISTORY_TRIPLES=1 bin/rspec
bundle exec ruby usr/scripts/check_history_mutations.rb
RUBOCOP_CACHE_ROOT=tmp/pgdepth/rubocop make lint
git diff --check
gem build active_version.gemspec --output tmp/pgdepth/final.gem
bundle exec ruby -rrubygems/package -e 'ARGV.each { |f| package = Gem::Package.new(f); package.verify; files = package.spec.files; abort unless files.include?("lib/active_version/identity.rb") && files.none? { |name| name.start_with?("benchmarks/", "tmp/") }; p [f, File.size(f), files.size] }' tmp/pgdepth/{base,final}.gem
```

The focused SQLite run passed 148 examples with 2 PostgreSQL skips. The subscriber test failed on the baseline and the joined-transaction variant and passed on the final implementation. The full SQLite run had 873 examples, zero failures and 44 pending. RuboCop inspected 159 files with no offenses. RBS and the whitespace check passed. The verified packages grew from 81408 to 82432 compressed bytes with 77 paths each.

The final PostgreSQL 18.1 run with Active Record 8.1.3 passed 873 examples. The 7.2.3.2 subset passed 101. Both included the subscriber regression and all 343 command triples. The mutation runner detected 19 variants, each with a passing control. The schema check returned zero. After all measurements, `pg_ctl -D tmp/writers/data -m fast -w stop` stopped the cluster.

## Pressure protocol

Ruby 4.0.2 on arm64 Darwin 24. PostgreSQL uses a local Unix socket. Network is not_in_scope. Process CPU is a proxy for client work only. Neither CPU nor process_lifetime RSS includes the PostgreSQL server. No energy or server memory claim. The RSS wrapper uses a fresh Python parent per child. One probe runs at a time in a new schema inside a rolled-back transaction. Two warmups precede 20 measured iterations. The self-test returned distinct nearest-rank p95 values [19,119,219]. The first width-20 probe had p95 values 0.150, 0.142 and 0.255 ms, client CPU 1.391 ms and wall 8.673 ms.

Audit runs a no-op, one integer increment and a dense increment. Every pair and all 45 versions including warmup and the initial insert are checked against the iteration index. Branch selects version 1, edits, checks the single retained snapshot and source, then rolls back and verifies the restored count, cursor and title. Audit callbacks are off in branch mode. The read counter includes application SELECTs for verification and excludes SQL internal to the trigger. Wall includes the whole measured loop. Stage p95s cover the named calls. Storage is pg_total_relation_size of the destination, including indexes, inside the transaction. The pressure run finished before the final test and package checks.

```sh
bundle exec ruby benchmarks/postgresql_history.rb --self-test
cat >tmp/pgdepth/sample <<'SH'
set -e
mode=$1
shift
for n in "$@"; do
python3 -c 'import json,resource,subprocess,sys
row=json.loads(subprocess.check_output(["bundle","exec","ruby","benchmarks/postgresql_history.rb",*sys.argv[1:]]))
print(json.dumps(row+[resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss*(1 if sys.platform=="darwin" else 1024)]))' "$mode" "$n"
done
SH
sh tmp/pgdepth/sample branch 20 20 20 500 500 500
sh tmp/pgdepth/sample audit 20 20 20 160 160 160
bundle exec rspec spec/integration/{wide_trigger,postgresql_trigger_contract,generated_triggers}_spec.rb
sh tmp/pgdepth/sample audit 160 160 160
bundle exec rspec spec/integration/{revision_navigation_writers,revision_boundaries,revision_traces,revisions,partitioned_tables_postgresql,revision_writers}_spec.rb
sh tmp/pgdepth/sample branch 500 500 500
sh tmp/pgdepth/sample audit 20 20 20 160 160 160 640 640 640
sh tmp/pgdepth/sample branch 20 20 20 500 500 500 2000 2000 2000
sh tmp/pgdepth/sample audit 20 20 20 160 160 160 160 160 160
```

Per-load median gates, three fresh processes per trial. Use the corrected baseline after source locking and version qualification. Each audit trial targets at least 3 percent lower wall than the best accepted width-160 result. Each branch trial targets strictly fewer allocations than the best depth-500 result. Revert on any guard failure. The following limits are local ceilings, with roughly 15 percent timing and RSS headroom and no read, allocation or storage growth relative to the corrected controls. The audit CPU ceiling uses the earlier, higher client CPU median. No continuous CI threshold changed.

- Audit at width 160 allows 0 reads, 990 allocations, 3.27 CPU ms, 219.443 wall ms, 3.16, 3.33 and 6.76 ms stage p95, 73728 storage bytes and 76900000 RSS bytes.
- Branch at depth 500 allows 240 reads, 166929 allocations, 149 CPU ms, 175 wall ms, 3.78 and 7.56 ms stage p95, 155648 storage bytes and 83700000 RSS bytes.

All six audit trials passed 14 examples each. All six branch trials passed 73 each. Each line gives the single change, primary series, ceiling, measured median and decision. Timings are local observations. A failed gate does not establish a causal slowdown.

1. Convert OLD once per update, wall at most 212.86, measured 18.301, kept.
2. Stop before expanding unchanged JSONB, wall at most 17.752, measured 17.316, kept.
3. Join expanded rows by field name, wall at most 16.797, measured 17.871, reverted for wall.
4. Omit empty aggregate conversion, wall at most 16.797, measured 17.016, reverted for wall.
5. Aggregate native JSONB arrays, wall at most 16.797, measured 17.102, reverted for wall.
6. Merge duplicate insert plans for AFTER triggers, wall at most 16.797, measured 17.213, reverted for wall.
7. Collect cursor nodes with reverse_each instead of reduce, objects at most 166928, measured 166869, kept.
8. Pass one integer array for large PostgreSQL deletions, objects at most 166868, measured 147089, kept.
9. Read only persisted payload fields for branch comparison, objects at most 147088, measured 146769, kept.
10. Ordered take for latest comparison, objects at most 146768, measured 146729, kept.
11. Reuse resolved version column in explicit switch, objects at most 146728, measured 146689, reverted for selection p95.
12. Build deletion keys in the comparison buffer, objects at most 146728, measured 146689, kept.

At width 160, the original median was 219.320 ms. The two retained changes measured 17.316 ms during optimization. All nine later verification samples together had a median of 19.988 ms. The spread reached 32.352 ms. The 3 percent selection threshold is smaller than the observed variation. Attribute the large combined effect to removing repeated conversion. Do not infer a precise independent benefit for the equality shortcut. Width 640 was an exploratory final-only check.

At depth 500 the original median was 140.120 ms, 220 reads and 165409 allocations. Source locking took this to 152.035 ms, 240 reads and 166929 allocations. Final verification measured 155.006 ms, 240 reads and 146689 allocations. The additional read per selection is intentional. Allocation fell while total time increased relative to the initial baseline. The first stale-head guard allocated two unnecessary empty arrays per iteration. The last run removes them. Depth 2000 was an exploratory final-only check.

SQLite controls used the same revision_navigation probe and the sample wrapper from docs/issues/20261219103324_translation-trigger-and-navigation.md with a copy of lib, the probe, pressure_probe and the two support files under each build. Run `for build in base current join cache; do sh tmp/pgdepth/$build/sample 100 100 100; done`. The join copy passed requires_new false only on redo. The cache copy replaced uncached dispatch with a direct block call. Current navigation took 93347 allocations versus 87071 before and 87147 with join. Disabling the cache bypass did not change that count. Retain the savepoint since the joined variant lost rollback. No SQLite timing ceiling was raised.

## Raw samples

PostgreSQL lines give mode, width or depth, reads, allocations, client CPU ms, wall ms, stage p95 ms, destination bytes and RSS bytes. Audit stages are no-op, sparse and dense. Branch stages are switch and edit. SQLite lines omit the mode and give depth, reads, allocations, CPU ms, wall ms, undo p95 ms, redo p95 ms, database bytes and RSS bytes.

```text
original branch
["branch", 20, 220, 50189, 39.8, 48.362, 0.982, 1.065, 65536, 70565888]
["branch", 20, 220, 50189, 40.691, 49.403, 1.109, 1.076, 65536, 70631424]
["branch", 20, 220, 50189, 42.314, 51.884, 1.231, 1.165, 65536, 70483968]
["branch", 500, 220, 165409, 119.267, 140.12, 3.054, 3.688, 155648, 72433664]
["branch", 500, 220, 165409, 132.745, 157.661, 3.307, 4.836, 155648, 72761344]
["branch", 500, 220, 165409, 118.991, 139.852, 2.549, 5.789, 155648, 73039872]
original audit
["audit", 20, 0, 990, 1.391, 8.673, 0.15, 0.142, 0.255, 81920, 65961984]
["audit", 20, 0, 990, 1.488, 9.187, 0.115, 0.215, 0.284, 81920, 66093056]
["audit", 20, 0, 990, 1.703, 9.897, 0.178, 0.184, 0.318, 81920, 66207744]
["audit", 160, 0, 990, 3.761, 226.593, 2.993, 3.064, 6.341, 73728, 66895872]
["audit", 160, 0, 990, 1.923, 214.729, 2.662, 2.808, 5.876, 73728, 66732032]
["audit", 160, 0, 990, 2.839, 219.32, 2.96, 3.05, 6.132, 73728, 66273280]
source lock
["branch", 20, 240, 51709, 43.293, 52.08, 1.248, 1.2, 65536, 70352896]
["branch", 20, 240, 51709, 42.908, 52.588, 1.17, 1.196, 65536, 70582272]
["branch", 20, 240, 51709, 44.994, 54.561, 1.627, 1.067, 65536, 70680576]
["branch", 500, 240, 166929, 129.276, 152.035, 3.286, 6.575, 155648, 72466432]
["branch", 500, 240, 166929, 149.043, 241.586, 4.68, 8.93, 155648, 72695808]
["branch", 500, 240, 166929, 117.519, 136.944, 2.693, 5.219, 155648, 72957952]
qualified version
["audit", 160, 0, 990, 2.465, 218.489, 2.837, 2.891, 5.775, 73728, 66289664]
["audit", 160, 0, 990, 2.579, 220.332, 2.742, 2.895, 5.873, 73728, 66895872]
["audit", 160, 0, 990, 2.449, 219.443, 2.743, 2.8, 6.063, 73728, 66977792]
trial 1
["audit", 160, 0, 990, 1.501, 17.886, 0.188, 0.234, 0.703, 73728, 66863104]
["audit", 160, 0, 990, 1.508, 18.301, 0.284, 0.2, 0.771, 73728, 66437120]
["audit", 160, 0, 990, 1.749, 18.845, 0.308, 0.198, 0.786, 73728, 66912256]
trial 2
["audit", 160, 0, 990, 1.511, 17.296, 0.159, 0.204, 0.77, 73728, 66715648]
["audit", 160, 0, 990, 1.754, 17.851, 0.197, 0.256, 0.741, 73728, 67141632]
["audit", 160, 0, 990, 1.793, 17.316, 0.192, 0.198, 0.691, 73728, 66633728]
trial 3
["audit", 160, 0, 990, 1.527, 17.52, 0.149, 0.238, 0.769, 73728, 66666496]
["audit", 160, 0, 990, 1.618, 18.03, 0.141, 0.258, 0.766, 73728, 66764800]
["audit", 160, 0, 990, 1.645, 17.871, 0.15, 0.236, 0.744, 73728, 66617344]
trial 4
["audit", 160, 0, 990, 1.382, 17.016, 0.161, 0.191, 0.803, 73728, 66568192]
["audit", 160, 0, 990, 1.44, 16.654, 0.133, 0.192, 0.7, 73728, 66699264]
["audit", 160, 0, 990, 1.5, 17.696, 0.153, 0.233, 0.712, 73728, 66797568]
trial 5
["audit", 160, 0, 990, 1.855, 18.557, 0.29, 0.32, 0.696, 73728, 67043328]
["audit", 160, 0, 990, 1.566, 17.102, 0.133, 0.2, 0.759, 73728, 66846720]
["audit", 160, 0, 990, 1.511, 17.083, 0.247, 0.254, 0.694, 73728, 66584576]
trial 6
["audit", 160, 0, 990, 1.465, 17.213, 0.157, 0.209, 0.741, 73728, 66551808]
["audit", 160, 0, 990, 1.451, 16.666, 0.15, 0.184, 0.678, 73728, 66732032]
["audit", 160, 0, 990, 1.621, 17.638, 0.18, 0.325, 0.691, 73728, 66748416]
trial 7
["branch", 500, 240, 166869, 132.095, 154.243, 3.237, 4.414, 155648, 72368128]
["branch", 500, 240, 166869, 136.895, 160.275, 3.31, 6.85, 155648, 72630272]
["branch", 500, 240, 166869, 142.523, 167.305, 3.136, 7.198, 155648, 72695808]
trial 8
["branch", 500, 240, 147089, 120.457, 139.201, 3.313, 3.575, 155648, 71909376]
["branch", 500, 240, 147089, 123.952, 145.805, 3.269, 3.73, 155648, 72089600]
["branch", 500, 240, 147089, 124.52, 144.759, 3.761, 3.887, 155648, 72171520]
trial 9
["branch", 500, 240, 146769, 117.154, 137.97, 3.285, 3.647, 155648, 72417280]
["branch", 500, 240, 146769, 118.661, 139.654, 3.021, 3.468, 155648, 72122368]
["branch", 500, 240, 146769, 116.564, 137.311, 3.056, 3.439, 155648, 72105984]
trial 10
["branch", 500, 240, 146729, 119.045, 141.532, 3.379, 3.719, 155648, 72302592]
["branch", 500, 240, 146729, 122.21, 146.469, 3.73, 4.316, 155648, 72286208]
["branch", 500, 240, 146729, 117.14, 137.072, 3.129, 3.532, 155648, 72138752]
trial 11
["branch", 500, 240, 146689, 137.871, 178.421, 6.095, 6.431, 155648, 72056832]
["branch", 500, 240, 146689, 117.694, 136.845, 3.37, 3.411, 155648, 72122368]
["branch", 500, 240, 146689, 130.916, 158.816, 5.621, 4.004, 155648, 71909376]
trial 12
["branch", 500, 240, 146689, 121.096, 141.797, 3.296, 3.581, 155648, 71925760]
["branch", 500, 240, 146689, 122.141, 143.023, 3.676, 3.651, 155648, 71991296]
["branch", 500, 240, 146689, 117.673, 138.325, 3.335, 3.565, 155648, 71925760]
audit verification
["audit", 20, 0, 990, 2.819, 10.197, 0.368, 0.304, 0.331, 81920, 65994752]
["audit", 20, 0, 990, 1.83, 7.732, 0.181, 0.223, 0.269, 81920, 66142208]
["audit", 20, 0, 990, 1.57, 7.279, 0.3, 0.238, 0.298, 81920, 66322432]
["audit", 160, 0, 990, 2.27, 20.515, 0.252, 0.289, 0.782, 73728, 66699264]
["audit", 160, 0, 990, 2.33, 20.846, 0.272, 0.256, 0.848, 73728, 66650112]
["audit", 160, 0, 990, 2.052, 19.988, 0.191, 0.385, 0.745, 73728, 67059712]
["audit", 640, 0, 990, 4.348, 114.31, 0.517, 0.617, 4.952, 131072, 69812224]
["audit", 640, 0, 990, 4.606, 142.824, 1.082, 1.231, 10.25, 131072, 69582848]
["audit", 640, 0, 990, 5.786, 152.717, 0.762, 0.976, 10.01, 131072, 69697536]
audit repeat
["audit", 20, 0, 990, 1.489, 5.602, 0.104, 0.145, 0.196, 81920, 66191360]
["audit", 20, 0, 990, 1.149, 4.74, 0.077, 0.088, 0.21, 81920, 66289664]
["audit", 20, 0, 990, 1.589, 15.683, 0.193, 0.178, 3.814, 81920, 66453504]
["audit", 160, 0, 990, 1.75, 18.908, 0.166, 0.23, 0.731, 73728, 66748416]
["audit", 160, 0, 990, 1.8, 18.784, 0.163, 0.231, 0.71, 73728, 66945024]
["audit", 160, 0, 990, 1.661, 18.581, 0.129, 0.211, 0.772, 73728, 66764800]
["audit", 160, 0, 990, 2.043, 32.352, 0.179, 0.22, 3.745, 73728, 66945024]
["audit", 160, 0, 990, 1.856, 19.303, 0.283, 0.282, 0.776, 73728, 66895872]
["audit", 160, 0, 990, 1.876, 30.056, 0.197, 0.265, 4.0, 73728, 66846720]
branch with first undo guard
["branch", 20, 240, 51289, 64.324, 102.37, 4.017, 3.108, 65536, 70746112]
["branch", 20, 240, 51289, 70.227, 105.228, 3.367, 3.671, 65536, 70467584]
["branch", 20, 240, 51289, 52.124, 63.351, 1.378, 1.318, 65536, 70615040]
["branch", 500, 240, 146729, 126.574, 148.495, 3.762, 3.729, 155648, 71925760]
["branch", 500, 240, 146729, 126.183, 146.73, 3.4, 3.653, 155648, 72138752]
["branch", 500, 240, 146729, 123.857, 144.99, 3.625, 3.663, 155648, 72024064]
["branch", 2000, 240, 446729, 345.249, 399.798, 8.505, 11.591, 368640, 73711616]
["branch", 2000, 240, 446729, 344.071, 398.129, 8.787, 11.752, 368640, 73498624]
["branch", 2000, 240, 446729, 333.643, 387.934, 8.349, 11.27, 368640, 73777152]
final branch
["branch", 20, 240, 51249, 45.053, 53.926, 1.191, 1.197, 65536, 70516736]
["branch", 20, 240, 51249, 43.692, 52.049, 1.081, 1.057, 65536, 70516736]
["branch", 20, 240, 51249, 45.974, 55.66, 1.252, 1.507, 65536, 70795264]
["branch", 500, 240, 146689, 122.747, 142.381, 3.397, 3.586, 155648, 72286208]
["branch", 500, 240, 146689, 131.42, 155.982, 3.473, 3.961, 155648, 72351744]
["branch", 500, 240, 146689, 130.839, 155.006, 3.729, 3.846, 155648, 72286208]
["branch", 2000, 240, 446689, 356.612, 414.956, 9.027, 12.109, 368640, 73728000]
["branch", 2000, 240, 446689, 338.479, 392.871, 8.773, 11.493, 368640, 73416704]
["branch", 2000, 240, 446689, 336.233, 391.011, 8.507, 11.144, 368640, 74022912]
SQLite base
[100, 204, 87071, 66.012, 66.116, 0.395, 0.421, 77824, 72237056]
[100, 204, 87071, 67.335, 67.508, 0.461, 0.476, 77824, 72876032]
[100, 204, 87071, 66.452, 66.591, 0.467, 0.445, 77824, 72237056]
SQLite current
[100, 204, 93347, 69.396, 69.5, 0.466, 0.469, 77824, 72335360]
[100, 204, 93347, 72.436, 72.659, 0.523, 0.507, 77824, 72450048]
[100, 204, 93347, 71.092, 71.269, 0.527, 0.448, 77824, 72433664]
SQLite join
[100, 204, 87147, 68.145, 68.276, 0.442, 0.397, 77824, 72450048]
[100, 204, 87147, 81.787, 86.728, 1.245, 0.941, 77824, 72318976]
[100, 204, 87147, 67.787, 67.887, 0.507, 0.413, 77824, 71991296]
SQLite cache
[100, 204, 93347, 69.814, 69.914, 0.504, 0.465, 77824, 72269824]
[100, 204, 93347, 69.837, 69.971, 0.488, 0.443, 77824, 72171520]
[100, 204, 93347, 70.146, 70.29, 0.455, 0.451, 77824, 72318976]
```

## Next

Measure server CPU, row transfer and lock duration under remote contention before extrapolating the results. Recheck the integer-array crossover for application-specific key and row widths. Keep serializing detached SQL from generation through execution. Review previously installed SQL and retained history independently.

## Source

- rfcs/0008-revision-branch-edits.md
- docs/issues/20261219103324_translation-trigger-and-navigation.md
- spec/integration/revision_navigation_writers_spec.rb
- spec/integration/revision_boundaries_spec.rb
- spec/integration/partitioned_tables_postgresql_spec.rb
- spec/integration/wide_trigger_spec.rb
- spec/integration/postgresql_trigger_contract_spec.rb
- benchmarks/postgresql_history.rb
- usr/scripts/check_history_mutations.rb
