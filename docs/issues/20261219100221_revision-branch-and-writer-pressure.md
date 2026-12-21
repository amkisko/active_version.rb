# Revision branch safety and batch pressure

## Participants

Andrei Makarov (@amkisko)

## Decisions

Tested the working tree at 0e5e5a5 including earlier uncommitted changes. The episode ran from 10:02:21 through 10:19:27 UTC on 2026-12-19. Use RFC-0008 for the proposed conflict policy. No release, dependency change or data migration. Keep the existing timing ceilings.

## Effects

1. High impact, high confidence, observed in the database. A later before_destroy callback returned false inside an outer transaction. The post remained but all three revisions disappeared and a destroy audit survived. Aborted updates could append a false snapshot or discard redo, with a false audit in both cases. Rescuing a branch conflict inside a transaction also left a false audit. Isolate update and destroy callbacks in a shared savepoint and roll it back on an aborted operation. The tests compare the persisted source and both histories after commit.
2. High impact, high confidence, confirmed. Fingerprint field-disclosure/revision-storage/HasRevisions/revision-payload. With access to revision rows, a reader could retrieve two synthetic source fields outside the configured projection. The model owner configured only title and body with body excluded. The model accepted a source value, the snapshot and SQL writers omitted the model policy and stored both body and status. Reproduced on five paths on both databases. Likelihood depends on using these options and giving readers access to the destination. Apply the intersection of destination payload, model and call restrictions at writes. Restore only configured fields. Previously stored data remains readable through raw rows. Audit, trigger and translation policy are independent. No production data was examined.
3. High impact, high confidence, observed. An old object could remove another writer's snapshot after reload. Testing only the maximum misses replacement at the same slot. The first fix checked the ordered suffix, then a PostgreSQL test without audit callbacks showed a write succeeding after a wait. Lock the source before reading the suffix, check uncached rows under lock and delete only known keys. A separate control replaces a middle row. A duplicate starts without a cursor. Implicit SQL upsert above a cursor used to replace C with B. Allocate above the stored maximum.
4. High impact, high confidence, observed. Revision capture kept a rolled-back event, nested captures collided and an escaping exception left source and audit writes committed. In SQLite separate statements inserted only one of two records. Keep nested callback events together, rewind allocations at rollback, execute the statements in a transaction and reject mixed destinations. Further probes caught duplicate string and symbol columns in a mixed collector and a mixed-policy upsert clearing an omitted value. Canonicalize columns and separate contiguous upsert groups by field set. SQL generation no longer modifies caller-owned Time values.
5. Medium impact, high confidence, observed. Undo during callback capture could return without restoring A because queued snapshots were absent from the queried history. Reject navigation during capture. An explicit batch still uses its requested version or 1. Applications coordinate competing revision batches, detached generation and execution themselves.
6. Medium impact, high confidence, observed. The earlier diff read the selected snapshot and reconstructed its prefix. A partial fix still loaded two records. Use the selected complete snapshot directly. The regression checks one instantiated record at version 10 with 12 changes and verifies the old and new title.

The library contract covers stored rows, application callbacks and same-connection transactions. Notifications already delivered to subscribers are outside database rollback. No guarantee extends to direct replacements retaining the same row key, version and timestamp. A suffix of length s costs O(s) key and time values at selection and validation. Repeated deep undo can cost quadratic work. An explicit navigation selects the then-current branch. Source edits outside this protocol still need application-level concurrency control.

This pass used synthetic database and audit fields only. Storage and trace review covered the resulting rows, not application logs, telemetry, backups or external recipients. No client, HTTP authentication, native interface, device, cloud deployment, messaging, independent service runtime or learned model participates in these paths. No interactive UI changed. Reviewed the README recovery steps and test commands as plain text. The package check covers local build contents only.

## Reproduction

Use an isolated test database. The suite clears its tables. Save the original working library before editing. The commands below refer to the current spec filenames. The first 13 examples shared one file before the writer tests moved. There were 12 failures on SQLite and 11 on PostgreSQL. After the first cursor fix the SQLite subset had nine failures. Four more examples exposed call filtering, projected reads, nested captures and destination validation. After the policy pass six cases failed, then the batch fix passed 158 examples with one PostgreSQL-only pending. A follow-up run found three failures on SQLite and four on PostgreSQL. The extra failure was the concurrent wait. Later rounds covered timestamps, identity override compatibility, in-batch navigation, SQL upsert, diff work and callback cancellation.

