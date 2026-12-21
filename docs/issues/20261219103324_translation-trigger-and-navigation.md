# Translation isolation, trigger migrations and revision navigation

## Participants

Andrei Makarov (@amkisko)

## Decisions

This pass ran on 2026-12-19 from 10:33:24 to 10:49:14 UTC on the working tree at 0e5e5a5, including earlier uncommitted changes. The comparison uses the library saved at the start of this pass. Keep the existing dependencies and SQL allocation contract. Update the RFC-0008 draft so adjacent moves retain the observed branch. Explicit selection still starts a fresh comparison.

## Effects

1. High impact, high confidence. A translated scope used the source id instead of the configured key. Swapping the two external ids returned another owner's row on SQLite and a type error on PostgreSQL. A first join fix let merge replace a caller's locale restriction. The scope now intersects both restrictions on the association join. A two-tenant fixture checks composite keys and a write after scope construction. Pending copies must match the source, and removal hides a stored copy. This addresses source isolation within the caller's relation. Applications still authorize the source and readable fields.
2. High impact when an application accepts an arbitrary field name, reproduced locally. Passing a model command as an attribute invoked it. Read attributes through the record. A locale collection formerly broadened a predicate. Exact lookups now accept one nonblank string or symbol. Two exact lookups across 41 locales instantiated 82 records before the fix and at most two under the new test. Exact persisted reads check the database. Other-language fallback may scan the remaining locales in batches of 32. Applications should supply only trusted presence checks.
3. High impact, high confidence. After an undo a peer could extend history. Another undo or redo refreshed the whole selection, so an edit could discard an unseen row. A replaced redo slot also wrote the wrong live value. For a selected list S of triples (version, row key, updated_at), undo now prepends the predecessor, and redo selects tail(S) after verifying its first triple. The edit still compares the entire selected suffix under lock. Rollback retains the original list. The check protects history deletion. Navigation writes the live source, which still needs application locking. Identical keys and timestamps cannot reveal in-place rewrites.
4. High impact, high confidence. A failed default translation could leave its source committed. The source now rolls back. Destination-only identity declarations missed stored revisions and translations. Loading the named destination first left validators on obsolete columns. Repeating setup made one validation issue 8 revision or 12 translation uniqueness reads in the focused SQLite run. Only the current signature runs now, with one query in either case. A real notification subscriber exposed another read of the literal locale method. The tests check create, update and destroy notifications on a language column.
5. High impact, high confidence on PostgreSQL 18.1. Both generated migrations referenced missing tables. The tests execute up and down and compare versions, actions and shared fields with Ruby for a short create and update trace. A later BEFORE trigger could cancel the update after a phantom snapshot. AFTER UPDATE records OLD only after the row changes. Record equality failed with json. A trial JSONB conversion lost the difference between SQL NULL and JSON null. Compare row text and test both cases. Textual changes such as JSON whitespace may count. Duplicate payload columns and reserved destination columns are removed. A metadata-only declaration fails at generation. Existing installations require a separate migration.
6. The first translation scope mutation survived because the caller already constrained the locale. The additional control omits the caller constraint. The final mutation run detects both removal of the requested locale and replacement of a caller constraint, plus reassigned pending copies and a silently refreshed undo branch. The regression set covers only the tested schemas and interleavings.

All probes use synthetic fields. Active Support subscribers can see translation records, the source and locale. No new identifiers, logging or external recipients were introduced. Review consumer subscriptions and retention separately. The paths have no device, remote service, queue, browser, native UI or learned model. The README and test commands were reviewed as plain text. This pass did not exercise a live deployment, production data, remote latency or every CI runtime.

## Reproduction

Use an isolated cluster. Tests clear their tables. SQLite runs below used the fallback with no PostgreSQL environment or reachable default server. Use a shell with brace expansion. The first SQLite translation run had 7 failures in 24 examples. PostgreSQL added two missing-table failures in 26. The first boundary run had four failures. The opening read count varied with earlier setups, so the final budget isolates the 39 moves after opening. It measured 58 before the redundant existence check was removed and now allows 39. The trigger tests initially included a fixture cleanup failure. After fixing cleanup the three independent failures were duplicate columns, a cancelled write and json equality. The next null test failed once. The later SQLite rounds reproduced three scope and pending-copy failures, the subscriber failure and two named-load failures.

