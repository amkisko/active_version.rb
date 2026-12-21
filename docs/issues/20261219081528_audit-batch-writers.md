# Concurrent audit writers

## Participants

Andrei Makarov (@amkisko)

## Decisions

Implement RFC-0007 in the existing executor. Use the persisted source row on PostgreSQL at READ COMMITTED. Lock before reading maxima, even for an empty history. Keep one unique index per complete type, identity and version. Keep separately generated SQL under caller control. No allocator, schema change, new dependency or block replay.

## Effects

Observed locally with high confidence. The database holds committed history. The caller authorizes the source. The execution store buffers events until the block returns. The version read bypasses the query cache. It must see the preceding commit after a lock wait.

- High, database and capture. A failed block left one source row without its audit. A rolled-back savepoint left three versions instead of two. Use a transaction or savepoint for the executor and drop reverted events before assigning versions. Tests check committed counts and values.
- High, SQLite execution. With combine: false, only one of two events persisted. Execute the statements individually on SQLite. Preserve a semicolon in the payload. PostgreSQL still receives a single request.
- Medium, version selection. Two connections chose version 2. A nested batch collided with its enclosing capture. A concurrent ordinary callback could insert before attempting the source update and deadlock with a caller holding the source lock. Acquire source locks first and assign captured versions after the block. The test waits for PostgreSQL to report the actual blocker. A stale persisted row formerly allowed an insert after deletion. Reject a missing lock target.
- Medium, destination selection. A mixed batch selected the first destination for records configured for distinct tables. Reject the mismatch before execution. See table_storage_without_changes_column_spec.rb. This is a routing error. Cross-principal access is unproven. A host would have to mix records from different access sets and allow a reader access to the other table. Verify those policies against two authorized fixture accounts in the host.
- Medium, database cost. The previous callback path queried one maximum per identity. Group up to 500 single integer identities per type and mapping. Keep one maximum per distinct other key. At most one extra lock read per page of persisted primary keys per source class for an explicit list. Ordinary updates and destroys add one lock read each. Captured source writes hold their own locks. Sort unique primary keys before paging. The sort costs O(n log n) time and O(n) space. Batches retain the rows and generated SQL in memory.

No application authorization bypass was demonstrated. A caller could previously retain a rolled-back field in the history table by writing inside a savepoint. This confirms incorrect persistence, with access limited to whoever can read that table. The regression checks that only the surviving change remains. Scoped exclusions and per-event context are covered together. The schema can retain request UUID, actor and address. Existing host SQL logging and notification subscribers can see payloads. No new identifier or transmission path was added. No live records were read or changed.

The checked path has no browser, HTTP identity flow, installed client, native interface, cloud deployment, external worker, physical control, learned system or standalone service runtime. No interactive surface changed. Reviewed the README example against the caller-lock spec. CI test jobs use read-only repository permissions. Packaging was local. No publishing or changes to trust settings.

## Pressure measurements

Started 2026-12-19 08:15:28 UTC. Finished measuring 08:26:24 UTC. Working tree at 0e5e5a5 including the pre-existing audit and release changes. Ruby 4.0.2 on arm64 Darwin. SQLite in memory and PostgreSQL 18.1 over a private Unix socket. Network is not_in_scope. CPU time is the energy proxy and excludes the database server. RSS is process_lifetime in bytes per fresh Ruby child, including fixtures.

Capture probe, two warmups then 20 build and insert pairs inside a transaction. Each event creates a post with only auditing enabled. Build includes source writes. Check one first version per post and roll back. The wrapper from the previous issue adds "--capture" before sys.argv[1] in the child command. Use the original wrapper for the array control.

```sh
bundle exec ruby benchmarks/audit_batch.rb --self-test
bundle exec ruby benchmarks/audit_batch.rb --capture 4
sh tmp/writers/run 4 16 16 4 4 16 16 16
sh tmp/writers/run 16 16 16
sh tmp/writers/run 16 4 4 16 16 4 16 16
sh tmp/writers/run 501 501 501
sh tmp/avcheck/run 32 32 32
```