```sh
mkdir -p tmp/suffix/base
cp -R lib tmp/suffix/base/
gem build active_version.gemspec --output tmp/suffix/base.gem
export POLYRUN_COVERAGE_DISABLE=1
bin/rspec spec/integration/revision_boundaries_spec.rb
bin/rspec spec/integration/revision_boundaries_spec.rb spec/integration/revisions_spec.rb spec/integration/revision_traces_spec.rb
bin/rspec spec/integration/revision_boundaries_spec.rb spec/active_version/revisions spec/integration/revisions_spec.rb
bin/rspec spec/integration/revision_boundaries_spec.rb spec/active_version/revisions spec/integration/revisions_spec.rb spec/integration/revision_traces_spec.rb spec/integration/configurable_identity_spec.rb
bin/rspec spec/integration/revision_{boundaries,writers}_spec.rb
bin/rspec spec/integration/revision_writers_spec.rb
bin/rspec spec/integration/revision_boundaries_spec.rb -e 'implicit SQL' -e 'deep history'
bin/rspec spec/integration/revision_boundaries_spec.rb -e 'later callback'
bin/rspec spec/integration/revision_boundaries_spec.rb -e 'outer transaction'
bundle exec ruby -Itmp/suffix/base/lib -S rspec spec/integration/audit_callbacks_spec.rb -e 'aborted audit-only'
bin/rspec spec/integration/audit_callbacks_spec.rb -e 'aborted audit-only'
```

The previous episode's disposable PostgreSQL 18.1 cluster was stopped before this run. Start it with a private socket directory. Use a shell with brace expansion. Unset the PostgreSQL variables for SQLite on a host without a default PostgreSQL connection.

```sh
pg_ctl -D tmp/writers/data -l "$PWD/tmp/suffix/server.log" -o "-h '' -k $PWD/tmp/suffix -p 55446" -w start
export PGHOST="$PWD/tmp/suffix" PGPORT=55446 PGUSER=postgres TEST_DB_NAME=active_version_test POLYRUN_COVERAGE_DISABLE=1
psql -d active_version_test -Atc "show server_version"
bundle exec rspec spec/integration/revision_{boundaries,writers}_spec.rb
for seed in 7 42 71; do bundle exec rspec spec/integration/revision_boundaries_spec.rb spec/integration/revision_writers_spec.rb --order rand:$seed; done
```

The three shuffled runs passed 27 examples each before the abort cases were added. The PostgreSQL waiter test requires an actual blocking relationship. A successful wait alone would miss the incorrect write after release.

## Pressure

Ruby 4.0.2 on arm64 Darwin, Active Record 8.1.3, in-memory SQLite, local only. Network not_in_scope. Process CPU is the energy proxy. Peak RSS is process_lifetime including fixture setup. The explicit batch builds and executes SQL twice for warmup, then 20 times with distinct versions. It checks row count and final identity, title and body. Fields are sources, SELECT count, allocations, process CPU ms, elapsed ms, build and insert p95 ms, SQLite bytes and RSS bytes. The separate audit history probe measures writes and replay in the two stage columns.

Calibrate with bundle exec ruby benchmarks/audit_batch.rb --self-test. The result was [19,119]. The first ten-source sample separated 0.387 and 0.140 ms stage p95 from 6.848 CPU and 7.015 elapsed ms. The high load is 100 sources. Profile allocation sites after warming the same call using ObjectSpace.trace_object_allocations_start and ObjectSpace.allocation_sourcefile. Repeated foreign key resolution, classification, complete attribute hashes and timestamp rendering were leading sites.

Save this wrapper as tmp/suffix/sample. Run sh tmp/suffix/sample 10 100 and sh tmp/suffix/sample 100 10 10 100 100 100 for the initial ladder. Each candidate uses sh tmp/suffix/sample 100 100 100 in fresh processes.

```sh
set -e
for n in "$@"; do
python3 -c 'import json,resource,subprocess,sys
row=json.loads(subprocess.check_output(["bundle","exec","ruby","benchmarks/audit_batch.rb","--revisions",sys.argv[1]]))
print(json.dumps(row+[resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss*(1 if sys.platform=="darwin" else 1024)]))' "$n"
done
```

