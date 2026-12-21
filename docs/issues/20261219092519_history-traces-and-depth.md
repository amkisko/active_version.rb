# History traces, writer schedules and replay depth

## Participants

Andrei Makarov (@amkisko)

## Decisions

Keep the command model and projection checks in RSpec. Run the independent schedule search, mutation checks and depth probe on demand. See spec/README.md. Ruby 4.0.2 on arm64 Darwin, working tree at 0e5e5a5 with the preceding uncommitted changes. The episode started at 09:25:19 UTC on 2026-12-19.

## Effects

1. A save with unchanged values after undo deleted the redo branch. The revision callback ran before Active Record decided whether to issue an update. Six of eight default traces failed, each shrinking to a single unchanged save that created a duplicate snapshot. A separate example confirmed loss of redo. Check pending changes before truncation. For the tested commands, the oracle compares the persisted title, cursor and ordered snapshot values after every step. A rollback restores the pre-command state. Shrinking finds a trace that fails after no further single deletion, without guaranteeing the shortest possible trace or the same cause.
2. Generated single and explicit batch SQL treated creates as update pairs and produced an empty payload on clean destroys. Use the same filtered snapshots as callback writes. This changes what is retained on destroy. Review the allowlist before upgrading.
3. On a serialized collection, redaction exposed the number of items through the number of placeholders. Any audit reader could count them. No raw element disclosure was observed. An enum mask could become nil when normalization followed redaction. Normalize first. Apply one mask per snapshot field and two for an update pair. Synthetic tests include an encrypted-attribute declaration and compaction. No keys or production data were used. Existing rows were untouched.
4. Two retained reads over 11 rows instantiated 22 records. The version and time queries now omit empty JSON changes. The regression allows at most four records across those two reads. A discarded-only prefix still returns the prior blank snapshot. A missing version before the first event returns nil. The query can still scan discarded rows. Full histories still materialize the complete prefix.
5. The schedule checker visits reachable states for two and three writers over two keys, with starting maxima 1 and 0, repeated keys, reversed inputs and all 4 or 8 commit masks. A transition takes one lock, reads committed maxima, stages events or ends a transaction. The oracle compares committed keys with serial writer order, checks contiguity per key and validates the surviving writer set. Ordered locking completed in all cases (81 and 452 visited states summed over masks). Unordered locking exposed a cycle. Unlocked reads exposed a version collision. This finite abstraction omits cancellation, fairness, timing and database-specific lock modes.
6. PostgreSQL checks exercise actual blocking, including a third writer queued behind another waiter. Checking only the leader as blocker timed out. The test now accepts only known participants as blockers. A separate NOWAIT probe checks that a reversed batch waits at the lower key before taking the higher key. Three shuffled runs passed 17 examples each. These checks do not prove deadlock freedom for arbitrary application transactions.

## Reproduction

Save the starting library before editing. The original checkout had local changes. Use a disposable test database only. The test helper empties tables. Run from the repository root in a POSIX shell. For SQLite leave PostgreSQL connection variables unset and use a host without a default PostgreSQL connection.

```sh
mkdir -p tmp/next/base
cp -R lib tmp/next/base/
export POLYRUN_COVERAGE_DISABLE=1
files="spec/integration/audit_projection_spec.rb spec/integration/audit_batch_writers_spec.rb spec/integration/revision_traces_spec.rb spec/integration/revisions_spec.rb spec/integration/audit_history_spec.rb spec/integration/audit_combiner_spec.rb spec/integration/jsonb_audit_payload_spec.rb spec/integration/table_storage_without_changes_column_spec.rb spec/integration/configurable_identity_spec.rb"
bundle exec ruby -Itmp/next/base/lib -S rspec $files
bin/rspec $files
BUNDLE_GEMFILE=gemfiles/rails72.gemfile bundle exec rspec $files
bin/rspec
for seed in 1 32 64 128 256 512 1024 4096; do
  HISTORY_SEED=$seed POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/revision_traces_spec.rb || break
done
bundle exec ruby usr/scripts/check_audit_schedules.rb
bundle exec ruby usr/scripts/check_history_mutations.rb
```