Calibration passed with distinct p95 values 19 and 119. Direct four-row stages took 1.416 and 0.060 ms versus 21.953 wall and 21.909 CPU ms. The local gate used three samples per cycle at 16, five at the initial and final high load. Medians for every series. Timing and RSS limits based on 1.15 times the initial high-load medians with rounding. Applied CPU 102.64, wall 102.78, build 5.6, insert 0.0885 ms and RSS 84108902 bytes. Hold SQLite pages at 184320 bytes. Tighten SELECTs from 320 to 20 and allocations from 132653 to at most 132652. Gate only at 16. No CI limits changed.

1. SELECTs. Defer capture numbering and group reads. 20 passed. After savepoint and destination fixes, 20 passed again.
2. CPU. Reuse the quoting connection. 70.549 ms. Insert p95 exceeded the gate.
3. Allocations. Normalize batch context once. 102572 passed.
4. Allocations. Share options between conditional checks. 98733. Insert p95 exceeded the gate.
5. Allocations. Use the same timestamp for both fields. 98413. Both p95 limits failed.
6. Allocations. Reuse the type column. 98093. Insert p95 exceeded the gate.
7. Allocations. Increment versions without an index enumerator. 97772. Wall and both p95 limits failed.
8. Allocations. Check for a missing identity value without materializing values. 97453. Insert p95 exceeded the gate.
9. Allocations. Collect the union of columns in one hash. 97112 passed.
10. Allocations. Merge batch context directly into the event context. 96793 passed.

Stop after ten cycles and the independent final ladder. The last two cycles and final medians met all local limits. The final 16-row run took 20 reads, 96793 objects and 65.754 CPU ms versus 320, 132653 and 89.250. The boundary run took two reads per batch. Do not extrapolate to remote databases. No reduction in RSS claimed. The compressed gem grew from 79360 to 79872 bytes with 76 files. Accept that increase for the correctness fixes and documentation. No release budget promoted.

Rows give load, SELECTs, objects, CPU ms, wall ms, build p95 ms, insert p95 ms, allocated SQLite bytes and RSS bytes.