For each optimization the primary metric is median allocations, strictly below the last retained result. Initial high-load median 117228, correctness baseline 111208. Fixed local median ceilings are zero reads, 68 CPU ms, 68 wall ms, 3.8 build ms, 0.35 insert ms, 327680 storage bytes and 85000000 process RSS bytes. These round approximately 15 percent above the initial high-load timing and RSS maxima. No permanent limits were written. The first ten cycles ran POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/revision_boundaries_spec.rb spec/active_version/revisions/sql_builder_spec.rb spec/integration/configurable_identity_spec.rb before each measurement. Each passed 51 examples.

Median results in the stated field order. The first ten changes each had one allocation target. Cycle 7 failed allocations and insert time, so it was reverted. Row 11 records a correctness change. In row 12, freezing string literals targeted the new per-column allocations. A zero-argument identity override had broken under cycle 1. The final implementation gets the default id directly, including Active Record composite ids, and preserves the override signature.

```text
0 post-correctness baseline [100, 0, 111208, 58.756, 58.89, 3.027, 0.272, 327680, 73580544]
1 pass identity columns once [100, 0, 87208, 43.296, 43.433, 2.355, 0.312, 327680, 73564160]
2 reuse classified model name [100, 0, 73068, 28.104, 28.18, 1.543, 0.292, 327680, 74366976]
3 avoid second scalar key array [100, 0, 71068, 28.01, 28.231, 1.466, 0.28, 327680, 74301440]
4 read selected attributes directly [100, 0, 63068, 26.677, 26.698, 1.548, 0.232, 327680, 73973760]
5 share timestamps per row [100, 0, 61068, 26.68, 26.742, 1.348, 0.235, 327680, 74104832]
6 share timestamps per explicit batch [100, 0, 59088, 27.267, 27.348, 1.419, 0.318, 327680, 74203136]
7 check pending database changes, rejected [100, 0, 59088, 26.837, 26.977, 1.591, 0.354, 327680, 74285056]
8 union keys by merging hashes [100, 0, 57068, 26.18, 26.307, 1.226, 0.246, 327680, 73695232]
9 join SQL row delimiters once [100, 0, 55068, 26.415, 26.605, 1.379, 0.293, 327680, 73498624]
10 reuse quoted timestamps within a statement [100, 0, 43148, 20.466, 20.515, 1.106, 0.237, 327680, 73629696]
11 normalize mixed fields, missed allocation target [100, 0, 73168, 21.622, 21.652, 1.187, 0.246, 327680, 73269248]
12 freeze SQL literals and repair identity and time handling [100, 0, 41128, 20.071, 20.138, 0.973, 0.257, 327680, 73564160]
```

Raw ladder and candidate samples.

