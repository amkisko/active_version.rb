# Active Record history column codecs

## Participants

Andrei Makarov (@amkisko)

## Decisions

Test the working tree at 0e5e5a5 with previous local changes. Started 2026-12-19 21:20:53 UTC. Use only disposable SQLite and PostgreSQL test databases and synthetic rows. No UI, external service, device, model training, HTTP identity, queue or deployment surface was involved. Scope is the Active Record writer and its library events. Trigger, Sequel, translation and application logging policies were outside this pass.

For destination column c, let T be its Active Record type and P the storage provider for an audit payload or the identity function otherwise. Store the adapter-quoted result of T.serialize(T.cast(P(x))). Compare values after a database round trip to the compatible source fields. For randomized encryption require the stored text to omit the known plaintext and the destination reader to recover it. Do not compare two ciphertexts for equality. The check covers destination encryption configured by the application.

For a batch that captures value x at time t and flushes at time u, require the decoded event to equal x(t) after editing x between t and u. For mirror updates take the new side of the change pair. For create and destroy take the entire field value. The combined batch checks 81 ordered pairs drawn from nine JSON values, including null, false, a number, two strings, empty containers and nested data. This is bounded evidence. The source and history types must agree.

## Effects

1. High impact, high confidence. Fingerprint plaintext-write/history-sql/insert/destination-column. A storage reader with access to history rows but no application key could read a synthetic text value on SQLite. Ordinary model saves encrypted it. All eight tested SQL cases wrote the plaintext. A separate SQLite control confirmed the difference. PostgreSQL also stored plaintext in the isolated audit text example. The main PostgreSQL cases failed earlier on invalid enum integers and array representations. No unauthorized access, production exposure or key compromise was observed. Likelihood depends on using generated inserts with encrypted destination columns. The audit and revision SQL builders previously quoted Ruby values directly. HistorySQL now applies the destination type before quoting. The tests read the physical text and the logical value. A rejected destination value now rolls back the captured write. Generated statements and the audit SQL notification can still contain other sensitive fields.
2. High impact, high confidence. Fingerprint owner-mismatch/revision-sql/implicit-version/peer-history. A caller using a resolver that changed between two calls could replace a peer's revision with a generated upsert. A generated audit skipped from version 1 to 3. Both reproductions used a deliberately unstable resolver. This is unlikely under the documented stable-key requirement. No tenant authorization bypass was tested. Resolve once per statement and reuse the map for the maximum and insert. Separately generated SQL still requires caller coordination until commit.
3. Medium impact, high confidence. The callback changed an empty mirror array to nil and truncated a destroy snapshot to its final element. SQL paths ignored a custom provider for changes and context. A later test also found the ordinary callback bypassed the provider on renamed columns. Use the logical audit writers for ordinary saves and the mapped physical columns for SQL.
4. Medium impact, high confidence. A nested array edit reached a captured revision before flush. A later edit to an input array also changed the recorded context. Copy captured values at the event boundary. Register explicit nested events after filling metadata. Moving this step exposed a regression in the working patch. Assigning the actor type reused the source type variable and caused a uniqueness error. The new actor test failed before separating those fields and passed afterwards.

## Validation

The initial codec set failed 10 of 11 examples on each adapter. With the provider and isolated text tests, 16 of 18 failed on both. The first correction passed 47 on PostgreSQL on both Active Record versions. SQLite ran 47 with three PostgreSQL skips. Additional SQLite checks failed three of 24, then the nested explicit event and both generated owner checks failed independently. After correction the 85-example set passed on PostgreSQL. SQLite ran 85 with 26 skips. The last focused SQLite set ran 128 with eight skips and zero failures.

PostgreSQL 18.1 with Active Record 8.1.3 passed 962 examples. SQLite ran 962 with 74 PostgreSQL skips and no failures. The Active Record 7.2.3.2 PostgreSQL subset passed 134 examples. Three randomized orders passed 78 each. All five parallel workers exited successfully. Worker-only coverage was 3262 of 3447 lines in 41 files (94.63 percent). The final table check returned zero. The test server stopped. All 35 mutations were detected after passing controls. The new six cover destination encryption, mirror arrays, both capture paths and both generated owner lookups.

