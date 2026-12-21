# Audit history and batch pressure

## Participants

Andrei Makarov (@amkisko)

## Decisions

Prioritize correct history, then isolation, then resource use. This pass covers Ruby callbacks, direct audit inserts, generated SQL, history lookups and PostgreSQL block context. The caller authorizes the source record. A lookup must preserve its full identity. Keep request defaults separate from explicit audit blocks. Group version reads only for single integer keys, with at most 500 identities per query and type. Keep a database uniqueness constraint.

## Effects

Observed findings, in priority order. Confidence is high for the local reproductions. Security impact is bounded to the library operations shown. No host application authorization bypass was tested or established.

- High, write, Audits::SQLBuilder.batch_insert_sql. When no callback produced an audit the same block created two source rows. An empty capture now returns immediately. The regression verifies one row.
- High, read, confirmed, likelihood conditional on caller input, impact high. Identity / AuditRecord.auditable_finder / history. An empty hash returned audits from the two-record fixture. A caller could shorten a configured composite key. Reject incomplete lookups, nested collections and replacement column lists. In audits, revisions and translations a resolver missing a column now raises before the query. See configurable_identity_spec.rb.
- High, write, confirmed, likelihood conditional on matching fields, impact high. Field selection / ChangeFilters / audit rows. A writer could change an excluded field together with an allowed field. The old instance cache and mirror fallback stored the excluded value. An allowlist based on physical columns also missed virtual attributes. Reapply the scoped policy on each event and restrict snapshots by actual keys. See custom_fields_spec.rb and table_storage_without_changes_column_spec.rb.
- High, context, confirmed, likelihood conditional on overlapping fibers, impact high. Context isolation / ActiveVersion.with_context / audit metadata. A suspended block exposed its actor to another fiber. Use the configured execution store and restore the previous block on exit. CurrentAttributes request fields continue to use host isolation.
- Medium, write, AuditRecord#set_audited_context and AuditWriter. Inner blocks lost outer keys. Empty blocks could persist request defaults. Direct inserts returned a Ruby string instead of the original map. Use the same context selection for callback and batch writes and the audit serializer for direct inserts. Two existing callback tests caught a regression that included request defaults during the first fix.
- Medium, database, with_transactional_context. Nested settings were incomplete and SET LOCAL survived block exit inside the same transaction. Read the prior setting, install the merged block and restore on exit. The default adapter uses three statements instead of one per transactional scope. Adapters without select_value can restore an enclosing Ruby block or DEFAULT, but cannot recover an unrelated setting.
- Medium, history, Query and generated audit SQL. Two rows used the concrete name instead of the configured type. Use the callback type for reads and writes. Remove the stale column cache. A remapped locale query now finds its row. Batch inserts into mirror tables select filtered fields instead of writing a missing payload column.
- Medium, events, Instrumentation.listening?. A subscriber installed after an unobserved write received zero events. Recheck a negative result on the next event.
- Medium, resource, SQLBuilder. Version discovery read once per distinct identity. The regression checks one grouped read for two records with different maxima and a repeated identity. The fallback still issues one maximum per distinct non-integer or composite key.

Missing coverage included partial identities and nested context. Two former field-filter examples never configured the options, and a comment example had no assertions. Replaced these with persisted payload checks. SQLite's independent in-memory connections caused a thread test to time out on an empty queue. Initialize the worker schema if absent and propagate failures through Thread#value.

The database owns history. Ruby relations and notification subscriptions are local to the host. Request UUID, actor and address columns can persist with audits. Notification consumers can receive model objects or SQL. Retention and log access belong to the host. No external telemetry destination was exercised. The test workflow has read-only contents permission. No dependency or runtime pin changed. No browser, distributed worker, physical control, installed client, cloud deployment or learned model is part of this library path. The README changes are text and code examples reviewed in source. No interactive UI changed.

## Pressure measurements

