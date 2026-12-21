# Executable history checks

## Participants

Andrei Makarov (@amkisko)

## Decisions

Keep the bounded model in the regular RSpec suite. The independent inputs are assignments, a transaction outcome and a retention limit. The oracle uses adjacent distinct states for updates and hash overwrite for projected fields. It compares committed source values, stored pairs, versions and every retained replay. A passing count or a correct final state alone misses intermediate corruption.

- Start with A and enumerate two assignments from A, B and C in ordinary, flat, nested and rollback modes. These 36 cases include returns to A and no-ops. Compare a longer trace with two sources and different contexts separately.
- Enumerate the six orders of three field edits under limits 1 and 2. Compare the source and retained prefix after every edit. Clear status explicitly. The translated body follows a separate rule. Clearing it persists nil, then a later validation can copy the default translation back. Test that transition separately.
- Hold allowed inputs fixed and vary excluded and redacted values. Check the persisted projection. Vary one component of a composite key and compare the other histories before and after compaction.
- On PostgreSQL, observe actual blocking through pg_blocking_pids. Check opposite input orders, an empty history, unrelated progress, rollback and a stale SQL preview. Keep the uncoordinated collision as a negative control.
- Use explicit expected snapshots, live value and cursor for the revision branch tests. A cursor belongs to the source object. Reload keeps it and a new lookup uses the stored maximum. Check a failed restore and a reverted edit. For translations use a partial map from source and locale to title, then check fallback separately.

## Effects

High confidence on these fixtures. The pre-change library failed four of nine nested two-write cases. A, B, A stored the two update pairs in reverse order. A nested executor now queues surviving events in the outer capture. Separate destinations keep separate buffers. See RFC-0007 for the return contract.

Combining previously truncated strings, raised on nil or false, and could move a newly excluded value into a later event. A retained update now wraps snapshot values in pairs, respects current field policy and scopes both updates to the complete history key. Invalid payloads stop that merge. Native JSON uses the destination serializer. Removing the count query also removes a redundant scan. Old metadata remains in the table. No production data was inspected or rewritten.

An appended undo could place the cursor behind its new snapshot, so the next edit deleted that history. A failed restore could leave extra snapshots. The write and restore now share a transaction and cursor changes follow savepoint rollback. Locale comparisons now match symbols and strings. One fallback test used an in-memory source because saving a translation can create the default copy.

## Regression commands

Ruby 4.0.2 on arm64 Darwin. The starting library was copied from the working tree at 0e5e5a5 with uncommitted changes. A clean checkout of that commit differs. To compare a later fix, save the old lib before editing and run the same specs against both versions. Use disposable databases only. The test helper empties test tables.

```sh
mkdir -p tmp/history/base
cp -R lib tmp/history/base/
export POLYRUN_COVERAGE_DISABLE=1
files="spec/integration/audit_history_spec.rb spec/integration/audit_combiner_spec.rb spec/integration/jsonb_audit_payload_spec.rb spec/integration/audit_batch_writers_spec.rb spec/integration/revisions_spec.rb spec/integration/translations_spec.rb spec/integration/configurable_identity_spec.rb spec/active_version/audits/has_audits/audit_combiner_spec.rb"
bundle exec ruby -Itmp/history/base/lib -S rspec $files
bin/rspec $files
BUNDLE_GEMFILE=gemfiles/rails72.gemfile bundle exec rspec $files
bin/rspec
```

The commands use a POSIX shell. For PostgreSQL 18.1 the local test cluster had active_version_test and five worker databases. Use the same files list.