All 72 seeded traces passed after the fix, covering 1440 command steps. The extra 64 traces ran on SQLite. Nine isolated changes were caught by expectation failures in the selected examples. Their unmodified controls passed. The runner checks the actual loaded library file. Its first path comparison failed on a temporary directory alias and now uses file identity. The mutations target event order, rollback, version increments, exclusions, redaction, collection size, composite identity, replay and unchanged saves. This is a fixed fault set.

The first schedule implementation cleared committed rows prematurely and flagged a serial run. The corrected model retains committed rows. To test its own oracle, the following mutation suppresses all commits whenever any writer rolls back. The initial checker exited zero. Adding an independent survivor check made it exit 1 with unexpected results for ordered.

```sh
sed 's/unless @rollback\[index\] == 1/unless @rollback.positive?/' usr/scripts/check_audit_schedules.rb >tmp/next/omitted.rb
bundle exec ruby tmp/next/omitted.rb
```

The PostgreSQL run used the isolated PostgreSQL 18.1 cluster from the previous episode, with five worker databases.

```sh
export PGHOST="$PWD/tmp/writers" PGPORT=55442 PGUSER=postgres TEST_DB_NAME=active_version_test POLYRUN_COVERAGE_DISABLE=1
bundle exec ruby -Itmp/next/base/lib -S rspec $files
bundle exec rspec $files
BUNDLE_GEMFILE=gemfiles/rails72.gemfile bundle exec rspec $files
for seed in 7 42 71; do bundle exec rspec spec/integration/audit_batch_writers_spec.rb --order rand:$seed; done
bundle exec rspec --format progress
unset TEST_DB_NAME POLYRUN_COVERAGE_DISABLE
POLYRUN_COVERAGE=1 ./bin/polyrun parallel-rspec --workers 5 --merge-failures -- env -u DATABASE_URL bundle exec rspec
./bin/polyrun merge-coverage -i 'coverage/polyrun-fragment-worker*.json' -o tmp/next/merged.json --format json,cobertura,console
```

Both adapters initially failed 12 of 130 examples. The count includes repeated manifestations of the same defects and the materialization budget. Active Record 8.1.3 and 7.2.3.2 passed the focused suite after the changes, with 12 pending on SQLite. The parallel PostgreSQL run passed all five workers. The explicit worker-only merge measured 3150 of 3399 lines (92.67 percent) across 39 files.

## Pressure

The probe seeds two SQLite histories in memory. One keeps all changes and the other keeps the last three. Each gets one warmup. A round reads each once and checks the resulting values. At 10, 100 and 1000 versions there are 20 rounds per process. At 10000 and 100000 there are two and one. For those larger loads the stage statistic is the maximum or single observation, unsuitable for tail estimates. SQLite page bytes measure fixture storage. CPU time is an energy proxy. Network is not_in_scope. Process peak RSS includes both fixtures and warmup. Do not attribute it to one stage.

```sh
bundle exec ruby benchmarks/audit_depth.rb --self-test
bundle exec ruby benchmarks/audit_depth.rb 10 --check
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/audit_projection_spec.rb
```

Calibration produced [19,119]. The initial 10-version probe separated 0.388 and 0.337 ms stage p95 from 8.352 CPU and 8.412 wall ms. It failed the discarded-row gate. Each optimization ran the then-current five projection examples and three fresh 1000-version samples. All five examples passed in each round. The later privacy cases bring this file to seven examples.

For raw process samples, save this optional wrapper as tmp/next/run. Add "--check" after sys.argv[1] in the child command for the final gate. For the old run insert "-Itmp/next/base/lib","-ractive_record","-ractive_version" before the benchmark path. The earlier capture predates the last redaction change, which affects writes. The depth probe seeds through direct SQL.