```text
ladder
[4, 80, 33891, 21.943, 22.009, 1.32, 0.044, 98304, 67878912]
[16, 320, 132652, 86.286, 86.554, 4.838, 0.074, 184320, 73138176]
[16, 320, 132654, 86.655, 87.079, 4.875, 0.071, 184320, 72974336]
[4, 80, 33892, 22.25, 22.382, 1.457, 0.042, 98304, 68501504]
[4, 80, 33892, 22.121, 22.181, 1.492, 0.04, 98304, 68255744]
[16, 320, 132653, 90.64, 90.831, 4.862, 0.077, 184320, 73203712]
[16, 320, 132653, 90.881, 91.037, 4.927, 0.111, 184320, 73400320]
[16, 320, 132653, 89.25, 89.382, 4.782, 0.088, 184320, 72859648]
c1
[16, 20, 102452, 71.563, 72.82, 5.09, 0.074, 184320, 73695232]
[16, 20, 102451, 67.711, 67.829, 3.894, 0.081, 184320, 73629696]
[16, 20, 102451, 68.416, 68.537, 3.808, 0.083, 184320, 73596928]
repair
[16, 20, 102873, 73.989, 74.144, 3.997, 0.076, 184320, 73515008]
[16, 20, 102873, 72.962, 73.192, 4.127, 0.081, 184320, 73826304]
[16, 20, 102873, 73.933, 74.242, 4.224, 0.072, 184320, 73793536]
c2
[16, 20, 102873, 70.549, 70.693, 3.677, 0.083, 184320, 73957376]
[16, 20, 102873, 68.554, 68.969, 3.795, 0.1, 184320, 73629696]
[16, 20, 102873, 77.223, 79.434, 5.779, 0.135, 184320, 73990144]
c3
[16, 20, 102572, 68.621, 69.262, 3.696, 0.078, 184320, 74039296]
[16, 20, 102573, 68.761, 68.972, 3.8, 0.067, 184320, 73990144]
[16, 20, 102572, 67.294, 67.381, 3.684, 0.063, 184320, 73728000]
c4
[16, 20, 98733, 69.918, 70.257, 4.025, 0.095, 184320, 73646080]
[16, 20, 98733, 71.38, 71.8, 4.127, 0.098, 184320, 73678848]
[16, 20, 98733, 72.18, 72.86, 4.333, 0.101, 184320, 73203712]
c5
[16, 20, 98413, 71.469, 72.521, 5.616, 0.075, 184320, 73531392]
[16, 20, 98413, 70.232, 70.492, 3.897, 0.11, 184320, 73515008]
[16, 20, 98412, 70.832, 71.891, 5.921, 0.1, 184320, 73728000]
c6
[16, 20, 98092, 67.414, 67.587, 3.676, 0.079, 184320, 73826304]
[16, 20, 98093, 69.327, 69.806, 4.073, 0.093, 184320, 73744384]
[16, 20, 98093, 79.44, 89.856, 6.604, 0.095, 184320, 73678848]
c7
[16, 20, 97772, 87.484, 154.104, 19.497, 0.108, 184320, 73564160]
[16, 20, 97773, 86.154, 205.878, 8.122, 0.196, 184320, 73515008]
[16, 20, 97771, 83.045, 90.48, 7.232, 0.081, 184320, 73744384]
c8
[16, 20, 97453, 74.306, 76.096, 4.449, 0.113, 184320, 73908224]
[16, 20, 97453, 79.903, 81.13, 5.229, 0.096, 184320, 73580544]
[16, 20, 97453, 77.418, 78.532, 4.945, 0.087, 184320, 73383936]
c9
[16, 20, 97112, 66.304, 66.456, 3.792, 0.073, 184320, 73220096]
[16, 20, 97113, 68.434, 68.587, 3.592, 0.072, 184320, 73351168]
[16, 20, 97112, 67.896, 68.15, 3.803, 0.085, 184320, 73203712]
c10
[16, 20, 96792, 67.733, 67.971, 3.723, 0.062, 184320, 73547776]
[16, 20, 96793, 66.511, 66.674, 3.676, 0.07, 184320, 73302016]
[16, 20, 96793, 69.019, 69.17, 3.824, 0.084, 184320, 73154560]
final
[16, 20, 96793, 63.074, 63.166, 3.644, 0.066, 184320, 73334784]
[4, 20, 28272, 18.604, 18.716, 1.22, 0.044, 98304, 67960832]
[4, 20, 28273, 17.774, 17.816, 1.082, 0.036, 98304, 67928064]
[16, 20, 96793, 64.071, 64.27, 3.509, 0.06, 184320, 73400320]
[16, 20, 96793, 67.33, 67.451, 3.775, 0.076, 184320, 73285632]
[4, 20, 28272, 19.126, 19.162, 1.2, 0.046, 98304, 67600384]
[16, 20, 96792, 66.781, 66.913, 3.732, 0.078, 184320, 73236480]
[16, 20, 96792, 65.754, 65.837, 3.592, 0.069, 184320, 73678848]
chunk
[501, 40, 2874573, 2024.955, 2029.175, 113.852, 0.924, 3747840, 134627328]
[501, 40, 2874572, 1989.311, 1993.562, 112.642, 0.94, 3747840, 133775360]
[501, 40, 2874572, 1969.202, 1972.476, 110.402, 1.043, 3747840, 132710400]
array
[32, 20, 79588, 33.054, 33.086, 1.756, 0.137, 200704, 74432512]
[32, 20, 79588, 32.204, 32.23, 1.772, 0.113, 200704, 74563584]
[32, 20, 79588, 30.532, 30.645, 1.677, 0.091, 200704, 74596352]
```

