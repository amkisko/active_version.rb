# frozen_string_literal: true

require_relative "pressure_probe"
require_relative "../spec/support/database"
require_relative "../spec/support/models"

def milliseconds(clock = Process::CLOCK_MONOTONIC)
  Process.clock_gettime(clock, :float_millisecond)
end

def percentiles(dense, retained)
  [dense, retained].map { |values| values.sort.fetch((values.size * 0.95).ceil - 1).round(3) }
end

if ARGV.first == "--self-test"
  result = percentiles((1..20).to_a.reverse, (101..120).to_a)
  abort "incorrect stage p95" unless result == [19, 119]
  puts JSON.generate(result)
  exit
end

depth = Integer(ARGV.fetch(0))
abort "expected at least four versions" unless depth >= 4
rounds = [20, (20_000.0 / depth).ceil].min
check = ARGV.include?("--check")
ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
ActiveRecord::Schema.verbose = false
DatabaseHelper.define_schema

# Seed directly to isolate read cost. Real compaction is tested in audit_projection_spec.
def fixture(depth, compact:)
  post = Post.without_auditing { Post.create!(title: "last") }
  first = compact ? depth - 2 : 1
  PostAudit.connection.execute(<<~SQL)
    WITH RECURSIVE numbers(n) AS (
      SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < #{depth}
    )
    INSERT INTO post_audits (auditable_type, auditable_id, version, action, audited_changes, created_at, updated_at)
    SELECT 'Post', #{post.id}, n, CASE WHEN n = 1 THEN 'create' ELSE 'update' END,
      CASE
        WHEN n < #{first} THEN '{}'
        WHEN n = 1 THEN '{"body":"kept","title":"start"}'
        WHEN n = #{first} THEN '{"body":[null,"kept"],"title":["start","next"]}'
        WHEN n = #{depth} THEN '{"title":["next","last"],"status":["old",null]}'
        ELSE '{"title":["start","next"],"status":[null,"old"]}'
      END, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP FROM numbers
  SQL
  post
end

def replay(post, depth)
  start = milliseconds
  snapshot = post.audit_revision(version: depth)
  elapsed = milliseconds - start
  abort "incorrect replay" unless snapshot.title == "last" && snapshot.body == "kept" && snapshot.status.nil?
  elapsed
end

posts = [false, true].map { |compact| fixture(depth, compact: compact) }
posts.each { |post| replay(post, depth) }
GC.start
records = [0, 0]
stage = 0
listener = lambda do |*args|
  event = args.last
  records[stage] += event[:record_count] if event[:class_name] == "PostAudit"
end
reads = 0
reader = ->(*args) { reads += 1 if args.last.fetch(:sql).start_with?("SELECT") }
times = [[], []]
objects = GC.stat(:total_allocated_objects)
cpu = milliseconds(Process::CLOCK_PROCESS_CPUTIME_ID)
wall = milliseconds
ActiveSupport::Notifications.subscribed(reader, "sql.active_record") do
  ActiveSupport::Notifications.subscribed(listener, "instantiation.active_record") do
    rounds.times do
      posts.each_with_index do |post, index|
        stage = index
        times[index] << replay(post, depth)
      end
    end
  end
end
wall = milliseconds - wall
cpu = milliseconds(Process::CLOCK_PROCESS_CPUTIME_ID) - cpu
objects = GC.stat(:total_allocated_objects) - objects
connection = PostAudit.connection
bytes = connection.select_value("PRAGMA page_size") * connection.select_value("PRAGMA page_count")
puts JSON.generate([depth, rounds, reads, *records, objects, cpu.round(3), wall.round(3), *percentiles(*times), bytes])
if check
  abort "too many queries" unless reads.between?(1, 2 * rounds)
  abort "discarded events materialized" if records.last > 3 * rounds
end
