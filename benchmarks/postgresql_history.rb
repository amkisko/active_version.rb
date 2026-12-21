# frozen_string_literal: true

require_relative "pressure_probe"
require_relative "../spec/support/database"
require_relative "../spec/support/models"

def milliseconds(clock = Process::CLOCK_MONOTONIC)
  Process.clock_gettime(clock, :float_millisecond)
end

def percentiles(stages)
  stages.transpose.map { |values| values.sort.fetch((values.size * 0.95).ceil - 1).round(3) }
end

def measure(connection, table)
  2.times { yield }
  reads = 0
  listener = lambda do |*args|
    event = args.last
    reads += 1 if event.fetch(:sql).start_with?("SELECT") && !event[:cached]
  end
  GC.start
  objects = GC.stat(:total_allocated_objects)
  cpu = milliseconds(Process::CLOCK_PROCESS_CPUTIME_ID)
  wall = milliseconds
  stages = ActiveSupport::Notifications.subscribed(listener, "sql.active_record") { Array.new(20) { yield } }
  wall = milliseconds - wall
  cpu = milliseconds(Process::CLOCK_PROCESS_CPUTIME_ID) - cpu
  objects = GC.stat(:total_allocated_objects) - objects
  bytes = connection.select_value("SELECT pg_total_relation_size('#{table}')")
  [reads, objects, cpu.round(3), wall.round(3), *percentiles(stages), bytes]
end

def branch(connection, size)
  DatabaseHelper.define_schema
  post = Post.create!(title: "live", body: "fixed")
  PostRevision.insert_all!((1..size).map { |version| {post_id: post.id, version: version, title: version.to_s, body: "fixed"} })
  Post.without_auditing do
    measure(connection, "post_revisions") do
      times = nil
      Post.transaction(requires_new: true) do
        start = milliseconds
        abort "wrong selection" unless post.switch_to!(1) && post.title == "1"
        selected = milliseconds
        post.update!(title: "next")
        times = [selected - start, milliseconds - selected]
        abort "wrong edit" unless post.revisions.pluck(:version, :title) == [[1, "1"]] && post.reload.title == "next"
        raise ActiveRecord::Rollback
      end
      abort "wrong rollback" unless post.reload.title == "live" && post.current_version == size && post.revisions.count == size
      times
    end
  end
end

def audit(connection, size)
  sql = ActiveVersion::Database::Triggers::PostgreSQL
  fields = Array.new(size) { |index| "field_#{index}" }
  connection.execute("CREATE TABLE wide_records (id bigint PRIMARY KEY, #{fields.map { |key| "#{key} int DEFAULT 0" }.join(", ")})")
  connection.execute(<<~SQL)
    CREATE TABLE wide_audits (
      auditable_id bigint, auditable_type text, action text, audited_changes jsonb,
      version integer, audited_context jsonb, created_at timestamp, updated_at timestamp,
      UNIQUE (auditable_type, auditable_id, version)
    )
  SQL
  connection.execute(sql.generate_audit_trigger_function("wide_records", "wide_audits"))
  connection.execute(sql.generate_audit_trigger("wide_records"))
  connection.execute("INSERT INTO wide_records (id) VALUES (1)")
  updates = ["field_0 = field_0", "field_0 = field_0 + 1", fields.map { |key| "#{key} = #{key} + 1" }.join(", ")]
  result = measure(connection, "wide_audits") do
    updates.map do |changes|
      start = milliseconds
      connection.execute("UPDATE wide_records SET #{changes}")
      milliseconds - start
    end
  end
  check_audits(connection, fields)
  result
end

def check_audits(connection, fields)
  rows = connection.select_rows("SELECT version, audited_changes FROM wide_audits ORDER BY version")
  abort "wrong versions" unless rows.map(&:first) == (1..45).to_a
  rows.drop(1).each_slice(2).with_index do |(sparse, dense), index|
    abort "wrong sparse change" unless JSON.parse(sparse.last) == {"field_0" => [2 * index, 2 * index + 1]}
    expected = fields.to_h { |key| [key, [index, index + 1]] }
    expected["field_0"] = [2 * index + 1, 2 * index + 2]
    abort "wrong dense change" unless JSON.parse(dense.last) == expected
  end
end

if ARGV.first == "--self-test"
  sample = percentiles((1..20).map { |i| [21 - i, i + 100, i + 200] })
  abort "incorrect stage p95" unless sample == [19, 119, 219]
  puts JSON.generate(sample)
  exit
end

mode, size = ARGV
size = Integer(size)
abort "expected branch or audit and positive size" unless %w[branch audit].include?(mode) && size.positive?
abort "set TEST_DB_NAME for a disposable database" if ENV["TEST_DB_NAME"].to_s.empty?
ActiveRecord::Base.establish_connection(DatabaseHelper.postgresql_connection_config)
DatabaseHelper.assert_polyrun_database!
ActiveRecord::Schema.verbose = false
connection = Post.connection
connection.transaction do
  # Only the new schema is visible when defining and dropping fixture tables.
  connection.execute("CREATE SCHEMA av_probe")
  connection.execute("SET LOCAL search_path TO av_probe")
  results = (mode == "branch") ? branch(connection, size) : audit(connection, size)
  puts JSON.generate([mode, size, *results])
  raise ActiveRecord::Rollback
end
