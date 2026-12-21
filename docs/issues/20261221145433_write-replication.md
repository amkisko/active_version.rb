# Audit writes and nested translations

## Participants

Andrei Makarov

## Decisions

Check the supplied replication cases against b1d71ac on main. Trace the source instance, association cache, callback, capture buffer, generated statement, stored row and reader. Use synthetic data on local SQLite and PostgreSQL. Reproduce each failure before editing its writer. Keep existing version allocation and commit boundaries. Do not repair historical rows from current parent links.

## Effects

Findings in order of impact, all observed with high confidence.

1. High, source creation. The default writer reset the translation collection before autosave. The source title replaced the explicit default and the second translation disappeared. Check the pending default by the configured locale column, leave autosave in charge of nested rows and add a generated copy to a loaded collection. Both input orders now survive reload. A rollback leaves zero sources, translations and audits. Saving the same instance again preserves both copies.
2. High, audit identity. The callback and single statement dropped the associated object during attribute projection. The batch builder omitted the parent. Three writers lost both fields. Write the configured column pair from the source foreign key for a direct belongs_to. Include parent keys in the locked projection for partial loads. Use the original key on destroy. Use the configured method for other associations. The test executes the generated SQL and reads back version two. A captured create, reassignment and destroy retain the expected three parent keys.
3. High, destination schema. A fabricated updated_at stopped a create and invalidated generated SQL. Missing actor and context fields also stopped writes. Check optional columns against the destination. The minimal table test covers five consecutive versions with an actor and context.
4. Medium, readers. Loading the audit model first left the parent reader undefined. The combined query used literal association names even with mapped columns. Register the association when the source registers. Query by source identity and mapped parent. A third unrelated record stays out of the result.
5. Medium, repeated work. Three nested non-default copies loaded the same default three times on both Rails versions. Scope the default check to the source create. The same fixture now loads zero translation rows while saving. The original after_commit example passed before changes. The expanded check queries the default at commit and covers both Rails callback selection settings.
6. Medium, test isolation. Three translation examples needed a connection from another group. Their own database setup and teardown make all six examples pass alone.

The source and history tables are durable. Unsaved translations belong to the caller until autosave commits. The capture buffer holds event values until flush. A later assignment must not rewrite earlier parent fields. Parent id and type persist with the audit and appear in generated SQL, including the existing SQL notification for local subscribers. Applications control access and retention. There is no separate network client, service, worker, authentication endpoint, physical control, learned system or product screen here. This pass does not measure application logs or subscriber behavior.

## Pressure checks

Run on arm64 Darwin, Ruby 4.0.2, from 14:58 to 15:06 EET on 2026-12-21. The control includes the correctness fixes needed to write parent identities. The earlier broken writer cannot pass this probe. Vary only the number of translations per batch. Each source refers to a distinct post. Check the parent pair across all stored versions. Use two warmups and 20 measured SQL builds and executions in one in-memory SQLite transaction per fresh process. The profile flagged repeated option copies and identity lookups. Test those first, then field projection, dirty tracking and grouping.

The self-test returned distinct build and insert p95 values [19,119]. The direct five-row run returned 0.690 and 0.074 ms, separate from 10.341 CPU and 10.565 wall ms. Each sample below gives batch size, SELECT count, allocated Ruby objects, process CPU ms, wall ms, build p95 ms, insert p95 ms, SQLite bytes and process lifetime peak RSS bytes from wait4 on Darwin. CPU time is the energy proxy. Network is not_in_scope for the local probe.

Use five alternating samples per control load. Each trial targets allocations at 50 rows. Require at least 500 fewer objects per 1000 events than the last accepted median. Hold reads to 20 and storage to 348160 bytes. Set CPU, wall, build p95, insert p95 and RSS limits to the initial maximum times 1.15. Compare three-run medians to 71.369 ms, 71.461 ms, 3.8985 ms, 0.27025 ms and 87311974 bytes respectively. Each trial ran 106 examples with 31 PostgreSQL skips and zero failures. Revert every rejected trial before the next change.

1. Copy only configured identity names. Accept 102748 objects against 114248.
2. Read filters internally and copy the mask at emission. Reject 96748 against 102248 on insert p95.
3. Pass projected keys to the default resolver. Reject 98748 against 102248 on CPU, wall and both p95 values.
4. Skip the user mapping without an actor. Reject 101748 against 102248 on CPU, wall and both p95 values.
5. Skip dirty tracking without stored values. Reject 101748 against 102248 on both p95 values.
6. Reuse destination reflection keys for reads and writes. Reject 100748 against 102248 on CPU, wall and both p95 values.
7. Append ignored columns to one list. Reject 101748 against 102248 on CPU, wall and both p95 values.
8. Page grouped keys without pairs. Reject 101768 against 102248 on both p95 values.
9. Read the stored projection for deletion or an unchanged key on a partial update. Accept 101748 against 102248.
10. Resolve the default single key directly. Accept 97748 against 101248.

Stop after ten trials. Recheck the final tree after the additional optional-column guards. It used 99748 objects at 50 rows and stayed within the final 101248 limit and all other median limits. The five-row median was 15148 objects. Both loads used one version SELECT per batch. The timing spread does not establish a speedup. Keep these limits local to this fixture. No continuous ceiling changed. The compressed gem grew from 84992 to 86016 bytes including the changelog.