```text
cal [[10,0,12828,6.848,7.015,0.387,0.14,90112,68648960],[100,0,117228,57.415,57.556,2.997,0.209,327680,73400320]]
init [[100,0,117228,56.838,57.108,2.926,0.22,327680,73449472],[10,0,12828,7.028,7.036,0.362,0.095,90112,68435968],[10,0,12828,6.779,6.785,0.35,0.081,90112,68288512],[100,0,117228,58.424,58.551,3.017,0.276,327680,73793536],[100,0,117228,57.152,57.322,2.996,0.224,327680,73678848],[100,0,117228,58.386,58.645,3.281,0.299,327680,73531392]]
c0 [[100,0,111208,58.756,58.89,3.027,0.272,327680,73646080],[100,0,111208,57.974,58.211,2.932,0.247,327680,73580544],[100,0,111208,74.574,79.153,5.063,0.474,327680,73580544]]
c1 [[100,0,87208,43.296,43.433,2.355,0.278,327680,74350592],[100,0,87208,45.42,45.903,2.406,0.376,327680,73564160],[100,0,87208,42.373,42.484,2.315,0.312,327680,73351168]]
c2 [[100,0,73068,27.408,27.481,1.543,0.292,327680,74088448],[100,0,73068,28.104,28.18,1.78,0.327,327680,74498048],[100,0,73068,28.546,28.698,1.413,0.26,327680,74366976]]
c3 [[100,0,71068,29.33,29.419,1.609,0.28,327680,74252288],[100,0,71068,28.01,28.231,1.466,0.243,327680,74301440],[100,0,71068,27.748,27.848,1.42,0.284,327680,74760192]]
c4 [[100,0,63068,29.331,37.64,3.253,0.271,327680,73940992],[100,0,63068,26.274,26.323,1.548,0.205,327680,73973760],[100,0,63068,26.677,26.698,1.274,0.232,327680,74285056]]
c5 [[100,0,61068,27.561,27.677,1.521,0.235,327680,73613312],[100,0,61068,26.68,26.742,1.272,0.255,327680,74170368],[100,0,61068,26.303,26.321,1.348,0.227,327680,74104832]]
c6 [[100,0,59088,27.267,27.348,1.419,0.318,327680,73940992],[100,0,59088,25.724,25.794,1.347,0.268,327680,74235904],[100,0,59088,36.311,43.088,3.56,0.721,327680,74203136]]
c7 [[100,0,59088,26.837,26.977,1.648,0.401,327680,74170368],[100,0,59088,28.638,28.953,1.591,0.304,327680,74678272],[100,0,59088,26.657,26.755,1.359,0.354,327680,74285056]]
c8 [[100,0,57068,43.88,59.318,4.931,0.855,327680,73695232],[100,0,57068,26.18,26.307,1.215,0.231,327680,74121216],[100,0,57068,25.907,26.022,1.226,0.246,327680,73564160]]
c9 [[100,0,55068,26.23,26.414,1.477,0.208,327680,73498624],[100,0,55068,26.415,26.605,1.324,0.293,327680,73465856],[100,0,55068,26.883,27.037,1.379,0.319,327680,73957376]]
c10 [[100,0,43148,20.355,20.424,0.977,0.232,327680,73629696],[100,0,43148,22.163,22.367,1.183,0.276,327680,73564160],[100,0,43148,20.466,20.515,1.106,0.237,327680,73662464]]
c11 [[100,0,73168,21.622,21.652,1.207,0.246,327680,73072640],[100,0,73168,21.781,21.851,1.187,0.257,327680,73580544],[100,0,73168,21.321,21.356,1.067,0.228,327680,73269248]]
c12 [[100,0,41128,20.05,20.127,0.974,0.232,327680,73564160],[100,0,41128,20.181,20.229,0.973,0.257,327680,73891840],[100,0,41128,20.071,20.138,0.928,0.258,327680,73318400]]
```

## Paired recheck

Save as tmp/suffix/paired and run sh tmp/suffix/paired. The first timing comparison used one Python process collecting cumulative child peak memory. Discard its memory series. The wrapper below uses a separate parent process for each sample. Size 4 measures the separate short audit history. Its 80 updates include the new rollback protection.

```sh
set -e
for n in 10 100 4; do
  for side in base final final base base final; do
    python3 -c 'import json,resource,subprocess,sys
n,side=sys.argv[1:]
flags=["-Itmp/suffix/base/lib","-ractive_record","-ractive_version"] if side=="base" else []
probe=["benchmarks/audit_history.rb"] if n=="4" else ["benchmarks/audit_batch.rb","--revisions"]
row=json.loads(subprocess.check_output(["bundle","exec","ruby",*flags,*probe,n]))
rss=resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss*(1 if sys.platform=="darwin" else 1024)
print(side,json.dumps(row+[rss]))' "$n" "$side"
  done
done
```