```sh
export PGHOST="$PWD/tmp/writers" PGPORT=55442 PGUSER=postgres TEST_DB_NAME=active_version_test POLYRUN_COVERAGE_DISABLE=1
bundle exec ruby -Itmp/history/base/lib -S rspec $files
bundle exec rspec $files
BUNDLE_GEMFILE=gemfiles/rails72.gemfile bundle exec rspec $files
for seed in 7 42 71; do bundle exec rspec spec/integration/audit_batch_writers_spec.rb --order rand:$seed; done
bundle exec rspec --format progress
unset TEST_DB_NAME POLYRUN_COVERAGE_DISABLE
POLYRUN_COVERAGE=1 ./bin/polyrun parallel-rspec --workers 5 --merge-failures -- env -u DATABASE_URL bundle exec rspec
./bin/polyrun merge-coverage -i 'coverage/polyrun-fragment-worker*.json' -o tmp/history/merged.json --format json,cobertura,console
```

The same 126 examples produced 45 failures on SQLite and 46 on PostgreSQL before the fixes. Both Active Record 8.1.3 and 7.2.3.2 passed after the fixes, with nine PostgreSQL-only skips on SQLite. Failure counts include multiple checks of the same defects. The three shuffled writer runs each passed 14 examples.

The first parallel run exposed five examples that needed another file to create the posts table. POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/active_version/audits/has_audits_spec.rb reproduced five failures in ten examples. Checking the public methods without constructing records passed all ten. All five workers then exited zero. The explicit worker-only merge measured 3141 of 3391 lines across 39 files (92.63 percent). The automatic merge also picked up other fragments.

## Pressure and replication

Use an in-memory SQLite fixture with one or four independent sources. Each process warms four writes per source and measures 20 updates with retention 3, replaying each version. The probe checks values and retained versions. Per-stage p95 is over 20 whole rounds. The object and CPU meters include replay and checks. SQLite pages measure allocated storage. Network is outside this fixture.

```sh
bundle exec ruby benchmarks/audit_history.rb --self-test
bundle exec ruby benchmarks/audit_history.rb 1
bundle exec ruby benchmarks/audit_history.rb --check
HISTORY_LIMITS='{"objects":165000,"cpu_ms":132.22,"wall_ms":132.46,"write_p95_ms":6.44,"replay_p95_ms":1.98,"sqlite_bytes":94208}' bundle exec ruby benchmarks/audit_history.rb --check
```

Calibration returned [19,119]. The direct single-source probe separated write and replay p95 of 1.381 and 0.307 ms from 26.671 CPU and 26.694 wall ms. The default check verifies at most four reads per source per round. It emits raw samples and medians. The optional local limits above passed. HISTORY_LIMITS='{"objects":1}' bundle exec ruby benchmarks/audit_history.rb --check exited 1 as intended. Recalibrate host-specific limits after changing runtime or hardware.

The performance baseline includes the correctness fixes before tuning. The broken reader cannot complete this workload. Use medians across three low and five high samples on the ladders. For each optimization run POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/audit_combiner_spec.rb and three fresh high samples. All 13 focused runs passed 16 examples. The primary target was 320 SELECTs for cycle 1 and fewer allocations thereafter. Keep storage flat. Local timing and process RSS limits used approximately 1.15 times the baseline median, including 82658000 bytes for RSS. The final portable check omits RSS. Save the following optional process-lifetime sampler in tmp/history/run to reproduce that measurement.

```sh
set -e
for n in "$@"; do
python3 -c 'import json,resource,subprocess,sys
row=json.loads(subprocess.check_output(["bundle","exec","ruby","benchmarks/audit_history.rb",sys.argv[1]]))
print(json.dumps(row+[resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss*(1 if sys.platform=="darwin" else 1024)]))' "$n"
done
```

Use sh tmp/history/run 1 4 4 1 1 4 4 4 for the baseline, sh tmp/history/run 4 4 4 per cycle and sh tmp/history/run 4 1 4 4 1 4 1 4 for confirmation. Rows give load, SELECTs, objects, CPU ms, wall ms, write p95 ms, replay p95 ms, SQLite bytes and process RSS bytes. Each row is a vector of medians.