RuboCop initially identified an extra blank line and later reported excessive complexity in the insert method. After correction and extraction of the conflict clause, 167 files passed and RBS validated. The library comparison was 109 lines added and 207 removed across eight files. No dependency changed. Both packages verified. The compressed gem went from 85504 bytes and 77 paths to 84992 bytes and 78 paths including history_sql.rb. The earlier 84480-byte build preceded the README and changelog edits. The whitespace check passed.

## Pressure checks

Ruby 4.0.2, arm64 Darwin 24. Use in-memory SQLite. The control checks the standard Post fixture. The codec cases are correctness tests, not throughput estimates for encryption. Each fresh process warms two batches then measures 20. Both stage meters returned [19,119]. The initial 10-row direct check gave 12.306 ms CPU, 12.342 ms wall, 0.745 ms build p95 and 0.059 ms insert p95. Measure at 10 and 100 records. Each gate uses medians of three independent processes. CPU is the work proxy. RSS is peak child process memory. Network transfer and energy were not measured. The local probe has no remote endpoint.

R denotes 100 revisions and A denotes 100 explicit audits. The first corrected allocation medians were 65068 and 241467. Require at least 500 fewer allocated objects for each trial relative to the last accepted median for its workload. Keep row and read counts unchanged. Cap each remaining median at 1.15 times the maximum corrected sample for that workload. Run the focused suite for every trial. Restore failed changes before the next trial. Trials 1, 2, 3, 6, 7, 8, 9, 10 and 12 passed. Withdraw trial 9 in review because individual source models can specify distinct polymorphic mappings. Keep the string fallback for trial 8. Recheck final results after the actor fix. Both workloads stayed within the corrected control budgets. The best intermediate result for A included trial 9.

Alternating initial and final builds gave these medians for 2000 measured writes per process.

- A allocations 227368 to 215747, wall ms 93.014 to 98.131, build p95 ms 5.268 to 5.370, insert p95 ms 0.267 to 0.297. SELECTs stayed at 20.
- R allocations 41148 to 43288, wall ms 19.795 to 20.668, build p95 ms 0.902 to 0.958, insert p95 ms 0.182 to 0.189. Both had zero SELECTs.

C measures 25 callback captures per batch, 500 per process. Its build stage includes the source saves. The first comparison showed a build p95 increase from 5.110 to 7.625 ms. Require at least 0.38 ms lower build p95 per additional trial, at most 155995 allocations, unchanged reads and size and the same 1.15 maximum rule on the three corrected C samples. Trials 13 to 15 failed and were rolled back. The tested library and the restored tree compared equal. A separate five-pair run confirmed the cost. The median of build p95 values rose from 5.359 to 7.816 ms, median wall from 102.820 to 112.342 ms and allocations from 145353 to 155995. The before and after runs differ in both serialization and capture isolation. These measurements do not identify a single cause.

## Reproduction

Run in a disposable local cluster initialized under tmp/writers/data with the test database already created. Save the original library before edits. The integration suite resets test tables. Start with an empty output directory and a shell with brace expansion.