```sh
bundle exec ruby benchmarks/audit_batch.rb --self-test
bundle exec ruby benchmarks/audit_batch.rb 5 --associated
bundle exec ruby benchmarks/audit_batch.rb 50 --associated
bundle exec ruby benchmarks/audit_batch.rb 50 --associated --profile
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/{write_replication,audit_projection,audit_payload_writers,history_identity_writers,audit_batch_writers,configurable_identity}_spec.rb
bundle exec gem build active_version.gemspec --output tmp/write-before.gem
bundle exec gem build active_version.gemspec --output tmp/write-after.gem
wc -c tmp/write-{before,after}.gem
```

Raw samples in execution order within each group.

```text
base
[5, 20, 16648, 9.807, 9.826, 0.502, 0.069, 94208, 68403200]
[50, 20, 114748, 56.182, 56.273, 3.06, 0.182, 348160, 75923456]
[50, 20, 114748, 54.429, 54.47, 2.802, 0.174, 348160, 75087872]
[5, 20, 16648, 9.098, 9.133, 0.69, 0.066, 94208, 68583424]
[5, 20, 16648, 8.813, 8.812, 0.414, 0.042, 94208, 68288512]
[50, 20, 114748, 62.06, 62.14, 3.327, 0.205, 348160, 75792384]
[50, 20, 114748, 59.701, 59.769, 3.39, 0.235, 348160, 75563008]
[5, 20, 16648, 9.83, 9.836, 0.627, 0.054, 94208, 68141056]
[5, 20, 16648, 8.929, 8.942, 0.429, 0.049, 94208, 68517888]
[50, 20, 114748, 57.055, 57.112, 3.133, 0.183, 348160, 75661312]
run1
[50, 20, 102748, 60.721, 61.127, 3.356, 0.226, 348160, 75071488]
[50, 20, 102748, 71.808, 75.69, 4.938, 0.292, 348160, 74612736]
[50, 20, 102748, 56.993, 57.046, 2.826, 0.205, 348160, 74792960]
run2
[50, 20, 96748, 55.422, 55.487, 2.678, 0.224, 348160, 74219520]
[50, 20, 96748, 57.59, 58.07, 2.942, 0.282, 348160, 73940992]
[50, 20, 96748, 64.739, 66.484, 3.951, 0.307, 348160, 74317824]
run3
[50, 20, 98748, 88.759, 110.024, 6.242, 0.515, 348160, 75005952]
[50, 20, 98748, 71.895, 180.885, 25.722, 1.324, 348160, 74252288]
[50, 20, 98748, 88.283, 111.758, 6.796, 0.398, 348160, 74661888]
run4
[50, 20, 101748, 91.118, 114.891, 6.247, 0.513, 348160, 74432512]
[50, 20, 101748, 104.788, 193.917, 29.188, 1.487, 348160, 74629120]
[50, 20, 101748, 119.42, 367.476, 57.682, 1.761, 348160, 74924032]
run5
[50, 20, 101748, 66.939, 69.726, 4.122, 0.365, 348160, 74579968]
[50, 20, 101748, 68.019, 70.425, 4.58, 0.293, 348160, 74727424]
[50, 20, 101748, 63.207, 64.051, 4.423, 0.219, 348160, 74334208]
run6
[50, 20, 100748, 90.288, 135.634, 12.47, 0.451, 348160, 73072640]
[50, 20, 100748, 71.884, 99.027, 9.741, 0.314, 348160, 74039296]
[50, 20, 100748, 68.183, 72.659, 4.868, 0.403, 348160, 74514432]
run7
[50, 20, 101748, 66.849, 69.282, 3.993, 0.323, 348160, 75071488]
[50, 20, 101748, 81.699, 102.689, 8.444, 0.571, 348160, 74678272]
[50, 20, 101748, 78.423, 131.128, 8.425, 0.421, 348160, 75005952]
run8
[50, 20, 101768, 71.95, 75.759, 4.75, 0.431, 348160, 74022912]
[50, 20, 101768, 63.894, 64.857, 3.687, 0.302, 348160, 74842112]
[50, 20, 101768, 63.537, 64.466, 4.594, 0.249, 348160, 75268096]
run9
[50, 20, 101748, 57.83, 57.93, 2.876, 0.23, 348160, 74366976]
[50, 20, 101748, 58.267, 58.477, 2.965, 0.222, 348160, 74334208]
[50, 20, 101748, 57.914, 58.104, 2.759, 0.272, 348160, 74530816]
run10
[50, 20, 97748, 57.272, 57.507, 2.937, 0.195, 348160, 75218944]
[50, 20, 97748, 66.588, 70.008, 3.945, 0.295, 348160, 74792960]
[50, 20, 97748, 57.176, 57.294, 2.809, 0.192, 348160, 74465280]
final
[50, 20, 99748, 56.277, 57.607, 4.152, 0.231, 348160, 74268672]
[5, 20, 15148, 8.686, 8.684, 0.423, 0.044, 94208, 68730880]
[5, 20, 15148, 12.067, 15.754, 1.35, 0.091, 94208, 68108288]
[50, 20, 99748, 52.348, 52.606, 2.984, 0.2, 348160, 74514432]
[50, 20, 99748, 53.952, 54.435, 2.725, 0.203, 348160, 74530816]
[5, 20, 15148, 8.403, 8.401, 0.389, 0.042, 94208, 68911104]
```

## Source

- [Replication checks](../../spec/integration/write_replication_spec.rb)
- [SQLite probe](../../benchmarks/audit_batch.rb)
- [Engineering changelog and validation](../changelogs/20261221145433_write-replication.md)