```text
base 1 100 46950 27.777 27.818 1.485 0.416 77824 69337088
base 4 400 187428 114.97 115.179 5.598 1.717 94208 71827456
1 offset instead of count 4 320 179825 101.805 102.063 6.092 1.391 94208 71958528
2 merge into accumulator 4 320 179505 102.561 102.978 4.819 1.332 94208 71876608
3 reuse changes column 4 320 178105 107.181 107.848 5.886 1.386 94208 71942144
4 native JSON type symbols 4 320 170265 105.496 105.671 4.663 1.49 94208 72302592
5 drop redundant null predicate 4 320 168105 104.701 104.918 4.682 1.507 94208 72253440
6 reuse context column 4 320 167945 102.852 103.038 4.383 1.506 94208 72155136
7 reject transform on empty updates 4 320 169825 104.868 105.042 4.712 1.599 94208 72138752
8 skip empty update decoding 4 320 166945 106.154 106.336 4.997 1.495 94208 72040448
9 read final version once 4 320 165705 101.59 101.769 4.328 1.384 94208 72269824
10 skip absent context 4 320 164745 104.785 104.998 4.689 1.431 94208 72073216
11 reject cached action 4 320 164265 104.752 104.899 4.567 3.383 94208 71942144
12 skip empty schema lookup 4 320 161064 100.616 100.731 4.705 1.287 94208 72351744
13 reverse private array in place 4 320 161064 97.19 97.404 4.319 1.271 94208 72335360
final 1 80 40359 24.956 25.066 1.365 0.357 77824 68567040
final 4 320 161064 99.674 99.786 4.524 1.343 94208 72417280
```

Rejected cycle 7 for higher allocation count and cycle 11 for replay latency. After lint cleanup the pluck variant used 161144 objects. Cycle 13 removed the extra copy of the private result array and restored 161064. At high load, SELECTs fell by 20 percent and allocations by about 14 percent versus the corrected baseline. Storage was unchanged. Median process peak RSS increased by 589824 bytes. One confirmation sample reached 6.923 ms write p95. The timing gate uses medians and gives no per-run latency guarantee.

## Final checks

The full PostgreSQL run passed 790 examples in 65.77 seconds. SQLite ran 790 in 56.72 seconds with zero failures and 25 pending. The focused Active Record 7.2 runs preceded the final array allocation change. The full runs used Active Record 8.1.3. The test server was stopped with pg_ctl -D tmp/writers/data -m fast stop.

```sh
RUBOCOP_CACHE_ROOT=tmp/writers/rubocop make lint
git diff --check
gem build active_version.gemspec --output tmp/history/before.gem
gem build active_version.gemspec --output tmp/history/final.gem
bundle exec ruby -rrubygems/package -e 'package = Gem::Package.new("tmp/history/final.gem"); package.verify; p [package.spec.version.to_s, package.spec.files.size, File.size("tmp/history/final.gem"), package.spec.files.grep(/^(benchmarks|spec|tmp)\//).size]'
```

Build the before package prior to the first change. RuboCop inspected 146 files with no offenses. RBS and whitespace checks passed. The verified 2.1.3 package contained 76 paths and none under benchmarks, spec or tmp. It measured 79360 bytes versus 79872 at entry. No runtime dependency changed. No tag or publication. The README and this record were checked as plain text for command sequence, scope and limitations. No interactive UI changed.

## Next

Review existing history against application retention policy. A legacy two-element array on an update is indistinguishable from an old/new pair without external evidence. Malformed payloads can leave the active count above the limit. A large backlog still requires materializing the merge prefix. The replay optimization and its limits are recorded in docs/issues/20261219092519_history-traces-and-depth.md. These bounded checks do not prove deadlock freedom, remote performance, other Ruby runtimes or coordination by external writers. Separate SQL generation still requires a caller lock through execution.

## Source

- docs/plans/20261219082823_executable-history-model.md
- docs/issues/20261219082823_audit-replay-counterexamples.md
- rfcs/0007-audit-batch-writers.md
- spec/integration/audit_history_spec.rb
- benchmarks/audit_history.rb