```sh
mkdir -p tmp/codecs/base/{spec/support,benchmarks}
cp -R lib tmp/codecs/base/
cp spec/support/{database,models}.rb tmp/codecs/base/spec/support
cp benchmarks/{pressure_probe,audit_batch}.rb tmp/codecs/base/benchmarks
gem build active_version.gemspec --output tmp/codecs/base.gem
export PGHOST="$PWD/tmp/codecs" PGPORT=55453 PGUSER=postgres TEST_DB_NAME=active_version_test POLYRUN_COVERAGE_DISABLE=1
pg_ctl -D tmp/writers/data -l "$PWD/tmp/codecs/server.log" -o "-h '' -k $PWD/tmp/codecs -p 55453" -w start
psql -d active_version_test -Atc 'show server_version'
bundle exec rspec spec/integration/history_codecs_spec.rb
bundle exec rspec spec/integration/{history_codecs,audit_payload_writers}_spec.rb
bundle exec rspec spec/integration/{history_codecs,audit_payload_writers,revision_writers,audit_projection,table_storage_without_changes_column,jsonb_audit_payload}_spec.rb
BUNDLE_GEMFILE=gemfiles/rails72.gemfile bundle exec rspec spec/integration/{history_codecs,audit_payload_writers,revision_writers,audit_projection,table_storage_without_changes_column,jsonb_audit_payload}_spec.rb
bundle exec rspec spec/integration/{history_codecs,audit_payload_writers,revision_writers,audit_projection,table_storage_without_changes_column,jsonb_audit_payload}_spec.rb spec/integration/audit_batch_writers_spec.rb
set -e
HISTORY_TRIPLES=1 BUNDLE_GEMFILE=gemfiles/rails72.gemfile bundle exec rspec spec/integration/{history_codecs,audit_payload_writers,revision_writers,audit_projection,table_storage_without_changes_column,jsonb_audit_payload,history_identity_writers,audit_batch_writers,revision_traces}_spec.rb spec/active_version/error_handling_spec.rb >tmp/codecs/pg72final 2>&1
for seed in 7 42 71; do
  bundle exec rspec spec/integration/{history_codecs,audit_payload_writers,history_identity_writers,audit_projection,revision_writers}_spec.rb --order rand:$seed >tmp/codecs/seed$seed 2>&1
done
HISTORY_TRIPLES=1 bundle exec rspec >tmp/codecs/finalpg 2>&1
unset TEST_DB_NAME POLYRUN_COVERAGE_DISABLE HISTORY_TRIPLES
POLYRUN_COVERAGE=1 ./bin/polyrun parallel-rspec --workers 5 --merge-failures -- env -u DATABASE_URL bundle exec rspec >tmp/codecs/parallel 2>&1
./bin/polyrun merge-coverage -i 'coverage/polyrun-fragment-worker*.json' -o tmp/codecs/merged.json --format json,cobertura,console >tmp/codecs/mergedlog 2>&1
psql -d active_version_test -Atc "select count(*) from pg_tables where schemaname = 'public' and tablename in ('codec_posts', 'codec_post_audits', 'codec_post_revisions', 'event_post_audits')"
pg_ctl -D tmp/writers/data -m fast -w stop
```

With the database variables unset, run the SQLite and packaging checks.

```sh
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/history_codecs_spec.rb
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/{history_codecs,audit_payload_writers}_spec.rb
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/audit_payload_writers_spec.rb -e 'nested explicit'
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/history_identity_writers_spec.rb -e 'generated upsert'
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/history_identity_writers_spec.rb -e 'generated audit SQL'
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/{audit_payload_writers,history_codecs}_spec.rb -e 'actor changes' -e 'one combined batch'
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/{history_codecs,audit_payload_writers,revision_writers,audit_projection,history_identity_writers,audit_history}_spec.rb
POLYRUN_COVERAGE_DISABLE=1 HISTORY_TRIPLES=1 bin/rspec >tmp/codecs/finalsqlite 2>&1
bundle exec ruby usr/scripts/check_history_mutations.rb >tmp/codecs/mutants 2>&1
RUBOCOP_CACHE_ROOT=tmp/codecs/rubocop make lint
gem build active_version.gemspec --output tmp/codecs/final.gem
bundle exec ruby -rrubygems/package -e 'ARGV.each { |f| package = Gem::Package.new(f); package.verify; files = package.spec.files; abort unless files.include?("lib/active_version/identity.rb") && files.none? { |name| name.start_with?("benchmarks/", "tmp/") }; abort if f.end_with?("/final.gem") && !files.include?("lib/active_version/history_sql.rb"); p [f, File.size(f), files.size] }' tmp/codecs/{base,final}.gem
git diff --no-index --stat tmp/codecs/base/lib lib || test $? = 1
git diff --check
```

Save the following sample wrapper as tmp/codecs/sample. Each invocation uses three fresh processes. Use the same probe and fixture in both trees.

```sh
set -e
n=$1
shift
for i in 1 2 3; do
python3 -c 'import json,resource,subprocess,sys
row=json.loads(subprocess.check_output(["bundle","exec","ruby","benchmarks/audit_batch.rb",*sys.argv[1:]]))
print(json.dumps(row+[resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss*(1 if sys.platform=="darwin" else 1024)]))' "$n" "$@"
done
```