```text
base [10, 0, 12828, 6.945, 7.495, 0.409, 0.099, 90112, 67616768] [[10,0,12828,6.945,7.495,0.409,0.099,90112,67534848],[10,0,12828,9.134,16.707,2.81,0.338,90112,67616768],[10,0,12828,6.767,6.763,0.302,0.046,90112,67862528]]
final [10, 0, 5128, 5.854, 8.377, 0.55, 0.269, 90112, 68026368] [[10,0,5128,2.869,2.867,0.107,0.042,90112,68386816],[10,0,5128,6.745,8.377,0.55,0.269,90112,68026368],[10,0,5128,5.854,38.479,0.979,1.201,90112,66469888]]
base [100, 0, 117228, 79.655, 89.421, 5.016, 0.604, 327680, 71139328] [[100,0,117228,83.289,602.426,68.177,11.943,327680,69910528],[100,0,117228,79.655,89.421,5.016,0.604,327680,71532544],[100,0,117228,72.933,83.766,4.647,0.513,327680,71139328]]
final [100, 0, 41128, 28.502, 35.706, 2.22, 0.59, 327680, 73842688] [[100,0,41128,31.703,41.384,3.746,0.59,327680,74006528],[100,0,41128,28.502,35.706,2.22,1.091,327680,73793536],[100,0,41128,22.694,23.371,1.289,0.419,327680,73842688]]
base [4, 320, 135385, 121.368, 125.192, 6.641, 2.288, 94208, 74350592] [[4,320,135385,121.368,125.192,6.641,2.288,94208,74579968],[4,320,135385,118.432,120.334,5.728,1.842,94208,73826304],[4,320,135385,154.944,186.538,12.341,3.508,94208,74350592]]
final [4, 320, 140504, 123.856, 131.015, 8.093, 2.083, 94208, 72744960] [[4,320,140504,108.909,109.349,5.306,1.287,94208,72548352],[4,320,140504,139.598,158.462,11.846,2.083,94208,72744960],[4,320,140504,123.856,131.015,8.093,2.707,94208,72826880]]
```

At 100 sources allocation counts declined from 117228 to 41128 over 20 measured batches. The paired insert median of 0.590 ms missed 0.35 ms. The control also missed it. RSS did not improve in this sample. At four audit sources the added rollback protection increased allocations from 135385 to 140504. The same 320 reads do not account for transaction control statements. Neither timing result generalizes to remote databases.

The earlier short-history limits stayed fixed. Run the following separately from the other tasks.

```sh
HISTORY_LIMITS='{"objects":165000,"cpu_ms":132.22,"wall_ms":132.46,"write_p95_ms":6.44,"replay_p95_ms":1.98,"sqlite_bytes":94208}' bundle exec ruby benchmarks/audit_history.rb --check
```

The first check exceeded the elapsed time limit. Its printed write and replay medians also exceeded their limits.

```text
wall_ms exceeds 132.46
{"samples":[[1,80,35939,34.162,35.831,2.549,1.009,77824],[1,80,35939,73.971,344.085,65.859,9.313,77824],[1,80,35940,86.635,218.984,22.4,2.691,77824]],"medians":{"sources":1,"reads":80,"objects":35939,"cpu_ms":73.971,"wall_ms":218.984,"write_p95_ms":22.4,"replay_p95_ms":2.691,"sqlite_bytes":77824}}
{"samples":[[4,320,140504,141.222,151.541,10.913,1.711,94208],[4,320,140504,131.038,150.832,11.22,1.505,94208],[4,320,140503,348.454,1121.336,74.442,36.367,94208],[4,320,140504,116.651,198.691,15.457,6.252,94208],[4,320,140503,120.521,137.861,10.874,2.452,94208]],"medians":{"sources":4,"reads":320,"objects":140504,"cpu_ms":131.038,"wall_ms":151.541,"write_p95_ms":11.22,"replay_p95_ms":2.452,"sqlite_bytes":94208}}
```

## Final checks

These commands follow the PostgreSQL setup above. For SQLite use the separate shell without PostgreSQL connection variables. HISTORY_TRIPLES enables 23 single-editor traces with all 343 triples and 458 command steps, in addition to the eight seeded examples. It does not enumerate every reachable state.

```sh
export HISTORY_TRIPLES=1 POLYRUN_COVERAGE_DISABLE=1
BUNDLE_GEMFILE=gemfiles/rails72.gemfile bundle exec rspec spec/integration/revision_{boundaries,writers,traces}_spec.rb spec/integration/revisions_spec.rb spec/active_version/revisions spec/integration/configurable_identity_spec.rb spec/integration/audit_{batch_writers,callbacks,history}_spec.rb
bundle exec rspec
pg_ctl -D tmp/writers/data -m fast -w stop
```

PostgreSQL 18.1 passed 263 focused examples on Active Record 7.2.3.2 and 841 full examples on 8.1.3. The server stopped after testing.