```sh
set -e
for n in "$@"; do
python3 -c 'import json,resource,subprocess,sys
row=json.loads(subprocess.check_output(["bundle","exec","ruby","benchmarks/audit_depth.rb",sys.argv[1]]))
print(json.dumps(row+[resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss*(1 if sys.platform=="darwin" else 1024)]))' "$n"
done
```

Use sh tmp/next/run 10 1000 1000 10 10 1000 1000 1000 for initial calibration and sh tmp/next/run 1000 1000 1000 for each candidate. Compare old and final at each depth with three fresh processes per version. Medians drive the local gate. Cycle 1 targets at most 60 retained records over 20 reads. Later cycles target fewer objects except cycle 5, which required at least two percent lower CPU without extra objects. Keep at most 40 reads and 356352 SQLite bytes. Local high-load limits were 275 CPU ms, 277 wall ms, 10.82 dense p95 ms, 1 retained p95 ms and 83800000 RSS bytes. Timing and RSS use approximately 15 percent headroom on initial medians or the dense maximum, with a tighter retained target. Only the query and retained record checks are portable.

Rows give depth, rounds, queries, full records, retained records, objects, CPU ms, wall ms, full and retained stage ms, SQLite bytes and process RSS bytes. Each row gives medians across processes.

```text
base-depth-10 10 20 40 200 200 21387 8.395 8.419 0.387 0.275 69632 68206592
base-depth-1000 1000 20 40 20000 20000 1149988 238.953 240.553 8.343 5.79 356352 72826880
c1 1000 20 40 20000 60 712467 152.42 152.961 8.879 0.593 356352 72826880
c2 1000 20 40 20000 60 672347 141.819 142.623 8.544 0.528 356352 72925184
c3 1000 20 40 20000 60 612167 139.262 139.508 8.67 0.599 356352 72679424
c4 1000 20 40 20000 60 592067 137.144 138.029 8.447 0.497 356352 72925184
c5 1000 20 40 20000 60 592068 135.671 136.216 7.889 0.576 356352 73023488
c6 1000 20 40 20000 60 571968 135.265 135.473 8.785 0.553 356352 73203712
c7 1000 20 40 20000 60 551907 135.238 136.007 8.466 0.584 356352 73318400
c8 1000 20 40 20000 60 551307 136.475 136.811 8.28 0.52 356352 73236480
c9 1000 20 40 20000 60 551147 135.102 135.43 8.298 0.582 356352 73334784
c10 1000 20 40 20000 60 550587 136.12 136.44 8.534 0.552 356352 73269248
c11 1000 20 40 20000 60 550587 130.824 131.306 8.332 0.548 356352 73367552
ladder-old-10 10 20 40 200 200 21388 8.979 9.008 0.305 0.243 69632 66650112
ladder-old-100 100 20 40 2000 2000 123988 32.762 32.868 1.052 0.872 90112 70107136
ladder-old-1000 1000 20 40 20000 20000 1149988 236.986 237.387 8.044 4.695 356352 70434816
ladder-old-10000 10000 2 4 20000 20000 1141077 229.804 230.536 69.001 47.893 2899968 100909056
ladder-old-100000 100000 1 2 100000 100000 5700582 1149.878 1155.657 672.582 482.253 29368320 352239616
ladder-final-10 10 20 40 200 60 16148 8.749 8.846 0.375 0.259 69632 68222976
ladder-final-100 100 20 40 2000 60 64747 19.307 19.344 0.869 0.323 90112 70877184
ladder-final-1000 1000 20 40 20000 60 550747 134.723 135.713 8.301 0.524 356352 73252864
ladder-final-10000 10000 2 4 20000 6 541153 121.718 122.073 60.094 1.156 2899968 95174656
ladder-final-100000 100000 1 2 100000 3 2700620 592.896 594.171 587.701 6.4 29368320 322846720
```