These are the before and after commands. The sample commands for each workload also reproduce the meter used for individual trials. Trial variants were temporary.

```sh
sed 's@"benchmarks/@"tmp/codecs/base/benchmarks/@' tmp/codecs/sample >tmp/codecs/old
set -e
bundle exec ruby tmp/codecs/base/benchmarks/audit_batch.rb --self-test
bundle exec ruby tmp/codecs/base/benchmarks/audit_batch.rb 10
sh tmp/codecs/old 10 >tmp/codecs/light
sh tmp/codecs/old 100 >tmp/codecs/hot
sh tmp/codecs/old 100 --revisions >tmp/codecs/revs
cat tmp/codecs/{hot,revs}
sh tmp/codecs/sample 100
sh tmp/codecs/sample 100 --revisions
sh tmp/codecs/sample 25 --capture
sed 's/for i in 1 2 3/for i in 1/' tmp/codecs/sample >tmp/codecs/After
sed 's/for i in 1 2 3/for i in 1/' tmp/codecs/old >tmp/codecs/Before
set -e
bundle exec ruby benchmarks/audit_batch.rb --self-test
bundle exec ruby tmp/codecs/base/benchmarks/audit_batch.rb --self-test
for test in A R C; do
  case "$test" in
    A) set -- 100 ;;
    R) set -- 100 --revisions ;;
    C) set -- 25 --capture ;;
  esac
  for run in Before After After Before Before After; do
    sh tmp/codecs/$run "$@" >>tmp/codecs/$test$run
  done
  tail -1 tmp/codecs/${test}After
done
set -e
for run in After Before Before After After Before Before After After Before; do
  sh tmp/codecs/$run 25 --capture >>tmp/codecs/check$run
done
```

## Measurements

Rows list batch size, reads, allocations, process CPU ms, wall ms, build and insert p95 ms, SQLite database bytes and client peak RSS bytes. Each trial names one target before the change. The next line gives its number, focused suite result, median vector and gate result. The first 12 ran 126 examples each. The final three ran 128 each. Each had eight PostgreSQL skips and no failures.

```text
R control [100, 0, 65068, 30.867, 30.898, 1.384, 0.224, 327680, 73793536] [100, 0, 65068, 38.452549999999995, 38.487049999999996, 1.7272999999999998, 0.26795, 376832.0, 84937932.8]
A control [100, 20, 241467, 106.453, 106.561, 5.539, 0.294, 487424, 75251712] [100, 20, 241467, 124.47599999999998, 124.65194999999999, 6.8988499999999995, 0.34729999999999994, 560537.6, 86671360.0]
1 R objects 64568 index types by column instead of enumerating positions
1 True [100, 0, 61068, 30.669, 30.714, 1.516, 0.232, 327680, 73482240] True
2 R objects 60568 reuse shared plain timestamp literals per column
2 True [100, 0, 45288, 21.397, 21.618, 0.981, 0.209, 327680, 73416704] True
3 R objects 44788 build the revision row from its fresh identity map
3 True [100, 0, 43288, 20.863, 20.887, 0.955, 0.184, 327680, 73367552] True
4 R objects 42788 avoid copying the revision key when no conflict clause is used
4 True [100, 0, 43168, 21.395, 21.45, 0.97, 0.204, 327680, 73170944] False
5 R objects 42788 share immutable foreign key name literals
5 True [100, 0, 43288, 21.026, 21.092, 0.986, 0.185, 327680, 73449472] False
6 A objects 240967 normalize only fresh audit row keys in place
6 True [100, 20, 239528, 105.056, 105.125, 5.693, 0.289, 487424, 75284480] True
7 A objects 239028 share explicit batch context conversion
7 True [100, 20, 237588, 98.942, 99.199, 5.239, 0.237, 487424, 75284480] True
8 A objects 237088 use symbol names directly for payload fields
8 True [100, 20, 235587, 99.928, 100.157, 5.396, 0.241, 487424, 75284480] True
9 A objects 235087 avoid reformatting the auditable type key
9 True [100, 20, 231607, 99.59, 99.871, 5.154, 0.256, 487424, 75169792] True
10 A objects 231107 use the same event time for explicit records in one insert
10 True [100, 20, 213788, 96.759, 96.863, 5.574, 0.264, 487424, 76120064] True
11 A objects 213288 build type keys once in each event
11 True [100, 20, 213788, 91.706, 91.905, 4.929, 0.241, 487424, 75874304] False
12 A objects 213288 skip empty exclusion union
12 True [100, 20, 211788, 89.373, 89.477, 4.843, 0.244, 487424, 75890688] True
[25, 20, 155995, 125.33159999999998, 125.89855, 8.92285, 0.1472, 296755.19999999995, 85371289.6] {'C': 7.625}
13 C build p95 ms 7.245 copy values under immutable column keys
13 True [25, 20, 155995, 110.425, 110.69, 7.538, 0.127, 258048, 74088448] False
14 C build p95 ms 7.245 limit quote cache to the first timestamp per column
14 True [25, 20, 155955, 114.561, 115.706, 8.374, 0.164, 258048, 74104832] False
15 C build p95 ms 7.245 serialize a row through its typed column map
15 True [25, 20, 156495, 128.691, 133.54, 11.042, 0.15, 258048, 74006528] False
```