Started 2026-12-18 05:27:17 UTC at 0e5e5a5. Last measurement 05:43:38 UTC. Ruby 4.0.2, arm64 Darwin, SQLite in memory, one process at a time. Two warmups and 20 measured build and insert pairs per sample. Each batch changes one field on every post. The probe checks row count and final versions and rolls back. Network is not_in_scope. CPU time is the energy proxy. Storage is allocated SQLite pages. RSS is process_lifetime in bytes, including setup. No stage memory or energy claim.

Run bundle exec ruby benchmarks/audit_batch.rb --self-test. The two nearest-rank p95 fixtures gave 19 and 119. A direct eight-row run gave 1.399 and 0.098 ms versus 25.360 ms wall and 25.163 ms CPU. The following local wrapper recorded fresh child RSS on this host. Save it as tmp/avcheck/run.

```sh
#!/bin/sh
set -eu
for n in "$@"; do
  python3 -c 'import json,resource,subprocess,sys
row=json.loads(subprocess.check_output(["bundle","exec","ruby","benchmarks/audit_batch.rb",sys.argv[1]]))
print(json.dumps(row+[resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss]))' "$n"
done
```

The ladder ran with sh tmp/avcheck/run 8 32 32 8 8 32 32 32 after the first correctness fixes. Each cycle used sh tmp/avcheck/run 32 32 32. The two final checks reversed the load order with sh tmp/avcheck/run 32 8 8 32 32 8 32 32 and used sh tmp/avcheck/run 501 501 501 to cross the page boundary. An archived copy of 0e5e5a5 used the same probe with sh ../run 32 32 32. Both the archived and final compressed gems measured 78848 bytes with gem build active_version.gemspec and a separate output path for each build.

Local evaluation uses medians per load. Compare CPU, wall, each p95 and RSS to 1.15 times the initial 32-row ladder medians. Keep SQLite bytes at 200704 and the compressed gem at or below 78848. Tighten reads from 640 to 20, then allocations from 297247 to below the last accepted median. The final proposed allocation ceiling is 93665 (81448 times 1.15 rounded down). No CI ceiling changed. The unrelated synthetic load probe uses different units of work.

1. Reads, group integer version maxima. 20, pass.
2. Allocations, transform option values directly. 116648, insert p95 failed at 0.144 ms against 0.1426. Same build repeated at 0.107, pass.
3. Allocations, remove redundant private option copies. 110248, pass.
4. Allocations, read each identity option once. 98728, pass.
5. Allocations, fetch pending changes once. 93608, pass.
6. Allocations, reuse the redaction options. 89768, pass.
7. Allocations, share filter options for the event. 85928, pass.
8. Allocations, merge into the fresh context. 84648, pass.
9. Allocations, reuse each row's creation timestamp. 84008, pass.
10. Allocations, construct the default column list directly. 81448, pass.

Stopped after ten cycles and the final correctness checks. The final 32-row medians were 20 reads, 81448 objects, 31.180 ms CPU and 31.239 ms wall. The archived version took 640 reads, 276787 objects, 98.213 ms CPU and 98.339 ms wall. The final 501-row run took 40 reads. Times describe this fixture alone. Peak RSS stayed within the initial sample spread.

Raw rows give load, SELECT count, allocated objects, CPU ms, wall ms, build p95 ms, insert p95 ms, SQLite bytes and peak RSS bytes. The intermediate recheck preceded the direct-insert context fix.