Cycle 1 filtered empty JSON rows. Cycle 2 read the action once per event. Cycle 3 transformed values directly. Cycle 4 reused the immutable built-in JSON providers. Cycle 5 tried the column hash and missed the CPU target. Cycle 6 reused symbol names. Cycle 7 froze string literals. Cycle 8 used a typed predicate for empty payloads. Cycle 9 removed a hash copy but would also have removed a source column named audit_version, so it was reverted. Cycle 10 used a typed version predicate. Cycle 11 cached the destination lookup without reducing allocations and was reverted. The final ladder retains eight changes.

Each line below expands a median row into its process samples. Fields are in the same order.

```text
base-depth-10 [[10,20,40,200,200,21387,8.395,8.419,0.387,0.275,69632,68206592],[10,20,40,200,200,21387,8.263,8.371,0.308,0.45,69632,68108288],[10,20,40,200,200,21388,8.556,8.579,0.418,0.264,69632,68534272]]
base-depth-1000 [[1000,20,40,20000,20000,1149988,238.953,240.553,8.176,5.79,356352,72826880],[1000,20,40,20000,20000,1149988,230.794,231.671,8.016,5.639,356352,72843264],[1000,20,40,20000,20000,1149987,244.755,248.56,9.404,5.972,356352,72761344],[1000,20,40,20000,20000,1149988,239.282,284.411,9.406,6.25,356352,73203712],[1000,20,40,20000,20000,1149988,237.713,238.325,8.343,5.705,356352,72761344]]
c1 [[1000,20,40,20000,60,712467,151.947,152.292,8.748,0.596,356352,72826880],[1000,20,40,20000,60,712467,157.502,158.291,9.768,0.593,356352,72728576],[1000,20,40,20000,60,712467,152.42,152.961,8.879,0.562,356352,73056256]]
c2 [[1000,20,40,20000,60,672347,142.969,143.441,7.939,0.542,356352,73023488],[1000,20,40,20000,60,672347,141.819,142.426,9.01,0.528,356352,72892416],[1000,20,40,20000,60,672347,141.627,142.623,8.544,0.455,356352,72925184]]
c3 [[1000,20,40,20000,60,612167,136.634,137.047,8.67,0.612,356352,72728576],[1000,20,40,20000,60,612167,139.262,139.508,8.923,0.556,356352,72663040],[1000,20,40,20000,60,612167,140.861,141.174,8.077,0.599,356352,72679424]]
c4 [[1000,20,40,20000,60,592067,137.144,137.905,8.447,0.465,356352,72859648],[1000,20,40,20000,60,592067,137.125,138.029,8.19,0.497,356352,72925184],[1000,20,40,20000,60,592067,148.964,188.621,18.926,0.676,356352,73072640]]
c5 [[1000,20,40,20000,60,592068,135.671,136.216,8.661,0.546,356352,72794112],[1000,20,40,20000,60,592067,134.032,134.211,7.889,0.586,356352,73089024],[1000,20,40,20000,60,592068,137.318,137.696,7.812,0.576,356352,73023488]]
c6 [[1000,20,40,20000,60,571967,134.03,134.386,8.89,0.631,356352,72925184],[1000,20,40,20000,60,571968,137.202,138.365,8.785,0.453,356352,73334784],[1000,20,40,20000,60,571968,135.265,135.473,8.33,0.553,356352,73203712]]
c7 [[1000,20,40,20000,60,551907,136.046,136.259,9.434,0.579,356352,73318400],[1000,20,40,20000,60,551907,133.604,133.905,7.733,0.603,356352,73351168],[1000,20,40,20000,60,551908,135.238,136.007,8.466,0.584,356352,73138176]]
c8 [[1000,20,40,20000,60,551308,139.354,140.26,9.025,0.574,356352,73236480],[1000,20,40,20000,60,551307,135.615,136.507,8.28,0.442,356352,73285632],[1000,20,40,20000,60,551307,136.475,136.811,8.131,0.52,356352,73154560]]
c9 [[1000,20,40,20000,60,551147,135.102,135.43,7.692,0.582,356352,72957952],[1000,20,40,20000,60,551148,133.58,134.405,8.298,0.488,356352,73334784],[1000,20,40,20000,60,551147,139.408,139.636,9.43,0.589,356352,74268672]]
c10 [[1000,20,40,20000,60,550587,136.12,136.44,8.534,0.566,356352,73269248],[1000,20,40,20000,60,550587,136.057,136.352,9.069,0.552,356352,73302016],[1000,20,40,20000,60,550588,138.895,139.165,8.262,0.546,356352,73121792]]
c11 [[1000,20,40,20000,60,550588,130.824,131.306,8.018,0.548,356352,73416704],[1000,20,40,20000,60,550587,139.463,140.12,9.532,0.639,356352,73367552],[1000,20,40,20000,60,550587,130.75,131.05,8.332,0.452,356352,73236480]]
ladder-old-10 [[10,20,40,200,200,21388,8.979,9.008,0.415,0.243,69632,66600960],[10,20,40,200,200,21388,9.021,9.041,0.267,0.372,69632,66863104],[10,20,40,200,200,21388,8.764,8.777,0.305,0.214,69632,66650112]]
ladder-old-100 [[100,20,40,2000,2000,123988,32.899,32.942,1.052,0.872,90112,69910528],[100,20,40,2000,2000,123988,31.828,31.877,0.956,0.813,90112,70385664],[100,20,40,2000,2000,123988,32.762,32.868,1.054,0.934,90112,70107136]]
ladder-old-1000 [[1000,20,40,20000,20000,1149988,236.986,237.387,8.044,4.695,356352,70434816],[1000,20,40,20000,20000,1149988,235.193,235.468,7.883,4.656,356352,69877760],[1000,20,40,20000,20000,1149988,239.018,239.535,8.391,5.139,356352,70434816]]
ladder-old-10000 [[10000,2,4,20000,20000,1141077,229.155,230.536,68.671,47.893,2899968,100909056],[10000,2,4,20000,20000,1141077,236.737,238.467,70.483,49.593,2899968,100958208],[10000,2,4,20000,20000,1141077,229.804,230.384,69.001,46.631,2899968,94568448]]
ladder-old-100000 [[100000,1,2,100000,100000,5700582,1143.195,1149.303,672.582,476.651,29368320,352239616],[100000,1,2,100000,100000,5700582,1159.84,1210.895,728.577,482.253,29368320,351748096],[100000,1,2,100000,100000,5700582,1149.878,1155.657,668.593,486.986,29368320,352796672]]
ladder-final-10 [[10,20,40,200,60,16148,8.514,8.529,0.375,0.259,69632,68468736],[10,20,40,200,60,16147,8.749,8.846,0.41,0.241,69632,68222976],[10,20,40,200,60,16148,8.853,8.925,0.353,0.308,69632,67846144]]
ladder-final-100 [[100,20,40,2000,60,64748,19.666,19.751,0.963,0.264,90112,70893568],[100,20,40,2000,60,64747,19.307,19.344,0.848,0.398,90112,70877184],[100,20,40,2000,60,64747,19.141,19.183,0.869,0.323,90112,70680576]]
ladder-final-1000 [[1000,20,40,20000,60,550747,134.723,135.713,8.301,0.492,356352,72941568],[1000,20,40,20000,60,550747,138.012,138.427,8.641,0.557,356352,73252864],[1000,20,40,20000,60,550747,134.282,134.551,8.01,0.524,356352,73465856]]
ladder-final-10000 [[10000,2,4,20000,6,541153,126.207,126.391,62.767,1.156,2899968,94978048],[10000,2,4,20000,6,541153,120.541,120.782,59.841,0.927,2899968,95174656],[10000,2,4,20000,6,541153,121.718,122.073,60.094,1.227,2899968,95649792]]
ladder-final-100000 [[100000,1,2,100000,3,2700620,589.933,592.276,585.966,6.246,29368320,322437120],[100000,1,2,100000,3,2700620,592.896,594.171,587.701,6.4,29368320,322846720],[100000,1,2,100000,3,2700620,594.742,597.912,591.341,6.504,29368320,323600384]]
```

