# Audit replay counterexamples

## Participants

Andrei Makarov (@amkisko)

## Decisions

Check a single writer, stable identity, full scalar payloads, ordinary create and update callbacks and a successful outer commit. No filters, triggers, compaction or manual audit rows in the ordering experiment. Treat nested capture order as a proposed contract until RFC-0007 addresses it. Test compaction separately at the newest retained version.

## Effects

Both findings are observed on the working tree at 0e5e5a5 including the uncommitted audit changes. High confidence for the fixtures. Neither result identifies the first affected release.

1. High impact on history reads. With max_audits set to 1, changing only title left body and status intact in the source. Reading audit_revision(version: 2) returned only the final character of each unchanged string. A nil status raised NoMethodError on last. AuditCombiner#combine_audits merges a create payload with update pairs. AuditRecord#new_attributes interprets every field in an update as a pair. The existing merge example in spec/integration/audit_combiner_spec.rb checks the payload type, which passes even when replay fails. Start with a retained-state regression. Define encoding for unchanged fields, including nil and arrays, before changing the reader or stored format.
2. High impact on event order. An outer change from A to B followed by an inner change from B to C produced versions 1, 2, 3 with title payloads A, [B,C], [A,B]. The source committed C. The latest audit returned B. SQLBuilder#capture_audit_values swaps buffers. The inner executor writes before the outer buffer receives versions. The existing nested example in spec/integration/audit_batch_writers_spec.rb inserts a forced row and checks the final outer update. It does not cover two nested callback captures ending at the inner update. Preserve source order across accepted captures or explicitly reject unsupported nesting before the inner write. No concurrent connection is needed.

## Reproduction

Create tmp/writer-model/evidence and save this one-off probe as tmp/writer-model/public.rb from the checkout root. The default uses SQLite in memory. PostgreSQL requires an empty disposable writer_model_matrix database on a local socket. The probe creates test tables. Never point it at host data.

```ruby
require "./benchmarks/pressure_probe"
require "./spec/support/database"
require "./spec/support/models"
ActiveRecord::Schema.verbose = false
if ENV["MODEL_PG_SOCKET"]
  ActiveRecord::Base.establish_connection(adapter: "postgresql", host: ENV.fetch("MODEL_PG_SOCKET"),
    port: 55442, username: "postgres", database: "writer_model_matrix")
  abort "use an empty database" if ActiveRecord::Base.connection.data_sources.any?
else
  ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
end
DatabaseHelper.define_schema

[:normal, :flat, :nested, :rollback].each do |mode|
  cases = %w[A B C].repeated_permutation(2).map do |middle, last|
    post = Post.create!(title: "A", body: "old", status: "draft")
    writes = lambda do
      post.update!(title: middle)
      case mode
      when :nested
        PostAudit.batch_insert { post.update!(title: last) }
      when :rollback
        Post.transaction(requires_new: true) do
          PostAudit.batch_insert { post.update!(title: last) }
          raise ActiveRecord::Rollback
        end
      else
        post.update!(title: last)
      end
    end
    mode == :normal ? writes.call : PostAudit.batch_insert { writes.call }
    inputs = mode == :rollback ? ["A", middle] : ["A", middle, last]
    expected = inputs.chunk_while { |x, y| x == y }.map(&:first)
    rows = post.reload.audits.order(:version).to_a
    replay = rows.map { |row| post.audit_revision(version: row.version).title }
    pairs = rows.drop(1).map { |row| row.audited_changes["title"] }
    [post.title == expected.last, rows.map(&:version) == (1..expected.size).to_a,
      pairs == expected.each_cons(2).to_a, replay == expected]
  end
  p [mode, cases.size, *cases.transpose.map { |column| column.count(false) }]
end

[nil, "draft"].each do |status|
  post = Post.create!(title: "A", body: "old", status: status)
  Post.with_audited_options(max_audits: 1) { post.update!(title: "B") }
  fields = %w[title body status]
  live = post.reload.attributes.values_at(*fields)
  replay = begin
    post.audit_revision(version: 2).attributes.values_at(*fields)
  rescue NoMethodError => error
    [error.class.name, error.name]
  end
  p [live, replay]
end
```

Ruby 4.0.2 and Active Record 8.1.3. The second run used the isolated PostgreSQL 18.1 cluster from the writer investigation. Both adapters produced the same output. The diff was empty. The PostgreSQL server was stopped afterwards.

```sh
bundle exec ruby tmp/writer-model/public.rb > tmp/writer-model/evidence/matrix
export PGHOST="$PWD/tmp/writers" PGPORT=55442 PGUSER=postgres
createdb writer_model_matrix
MODEL_PG_SOCKET="$PGHOST" bundle exec ruby tmp/writer-model/public.rb > tmp/writer-model/evidence/matrix-pg
diff -u tmp/writer-model/evidence/matrix{,-pg}
```

Each mode reports case count followed by failures for the live title, version sequence, change pairs and replay at every version. Repeated assignments count only when a value changes. The final rows compare live and replayed fields in title, body, status order.

```text
[:normal, 9, 0, 0, 0, 0]
[:flat, 9, 0, 0, 0, 0]
[:nested, 9, 0, 0, 4, 4]
[:rollback, 9, 0, 0, 0, 0]
[["B", "old", nil], ["NoMethodError", :last]]
[["B", "old", "draft"], ["B", "d", "t"]]
```

## Next

The follow-up in docs/issues/20261219083311_executable-history-checks.md covers both fixes and their regression checks. Assess existing compacted rows separately before proposing any rewrite.

## Source

- docs/plans/20261219082823_executable-history-model.md
- rfcs/0007-audit-batch-writers.md
- lib/active_version/audits/sql_builder.rb
- lib/active_version/audits/has_audits/audit_combiner.rb
- lib/active_version/audits/audit_record.rb