```text
original
[32, 640, 276787, 99.259, 99.383, 5.559, 0.12, 200704, 74530816]
[32, 640, 276787, 98.213, 98.339, 5.407, 0.118, 200704, 74170368]
[32, 640, 276787, 97.969, 98.198, 5.249, 0.121, 200704, 74743808]
ladder
[8, 160, 75008, 25.463, 25.647, 1.397, 0.079, 94208, 72843264]
[32, 640, 297247, 99.482, 99.71, 5.417, 0.116, 200704, 74579968]
[32, 640, 297247, 99.705, 100.012, 5.658, 0.114, 200704, 74809344]
[8, 160, 75008, 26.282, 26.726, 1.79, 0.087, 94208, 73056256]
[8, 160, 75008, 25.487, 25.609, 1.364, 0.072, 94208, 72925184]
[32, 640, 297247, 99.281, 99.441, 5.486, 0.124, 200704, 74612736]
[32, 640, 297247, 100.081, 100.208, 5.842, 0.128, 200704, 75071488]
[32, 640, 297247, 102.099, 102.313, 5.799, 0.128, 200704, 74498048]
c1
[32, 20, 238247, 55.426, 55.517, 3.238, 0.104, 200704, 75481088]
[32, 20, 238247, 55.058, 55.145, 3.176, 0.107, 200704, 75677696]
[32, 20, 238247, 55.067, 55.222, 3.074, 0.117, 200704, 75448320]
c2
[32, 20, 116648, 59.147, 62.858, 5.997, 0.256, 200704, 80134144]
[32, 20, 116648, 46.796, 46.846, 2.974, 0.144, 200704, 80642048]
[32, 20, 116648, 48.921, 49.135, 2.583, 0.118, 200704, 80347136]
c2b
[32, 20, 116648, 45.96, 46.066, 2.791, 0.105, 200704, 80642048]
[32, 20, 116648, 48.394, 48.658, 2.764, 0.107, 200704, 80412672]
[32, 20, 116648, 46.559, 46.63, 2.912, 0.123, 200704, 80723968]
c3
[32, 20, 110248, 44.576, 44.675, 2.344, 0.104, 200704, 76431360]
[32, 20, 110248, 45.141, 45.279, 2.392, 0.115, 200704, 76447744]
[32, 20, 110248, 45.055, 45.183, 2.578, 0.101, 200704, 76775424]
c4
[32, 20, 98728, 40.8, 41.454, 2.372, 0.123, 200704, 75857920]
[32, 20, 98728, 41.495, 41.642, 2.16, 0.153, 200704, 75939840]
[32, 20, 98728, 41.282, 41.428, 2.219, 0.118, 200704, 75317248]
c5
[32, 20, 93608, 38.315, 38.471, 1.867, 0.111, 200704, 75808768]
[32, 20, 93608, 39.59, 39.971, 2.124, 0.114, 200704, 75595776]
[32, 20, 93608, 36.591, 36.657, 1.912, 0.101, 200704, 75661312]
c6
[32, 20, 89768, 48.144, 61.181, 7.312, 0.276, 200704, 75939840]
[32, 20, 89768, 36.662, 36.742, 1.772, 0.126, 200704, 75595776]
[32, 20, 89768, 38.327, 38.557, 3.017, 0.124, 200704, 75661312]
c7
[32, 20, 85928, 30.911, 30.98, 1.617, 0.105, 200704, 75399168]
[32, 20, 85928, 31.577, 31.625, 1.738, 0.107, 200704, 74956800]
[32, 20, 85928, 32.131, 32.268, 1.8, 0.112, 200704, 75137024]
c8
[32, 20, 84648, 31.889, 31.945, 1.666, 0.101, 200704, 75464704]
[32, 20, 84648, 31.823, 31.895, 1.868, 0.134, 200704, 75268096]
[32, 20, 84648, 31.862, 32.098, 1.725, 0.136, 200704, 75218944]
c9
[32, 20, 84008, 31.755, 31.919, 1.678, 0.108, 200704, 75153408]
[32, 20, 84008, 31.588, 31.755, 1.763, 0.102, 200704, 75104256]
[32, 20, 84008, 31.063, 31.307, 1.698, 0.114, 200704, 75104256]
c10
[32, 20, 81448, 31.388, 31.441, 1.686, 0.114, 200704, 75120640]
[32, 20, 81448, 30.973, 31.035, 1.705, 0.102, 200704, 74989568]
[32, 20, 81448, 30.143, 30.169, 1.648, 0.087, 200704, 74448896]
final
[32, 20, 82088, 31.36, 31.391, 1.72, 0.139, 200704, 75120640]
[8, 20, 24488, 10.495, 10.506, 0.639, 0.048, 94208, 68943872]
[8, 20, 24488, 10.913, 10.922, 0.797, 0.065, 94208, 68763648]
[32, 20, 82088, 32.369, 32.461, 1.818, 0.119, 200704, 75087872]
[32, 20, 82088, 33.009, 33.068, 1.723, 0.106, 200704, 74399744]
[8, 20, 24488, 11.054, 11.065, 0.772, 0.064, 94208, 69287936]
[32, 20, 82088, 48.302, 60.62, 3.468, 0.26, 200704, 75317248]
[32, 20, 82088, 34.859, 35.128, 1.844, 0.118, 200704, 75268096]
boundary
[501, 40, 1211227, 472.648, 483.064, 32.292, 1.152, 2191360, 81477632]
[501, 40, 1211227, 457.11, 465.344, 26.478, 1.091, 2191360, 79757312]
[501, 40, 1211227, 456.799, 461.157, 22.743, 1.099, 2191360, 80248832]
verified
[32, 20, 81448, 31.249, 31.284, 1.748, 0.118, 200704, 75218944]
[8, 20, 24328, 10.483, 10.506, 0.624, 0.082, 94208, 68927488]
[8, 20, 24328, 10.518, 10.529, 0.654, 0.059, 94208, 68812800]
[32, 20, 81448, 30.705, 30.756, 1.632, 0.101, 200704, 74448896]
[32, 20, 81448, 31.18, 31.239, 1.67, 0.122, 200704, 74416128]
[8, 20, 24328, 11.781, 11.803, 0.649, 0.065, 94208, 69074944]
[32, 20, 81448, 31.225, 31.297, 1.588, 0.109, 200704, 74874880]
[32, 20, 81448, 30.659, 30.695, 1.676, 0.099, 200704, 74317824]
chunk
[501, 40, 1201207, 449.077, 450.24, 21.768, 1.086, 2191360, 79855616]
[501, 40, 1201207, 455.721, 456.821, 22.403, 1.062, 2191360, 79790080]
[501, 40, 1201207, 446.337, 447.703, 21.668, 1.065, 2191360, 78954496]
```