Raw observations follow. The first three groups are the initial samples. A, R and C with a number name the trial. Before and After are alternating comparison runs. The check groups use five samples each.

```text
light
[10, 20, 27568, 13.146, 13.15, 0.829, 0.059, 102400, 68976640]
[10, 20, 27568, 12.987, 13.097, 0.801, 0.06, 102400, 69222400]
[10, 20, 27568, 12.623, 12.642, 0.769, 0.068, 102400, 69238784]
hot
[100, 20, 227367, 93.614, 93.949, 5.745, 0.374, 487424, 75776000]
[100, 20, 227368, 97.137, 97.645, 5.908, 0.284, 487424, 75431936]
[100, 20, 227368, 90.456, 90.534, 4.961, 0.222, 487424, 75661312]
revs
[100, 0, 41148, 20.676, 20.702, 0.946, 0.227, 327680, 73187328]
[100, 0, 41148, 21.268, 21.286, 1.029, 0.231, 327680, 73416704]
[100, 0, 41148, 20.855, 21.207, 1.093, 0.264, 327680, 73449472]
Rcontrol
[100, 0, 65068, 30.867, 30.898, 1.384, 0.218, 327680, 73744384]
[100, 0, 65068, 33.437, 33.467, 1.502, 0.233, 327680, 73859072]
[100, 0, 65068, 30.313, 30.345, 1.383, 0.224, 327680, 73793536]
Acontrol
[100, 20, 241467, 108.24, 108.393, 5.999, 0.294, 487424, 75235328]
[100, 20, 241468, 106.453, 106.561, 5.539, 0.302, 487424, 75366400]
[100, 20, 241467, 101.133, 101.343, 5.314, 0.25, 487424, 75251712]
R1
[100, 0, 61068, 30.044, 30.152, 1.354, 0.223, 327680, 73482240]
[100, 0, 61068, 32.625, 32.677, 1.679, 0.263, 327680, 73580544]
[100, 0, 61068, 30.669, 30.714, 1.516, 0.232, 327680, 73334784]
R2
[100, 0, 45288, 21.106, 21.135, 0.981, 0.19, 327680, 73859072]
[100, 0, 45288, 21.397, 21.618, 1.139, 0.254, 327680, 73416704]
[100, 0, 45288, 21.709, 21.736, 0.98, 0.209, 327680, 73285632]
R3
[100, 0, 43288, 20.863, 20.887, 0.955, 0.184, 327680, 73302016]
[100, 0, 43288, 22.138, 22.205, 1.105, 0.228, 327680, 73367552]
[100, 0, 43288, 20.715, 20.763, 0.931, 0.176, 327680, 73531392]
R4
[100, 0, 43168, 22.184, 22.227, 1.046, 0.21, 327680, 72908800]
[100, 0, 43168, 21.284, 21.32, 0.96, 0.196, 327680, 73170944]
[100, 0, 43168, 21.395, 21.45, 0.97, 0.204, 327680, 73383936]
R5
[100, 0, 43288, 20.774, 20.797, 0.969, 0.178, 327680, 73203712]
[100, 0, 43288, 21.026, 21.092, 0.987, 0.227, 327680, 73580544]
[100, 0, 43288, 21.216, 21.318, 0.986, 0.185, 327680, 73449472]
A6
[100, 20, 239528, 104.576, 104.658, 5.693, 0.304, 487424, 75235328]
[100, 20, 239527, 105.056, 105.125, 5.416, 0.289, 487424, 75284480]
[100, 20, 239528, 108.121, 108.261, 5.919, 0.289, 487424, 75726848]
A7
[100, 20, 237588, 98.942, 99.199, 5.239, 0.237, 487424, 75186176]
[100, 20, 237588, 97.267, 97.492, 5.037, 0.228, 487424, 75333632]
[100, 20, 237588, 105.519, 105.865, 5.403, 0.361, 487424, 75284480]
A8
[100, 20, 235587, 99.928, 100.157, 5.396, 0.258, 487424, 75284480]
[100, 20, 235587, 101.93, 102.034, 5.664, 0.241, 487424, 75694080]
[100, 20, 235588, 96.779, 96.966, 4.955, 0.237, 487424, 74907648]
A9
[100, 20, 231607, 99.59, 99.871, 5.11, 0.256, 487424, 75169792]
[100, 20, 231605, 100.143, 100.306, 5.272, 0.263, 487424, 75317248]
[100, 20, 231607, 99.221, 99.455, 5.154, 0.233, 487424, 75104256]
A10
[100, 20, 213788, 88.852, 88.913, 4.781, 0.228, 487424, 75776000]
[100, 20, 213788, 97.968, 98.049, 5.574, 0.264, 487424, 76120064]
[100, 20, 213787, 96.759, 96.863, 5.699, 0.284, 487424, 76120064]
A11
[100, 20, 213788, 92.761, 93.096, 5.158, 0.235, 487424, 76234752]
[100, 20, 213788, 91.706, 91.905, 4.929, 0.257, 487424, 75612160]
[100, 20, 213787, 90.198, 90.36, 4.805, 0.241, 487424, 75874304]
A12
[100, 20, 211788, 91.404, 91.483, 4.78, 0.225, 487424, 75857920]
[100, 20, 211788, 89.373, 89.477, 4.843, 0.246, 487424, 76136448]
[100, 20, 211787, 88.801, 89.024, 5.366, 0.244, 487424, 75890688]
ABefore
[100, 20, 227368, 92.775, 93.014, 5.268, 0.267, 487424, 75726848]
[100, 20, 227368, 92.94, 93.057, 5.291, 0.272, 487424, 75612160]
[100, 20, 227368, 91.519, 91.576, 4.91, 0.259, 487424, 75431936]
AAfter
[100, 20, 215748, 97.905, 98.131, 5.494, 0.297, 487424, 75907072]
[100, 20, 215747, 97.502, 97.615, 5.37, 0.336, 487424, 75972608]
[100, 20, 215747, 98.553, 98.659, 5.12, 0.273, 487424, 76398592]
RBefore
[100, 0, 41148, 20.45, 20.469, 0.976, 0.23, 327680, 73613312]
[100, 0, 41148, 18.699, 18.701, 0.824, 0.182, 327680, 73482240]
[100, 0, 41148, 19.754, 19.795, 0.902, 0.182, 327680, 73203712]
RAfter
[100, 0, 43288, 20.909, 20.929, 0.958, 0.213, 327680, 73695232]
[100, 0, 43288, 20.445, 20.481, 0.936, 0.184, 327680, 73482240]
[100, 0, 43288, 20.587, 20.668, 1.018, 0.189, 327680, 73252864]
CBefore
[25, 20, 145354, 94.469, 94.752, 5.11, 0.078, 258048, 73760768]
[25, 20, 145352, 100.649, 100.839, 5.325, 0.095, 258048, 73580544]
[25, 20, 145352, 97.407, 97.546, 5.047, 0.098, 258048, 73842688]
CAfter
[25, 20, 155995, 106.998, 107.223, 7.397, 0.106, 258048, 73842688]
[25, 20, 155995, 106.544, 106.675, 7.625, 0.128, 258048, 74121216]
[25, 20, 155995, 108.984, 109.477, 7.759, 0.117, 258048, 74235904]
C13
[25, 20, 155994, 109.13, 109.342, 7.538, 0.092, 258048, 74088448]
[25, 20, 155995, 110.425, 110.69, 7.293, 0.127, 258048, 73793536]
[25, 20, 155995, 112.167, 112.581, 8.28, 0.16, 258048, 74203136]
C14
[25, 20, 155954, 114.561, 115.706, 8.539, 0.164, 258048, 74006528]
[25, 20, 155955, 117.706, 118.719, 8.374, 0.168, 258048, 74383360]
[25, 20, 155955, 110.577, 110.796, 7.462, 0.147, 258048, 74104832]
C15
[25, 20, 156495, 128.691, 133.54, 12.066, 0.15, 258048, 73580544]
[25, 20, 156495, 117.055, 117.924, 7.774, 0.167, 258048, 74006528]
[25, 20, 156495, 131.329, 135.762, 11.042, 0.136, 258048, 74137600]
checkBefore
[25, 20, 145353, 101.424, 101.58, 5.359, 0.095, 258048, 74022912]
[25, 20, 145352, 102.639, 102.82, 5.27, 0.085, 258048, 73957376]
[25, 20, 145354, 100.081, 100.262, 5.236, 0.106, 258048, 74121216]
[25, 20, 145353, 103.323, 103.571, 5.588, 0.121, 258048, 73793536]
[25, 20, 145352, 102.971, 103.25, 5.602, 0.088, 258048, 73842688]
checkAfter
[25, 20, 155995, 109.164, 109.371, 7.254, 0.121, 258048, 73924608]
[25, 20, 155995, 109.859, 110.366, 7.816, 0.107, 258048, 73695232]
[25, 20, 155996, 113.622, 114.384, 8.065, 0.108, 258048, 74252288]
[25, 20, 155994, 114.174, 114.694, 8.573, 0.125, 258048, 74055680]
[25, 20, 155994, 112.082, 112.342, 7.634, 0.112, 258048, 73875456]
```