## PostgreSQL contention

The one-off probe used the original SQLBuilder and AuditWriter snapshots for base. Each connection issued 20 operations after a shared start signal. Two warmup batches brought both rows to version 3. Alternate input order by writer. Check every version through the final committed count. Mixed uses two list writers, one captured update of both sources in order and one ordinary update of the first source. The socket cluster was disposable. The probe resets its test tables. Use the integration spec for the deterministic reproduction.

```sh
export PGHOST="$PWD/tmp/writers" PGPORT=55442 PGUSER=postgres TEST_DB_NAME=active_version_test POLYRUN_COVERAGE_DISABLE=1
bundle exec ruby tmp/writers/contend.rb --self-test
bundle exec ruby tmp/writers/contend.rb head 1
sh tmp/writers/race base-1 head-1 head-4 base-4 base-4 head-4 head-1 base-1 base-1 head-1 base-4 head-4 mixed-4 mixed-4 mixed-4
sh tmp/writers/race mixed-4 head-4 head-1 head-1 head-4 mixed-4 head-1 head-4 mixed-4
```

Single-stage p95 fixture 19 passed. Direct operation p95 1.033 ms versus 16.960 wall and 11.553 CPU ms. Require zero conflicts and consecutive versions. At four writers 177 of 240 original operations failed. All 240 final list operations and 240 final mixed operations succeeded. At one writer the median for 20 operations rose from 9.689 to 14.775 ms wall. Four-writer timing compares different amounts of committed work. Each final two-row list took two SELECTs. The final run includes the stale-row check.

Rows give variant, writers, failed operations, SELECTs, objects, CPU ms, wall ms, operation p95 ms, final PostgreSQL audit relation bytes including indexes and process RSS bytes.

```text
["base", 1, 0, 20, 9571, 6.155, 9.689, 0.737, 81920, 67715072]
["head", 1, 0, 40, 13431, 10.867, 15.661, 0.944, 81920, 68190208]
["head", 4, 0, 160, 53460, 40.818, 52.192, 3.607, 139264, 71122944]
["base", 4, 57, 80, 41376, 26.873, 25.655, 1.68, 139264, 70713344]
["base", 4, 60, 80, 41550, 31.679, 30.802, 2.522, 139264, 71073792]
["head", 4, 0, 160, 53460, 42.848, 55.625, 4.29, 139264, 70795264]
["head", 1, 0, 40, 13431, 10.351, 18.74, 1.087, 81920, 67715072]
["base", 1, 0, 20, 9571, 5.551, 8.81, 0.719, 81920, 67649536]
["base", 1, 0, 20, 9571, 6.078, 9.715, 0.656, 81920, 67796992]
["head", 1, 0, 40, 13431, 10.026, 14.582, 1.081, 81920, 68124672]
["base", 4, 60, 80, 41550, 29.289, 28.157, 1.779, 155648, 71057408]
["head", 4, 0, 160, 53460, 39.681, 50.923, 3.776, 139264, 71155712]
["mixed", 4, 0, 160, 62120, 56.232, 69.082, 5.122, 139264, 72024064]
["mixed", 4, 0, 160, 62120, 60.018, 75.301, 5.754, 139264, 72024064]
["mixed", 4, 0, 160, 62120, 53.889, 66.382, 4.633, 139264, 71843840]
final
["mixed", 4, 0, 160, 61920, 53.914, 66.205, 4.782, 139264, 72187904]
["head", 4, 0, 160, 53140, 39.565, 50.294, 3.13, 139264, 71090176]
["head", 1, 0, 40, 13351, 9.891, 14.018, 1.17, 81920, 67944448]
["head", 1, 0, 40, 13351, 10.16, 14.775, 0.886, 81920, 67796992]
["head", 4, 0, 160, 53140, 39.871, 51.131, 3.609, 139264, 71254016]
["mixed", 4, 0, 160, 61920, 51.526, 63.323, 4.245, 139264, 71876608]
["head", 1, 0, 40, 13351, 10.566, 17.287, 1.169, 81920, 67584000]
["head", 4, 0, 160, 53140, 39.231, 49.903, 3.304, 139264, 70975488]
["mixed", 4, 0, 160, 61920, 55.829, 69.992, 5.606, 139264, 72073216]
```