At 100000 versions the median single replay over three fresh processes changed from 482.253 to 6.400 ms for compacted data and from 672.582 to 587.701 ms for complete history. The compacted case loaded three audit objects instead of 100000. At depth 10 the stage medians were slightly higher after the change. These measurements do not establish remote performance.

## Short history recheck

HISTORY_LIMITS='{"objects":165000,"cpu_ms":132.22,"wall_ms":132.46,"write_p95_ms":6.44,"replay_p95_ms":1.98,"sqlite_bytes":94208}' bundle exec ruby benchmarks/audit_history.rb --check

The prior short-history timing gate failed during the full run and again after it. Four-source median CPU was 187.332 and 175.439 ms. Wall time was 229.137 and 331.678 ms. The latter run had 26.615 and 3.788 ms write and replay p95 medians. One-minute host load averages during diagnosis exceeded 35. Keep the limits unchanged. To pair the control with the new implementation, use the following order.

```sh
set -e
for side in old final final old old final final old old final; do
  if [ "$side" = old ]; then
    bundle exec ruby -Itmp/next/base/lib -ractive_record -ractive_version benchmarks/audit_history.rb 4
  else
    bundle exec ruby benchmarks/audit_history.rb 4
  fi
done
```

All ten samples exceeded the wall limit, including every control. Median control and candidate were 622.402 and 1163.015 wall ms, 260.223 and 280.137 CPU ms. Reads held at 320. Allocations changed from 161067 to 135384. The timing comparison is inconclusive under this load. A regression remains possible.