```sh
mkdir -p tmp/locale/base
cp -R lib tmp/locale/base/
gem build active_version.gemspec --output tmp/locale/base.gem
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/{translations,configurable_identity}_spec.rb
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/revision_boundaries_spec.rb
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/revision_boundaries_spec.rb -e 'reads at most'
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/configurable_identity_spec.rb spec/active_version/database/triggers/postgresql_spec.rb
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/configurable_identity_spec.rb -e 'destination-owned'
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/translations_spec.rb
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/configurable_identity_spec.rb
POLYRUN_COVERAGE_DISABLE=1 HISTORY_TRIPLES=1 bin/rspec
bundle exec ruby usr/scripts/check_history_mutations.rb
RUBOCOP_CACHE_ROOT=tmp/locale/rubocop make lint
git diff --check
gem build active_version.gemspec --output tmp/locale/final.gem
bundle exec ruby -rrubygems/package -e 'ARGV.each { |f| package = Gem::Package.new(f); package.verify; files = package.spec.files; abort unless files.include?("lib/active_version/identity.rb") && files.none? { |name| name.start_with?("benchmarks/", "tmp/") }; p [f, File.size(f), files.size] }' tmp/locale/{base,final}.gem
```

SQLite ran 861 examples, zero failures, 34 pending. The 18 controls and their mutations passed detection. RuboCop inspected 156 files with no offenses after a correction to the probe parameter names and formatting. RBS and the whitespace check passed. The two verified packages contained 77 paths each, increasing from 80384 to 81408 compressed bytes. No dependency or publication change.

The earlier local test cluster had a template and five test shards. Its socket was private to this checkout. The following commands show the connection used for the PostgreSQL runs.

```sh
pg_ctl -D tmp/writers/data -l "$PWD/tmp/locale/server.log" -o "-h '' -k $PWD/tmp/locale -p 55448" -w start
export PGHOST="$PWD/tmp/locale" PGPORT=55448 PGUSER=postgres TEST_DB_NAME=active_version_test POLYRUN_COVERAGE_DISABLE=1
bundle exec rspec spec/integration/{translations,configurable_identity,generated_triggers}_spec.rb
bundle exec rspec spec/integration/postgresql_trigger_contract_spec.rb
unset POLYRUN_COVERAGE_DISABLE
HISTORY_TRIPLES=1 bundle exec rspec
POLYRUN_COVERAGE_DISABLE=1 HISTORY_TRIPLES=1 BUNDLE_GEMFILE=gemfiles/rails72.gemfile bundle exec rspec spec/integration/{translations,configurable_identity,generated_triggers,postgresql_trigger_contract,revision_boundaries,revision_traces,revisions}_spec.rb
unset TEST_DB_NAME POLYRUN_COVERAGE_DISABLE
POLYRUN_COVERAGE=1 ./bin/polyrun parallel-rspec --workers 5 --merge-failures -- env -u DATABASE_URL bundle exec rspec
./bin/polyrun merge-coverage -i 'coverage/polyrun-fragment-worker*.json' -o tmp/locale/merged.json --format json,cobertura,console
pg_ctl -D tmp/writers/data -m fast -w stop
```

Active Record 8.1.3 ran 861 examples with zero failures and no pending examples. The Rails 7.2.3.2 subset ran 85 with zero failures. Both included all 343 contiguous command triples. The five parallel workers exited 0. Merging only worker fragments measured 3175 of 3382 lines across 40 files (93.88 percent). The cluster stopped after the runs.

## Navigation pressure