```sh
export HISTORY_TRIPLES=1 POLYRUN_COVERAGE_DISABLE=1
BUNDLE_GEMFILE=gemfiles/rails72.gemfile bundle exec rspec spec/integration/revision_{boundaries,writers,traces}_spec.rb spec/integration/revisions_spec.rb spec/active_version/revisions spec/integration/configurable_identity_spec.rb spec/integration/audit_{batch_writers,callbacks,history}_spec.rb
bin/rspec
bundle exec ruby usr/scripts/check_history_mutations.rb
RUBOCOP_CACHE_ROOT=tmp/suffix/rubocop make lint
gem build active_version.gemspec --output tmp/suffix/final.gem
bundle exec ruby -rrubygems/package -e 'package = Gem::Package.new("tmp/suffix/final.gem"); package.verify; files = package.spec.files; abort unless files.include?("lib/active_version/history_transactions.rb") && files.grep(/^(benchmarks|spec|tmp|usr)\//).empty?; p [package.spec.version.to_s, files.size, *%w[base final].map { |name| File.size("tmp/suffix/#{name}.gem") }]'
git diff --check
```

SQLite completed 263 focused examples with 11 pending and 841 full examples with 29 pending, both with zero failures. All 14 fixed mutations produced expectation failures after their corresponding controls passed. Added variants target middle-slot reuse, field exclusion, rollback numbering, cancelled destroy and implicit upsert. Coverage collection was disabled for these serial runs. RuboCop inspected 154 files with no offenses after correcting five initial offenses. RBS and whitespace checks passed. The verified local gem contained 77 paths. Compressed bytes increased from 79872 to 80384. No package was published.

## Isolated recheck

After both full suites finished and PostgreSQL stopped, sh tmp/suffix/sample 100 100 100 followed by the same HISTORY_LIMITS command passed the unchanged local ceilings. The high-load revision medians were 41128 allocations, 20.040 CPU ms, 20.077 wall ms, 0.910 build p95 ms, 0.219 insert p95 ms and 73531392 process RSS bytes. The audit gate exited zero. Keep the failed samples above as evidence of variability.

```text
[100, 0, 41128, 19.201, 19.232, 0.906, 0.19, 327680, 73711616]
[100, 0, 41128, 20.04, 20.077, 0.945, 0.255, 327680, 73105408]
[100, 0, 41128, 20.123, 20.172, 0.91, 0.219, 327680, 73531392]
{"samples":[[1,80,35940,25.867,26.065,1.257,0.33,77824],[1,80,35939,25.875,25.931,1.354,0.347,77824],[1,80,35939,25.854,25.887,1.435,0.396,77824]],"medians":{"sources":1,"reads":80,"objects":35939,"cpu_ms":25.867,"wall_ms":25.931,"write_p95_ms":1.354,"replay_p95_ms":0.347,"sqlite_bytes":77824}}
{"samples":[[4,320,140504,101.57,101.892,5.783,1.106,94208],[4,320,140504,103.559,103.755,4.602,1.196,94208],[4,320,140504,102.53,102.696,5.248,1.149,94208],[4,320,140504,102.957,103.146,4.767,1.129,94208],[4,320,140504,100.172,100.363,4.411,1.008,94208]],"medians":{"sources":4,"reads":320,"objects":140504,"cpu_ms":102.53,"wall_ms":102.696,"write_p95_ms":4.767,"replay_p95_ms":1.129,"sqlite_bytes":94208}}
```

The later navigation pass replaces full selection on each adjacent move with a shared suffix. Its measurements and conflict rules supersede the deep undo estimate above. See docs/issues/20261219103324_translation-trigger-and-navigation.md.

## Next

Stop this episode after the ten optimization cycles, follow-up regressions and isolated recheck. Keep timing gates local. Measure savepoint cost on remote databases separately before making latency claims. Assess a durable branch generation if clients use long undo chains. Review pre-existing restricted fields in revision tables and the draft conflict policy before release.

## Source

- docs/issues/20261219094035_revision-cursor-after-peer-edits.md
- docs/plans/20261219094035_history-properties-and-experiments.md
- docs/issues/20261219092519_history-traces-and-depth.md
- rfcs/0008-revision-branch-edits.md
- spec/integration/revision_boundaries_spec.rb
- spec/integration/revision_writers_spec.rb
- spec/integration/revision_traces_spec.rb
- spec/integration/audit_callbacks_spec.rb
- benchmarks/audit_batch.rb
- usr/scripts/check_history_mutations.rb