## Validation

- POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/audit_callbacks_spec.rb spec/active_version/context_system_spec.rb spec/active_version/audits/sql_builder_spec.rb ran 79 examples with 0 failures and 3 PostgreSQL skips on SQLite.
- POLYRUN_COVERAGE_DISABLE=1 bin/rspec ran 730 examples with 0 failures and 19 pending on SQLite.
- PostgreSQL 18.1 used a private Unix socket, a dedicated cluster and separate worker databases. Polyrun assigned TEST_DB_NAME per worker. Removing the generated TCP URL lets the helper use PGHOST. All five workers exited successfully, with 730 passing examples and an empty failure log.

```sh
export PGHOST="$PWD/tmp/avcheck" PGPORT=55439 PGUSER=postgres
./bin/polyrun parallel-rspec --workers 5 --merge-failures -- env -u DATABASE_URL bundle exec rspec
./bin/polyrun merge-coverage -i 'coverage/polyrun-fragment-worker*.json' -o coverage/merged.json --format json,cobertura,console
```

- The automatic merge included five unrelated fragments. The explicit worker-only merge above measured 3161 of 3432 lines (92.10 percent). The project threshold is 90 percent.
- RUBOCOP_CACHE_ROOT=tmp/avcheck/rubocop make lint passed, 143 files inspected with no offenses and bundle exec rbs validate successful.
- make bench-fiber completed all three scenarios. Its RSS reading was zero and was excluded from the resource comparison.
- git diff --check passed.

## Next

The follow-up in docs/issues/20261219081528_audit-batch-writers.md covers the reproduced PostgreSQL collision, callback reads, and concurrent writer measurements. Applications still coordinate SQL they generate separately and review existing history against their retention policy.

## Source

- benchmarks/audit_batch.rb
- spec/active_version/audits/sql_builder_spec.rb
- spec/active_version/context_system_spec.rb
- spec/integration/audit_callbacks_spec.rb
- spec/integration/configurable_identity_spec.rb
- spec/integration/custom_fields_spec.rb
- spec/integration/table_storage_without_changes_column_spec.rb
- docs/issues/20261021190616_engineering-audit-2-1-0.md