## Final checks

The full PostgreSQL run passed 809 examples in 118.43 seconds. SQLite ran 809 in 66.8 seconds with zero failures and 28 pending. These runs used Active Record 8.1.3. The server was stopped with pg_ctl -D tmp/writers/data -m fast stop.

```sh
RUBOCOP_CACHE_ROOT=tmp/writers/rubocop make lint
git diff --check
gem build active_version.gemspec --output tmp/next/active_version.gem
bundle exec ruby -rrubygems/package -e 'package = Gem::Package.new("tmp/next/active_version.gem"); package.verify; p [package.spec.version.to_s, package.spec.files.size, File.size("tmp/next/active_version.gem"), package.spec.files.grep(/^(benchmarks|spec|tmp|usr)\//).size]'
```

RuboCop inspected 151 files with no offenses. RBS and whitespace checks passed. The verified 2.1.3 package contained 76 paths and none under benchmarks, spec, tmp or usr. Package size was 79872 bytes versus 79360 in the prior episode. No runtime dependency changed. No release was published. The README and testing instructions were reviewed as plain text with repository-relative paths. There is no interactive UI or external service in this change.

## Next

Repeat the short-history gate on an idle host before accepting its latency budget. Review pre-existing audit data for collection length disclosure and application retention requirements. Review the additional allowed fields on SQL destroy snapshots. Assess large uncombined histories and non-JSON storage separately before expanding the optimization.

## Source

- docs/issues/20261219083311_executable-history-checks.md
- rfcs/0007-audit-batch-writers.md
- spec/integration/revision_traces_spec.rb
- spec/integration/audit_projection_spec.rb
- spec/integration/audit_batch_writers_spec.rb
- usr/scripts/check_audit_schedules.rb
- usr/scripts/check_history_mutations.rb
- benchmarks/audit_depth.rb