Ruby 4.0.2 on arm64 Darwin 24 with in-memory SQLite. One warm traversal rolls back. Each measured traversal runs in an outer transaction with audit callbacks off. At depth n, undo must visit n through 1, then redo must visit 2 through n+1 and finish with the original live title. Verify the cursor and title on every step, then the persisted live title and snapshot count. One SQL SELECT is the read unit. Redo and undo formerly transferred a growing or shrinking suffix on every move. For this dense history those suffix lengths summed to n(n+2) across the round trip. Sharing tails makes the number of retained cursor nodes linear in the moves, with one initial suffix read. Explicit switch and edit validation still cost O(s) for s selected rows. No general wall-time bound follows from the count.

Calibrate with distinct nearest-rank p95 values [19,119]. The first depth-20 sample separated undo 0.689 and redo 0.583 ms from CPU 20.555 and wall 20.605 ms. Each line below records depth, SELECTs, allocations, process CPU ms, wall ms, undo p95 ms, redo p95 ms, SQLite page bytes and process_lifetime peak RSS bytes. CPU is an energy proxy. Network is not_in_scope. RSS covers the whole child. Each sample has a fresh parent. The wrapper used on macOS is reproduced below. Run the pre-change samples on the saved library with the same probe and support files.

```sh
bundle exec ruby benchmarks/revision_navigation.rb --self-test
cat >tmp/locale/sample <<'SH'
set -e
for n in "$@"; do
python3 -c 'import json,resource,subprocess,sys
row=json.loads(subprocess.check_output(["bundle","exec","ruby","benchmarks/revision_navigation.rb",sys.argv[1]]))
print(json.dumps(row+[resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss*(1 if sys.platform=="darwin" else 1024)]))' "$n"
done
SH
sh tmp/locale/sample 20 20 20 100 100 100
POLYRUN_COVERAGE_DISABLE=1 bin/rspec spec/integration/revision_boundaries_spec.rb spec/integration/revision_traces_spec.rb spec/integration/revisions_spec.rb
sh tmp/locale/sample 100 100 100
sh tmp/locale/sample 20 20 20 100 100 100 400 400 400
mkdir -p tmp/locale/base/{benchmarks,spec/support}
cp benchmarks/{pressure_probe,revision_navigation}.rb tmp/locale/base/benchmarks/
cp spec/support/{database,models}.rb tmp/locale/base/spec/support/
sed 's|benchmarks/revision_navigation|tmp/locale/base/benchmarks/revision_navigation|' tmp/locale/sample >tmp/locale/before
bundle exec ruby tmp/locale/base/benchmarks/revision_navigation.rb --self-test
sh tmp/locale/before 100 400 400 400
sh tmp/locale/sample 20 20 20 100 100 100 400 400 400
```

The depth-100 baseline median was 504 reads, 177204 allocations, 104.971 CPU ms, 105.119 wall ms and 0.753 and 0.558 ms for the two p95s. The branch correctness fix cut allocations to 104478 and reads to 305 but still failed the adjacent-move budget. From that starting point run ten separate trials. The primary metric is the median allocation count, strictly below the best accepted value before each trial. Keep median reads at most 305, CPU and wall at most 121 ms each, undo and redo p95 at most 0.87 and 0.65 ms, storage at most 77824 bytes and peak RSS at most 83100000 bytes. Timing and RSS bounds use roughly 15 percent headroom on baseline medians. Revert a failed trial before the next change. No continuous timing limits changed.

The focused suite ran 44 examples in each trial with zero failures and two PostgreSQL skips. Each list item gives the proposed change, allocation ceiling, median result and outcome. The failed latency gates record noisy local observations. They do not establish that the specific change caused the delay.

1. Skip exists for an established cursor, at most 104477, measured 94281, kept.
2. Use captured head for first undo, at most 94280, measured 94179, reverted for redo p95.
3. Skip disabled debounce lookup, at most 94280, measured 94134, reverted for wall and undo p95.
4. Freeze literals, at most 94280, measured 94276, kept.
5. Ordered take for adjacent rows, at most 94275, measured 93876, kept.
6. Avoid copying revision metadata, at most 93875, measured 91476, kept.
7. Splat scalar or composite key directly, at most 91475, measured 91276, kept.
8. Target selected redo version, at most 91275, measured 87676, kept.
9. Use observed position for both first-undo reads, at most 87675, measured 87471, kept.
10. Resolve version column once per move, at most 87470, measured 87071, kept.