## Validation

With the socket environment above, the following commands exercised the failure paths and the fix.

- bundle exec ruby tmp/avcheck/collision.rb reproduced the stale SQL rejection before and after the changes. Committed versions stayed [1, 2].
- bundle exec rspec spec/integration/audit_batch_writers_spec.rb initially failed four of five examples. The next pass exposed a missing source lock target. RUBYLIB=tmp/writers/base/lib bundle exec rspec spec/integration/audit_batch_writers_spec.rb -e 'lets the caller' reproduced the original deadlock.
- bundle exec rspec spec/integration/audit_batch_writers_spec.rb spec/integration/table_storage_without_changes_column_spec.rb spec/active_version/audits/sql_builder_spec.rb passed 42 examples. The mixed table case previously failed on SQLite.
- bundle exec rspec spec/integration/audit_batch_writers_spec.rb --order rand:42 passed all ten.
- BUNDLE_FROZEN=true BUNDLE_GEMFILE=gemfiles/rails8ruby4.gemfile bundle exec rspec --format progress passed 740 examples on PostgreSQL. With the socket environment unset, POLYRUN_COVERAGE_DISABLE=1 bin/rspec ran 740 examples with 23 PostgreSQL skips and no failures. The final focused and parallel runs followed a test-only adjustment to cover context and filters in place of a redundant destination test.
- The first parallel run missed shard zero. After createdb active_version_test_0, all five workers exited zero with an empty failure log. The automatic merge saw ten fragments. Merging just the five workers measured 3171 of 3435 lines (92.31 percent).
- The Ruby 3.4 and TruffleRuby locked bundles were incomplete locally. Two separate Ruby 3.4.10 mixed probes using installed Active Record versions completed 80 operations each without conflict. These are smoke checks.
- RUBOCOP_CACHE_ROOT=tmp/writers/rubocop make lint inspected 144 files with zero offenses and passed bundle exec rbs validate after three formatting fixes.
- gem build active_version.gemspec --output tmp/writers/before.gem and gem build active_version.gemspec --output tmp/writers/final.gem built the local packages. The final package verified and excluded benchmarks.

```sh
for version in 7.2.3.2 8.1.3; do
  RBENV_VERSION=3.4.10 ruby -Ilib -e 'gem "activerecord", ARGV.shift; load "tmp/writers/contend.rb"' "$version" mixed 4
done
unset TEST_DB_NAME POLYRUN_COVERAGE_DISABLE
POLYRUN_COVERAGE=1 ./bin/polyrun parallel-rspec --workers 5 --merge-failures -- env -u DATABASE_URL bundle exec rspec
./bin/polyrun merge-coverage -i 'coverage/polyrun-fragment-worker*.json' -o tmp/writers/merged.json --format json,cobertura,console
ruby -rrubygems/package -e 'package = Gem::Package.new(ARGV.first); abort unless package.verify; p [File.size(ARGV.first), package.contents.size, package.contents.grep(/benchmarks/)]' tmp/writers/final.gem
```

## Next

Review RFC-0007 before release. Hosts using exclusions should compare past rows, archived copies and log access against their retention policies. No host policy or production history was available here. The application still owns coordination for detached SQL, different connections, histories shared across source rows and adapters or isolation levels outside the tested contract.

## Source

- rfcs/0007-audit-batch-writers.md
- spec/integration/audit_batch_writers_spec.rb
- benchmarks/audit_batch.rb
- docs/issues/20261218052717_audit-history-and-batch-pressure.md
- docs/changelogs/20261219101300_audit-history-and-batch-pressure.md