Recompute the resource gates from this file. Expected passing trials are [1, 2, 3, 6, 7, 8, 9, 10, 12]. This checks recorded numbers. The review decision to drop trial 9 remains separate.

```sh
ruby - docs/issues/20261219212053_history-column-codecs.md <<'RUBY'
require "json"
LINES = File.readlines(ARGV.fetch(0), chomp: true)
def series(name)
  start = LINES.index(name) || abort(name)
  LINES.slice(start + 1, 3).map { |line| JSON.parse(line) }.transpose
end
accepted = []
{"R" => 1..5, "A" => 6..12, "C" => 13..15}.each do |work, trials|
  control = series(work == "C" ? "CAfter" : "#{work}control")
  limits = control.map { |values| values.max * 1.15 }
  limits[0..2] = control.first(3).map { |values| values.sort[1] }
  primary, step = work == "C" ? [5, 0.38] : [2, 500]
  best = control[primary].sort[1]
  trials.each do |trial|
    values = series("#{work}#{trial}").map { |numbers| numbers.sort[1] }
    next unless values[primary] <= best - step
    next unless values.zip(limits).all? { |value, limit| value <= limit }
    accepted << trial
    best = values[primary]
  end
  final = series("#{work}After").map { |numbers| numbers.sort[1] }
  abort work unless final.zip(limits).all? { |value, limit| value <= limit }
end
p accepted
RUBY
```

## Next

Review retained rows for unencrypted values or malformed history, especially before changing application read policies. Regenerate queued statements. The library did not migrate any data. The [capture profile](20261219213637_audit-replay-and-capture.md) covers the standard callback workload. Measure nested values and actual application codecs separately. Test distributed and remote database workloads separately. No atomic allocation guarantee was added for delayed SQL.

## Source

- docs/changelogs/20261219212053_history-column-codecs.md
- docs/issues/20261219204723_history-interruptions-and-identity.md
- lib/active_version/history_sql.rb
- spec/integration/history_codecs_spec.rb
- spec/integration/audit_payload_writers_spec.rb
- spec/integration/history_identity_writers_spec.rb
- usr/scripts/check_history_mutations.rb
- benchmarks/audit_batch.rb