The final two runs both met the gate with 87071 allocations and 204 reads at depth 100. At depth 400 the final check reduced median reads from 2004 to 804, allocations from 1185804 to 345071, CPU from 522.729 to 249.544 ms and wall from 523.496 to 249.839 ms. RSS went from 109461504 to 73089024 bytes. Database pages stayed at 106496 bytes. The single depth-100 pre-change replay below confirms the original read and allocation counts and is excluded from all medians. The depth-400 comparison is exploratory.

## Raw samples

```text
baseline
[20, 104, 29844, 20.555, 20.605, 0.689, 0.583, 69632, 68337664]
[20, 104, 29844, 20.609, 20.689, 0.664, 0.426, 69632, 68960256]
[20, 104, 29844, 19.537, 19.576, 0.545, 0.57, 69632, 68370432]
[100, 504, 177204, 100.027, 100.408, 0.734, 0.532, 77824, 72368128]
[100, 504, 177204, 105.252, 105.403, 0.753, 0.632, 77824, 72204288]
[100, 504, 177204, 104.971, 105.119, 0.776, 0.558, 77824, 72089600]
shared suffix
[100, 305, 104478, 78.02, 78.135, 0.559, 0.502, 77824, 72482816]
[100, 305, 104478, 79.924, 80.38, 0.635, 0.531, 77824, 72155136]
[100, 305, 104478, 78.042, 78.145, 0.614, 0.366, 77824, 71958528]
trial 1
[100, 206, 94281, 71.372, 71.604, 0.501, 0.493, 77824, 72138752]
[100, 206, 94281, 72.136, 72.249, 0.596, 0.495, 77824, 72187904]
[100, 206, 94281, 71.121, 71.338, 0.462, 0.523, 77824, 72073216]
trial 2
[100, 205, 94179, 74.352, 75.393, 0.368, 0.743, 77824, 72548352]
[100, 205, 94179, 98.226, 116.814, 2.033, 1.179, 77824, 71860224]
[100, 205, 94179, 74.709, 75.447, 0.535, 0.539, 77824, 71876608]
trial 3
[100, 205, 94134, 110.109, 214.063, 1.212, 3.003, 77824, 72761344]
[100, 205, 94134, 72.148, 76.903, 0.379, 0.36, 77824, 72384512]
[100, 205, 94134, 86.635, 157.15, 3.316, 0.593, 77824, 72073216]
trial 4
[100, 206, 94276, 69.952, 70.042, 0.369, 0.475, 77824, 72400896]
[100, 206, 94276, 68.889, 68.989, 0.461, 0.392, 77824, 72450048]
[100, 206, 94276, 69.365, 69.534, 0.476, 0.397, 77824, 72531968]
trial 5
[100, 206, 93876, 70.902, 71.256, 0.546, 0.487, 77824, 72187904]
[100, 206, 93876, 69.583, 69.712, 0.42, 0.492, 77824, 72220672]
[100, 206, 93876, 70.068, 70.25, 0.472, 0.475, 77824, 72318976]
trial 6
[100, 206, 91476, 67.647, 67.788, 0.421, 0.414, 77824, 72105984]
[100, 206, 91476, 68.23, 68.344, 0.444, 0.402, 77824, 72204288]
[100, 206, 91476, 68.479, 68.611, 0.472, 0.399, 77824, 72302592]
trial 7
[100, 206, 91276, 72.851, 77.353, 0.348, 0.743, 77824, 72450048]
[100, 206, 91276, 75.455, 77.121, 0.623, 0.566, 77824, 72138752]
[100, 206, 91276, 68.845, 68.907, 0.342, 0.44, 77824, 72024064]
trial 8
[100, 206, 87676, 65.372, 65.494, 0.492, 0.359, 77824, 72056832]
[100, 206, 87676, 65.737, 65.905, 0.379, 0.384, 77824, 72433664]
[100, 206, 87676, 65.939, 65.995, 0.407, 0.438, 77824, 72204288]
trial 9
[100, 204, 87471, 65.583, 65.689, 0.477, 0.392, 77824, 72548352]
[100, 204, 87471, 66.456, 66.534, 0.437, 0.29, 77824, 72056832]
[100, 204, 87471, 67.241, 67.436, 0.516, 0.405, 77824, 72499200]
trial 10
[100, 204, 87071, 70.695, 72.841, 0.575, 0.497, 77824, 72204288]
[100, 204, 87071, 69.653, 70.859, 0.593, 0.426, 77824, 72237056]
[100, 204, 87071, 66.153, 66.319, 0.526, 0.324, 77824, 72450048]
final
[20, 44, 18272, 13.544, 13.571, 0.694, 0.289, 69632, 68517888]
[20, 44, 18272, 12.968, 13.021, 0.48, 0.305, 69632, 68009984]
[20, 44, 18272, 12.963, 13.038, 0.41, 0.347, 69632, 68485120]
[100, 204, 87071, 65.547, 65.605, 0.395, 0.339, 77824, 72531968]
[100, 204, 87071, 66.141, 66.213, 0.418, 0.334, 77824, 72876032]
[100, 204, 87071, 64.495, 64.561, 0.416, 0.343, 77824, 72417280]
[400, 804, 345071, 250.75, 251.148, 0.427, 0.368, 106496, 73465856]
[400, 804, 345071, 252.407, 252.973, 0.448, 0.409, 106496, 72810496]
[400, 804, 345071, 248.895, 249.807, 0.438, 0.387, 106496, 72974336]
baseline replay and depth 400
[100, 504, 177204, 106.066, 106.232, 0.705, 0.61, 77824, 72351744]
[400, 2004, 1185804, 521.179, 522.341, 0.855, 0.784, 106496, 110133248]
[400, 2004, 1185804, 522.729, 523.496, 0.883, 0.784, 106496, 109461504]
[400, 2004, 1185804, 543.8, 544.782, 0.918, 0.932, 106496, 105234432]
final repeat
[20, 44, 18272, 13.879, 13.927, 0.634, 0.327, 69632, 68239360]
[20, 44, 18272, 15.575, 18.883, 1.966, 0.546, 69632, 68108288]
[20, 44, 18272, 13.537, 13.631, 0.722, 0.286, 69632, 68255744]
[100, 204, 87071, 65.337, 65.565, 0.404, 0.394, 77824, 71925760]
[100, 204, 87071, 62.56, 62.719, 0.373, 0.303, 77824, 72007680]
[100, 204, 87071, 60.625, 60.739, 0.338, 0.294, 77824, 72335360]
[400, 804, 345071, 249.544, 249.811, 0.41, 0.342, 106496, 73498624]
[400, 804, 345071, 249.492, 249.839, 0.415, 0.351, 106496, 73023488]
[400, 804, 345071, 250.933, 251.296, 0.411, 0.361, 106496, 73089024]
```

## Next

Measure PostgreSQL row transfer and retained state during explicit switches and edits of deep histories. Include wide rows, other data types and existing trigger installations in the next parity run. Continue to serialize detached SQL generation and execution through commit. Review existing audit, revision and translation rows against application retention policy outside this synthetic suite.

## Source

- rfcs/0008-revision-branch-edits.md
- docs/issues/20261219100221_revision-branch-and-writer-pressure.md
- spec/integration/revision_boundaries_spec.rb
- spec/integration/configurable_identity_spec.rb
- spec/integration/translations_spec.rb
- spec/integration/generated_triggers_spec.rb
- spec/integration/postgresql_trigger_contract_spec.rb
- benchmarks/revision_navigation.rb
- usr/scripts/check_history_mutations.rb
